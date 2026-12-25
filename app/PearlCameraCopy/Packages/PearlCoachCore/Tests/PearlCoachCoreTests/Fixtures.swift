// Loads the shared scenario fixtures (same file the backend tests use).
import Foundation
import PearlCoachCore

struct ExpectationFixture: Decodable {
    let primaryIssue: String?
    let verdict: String
    let issuesContain: [String]
    let issuesNotContain: [String]
    let minComposition: Int
    let movement: String
    let compositionStyle: String

    enum CodingKeys: String, CodingKey {
        case primaryIssue = "primary_issue"
        case verdict
        case issuesContain = "issues_contain"
        case issuesNotContain = "issues_not_contain"
        case minComposition = "min_composition"
        case movement
        case compositionStyle = "composition_style"
    }
}

struct ScenarioFixture: Decodable {
    let id: String
    let title: String
    let mode: String
    let subjectBox: [Double]?
    let subjectSource: String
    let subjectType: String
    let subjectConfidence: Double
    let faceCount: Int
    let salientBoxes: [[Double]]
    let horizonDegrees: Double?
    let motionStability: Double
    let motionDelta: Double
    let lumaMean: Double
    let lumaStd: Double
    let highlightClip: Double
    let shadowClip: Double
    let subjectLuma: Double?
    let backgroundLuma: Double?
    let sharpness: Double
    let edgeDensity: Double
    let warmth: Double
    let frameDelta: Double
    let expect: ExpectationFixture

    enum CodingKeys: String, CodingKey {
        case id, title, mode, sharpness, warmth, expect
        case subjectBox = "subject_box"
        case subjectSource = "subject_source"
        case subjectType = "subject_type"
        case subjectConfidence = "subject_confidence"
        case faceCount = "face_count"
        case salientBoxes = "salient_boxes"
        case horizonDegrees = "horizon_degrees"
        case motionStability = "motion_stability"
        case motionDelta = "motion_delta"
        case lumaMean = "luma_mean"
        case lumaStd = "luma_std"
        case highlightClip = "highlight_clip"
        case shadowClip = "shadow_clip"
        case subjectLuma = "subject_luma"
        case backgroundLuma = "background_luma"
        case edgeDensity = "edge_density"
        case frameDelta = "frame_delta"
    }
}

struct ScenarioFile: Decodable {
    let version: Int
    let scenarios: [ScenarioFixture]
    let modeTests: [ScenarioFixture]

    enum CodingKeys: String, CodingKey {
        case version, scenarios
        case modeTests = "mode_tests"
    }
}

enum FixtureLoader {
    static func load() throws -> ScenarioFile {
        let bundle = Bundle.module
        let url = bundle.url(forResource: "scenarios", withExtension: "json", subdirectory: "Fixtures")
            ?? bundle.url(forResource: "scenarios", withExtension: "json")
        guard let url else {
            throw NSError(domain: "PearlCoachCoreTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "scenarios.json not found in test bundle"])
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(ScenarioFile.self, from: data)
    }
}

extension ScenarioFixture {
    var photographyMode: PhotographyMode { PhotographyMode(rawValue: mode) ?? .automatic }
    var parsedSource: SubjectSource { SubjectSource(rawValue: subjectSource) ?? .none }
    var parsedType: SubjectType { SubjectType(rawValue: subjectType) ?? .other }

    var parsedBox: NormRect? {
        guard let b = subjectBox, b.count == 4 else { return nil }
        return NormRect(x: b[0], y: b[1], width: b[2], height: b[3])
    }

    var parsedSalient: [NormRect] {
        salientBoxes.compactMap { b in
            guard b.count == 4 else { return nil }
            return NormRect(x: b[0], y: b[1], width: b[2], height: b[3])
        }
    }

    func signals() -> LocalSignals {
        let box = parsedBox
        let whole = LumaStats(mean: lumaMean, stdDev: lumaStd, shadowClip: shadowClip,
                              highlightClip: highlightClip,
                              p10: max(0, lumaMean - lumaStd), p50: lumaMean,
                              p90: min(1, lumaMean + lumaStd))
        let metrics = FrameMetrics(whole: whole, subjectLuma: subjectLuma, backgroundLuma: backgroundLuma,
                                   subjectCoverage: box?.area ?? 0, warmth: warmth, sharpness: sharpness,
                                   frameDelta: frameDelta, edgeDensity: edgeDensity)
        return LocalSignals(subjectBox: box, subjectSource: parsedSource, subjectTypeHint: parsedType,
                            subjectName: "", subjectConfidence: subjectConfidence, subjectStableFrames: 10,
                            faceCount: faceCount, faceRollDegrees: nil, salientBoxes: parsedSalient,
                            classifiedLabels: [], frame: metrics, horizonDegrees: horizonDegrees,
                            motionStability: motionStability, motionDelta: motionDelta,
                            isFrontCamera: false, isMirrored: false, sceneChanged: false)
    }
}
