// Photography modes: each shifts evaluation weights, framing targets and advice.
import Foundation

public struct DimensionWeights: Equatable {
    public var subject: Double
    public var composition: Double
    public var lighting: Double
    public var background: Double
    public var technical: Double
    public var potential: Double

    public init(subject: Double, composition: Double, lighting: Double, background: Double,
                technical: Double, potential: Double) {
        self.subject = subject
        self.composition = composition
        self.lighting = lighting
        self.background = background
        self.technical = technical
        self.potential = potential
    }

    public func overall(for s: ScoreSet) -> Double {
        let total = subject + composition + lighting + background + technical + potential
        guard total > 0 else { return 0 }
        let sum = Double(s.subject) * subject + Double(s.composition) * composition
            + Double(s.lighting) * lighting + Double(s.background) * background
            + Double(s.technicalQuality) * technical + Double(s.photographicPotential) * potential
        return sum / total
    }

    public func weight(for kind: IssueKind) -> Double {
        switch kind {
        case .noSubject, .subjectTooSmall, .subjectTooLarge, .subjectNearEdge, .headroomTight, .headroomExcess:
            return subject * 0.8 + composition * 0.4
        case .competingSubjects, .clutteredBackground, .mergedBackground:
            return background * 0.7 + composition * 0.5
        case .backlit, .underexposed, .overexposed, .lowLight, .harshLight, .flatLight, .colorCast:
            return lighting
        case .unstableCamera, .motionBlur, .lowSharpness, .tiltedHorizon:
            return technical
        }
    }
}

public enum PhotographyMode: String, Codable, CaseIterable, Identifiable, Equatable {
    case automatic, portrait, street, landscape, architecture, food, night, pets

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Auto"
        case .portrait: return "Portrait"
        case .street: return "Street"
        case .landscape: return "Landscape"
        case .architecture: return "Arch"
        case .food: return "Food"
        case .night: return "Night"
        case .pets: return "Pets"
        }
    }

    public var symbol: String {
        switch self {
        case .automatic: return "wand.and.stars"
        case .portrait: return "person.crop.square"
        case .street: return "building.2.crop.circle"
        case .landscape: return "mountain.2"
        case .architecture: return "building.columns"
        case .food: return "fork.knife"
        case .night: return "moon.stars"
        case .pets: return "pawprint"
        }
    }

    public var summary: String {
        switch self {
        case .automatic: return "Balanced judgement across subject, light and framing."
        case .portrait: return "Face visibility, flattering light, background separation and headroom."
        case .street: return "Moments, storytelling, leading lines and subject placement."
        case .landscape: return "Horizon, depth, foreground and visual balance."
        case .architecture: return "Straight lines, symmetry, structure and perspective."
        case .food: return "Light, perspective, focus and presentation."
        case .night: return "Low-light exposure, stability and clean highlights."
        case .pets: return "Eye-level connection, sharp focus on the face and clean background."
        }
    }

    public var weights: DimensionWeights {
        switch self {
        case .automatic:
            return DimensionWeights(subject: 1.0, composition: 1.0, lighting: 1.0, background: 0.9, technical: 1.0, potential: 0.8)
        case .portrait:
            return DimensionWeights(subject: 1.1, composition: 1.0, lighting: 1.25, background: 1.2, technical: 0.8, potential: 0.8)
        case .street:
            return DimensionWeights(subject: 1.0, composition: 1.2, lighting: 0.9, background: 0.9, technical: 0.7, potential: 1.25)
        case .landscape:
            return DimensionWeights(subject: 0.8, composition: 1.1, lighting: 1.1, background: 1.0, technical: 1.1, potential: 1.0)
        case .architecture:
            return DimensionWeights(subject: 0.9, composition: 1.2, lighting: 1.0, background: 0.9, technical: 1.3, potential: 0.8)
        case .food:
            return DimensionWeights(subject: 1.1, composition: 1.0, lighting: 1.2, background: 1.0, technical: 0.9, potential: 0.8)
        case .night:
            return DimensionWeights(subject: 0.8, composition: 0.8, lighting: 1.35, background: 0.6, technical: 1.3, potential: 0.9)
        case .pets:
            return DimensionWeights(subject: 1.2, composition: 0.9, lighting: 1.0, background: 0.9, technical: 0.9, potential: 1.0)
        }
    }

    /// Preferred subject bounding-box area as a fraction of the frame (box area, not pixel coverage).
    public var idealSubjectArea: ClosedRange<Double> {
        switch self {
        case .automatic: return 0.06...0.42
        case .portrait: return 0.07...0.42
        case .street: return 0.04...0.40
        case .landscape: return 0.03...0.38
        case .architecture: return 0.05...0.45
        case .food: return 0.10...0.55
        case .night: return 0.06...0.45
        case .pets: return 0.07...0.48
        }
    }

    /// Target box height as a fraction of the upright frame height.
    public var targetHeightFraction: Double {
        switch self {
        case .automatic, .street: return 0.62
        case .portrait, .pets, .food: return 0.66
        case .landscape: return 0.48
        case .architecture: return 0.56
        case .night: return 0.60
        }
    }

    public var prefersHorizonLevel: Bool {
        self == .landscape || self == .architecture || self == .automatic
    }

    public var horizonToleranceDegrees: Double {
        switch self {
        case .architecture: return 2.0
        case .landscape: return 2.2
        case .automatic: return 3.5
        default: return 12.0
        }
    }

    public var prefersHeadroom: Bool {
        self == .portrait || self == .pets || self == .automatic
    }

    public var toleratesMultipleSubjects: Bool {
        self == .street
    }

    /// Night mode accepts much darker scenes as intentional.
    public var underexposedMean: Double { self == .night ? 0.07 : 0.20 }
    public var lowLightMean: Double { self == .night ? 0.10 : 0.28 }
    public var harshStdThreshold: Double { self == .night ? 0.30 : 0.25 }

    public var modeTip: String {
        switch self {
        case .automatic:
            return "Tap the subject to lock focus and exposure before you shoot."
        case .portrait:
            return "Window light at about 45° gives soft, flattering shadows on faces."
        case .street:
            return "Wait for a gesture to enter the frame — the moment matters more than perfection."
        case .landscape:
            return "Place the horizon on a third line and look for foreground interest."
        case .architecture:
            return "Keep verticals straight and step back to include the whole structure."
        case .food:
            return "Shoot from a low 30–45° angle and let side light reveal texture."
        case .night:
            return "Brace the phone on a wall or use the 3-second timer to avoid shake."
        case .pets:
            return "Get down to eye level — it makes pets look far more engaging."
        }
    }
}

public enum FramingTarget {
    /// Centered target box in normalized Vision space for the upright frame.
    /// `aspect` is upright width / height (portrait phone ≈ 0.75).
    public static func targetBox(mode: PhotographyMode, aspect: Double) -> NormRect {
        let a = max(0.3, min(aspect, 3.0))
        let heightFrac = mode.targetHeightFraction
        let sidePx = min(heightFrac * 1.0, 0.82 * a)   // in units of frame height
        let normH = sidePx
        let normW = sidePx / a
        let x = max(0, min(1 - normW, 0.5 - normW / 2))
        let y = max(0, min(1 - normH, 0.5 - normH / 2))
        return NormRect(x: x, y: y, width: normW, height: normH)
    }
}
