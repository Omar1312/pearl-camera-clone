// Scene understanding: tracked subjects → photographic opportunities → ranked scene model.
// Opportunities are only created from confirmed tracked subjects / anchored labels or measured
// frame evidence (brightness). Nothing is invented when no subject exists.
import Foundation

public struct SceneUnderstandingConfig: Equatable {
    public var minOpportunityConfidence: Double = 0.35
    public var minOpportunityArea: Double = 0.0015
    public var minSubjectConfidence: Double = 0.30
    public var maxOpportunities: Int = 8
    public var dynamicVelocityThreshold: Double = 0.012
    public var symmetryTolerance: Double = 0.12
    public var symmetryVerticalTolerance: Double = 0.15
    public var nightLumaThreshold: Double = 0.22

    public init(minOpportunityConfidence: Double = 0.35, minOpportunityArea: Double = 0.0015,
                minSubjectConfidence: Double = 0.30, maxOpportunities: Int = 8,
                dynamicVelocityThreshold: Double = 0.012, symmetryTolerance: Double = 0.12,
                symmetryVerticalTolerance: Double = 0.15, nightLumaThreshold: Double = 0.22) {
        self.minOpportunityConfidence = minOpportunityConfidence
        self.minOpportunityArea = minOpportunityArea
        self.minSubjectConfidence = minSubjectConfidence
        self.maxOpportunities = maxOpportunities
        self.dynamicVelocityThreshold = dynamicVelocityThreshold
        self.symmetryTolerance = symmetryTolerance
        self.symmetryVerticalTolerance = symmetryVerticalTolerance
        self.nightLumaThreshold = nightLumaThreshold
    }
}

public struct SceneUnderstandingEngine {
    public var config: SceneUnderstandingConfig
    private var tracker: SubjectTrackingEngine

    public init(config: SceneUnderstandingConfig = SceneUnderstandingConfig(),
                trackingConfig: SubjectTrackingConfig = SubjectTrackingConfig()) {
        self.config = config
        self.tracker = SubjectTrackingEngine(config: trackingConfig)
    }

    public mutating func reset() {
        tracker.reset()
    }

