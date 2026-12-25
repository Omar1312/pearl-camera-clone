// v3.0 scene models: observed features, tracked subjects, photographic opportunities,
// composition plans, moment state, and session/capture state.
// Pure Foundation so the whole scene layer is testable on macOS without Vision or UIKit.
import Foundation

// MARK: - Observations

/// Where a single observation came from. Kept so confidence can be traceable to its source.
public enum ObservationKind: String, Codable, Equatable {
    case face, human, animal, rectangle, saliency, objectness, classification
}

/// One real observation handed to the scene layer for a frame (Vision box or anchored label).
public struct SceneObservation: Equatable {
    public var kind: ObservationKind
    public var label: String
    public var box: NormRect
    public var confidence: Double
    public var angleDegrees: Double?

    public init(kind: ObservationKind, label: String = "", box: NormRect,
                confidence: Double, angleDegrees: Double? = nil) {
        self.kind = kind
        self.label = label
        self.box = box
        self.confidence = confidence
        self.angleDegrees = angleDegrees
    }
}

/// Everything the on-device scene layer reads for one video frame.
public struct SceneFrameInput: Equatable {
    public var observations: [SceneObservation]
    public var classifiedLabels: [String]
    public var horizonDegrees: Double?
    public var frame: FrameMetrics?
    public var stability: Double
    public var motionDelta: Double
    public var sceneChanged: Bool
    public var isMirrored: Bool
    public var isFrontCamera: Bool
    /// Upright width / height of the frame (portrait phone ≈ 0.75).
    public var aspect: Double
    public var frameIndex: Int
    public var remoteOpportunities: [RemoteOpportunity]?
    public var remoteSummary: String?
    public var remoteTip: String?
    public var isAnalyzingRemote: Bool
    public var remoteNote: String

    public init(observations: [SceneObservation] = [],
                classifiedLabels: [String] = [],
                horizonDegrees: Double? = nil,
                frame: FrameMetrics? = nil,
                stability: Double = 0.5,
                motionDelta: Double = 0,
                sceneChanged: Bool = false,
                isMirrored: Bool = false,
                isFrontCamera: Bool = false,
                aspect: Double = 0.75,
                frameIndex: Int = 0,
                remoteOpportunities: [RemoteOpportunity]? = nil,
                remoteSummary: String? = nil,
                remoteTip: String? = nil,
                isAnalyzingRemote: Bool = false,
                remoteNote: String = "") {
        self.observations = observations
        self.classifiedLabels = classifiedLabels
        self.horizonDegrees = horizonDegrees
        self.frame = frame
        self.stability = stability
        self.motionDelta = motionDelta
        self.sceneChanged = sceneChanged
        self.isMirrored = isMirrored
        self.isFrontCamera = isFrontCamera
        self.aspect = aspect
        self.frameIndex = frameIndex
        self.remoteOpportunities = remoteOpportunities
        self.remoteSummary = remoteSummary
        self.remoteTip = remoteTip
        self.isAnalyzingRemote = isAnalyzingRemote
        self.remoteNote = remoteNote
    }
}

// MARK: - Tracked subjects

/// One subject tracked across frames with stable identity, smoothed box and motion.
public struct SceneSubject: Equatable {
    public var id: String
    public var type: SubjectType
    /// Lowercase name used in sentences, e.g. "person", "dog", "building".
    public var label: String
    public var box: NormRect
    public var confidence: Double
    public var stableFrames: Int
    public var misses: Int
    public var velocityX: Double
    public var velocityY: Double
    public var motionMagnitude: Double
    public var source: ObservationKind
    public var isConfirmed: Bool
    public var ageFrames: Int

    public init(id: String, type: SubjectType, label: String, box: NormRect,
                confidence: Double, stableFrames: Int = 0, misses: Int = 0,
                velocityX: Double = 0, velocityY: Double = 0, motionMagnitude: Double = 0,
                source: ObservationKind = .saliency, isConfirmed: Bool = false,
                ageFrames: Int = 1) {
        self.id = id
        self.type = type
        self.label = label
        self.box = box
        self.confidence = confidence
        self.stableFrames = stableFrames
        self.misses = misses
        self.velocityX = velocityX
        self.velocityY = velocityY
        self.motionMagnitude = motionMagnitude
        self.source = source
        self.isConfirmed = isConfirmed
        self.ageFrames = ageFrames
    }
}

