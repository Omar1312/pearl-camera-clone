// Persistent subject tracking: associates per-frame observations into stable tracked subjects.
// IDs survive across frames; boxes/confidence are smoothed; colour comes from real detections only.
import Foundation

public struct SubjectTrackingConfig: Equatable {
    public var smoothing: Double = 0.45
    public var minConfidence: Double = 0.25
    public var minBoxArea: Double = 0.0015
    public var confirmFrames: Int = 2
    public var maxMisses: Int = 4
    public var matchIou: Double = 0.12
    public var matchDistance: Double = 0.16
    public var stableMoveThreshold: Double = 0.045
    public var maxVelocity: Double = 0.30
    public var maxSubjects: Int = 14

    public init(smoothing: Double = 0.45, minConfidence: Double = 0.25, minBoxArea: Double = 0.0015,
                confirmFrames: Int = 2, maxMisses: Int = 4, matchIou: Double = 0.12,
                matchDistance: Double = 0.16, stableMoveThreshold: Double = 0.045,
                maxVelocity: Double = 0.30, maxSubjects: Int = 14) {
        self.smoothing = smoothing
        self.minConfidence = minConfidence
        self.minBoxArea = minBoxArea
        self.confirmFrames = confirmFrames
        self.maxMisses = maxMisses
        self.matchIou = matchIou
        self.matchDistance = matchDistance
        self.stableMoveThreshold = stableMoveThreshold
        self.maxVelocity = maxVelocity
        self.maxSubjects = maxSubjects
    }
}

public struct SubjectTrackingEngine {
    public var config: SubjectTrackingConfig
    public private(set) var frameIndex: Int = 0

    private struct Track {
        var id: String
        var type: SubjectType
        var label: String
        var box: NormRect
        var confidence: Double
        var source: ObservationKind
        var velocityX: Double
        var velocityY: Double
        var stableFrames: Int
        var misses: Int
        var ageFrames: Int
        var hits: Int
    }

    private var nextID = 1
    private var tracks: [Track] = []

    public init(config: SubjectTrackingConfig = SubjectTrackingConfig()) {
        self.config = config
    }

    public mutating func reset() {
        frameIndex = 0
        nextID = 1
        tracks = []
    }

    public mutating func update(observations: [SceneObservation]) -> [SceneSubject] {
        frameIndex += 1
        let incoming = filterAndSort(observations)
        var matchedTrackIndices = Set<Int>()
        var matchedObservationIndices = Set<Int>()

        // Greedy best-cost association: highest priority observation first.
        for (obsIdx, obs) in incoming.enumerated() {
            var bestTrack: Int?
            var bestCost = Double.greatestFiniteMagnitude
            for (tIdx, track) in tracks.enumerated() where !matchedTrackIndices.contains(tIdx) {
                guard typesCompatible(track.type, obsType(for: obs)) else { continue }
                let iou = track.box.iou(obs.box)
                let dist = hypot(track.box.midX - obs.box.midX, track.box.midY - obs.box.midY)
                let reach = max(config.matchDistance,
                                1.20 * max(track.box.width, track.box.height, obs.box.width, obs.box.height))
                guard iou >= config.matchIou || dist <= reach else { continue }
                let cost = (1.0 - iou) + dist * 2.0
                if cost < bestCost {
                    bestCost = cost
                    bestTrack = tIdx
                }
            }
            if let tIdx = bestTrack {
                matchedTrackIndices.insert(tIdx)
                matchedObservationIndices.insert(obsIdx)
                apply(obs, to: &tracks[tIdx])
            }
        }

        // Unmatched observations start new tracks.
        for (obsIdx, obs) in incoming.enumerated() where !matchedObservationIndices.contains(obsIdx) {
            guard tracks.count < config.maxSubjects else { break }
            let type = obsType(for: obs)
            let track = Track(id: "s\(nextID)", type: type, label: label(for: obs, type: type),
                              box: obs.box.clamped(), confidence: clampD(obs.confidence, 0, 1),
                              source: obs.kind, velocityX: 0, velocityY: 0,
                              stableFrames: 1, misses: 0, ageFrames: 1, hits: 1)
            nextID += 1
            tracks.append(track)
            matchedTrackIndices.insert(tracks.count - 1)
        }

        // Age unmatched tracks and drop stale ones.
        var survivors: [Track] = []
        survivors.reserveCapacity(tracks.count)
        for (idx, var track) in tracks.enumerated() {
            if matchedTrackIndices.contains(idx) {
                survivors.append(track)
            } else {
                track.misses += 1
                track.stableFrames = 0
                track.velocityX *= 0.5
                track.velocityY *= 0.5
                if track.misses <= config.maxMisses {
                    survivors.append(track)
                }
            }
        }
        tracks = survivors

        let output: [SceneSubject] = tracks.map { t in
            let motion = hypot(t.velocityX, t.velocityY)
            return SceneSubject(id: t.id, type: t.type, label: t.label, box: t.box,
                                confidence: t.confidence, stableFrames: t.stableFrames,
                                misses: t.misses, velocityX: t.velocityX, velocityY: t.velocityY,
                                motionMagnitude: motion, source: t.source,
                                isConfirmed: t.hits >= config.confirmFrames,
                                ageFrames: t.ageFrames)
        }
        return output.sorted { a, b in
            if a.isConfirmed != b.isConfirmed { return a.isConfirmed && !b.isConfirmed }
            let aa = a.box.area, ba = b.box.area
            if aa != ba { return aa > ba }
            return a.id < b.id
        }
    }