    public mutating func update(_ input: SceneFrameInput, mode: PhotographyMode = .automatic) -> SceneUnderstanding {
        let tracked = tracker.update(observations: input.observations)
        let confirmed = tracked.filter {
            $0.isConfirmed && $0.misses == 0 && $0.confidence >= config.minSubjectConfidence
                && $0.box.area >= config.minOpportunityArea
        }

        var built: [SceneOpportunity] = []
        let urbanContext = input.classifiedLabels.contains { label in
            let l = label.lowercased()
            return ["street", "city", "crosswalk", "traffic", "alley", "sidewalk", "urban", "downtown"].contains { l.contains($0) }
        }
        let personCount = confirmed.filter { $0.type == .person }.count

        for subject in confirmed {
            guard subject.confidence >= config.minOpportunityConfidence else { continue }
            let rawLabel = subject.label.lowercased()
            var kind: OpportunityKind
            switch subject.type {
            case .person:
                if personCount >= 2 {
                    kind = .people
                } else if urbanContext {
                    kind = .street
                } else {
                    kind = .portrait
                }
            case .animal:
                kind = .animal
            case .building:
                kind = .architecture
            case .food:
                kind = .food
            case .landscape:
                kind = .landscape
            case .plant:
                kind = .plant
            case .vehicle:
                kind = .vehicle
            case .text, .object, .other:
                kind = OpportunityKind.infer(from: rawLabel) ?? .detail
            }
            let isDynamic: Bool = {
                switch kind {
                case .street, .people, .vehicle, .animal: return true
                default: return subject.motionMagnitude >= config.dynamicVelocityThreshold
                }
            }()
            let dynamicLabel = Self.displayLabel(kind: kind, rawLabel: rawLabel)
            let opp = makeOpportunity(subjectID: subject.id, kind: kind, label: dynamicLabel,
                                      box: subject.box, confidence: subject.confidence,
                                      subjectType: subject.type, isDynamic: isDynamic,
                                      mode: mode, input: input, confirmed: confirmed)
            built.append(opp)

            // Secondary real opportunities tied to the same building subject.
            if subject.type == .building {
                if let partner = confirmed.first(where: { other in
                    other.id != subject.id && other.type == .building
                        && abs((subject.box.midX + other.box.midX) - 1.0) <= config.symmetryTolerance
                        && abs(subject.box.midY - other.box.midY) <= config.symmetryVerticalTolerance
                        && Self.ratio(subject.box.area, other.box.area) >= 0.5
                        && Self.ratio(subject.box.area, other.box.area) <= 2.0
                }) {
                    let union = Self.unionBox(subject.box, partner.box)
                    let sym = makeOpportunity(subjectID: subject.id, kind: .symmetry, label: "SYMMETRY",
                                              box: union, confidence: min(subject.confidence, partner.confidence),
                                              subjectType: .building, isDynamic: false,
                                              mode: mode, input: input, confirmed: confirmed)
                    if !built.contains(where: { $0.kind == .symmetry && $0.subjectID == subject.id }) {
                        built.append(sym)
                    }
                }
                let inferred = OpportunityKind.infer(from: rawLabel)
                if inferred == .leadingLines || inferred == .geometric || inferred == .lighting {
                    let extra = makeOpportunity(subjectID: subject.id, kind: inferred!,
                                                label: Self.displayLabel(kind: inferred!, rawLabel: rawLabel),
                                                box: subject.box, confidence: subject.confidence,
                                                subjectType: .building, isDynamic: false,
                                                mode: mode, input: input, confirmed: confirmed)
                    if !built.contains(where: { $0.subjectID == subject.id && $0.kind == extra.kind }) {
                        built.append(extra)
                    }
                }
            }
        }

        // Night is measured from real luma, anchored to the strongest confirmed subject.
        if let mean = input.frame?.whole.mean, mean < config.nightLumaThreshold,
           let anchor = confirmed.max(by: { ($0.box.area * $0.confidence) < ($1.box.area * $1.confidence) }),
           !built.contains(where: { $0.kind == .night }) {
            built.append(makeOpportunity(subjectID: anchor.id, kind: .night, label: "NIGHT",
                                         box: anchor.box, confidence: anchor.confidence,
                                         subjectType: anchor.type, isDynamic: false,
                                         mode: mode, input: input, confirmed: confirmed))
        }

        // Deduplicate by stable id, keep the highest potential copy.
        var byID: [String: SceneOpportunity] = [:]
        for opp in built {
            if let existing = byID[opp.id], existing.potentialScore >= opp.potentialScore { continue }
            byID[opp.id] = opp
        }
        let ranked = OpportunityRanker.rank(Array(byID.values), mode: mode)
        let capped = Array(ranked.prefix(config.maxOpportunities))

        let dominant = Self.dominantType(confirmed)
        let isDynamic = confirmed.contains { $0.motionMagnitude >= config.dynamicVelocityThreshold }
            || capped.contains { $0.isDynamic }
        let summary = Self.summary(subjects: confirmed, opportunities: capped)
        return SceneUnderstanding(subjects: tracked, opportunities: capped, dominantType: dominant,
                                  topKind: capped.first?.kind, isDynamic: isDynamic, summary: summary,
                                  classifiedLabels: input.classifiedLabels, frameIndex: input.frameIndex)
    }

    // MARK: Opportunity construction

    private func makeOpportunity(subjectID: String, kind: OpportunityKind, label: String,
                                 box: NormRect, confidence: Double, subjectType: SubjectType,
                                 isDynamic: Bool, mode: PhotographyMode, input: SceneFrameInput,
                                 confirmed: [SceneSubject]) -> SceneOpportunity {
        let potential = Self.potential(kind: kind, box: box, confidence: confidence, mode: mode,
                                       input: input, subjectID: subjectID, confirmed: confirmed)
        let layout = Self.layout(for: kind)
        let moment: MomentKind = {
            switch kind {
            case .street, .people, .vehicle: return .subjectEntry
            case .animal: return .gesture
            case .lighting, .reflection: return .lightSweep
            case .portrait: return isDynamic ? .gesture : .staticAlignment
            case .landscape, .architecture, .symmetry, .leadingLines, .food, .plant, .detail,
                 .geometric, .night: return .staticAlignment
            }
        }()
        return SceneOpportunity(
            id: "\(subjectID):\(kind.rawValue)",
            subjectID: subjectID,
            kind: kind,
            label: label,
            box: box.clamped(),
            confidence: clampD(confidence, 0, 1),
            potentialScore: potential,
            suggestedComposition: layout.composition,
            suggestedCameraPosition: layout.cameraPosition,
            relevantMode: layout.mode,
            isDynamic: isDynamic,
            momentKind: moment,
            tip: layout.tip,
            subjectType: subjectType,
            rank: 0
        )
    }

    private static func displayLabel(kind: OpportunityKind, rawLabel: String) -> String {
        let raw = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let generic: Set<String> = ["subject", "object", "detail", "saliency", "region", "thing",
                                    "other", "face", "human", "subject area"]
        let upper = raw.uppercased()
        if !raw.isEmpty, !generic.contains(raw), raw != kind.rawValue,
           raw.count <= 20, raw.rangeOfCharacter(from: .letters) != nil,
           !kind.displayLabel.hasPrefix(upper) {
            return upper
        }
        return kind.displayLabel
    }

