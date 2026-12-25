// Decoders for Fixtures/scene_v3_scenarios.json (good/poor street, portrait, architecture,
// landscape, food and nature scenes).
import Foundation
import PearlCoachCore

struct SceneV3ObservationFixture: Decodable {
    let kind: String
    let label: String
    let box: [Double]
    let confidence: Double

    var sceneObservation: SceneObservation? {
        guard let k = ObservationKind(rawValue: kind), box.count == 4 else { return nil }
        return SceneObservation(kind: k, label: label,
                                box: NormRect(x: box[0], y: box[1], width: box[2], height: box[3]),
                                confidence: confidence)
    }
}

struct SceneV3EntrantFixture: Decodable {
    let kind: String
    let label: String
    let box: [Double]
    let confidence: Double
    let afterFrames: Int

    enum CodingKeys: String, CodingKey {
        case kind, label, box, confidence
        case afterFrames = "after_frames"
    }

    var sceneObservation: SceneObservation? {
        guard let k = ObservationKind(rawValue: kind), box.count == 4 else { return nil }
        return SceneObservation(kind: k, label: label,
                                box: NormRect(x: box[0], y: box[1], width: box[2], height: box[3]),
                                confidence: confidence)
    }
}

struct SceneV3ExpectationFixture: Decodable {
    let hasOpportunity: Bool
    let topKind: String?
    let effectiveMode: String?
    let expectReady: Bool
    let expectWaitingMessage: String?

    enum CodingKeys: String, CodingKey {
        case hasOpportunity = "has_opportunity"
        case topKind = "top_kind"
        case effectiveMode = "effective_mode"
        case expectReady = "expect_ready"
        case expectWaitingMessage = "expect_waiting_message"
    }
}

struct SceneV3ScenarioFixture: Decodable {
    let id: String
    let category: String
    let title: String
    let mode: String
    let classifiedLabels: [String]
    let stability: Double
    let motionDelta: Double
    let horizonDegrees: Double?
    let lumaMean: Double
    let lumaStd: Double
    let observations: [SceneV3ObservationFixture]
    let entrant: SceneV3EntrantFixture?
    let expect: SceneV3ExpectationFixture

    enum CodingKeys: String, CodingKey {
        case id, category, title, mode, stability, observations, entrant, expect
        case classifiedLabels = "classified_labels"
        case motionDelta = "motion_delta"
        case horizonDegrees = "horizon_degrees"
        case lumaMean = "luma_mean"
        case lumaStd = "luma_std"
    }
}

struct SceneV3FixtureFile: Decodable {
    let version: Int
    let scenarios: [SceneV3ScenarioFixture]
}

enum SceneV3FixtureLoader {
    static func load() throws -> SceneV3FixtureFile {
        let bundle = Bundle.module
        let url = bundle.url(forResource: "scene_v3_scenarios", withExtension: "json", subdirectory: "Fixtures")
            ?? bundle.url(forResource: "scene_v3_scenarios", withExtension: "json")
        guard let url else {
            throw NSError(domain: "PearlCoachCoreTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "scene_v3_scenarios.json not found in test bundle"])
        }
        return try JSONDecoder().decode(SceneV3FixtureFile.self, from: Data(contentsOf: url))
    }
}