// MARK: - Opportunities

public enum OpportunityKind: String, Codable, CaseIterable, Equatable {
    case portrait, people, street, architecture, symmetry, leadingLines, lighting, reflection
    case landscape, food, animal, plant, vehicle, detail, geometric, night

    /// Compact uppercase tag shown next to the confidence figure.
    public var displayLabel: String {
        switch self {
        case .portrait: return "PERSON"
        case .people: return "PEOPLE"
        case .street: return "STREET"
        case .architecture: return "ARCHITECTURE"
        case .symmetry: return "SYMMETRY"
        case .leadingLines: return "LEADING LINES"
        case .lighting: return "LIGHTING"
        case .reflection: return "REFLECTIONS"
        case .landscape: return "LANDSCAPE"
        case .food: return "FOOD"
        case .animal: return "ANIMAL"
        case .plant: return "PLANTS"
        case .vehicle: return "VEHICLE"
        case .detail: return "DETAIL"
        case .geometric: return "GEOMETRY"
        case .night: return "NIGHT"
        }
    }

    /// Text-based inference used when remote hints or classification labels are reconciled.
    public static func infer(from text: String) -> OpportunityKind? {
        let t = text.lowercased()
        guard !t.isEmpty else { return nil }
        func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        if has(["reflect", "mirror", "puddle", "water"]) { return .reflection }
        if has(["symmetr"]) { return .symmetry }
        if has(["leading line", "road", "path", "rail", "corridor"]) { return .leadingLines }
        if has(["night", "dark", "dusk", "twilight"]) { return .night }
        if has(["building", "architecture", "tower", "bridge", "facade", "skyscraper", "church", "castle", "column", "window", "arch"]) {
            return .architecture
        }
        if has(["light", "lamp", "lantern", "neon", "chandelier", "sunbeam"]) {
            return .lighting
        }
        if has(["pet", "dog", "cat", "animal", "bird", "horse", "kitten", "puppy"]) { return .animal }
        if has(["food", "dish", "pizza", "burger", "cake", "coffee", "drink", "fruit", "meal", "plate", "bread", "dessert"]) { return .food }
        if has(["flower", "plant", "tree", "leaf", "garden"]) { return .plant }
        if has(["car", "vehicle", "truck", "bus", "bicycle", "train", "boat", "motorcycle"]) { return .vehicle }
        if has(["street", "crosswalk", "city", "traffic", "alley", "sidewalk"]) { return .street }
        if has(["people", "crowd", "group"]) { return .people }
        if has(["person", "portrait", "face", "woman", "man", "child", "pedestrian", "selfie", "human"]) { return .portrait }
        if has(["landscape", "mountain", "sky", "beach", "forest", "ocean", "sea", "sunset", "valley", "field", "cloud"]) { return .landscape }
        if has(["geometr", "pattern", "grid"]) { return .geometric }
        if has(["detail", "texture"]) { return .detail }
        return nil
    }
}

/// What kind of observable moment makes this opportunity worth capturing.
public enum MomentKind: String, Codable, CaseIterable, Equatable {
    /// Static subject/structure: wait for a steady, aligned hold.
    case staticAlignment
    /// Wait for a subject to enter the frame or the target zone.
    case subjectEntry
    /// Wait for a person/animal gesture or peak of motion.
    case gesture
    /// Wait for a tracked subject to settle inside the composition target.
    case subjectSettle
    /// Wait for a measurable light change (brightness sweep) while aligned.
    case lightSweep
}

/// One ranked photographic opportunity derived from real detected subjects/labels.
public struct SceneOpportunity: Equatable {
    public var id: String
    public var subjectID: String
    public var kind: OpportunityKind
    /// Uppercase display tag, e.g. "ARCHITECTURE", "LIGHT ARCHES".
    public var label: String
    public var box: NormRect
    public var confidence: Double
    public var potentialScore: Double
    public var suggestedComposition: String
    public var suggestedCameraPosition: String
    public var relevantMode: PhotographyMode
    public var isDynamic: Bool
    public var momentKind: MomentKind
    public var tip: String
    public var subjectType: SubjectType
    public var rank: Int