    // MARK: Potential score (0...100), every term traceable

    public static func potential(kind: OpportunityKind, box: NormRect, confidence: Double,
                                 mode: PhotographyMode, input: SceneFrameInput,
                                 subjectID: String, confirmed: [SceneSubject]) -> Double {
        let ideal = idealArea(for: kind, mode: mode)
        let area = max(box.area, 0.0001)
        let sizeFit: Double
        if area < ideal.lowerBound {
            sizeFit = clampD(area / max(ideal.lowerBound, 0.0001), 0, 1)
        } else if area > ideal.upperBound {
            sizeFit = clampD(ideal.upperBound / area, 0, 1)
        } else {
            sizeFit = 1
        }
        let centeredKinds: Set<OpportunityKind> = [.architecture, .symmetry, .portrait, .food, .detail, .geometric, .night]
        let placement: Double = {
            let dCenter = hypot(box.midX - 0.5, box.midY - 0.5)
            let centerScore = clampD(1 - dCenter / 0.5, 0, 1)
            let thirds: [(Double, Double)] = [(1.0 / 3, 1.0 / 3), (2.0 / 3, 1.0 / 3), (1.0 / 3, 2.0 / 3), (2.0 / 3, 2.0 / 3)]
            let dThirds = thirds.map { hypot(box.midX - $0.0, box.midY - $0.1) }.min() ?? 1
            let thirdScore = clampD(1 - dThirds / 0.35, 0, 1)
            return centeredKinds.contains(kind) ? max(centerScore, thirdScore * 0.75) : max(thirdScore, centerScore * 0.7)
        }()
        let light: Double = {
            guard let w = input.frame?.whole else { return 0.60 }
            let meanOK = w.mean >= 0.22 && w.mean <= 0.78
            let stdOK = w.stdDev >= 0.06 && w.stdDev <= 0.30
            if meanOK && stdOK { return 1.0 }
            if w.mean < 0.12 || w.mean > 0.90 { return 0.30 }
            return 0.62
        }()
        let otherBoxes = confirmed.filter { $0.id != subjectID }.map { $0.box }
        let maxOverlap = otherBoxes.map { box.iou($0) }.max() ?? 0
        let isolation = clampD(1 - maxOverlap * 1.4, 0.15, 1)
        let stability = clampD(input.stability, 0, 1)
        let conf = clampD(confidence, 0, 1)
        let raw = 0.30 * conf + 0.20 * sizeFit + 0.15 * placement + 0.20 * light
            + 0.10 * isolation + 0.05 * stability
        return ((clampD(raw * 100, 0, 100)) * 10).rounded() / 10
    }

    private static func idealArea(for kind: OpportunityKind, mode: PhotographyMode) -> ClosedRange<Double> {
        switch kind {
        case .architecture, .symmetry, .landscape, .leadingLines, .geometric:
            return 0.05...0.58
        case .street, .people, .lighting, .reflection, .night:
            return 0.03...0.50
        case .portrait, .animal, .food, .plant, .vehicle, .detail:
            let base = mode.idealSubjectArea
            return max(0.03, base.lowerBound * 0.8)...min(0.55, base.upperBound * 1.1)
        }
    }

    // MARK: Layout copy

    private struct Layout {
        var composition: String
        var cameraPosition: String
        var mode: PhotographyMode
        var tip: String
    }

