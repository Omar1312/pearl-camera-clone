// Photography mode engine: resolves the effective mode (including automatic inference from
// real scene content) and exposes each mode's opportunity preferences and advice.
import Foundation

public struct ModeResolution: Equatable {
    public var requested: PhotographyMode
    public var effective: PhotographyMode
    public var inferredFromScene: Bool
    public var reason: String
    public var matchedCue: String

    public init(requested: PhotographyMode, effective: PhotographyMode, inferredFromScene: Bool,
                reason: String, matchedCue: String = "") {
        self.requested = requested
        self.effective = effective
        self.inferredFromScene = inferredFromScene
        self.reason = reason
        self.matchedCue = matchedCue
    }
}

public enum PhotographyModeEngine {

    public static func resolve(requested: PhotographyMode, understanding: SceneUnderstanding,
                               frame: FrameMetrics?, labels: [String]) -> ModeResolution {
        if requested != .automatic {
            return ModeResolution(requested: requested, effective: requested, inferredFromScene: false,
                                  reason: "\(requested.title) mode", matchedCue: requested.rawValue)
        }
        let inferred = infer(from: understanding, frame: frame, labels: labels)
        if inferred == .automatic {
            return ModeResolution(requested: .automatic, effective: .automatic, inferredFromScene: true,
                                  reason: "Auto — balanced scene evaluation", matchedCue: "balanced")
        }
        return ModeResolution(requested: .automatic, effective: inferred, inferredFromScene: true,
                              reason: "Auto → \(inferred.title) — \(cue(for: inferred))",
                              matchedCue: inferred.rawValue)
    }

    /// Automatic mode inference from confirmed subjects, labels, frame brightness and horizon.
    public static func infer(from understanding: SceneUnderstanding, frame: FrameMetrics?, labels: [String]) -> PhotographyMode {
        let allLabels = (labels + understanding.classifiedLabels + understanding.opportunities.map { $0.label })
            .map { $0.lowercased() }
        let joined = allLabels.joined(separator: " ")
        let confirmed = understanding.confirmedSubjects
        let people = confirmed.filter { $0.type == .person }.count
        let animals = confirmed.filter { $0.type == .animal }.count
        let topKind = understanding.opportunities.first?.kind

        if joined.contains("food") || joined.contains("pizza") || joined.contains("coffee")
            || joined.contains("dish") || joined.contains("cake") || topKind == .food
            || understanding.dominantType == .food {
            return .food
        }
        if animals > 0 || topKind == .animal || joined.contains("dog") || joined.contains("cat")
            || understanding.dominantType == .animal {
            return .pets
        }
        if let mean = frame?.whole.mean, mean < 0.22 { return .night }
        if topKind == .night { return .night }

        if people >= 2 { return .street }
        if let topKind {
            switch topKind {
            case .street, .people, .lighting, .reflection, .vehicle: return .street
            case .portrait: return .portrait
            case .architecture, .symmetry, .geometric, .leadingLines, .detail: return .architecture
            case .landscape, .plant: return .landscape
            case .food: return .food
            case .animal: return .pets
            case .night: return .night
            }
        }
        if joined.contains("street") || joined.contains("city") || joined.contains("crosswalk")
            || joined.contains("traffic") || joined.contains("urban") {
            return .street
        }
        if joined.contains("mountain") || joined.contains("beach") || joined.contains("sunset")
            || joined.contains("forest") || joined.contains("ocean") {
            return .landscape
        }
        switch understanding.dominantType {
        case .person: return .portrait
        case .building: return .architecture
        case .landscape, .plant: return .landscape
        case .food: return .food
        case .animal: return .pets
        case .vehicle: return .street
        default: return .automatic
        }
    }

    private static func cue(for mode: PhotographyMode) -> String {
        switch mode {
        case .automatic: return "balanced scene evaluation"
        case .portrait: return "single person in frame"
        case .street: return "urban scene with movement"
        case .landscape: return "wide outdoor scene"
        case .architecture: return "structure and geometry"
        case .food: return "food subject"
        case .night: return "low measured light"
        case .pets: return "animal subject"
        }
    }

    public static func preferredKinds(for mode: PhotographyMode) -> [OpportunityKind] {
        switch mode {
        case .automatic:
            return [.portrait, .architecture, .landscape, .street, .food, .animal, .people, .lighting, .reflection, .symmetry, .leadingLines, .vehicle, .plant, .geometric, .night, .detail]
        case .portrait:
            return [.portrait, .people, .lighting, .architecture, .detail]
        case .street:
            return [.street, .people, .lighting, .reflection, .leadingLines, .vehicle, .portrait, .architecture]
        case .landscape:
            return [.landscape, .leadingLines, .lighting, .reflection, .night, .plant, .geometric]
        case .architecture:
            return [.architecture, .symmetry, .geometric, .leadingLines, .detail, .lighting]
        case .food:
            return [.food, .detail, .lighting]
        case .night:
            return [.night, .lighting, .reflection, .street, .architecture]
        case .pets:
            return [.animal, .portrait, .plant]
        }
    }

    public static func backgroundAdvice(for mode: PhotographyMode) -> String {
        switch mode {
        case .automatic: return "Keep the background simple enough that the subject reads first."
        case .portrait: return "Look for a clean background that separates from the face."
        case .street: return "Let the street layers stack without swallowing the main subject."
        case .landscape: return "Use foreground, middle distance and sky to build depth."
        case .architecture: return "Square up so background lines stay parallel and uncluttered."
        case .food: return "Clear the table edges and keep the plate as the hero."
        case .night: return "Let dark areas stay dark; protect the brightest lights."
        case .pets: return "Get low and find a clean backdrop behind the animal's head."
        }
    }

    public static func lightingAdvice(for mode: PhotographyMode) -> String {
        switch mode {
        case .automatic: return "Face the subject toward the softest light available."
        case .portrait: return "Softer side light flatters faces; avoid harsh overhead light."
        case .street: return "Shoot toward the light for silhouettes or with it for clean color."
        case .landscape: return "Side light adds texture; shoot near golden hour when possible."
        case .architecture: return "Angled light reveals structure; avoid flat midday glare."
        case .food: return "Side light reveals texture on the dish."
        case .night: return "Brace and expose for the highlights, not the dark sky."
        case .pets: return "Light the eyes; catchlights make animals look alive."
        }
    }
}