    public init(id: String, subjectID: String, kind: OpportunityKind, label: String,
                box: NormRect, confidence: Double, potentialScore: Double,
                suggestedComposition: String, suggestedCameraPosition: String,
                relevantMode: PhotographyMode, isDynamic: Bool, momentKind: MomentKind,
                tip: String, subjectType: SubjectType, rank: Int = 0) {
        self.id = id
        self.subjectID = subjectID
        self.kind = kind
        self.label = label
        self.box = box
        self.confidence = confidence
        self.potentialScore = potentialScore
        self.suggestedComposition = suggestedComposition
        self.suggestedCameraPosition = suggestedCameraPosition
        self.relevantMode = relevantMode
        self.isDynamic = isDynamic
        self.momentKind = momentKind
        self.tip = tip
        self.subjectType = subjectType
        self.rank = rank
    }

    /// Compact tracked label, e.g. "ARCHITECTURE · 92%".
    public var visualLabel: String {
        let pct = Int((min(max(confidence, 0), 1) * 100).rounded())
        return "\(label.uppercased()) · \(pct)%"
    }
}

public struct SceneUnderstanding: Equatable {
    public var subjects: [SceneSubject]
    public var opportunities: [SceneOpportunity]
    public var dominantType: SubjectType
    public var topKind: OpportunityKind?
    public var isDynamic: Bool
    public var summary: String
    public var classifiedLabels: [String]
    public var frameIndex: Int

    public init(subjects: [SceneSubject] = [], opportunities: [SceneOpportunity] = [],
                dominantType: SubjectType = .other, topKind: OpportunityKind? = nil,
                isDynamic: Bool = false, summary: String = "", classifiedLabels: [String] = [],
                frameIndex: Int = 0) {
        self.subjects = subjects
        self.opportunities = opportunities
        self.dominantType = dominantType
        self.topKind = topKind
        self.isDynamic = isDynamic
        self.summary = summary
        self.classifiedLabels = classifiedLabels
        self.frameIndex = frameIndex
    }

    public var confirmedSubjects: [SceneSubject] {
        subjects.filter { $0.isConfirmed && $0.misses == 0 }
    }
}

// MARK: - Ranking

public enum OpportunityRanker {

    /// Mode preference boost, added to the potential score for ordering only.
    public static func modeBoost(_ mode: PhotographyMode, _ kind: OpportunityKind) -> Double {
        switch mode {
        case .automatic:
            return 0
        case .portrait:
            switch kind {
            case .portrait: return 10
            case .people: return 5
            case .lighting: return 2
            case .architecture, .symmetry, .landscape, .leadingLines, .reflection, .geometric, .night: return -4
            default: return 0
            }
        case .street:
            switch kind {
            case .street: return 10
            case .people: return 7
            case .lighting: return 4
            case .leadingLines: return 4
            case .reflection: return 3
            case .portrait: return 2
            default: return 0
            }
        case .architecture:
            switch kind {
            case .architecture: return 10
            case .symmetry: return 8
            case .geometric: return 6
            case .leadingLines: return 4
            case .detail: return 1
            default: return 0
            }
        case .landscape:
            switch kind {
            case .landscape: return 10
            case .leadingLines: return 5
            case .lighting: return 4
            case .reflection: return 4
            case .night: return 2
            default: return 0
            }
        case .food:
            switch kind {
            case .food: return 12
            case .detail: return 2
            default: return 0
            }
        case .night:
            switch kind {
            case .night: return 10
            case .lighting: return 6
            case .reflection: return 3
            case .street: return 3
            default: return 0
            }
        case .pets:
            switch kind {
            case .animal: return 12
            case .portrait: return -2
            default: return 0
            }
        }
    }

    public static func adjustedPotential(_ opportunity: SceneOpportunity, mode: PhotographyMode) -> Double {
        min(100, max(0, opportunity.potentialScore + modeBoost(mode, opportunity.kind)))
    }

    /// Ranks opportunities highest adjusted potential first, then confidence, then stable id.
    public static func rank(_ opportunities: [SceneOpportunity], mode: PhotographyMode) -> [SceneOpportunity] {
        let sorted = opportunities.sorted { a, b in
            let sa = adjustedPotential(a, mode: mode)
            let sb = adjustedPotential(b, mode: mode)
            if sa != sb { return sa > sb }
            if a.confidence != b.confidence { return a.confidence > b.confidence }
            return a.id < b.id
        }
        return sorted.enumerated().map { idx, o in
            var copy = o
            copy.rank = idx
            return copy
        }
    }
}