    private static func layout(for kind: OpportunityKind) -> Layout {
        switch kind {
        case .portrait:
            return Layout(composition: "Place the person on the upper-left third with headroom above the eyes.",
                          cameraPosition: "Shoot from eye level, one step back.",
                          mode: .portrait,
                          tip: "Keep the face sharp and let the background fall away.")
        case .people:
            return Layout(composition: "Layer the people across the frame and keep faces separated.",
                          cameraPosition: "Shoot from chest height a few steps back.",
                          mode: .street,
                          tip: "Wait for one person to step into the open space.")
        case .street:
            return Layout(composition: "Compose around the street scene and let action pass through the frame.",
                          cameraPosition: "Stand at the edge of the flow and hold your position.",
                          mode: .street,
                          tip: "Shoot in burst when the action peaks.")
        case .architecture:
            return Layout(composition: "Center the structure and keep vertical lines parallel to the edges.",
                          cameraPosition: "Step back and line up with the building's center axis.",
                          mode: .architecture,
                          tip: "Keep the phone level; small tilts bend verticals.")
        case .symmetry:
            return Layout(composition: "Align the camera with the midpoint so both sides mirror evenly.",
                          cameraPosition: "Move to the midpoint between the two sides.",
                          mode: .architecture,
                          tip: "Square the phone to the facade before shooting.")
        case .leadingLines:
            return Layout(composition: "Line up the leading lines so they run toward the subject area.",
                          cameraPosition: "Lower the camera to follow the lines.",
                          mode: .architecture,
                          tip: "Let the lines pull the eye into the picture.")
        case .lighting:
            return Layout(composition: "Expose for the lights and place the brightest cluster in the upper third.",
                          cameraPosition: "Move below the lights and point slightly up.",
                          mode: .street,
                          tip: "Hold steady so highlights stay clean.")
        case .reflection:
            return Layout(composition: "Frame the reflection low and keep the real subject above it.",
                          cameraPosition: "Lower the camera closer to the reflective surface.",
                          mode: .street,
                          tip: "Wait for ripples to settle before shooting.")
        case .landscape:
            return Layout(composition: "Level the horizon on a third and include foreground depth.",
                          cameraPosition: "Step back for more foreground and level the phone.",
                          mode: .landscape,
                          tip: "Find something in the foreground to anchor depth.")
        case .food:
            return Layout(composition: "Shoot from about 40° above the table with the dish filling the center.",
                          cameraPosition: "Raise the phone to about 40° above the table.",
                          mode: .food,
                          tip: "Side light reveals texture on the dish.")
        case .animal:
            return Layout(composition: "Get to eye level and keep the eyes in the upper third.",
                          cameraPosition: "Lower the phone to the animal's eye level.",
                          mode: .pets,
                          tip: "Wait for the animal to look toward the camera.")
        case .plant:
            return Layout(composition: "Isolate the plant against a clean background with room to grow into.",
                          cameraPosition: "Step to a clean angle behind the plant.",
                          mode: .landscape,
                          tip: "Use a shallow background and soft light.")
        case .vehicle:
            return Layout(composition: "Frame the vehicle in a three-quarter view with room to move into.",
                          cameraPosition: "Stand at the front corner for a three-quarter view.",
                          mode: .street,
                          tip: "Wait for the vehicle to enter the open frame.")
        case .detail:
            return Layout(composition: "Fill the frame with the detail and keep the background simple.",
                          cameraPosition: "Step closer and hold the phone steady.",
                          mode: .automatic,
                          tip: "Check focus on the strongest texture.")
        case .geometric:
            return Layout(composition: "Square up to the geometry and keep repeated lines even.",
                          cameraPosition: "Face the surface straight on.",
                          mode: .architecture,
                          tip: "Keep the phone parallel to the repeated lines.")
        case .night:
            return Layout(composition: "Brace for a steady frame and protect the brightest highlights.",
                          cameraPosition: "Brace the phone against a solid support.",
                          mode: .night,
                          tip: "Hold steady; night shots are sensitive to shake.")
        }
    }

    // MARK: Summary helpers

    private static func dominantType(_ subjects: [SceneSubject]) -> SubjectType {
        var weight: [SubjectType: Double] = [:]
        for s in subjects {
            weight[s.type, default: 0] += max(s.box.area, 0.001) * max(s.confidence, 0.01)
        }
        return weight.max { $0.value < $1.value }?.key ?? .other
    }

    private static func summary(subjects: [SceneSubject], opportunities: [SceneOpportunity]) -> String {
        guard !subjects.isEmpty else { return "Reading the scene…" }
        var counts: [String: Int] = [:]
        var order: [String] = []
        for s in subjects {
            let name = s.label.lowercased()
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        var parts: [String] = []
        for name in order.prefix(4) {
            let n = counts[name] ?? 1
            let clean = name == "architecture" ? "architecture" : name
            parts.append(n > 1 ? "\(clean) ×\(n)" : clean)
        }
        let noun = subjects.count == 1 ? "subject" : "subjects"
        var text = "\(subjects.count) \(noun) in view: \(parts.joined(separator: ", "))."
        if subjects.count == 1, let first = opportunities.first, first.kind != .portrait {
            text = "1 subject in view: \(first.label.lowercased())."
        }
        if text.count > 300 { text = String(text.prefix(300)) }
        return text
    }

    private static func unionBox(_ a: NormRect, _ b: NormRect) -> NormRect {
        let x0 = min(a.minX, b.minX), y0 = min(a.minY, b.minY)
        let x1 = max(a.maxX, b.maxX), y1 = max(a.maxY, b.maxY)
        return NormRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0)).clamped()
    }

    private static func ratio(_ a: Double, _ b: Double) -> Double {
        guard a > 0, b > 0 else { return 0 }
        return max(a / b, b / a)
    }
}