    // MARK: Matching helpers

    private func filterAndSort(_ observations: [SceneObservation]) -> [SceneObservation] {
        var filtered: [SceneObservation] = []
        for raw in observations {
            guard raw.confidence.isFinite, raw.box.x.isFinite, raw.box.y.isFinite,
                  raw.box.width.isFinite, raw.box.height.isFinite else { continue }
            let box = raw.box.clamped()
            guard box.area >= config.minBoxArea, box.area > 0 else { continue }
            guard raw.confidence >= config.minConfidence else { continue }
            var normalized = raw
            normalized.box = box
            // Drop a face observation when a human-body observation already contains it.
            if normalized.kind == .face {
                let cx = box.midX, cy = box.midY
                let covered = observations.contains { other in
                    guard other.kind == .human else { return false }
                    let ob = other.box.clamped()
                    return ob.iou(box) >= 0.15 || (cx >= ob.minX && cx <= ob.maxX && cy >= ob.minY && cy <= ob.maxY)
                }
                if covered { continue }
            }
            filtered.append(normalized)
        }
        return filtered.sorted { a, b in
            let pa = priority(a.kind), pb = priority(b.kind)
            if pa != pb { return pa > pb }
            if a.confidence != b.confidence { return a.confidence > b.confidence }
            return a.box.area > b.box.area
        }
    }

    private func priority(_ kind: ObservationKind) -> Int {
        switch kind {
        case .human: return 6
        case .face: return 5
        case .animal: return 4
        case .rectangle: return 3
        case .classification: return 3
        case .objectness: return 2
        case .saliency: return 1
        }
    }

    private func typesCompatible(_ a: SubjectType, _ b: SubjectType) -> Bool {
        if a == b { return true }
        let weak: Set<SubjectType> = [.object, .other]
        return weak.contains(a) || weak.contains(b)
    }

    private func obsType(for obs: SceneObservation) -> SubjectType {
        switch obs.kind {
        case .face, .human:
            return .person
        case .animal:
            return .animal
        case .rectangle:
            let l = obs.label.lowercased()
            if ["architecture", "building", "window", "arch", "tower", "bridge", "facade", "column", "door", "skyscraper"].contains(where: { l.contains($0) }) {
                return .building
            }
            if obs.box.area >= 0.06 { return .building }
            let guess = SubjectTypeGuesser.guess(labels: [l])
            return guess == .other ? .object : guess
        case .classification, .saliency, .objectness:
            let guess = SubjectTypeGuesser.guess(labels: [obs.label.lowercased()])
            return guess == .other ? .object : guess
        }
    }

    private func label(for obs: SceneObservation, type: SubjectType) -> String {
        let raw = obs.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch obs.kind {
        case .face, .human:
            return "person"
        case .animal:
            return raw.isEmpty ? "animal" : raw
        case .rectangle:
            if !raw.isEmpty { return raw }
            return type == .building ? "architecture" : "detail"
        default:
            if !raw.isEmpty && raw != "subject" { return raw }
            if type == .building { return "architecture" }
            return "subject"
        }
    }

    private func apply(_ obs: SceneObservation, to track: inout Track) {
        let a = clampD(config.smoothing, 0.05, 1.0)
        let dx = obs.box.midX - track.box.midX
        let dy = obs.box.midY - track.box.midY
        let move = hypot(dx, dy)

        var vx = a * dx + (1 - a) * track.velocityX
        var vy = a * dy + (1 - a) * track.velocityY
        let speed = hypot(vx, vy)
        if speed > config.maxVelocity && speed > 0 {
            let s = config.maxVelocity / speed
            vx *= s
            vy *= s
        }

        track.box = NormRect(x: (1 - a) * track.box.x + a * obs.box.x,
                             y: (1 - a) * track.box.y + a * obs.box.y,
                             width: (1 - a) * track.box.width + a * obs.box.width,
                             height: (1 - a) * track.box.height + a * obs.box.height).clamped()
        track.confidence = clampD(a * clampD(obs.confidence, 0, 1) + (1 - a) * track.confidence, 0, 1)
        track.velocityX = vx
        track.velocityY = vy
        track.stableFrames = move <= config.stableMoveThreshold ? track.stableFrames + 1 : 1
        track.misses = 0
        track.ageFrames += 1
        track.hits += 1
        track.source = obs.kind

        let incomingType = obsType(for: obs)
        if track.type == .object || track.type == .other {
            track.type = incomingType
        }
        let raw = obs.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !raw.isEmpty && raw != "subject" && raw != "object" {
            track.label = label(for: obs, type: incomingType)
        }
        _ = move
    }
}
