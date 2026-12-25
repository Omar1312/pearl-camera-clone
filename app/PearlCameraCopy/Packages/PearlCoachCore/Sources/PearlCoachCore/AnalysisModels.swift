// Structured analysis model + strict validation. Mirrors the backend contract in backend/app/schema.py.
import Foundation

public enum SubjectType: String, Codable, CaseIterable, Equatable {
    case person, animal, building, landscape, food, object, plant, vehicle, text, other

    public var title: String {
        switch self {
        case .person: return "Person"
        case .animal: return "Animal"
        case .building: return "Building"
        case .landscape: return "Landscape"
        case .food: return "Food"
        case .object: return "Object"
        case .plant: return "Plant"
        case .vehicle: return "Vehicle"
        case .text: return "Text"
        case .other: return "Subject"
        }
    }
}

public enum Movement: String, Codable, CaseIterable, Equatable {
    case rotateTowardLight = "rotate_toward_light"
    case moveLeft = "move_left"
    case moveRight = "move_right"
    case moveUp = "move_up"
    case moveDown = "move_down"
    case stepCloser = "step_closer"
    case stepBack = "step_back"
    case lowerCamera = "lower_camera"
    case raiseCamera = "raise_camera"
    case changeAngle = "change_angle"
    case holdSteady = "hold_steady"
    case steadyHorizon = "steady_horizon"
    case simplifyBackground = "simplify_background"
    case chooseSubject = "choose_subject"
    case waitForLight = "wait_for_light"
    case none = "none"
}

public enum CoachVerdict: String, Codable, CaseIterable, Equatable {
    case notReady = "not_ready"
    case needsAdjustment = "needs_adjustment"
    case ready
    case uncertain
}

public struct ScoreSet: Codable, Equatable {
    public var subject: Int
    public var composition: Int
    public var lighting: Int
    public var background: Int
    public var technicalQuality: Int
    public var photographicPotential: Int

    public init(subject: Int, composition: Int, lighting: Int, background: Int,
                technicalQuality: Int, photographicPotential: Int) {
        self.subject = subject
        self.composition = composition
        self.lighting = lighting
        self.background = background
        self.technicalQuality = technicalQuality
        self.photographicPotential = photographicPotential
    }

    enum CodingKeys: String, CodingKey {
        case subject, composition, lighting, background
        case technicalQuality = "technical_quality"
        case photographicPotential = "photographic_potential"
    }

    public var all: [Int] { [subject, composition, lighting, background, technicalQuality, photographicPotential] }

    public var overall: Int {
        guard !all.isEmpty else { return 0 }
        return Int((Double(all.reduce(0, +)) / Double(all.count)).rounded())
    }

    public func clamped() -> ScoreSet {
        func c(_ v: Int) -> Int { min(max(v, 0), 100) }
        return ScoreSet(subject: c(subject), composition: c(composition), lighting: c(lighting),
                        background: c(background), technicalQuality: c(technicalQuality),
                        photographicPotential: c(photographicPotential))
    }
}

public struct SubjectAssessment: Codable, Equatable {
    public var type: SubjectType
    public var confidence: Double

    public init(type: SubjectType, confidence: Double) {
        self.type = type
        self.confidence = confidence
    }
}

public struct CoachInstruction: Codable, Equatable {
    public var title: String
    public var description: String
    public var movement: Movement

    public init(title: String, description: String, movement: Movement) {
        self.title = title
        self.description = description
        self.movement = movement
    }
}

public enum AnalysisValidationError: Error, Equatable, LocalizedError {
    case malformed(String)
    case missingField(String)
    case invalidType(String)
    case emptyField(String)
    case tooLong(String, Int)
    case scoreOutOfRange(String, Int)
    case confidenceOutOfRange(String, Double)
    case invalidVerdict(String)
    case invalidMovement(String)
    case invalidSubjectType(String)
    case inconsistent(String)

    public var errorDescription: String? {
        switch self {
        case .malformed(let d): return "Malformed JSON: \(d)"
        case .missingField(let f): return "Missing field: \(f)"
        case .invalidType(let f): return "Invalid type for: \(f)"
        case .emptyField(let f): return "Empty field: \(f)"
        case .tooLong(let f, let n): return "Field \(f) exceeds \(n) characters"
        case .scoreOutOfRange(let f, let v): return "Score \(f)=\(v) outside 0...100"
        case .confidenceOutOfRange(let f, let v): return "Confidence \(f)=\(v) outside 0...1"
        case .invalidVerdict(let v): return "Invalid verdict: \(v)"
        case .invalidMovement(let v): return "Invalid movement: \(v)"
        case .invalidSubjectType(let v): return "Invalid subject type: \(v)"
        case .inconsistent(let d): return "Inconsistent analysis: \(d)"
        }
    }
}

/// A single remote-VLM opportunity hint. Optional and always reconciled against local detection:
/// remote hints never create a boxed local label on their own.
public struct RemoteOpportunity: Codable, Equatable {
    public var label: String
    public var composition: String
    public var cameraPosition: String
    public var moment: String
    public var confidence: Double
    public var mode: String?
    public var box: [Double]?

    public init(label: String, composition: String, cameraPosition: String, moment: String,
                confidence: Double, mode: String? = nil, box: [Double]? = nil) {
        self.label = label
        self.composition = composition
        self.cameraPosition = cameraPosition
        self.moment = moment
        self.confidence = confidence
        self.mode = mode
        self.box = box
    }

    enum CodingKeys: String, CodingKey {
        case label, composition, moment, confidence, mode, box
        case cameraPosition = "camera_position"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.label) else { throw AnalysisValidationError.missingField("opportunities.label") }
        guard c.contains(.composition) else { throw AnalysisValidationError.missingField("opportunities.composition") }
        guard c.contains(.cameraPosition) else { throw AnalysisValidationError.missingField("opportunities.camera_position") }
        guard c.contains(.moment) else { throw AnalysisValidationError.missingField("opportunities.moment") }
        guard c.contains(.confidence) else { throw AnalysisValidationError.missingField("opportunities.confidence") }
        self.label = try c.decode(String.self, forKey: .label)
        self.composition = try c.decode(String.self, forKey: .composition)
        self.cameraPosition = try c.decode(String.self, forKey: .cameraPosition)
        self.moment = try c.decode(String.self, forKey: .moment)
        self.confidence = try c.decode(Double.self, forKey: .confidence)
        self.mode = try c.decodeIfPresent(String.self, forKey: .mode)
        self.box = try c.decodeIfPresent([Double].self, forKey: .box)
    }
}

public struct CoachAnalysis: Codable, Equatable {
    public var sceneSummary: String
    public var subject: SubjectAssessment
    public var scores: ScoreSet
    public var verdict: CoachVerdict
    public var mainIssue: String
    public var instruction: CoachInstruction
    public var readyToCapture: Bool
    public var confidence: Double
    /// Optional v3.0 multi-opportunity hints; nil when the backend did not send them.
    public var opportunities: [RemoteOpportunity]?

    public init(sceneSummary: String, subject: SubjectAssessment, scores: ScoreSet, verdict: CoachVerdict,
                mainIssue: String, instruction: CoachInstruction, readyToCapture: Bool, confidence: Double,
                opportunities: [RemoteOpportunity]? = nil) {
        self.sceneSummary = sceneSummary
        self.subject = subject
        self.scores = scores
        self.verdict = verdict
        self.mainIssue = mainIssue
        self.instruction = instruction
        self.readyToCapture = readyToCapture
        self.confidence = confidence
        self.opportunities = opportunities
    }

    enum CodingKeys: String, CodingKey {
        case sceneSummary = "scene_summary"
        case subject, scores, verdict
        case mainIssue = "main_issue"
        case instruction
        case readyToCapture = "ready_to_capture"
        case confidence
        case opportunities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func require<T: Decodable>(_ key: CodingKeys, _ name: String, _ type: T.Type) throws -> T {
            guard c.contains(key) else { throw AnalysisValidationError.missingField(name) }
            do {
                return try c.decode(type, forKey: key)
            } catch let e as AnalysisValidationError {
                throw e
            } catch {
                throw AnalysisValidationError.invalidType(name)
            }
        }
        self.sceneSummary = try require(.sceneSummary, "scene_summary", String.self)
        self.subject = try require(.subject, "subject", SubjectAssessment.self)
        self.scores = try require(.scores, "scores", ScoreSet.self)
        let verdictRaw = try require(.verdict, "verdict", String.self)
        guard let verdict = CoachVerdict(rawValue: verdictRaw) else {
            throw AnalysisValidationError.invalidVerdict(verdictRaw)
        }
        self.verdict = verdict
        self.mainIssue = try require(.mainIssue, "main_issue", String.self)
        self.instruction = try require(.instruction, "instruction", CoachInstruction.self)
        self.readyToCapture = try require(.readyToCapture, "ready_to_capture", Bool.self)
        self.confidence = try require(.confidence, "confidence", Double.self)
        if c.contains(.opportunities) {
            if (try? c.decodeNil(forKey: .opportunities)) == true {
                self.opportunities = nil
            } else {
                self.opportunities = try c.decode([RemoteOpportunity].self, forKey: .opportunities)
            }
        } else {
            self.opportunities = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sceneSummary, forKey: .sceneSummary)
        try c.encode(subject, forKey: .subject)
        try c.encode(scores, forKey: .scores)
        try c.encode(verdict, forKey: .verdict)
        try c.encode(mainIssue, forKey: .mainIssue)
        try c.encode(instruction, forKey: .instruction)
        try c.encode(readyToCapture, forKey: .readyToCapture)
        try c.encode(confidence, forKey: .confidence)
        if let opportunities {
            try c.encode(opportunities, forKey: .opportunities)
        }
    }

    /// Decode + validate. Never returns an untrusted, out-of-range analysis.
    public static func decode(from data: Data) throws -> CoachAnalysis {
        let analysis: CoachAnalysis
        do {
            analysis = try JSONDecoder().decode(CoachAnalysis.self, from: data)
        } catch let e as AnalysisValidationError {
            throw e
        } catch let e as DecodingError {
            throw CoachAnalysis.mapDecodingError(e)
        } catch {
            throw AnalysisValidationError.malformed(error.localizedDescription)
        }
        try CoachAnalysisValidator.validate(analysis)
        return analysis
    }

    private static func mapDecodingError(_ error: DecodingError) -> AnalysisValidationError {
        switch error {
        case .keyNotFound(let key, _):
            return .missingField(key.stringValue)
        case .typeMismatch(_, let ctx):
            let path = ctx.codingPath.map { $0.stringValue }.joined(separator: ".")
            return .invalidType(path.isEmpty ? "root" : path)
        case .valueNotFound(_, let ctx):
            let path = ctx.codingPath.map { $0.stringValue }.joined(separator: ".")
            return .invalidType(path.isEmpty ? "root" : path)
        case .dataCorrupted(let ctx):
            return .malformed(ctx.debugDescription)
        @unknown default:
            return .malformed("unknown decoding error")
        }
    }
}

extension SubjectAssessment {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.type) else { throw AnalysisValidationError.missingField("subject.type") }
        let raw = try c.decode(String.self, forKey: .type)
        guard let t = SubjectType(rawValue: raw) else {
            throw AnalysisValidationError.invalidSubjectType(raw)
        }
        self.type = t
        guard c.contains(.confidence) else { throw AnalysisValidationError.missingField("subject.confidence") }
        self.confidence = try c.decode(Double.self, forKey: .confidence)
    }
}

extension CoachInstruction {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard c.contains(.title) else { throw AnalysisValidationError.missingField("instruction.title") }
        guard c.contains(.description) else { throw AnalysisValidationError.missingField("instruction.description") }
        guard c.contains(.movement) else { throw AnalysisValidationError.missingField("instruction.movement") }
        let raw = try c.decode(String.self, forKey: .movement)
        guard let m = Movement(rawValue: raw) else {
            throw AnalysisValidationError.invalidMovement(raw)
        }
        self.title = try c.decode(String.self, forKey: .title)
        self.description = try c.decode(String.self, forKey: .description)
        self.movement = m
    }
}

public enum CoachAnalysisValidator {
    public static let maxSceneSummary = 300
    public static let maxMainIssue = 240
    public static let maxInstructionTitle = 60
    public static let maxInstructionDescription = 240
    public static let maxOpportunities = 6
    public static let maxOpportunityField = 160
    public static let maxOpportunityLabel = 32

    public static func validate(_ a: CoachAnalysis) throws {
        let summary = a.sceneSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if summary.isEmpty { throw AnalysisValidationError.emptyField("scene_summary") }
        if summary.count > maxSceneSummary { throw AnalysisValidationError.tooLong("scene_summary", maxSceneSummary) }

        if !(0.0...1.0).contains(a.subject.confidence) {
            throw AnalysisValidationError.confidenceOutOfRange("subject.confidence", a.subject.confidence)
        }
        let scoreFields: [(String, Int)] = [
            ("subject", a.scores.subject),
            ("composition", a.scores.composition),
            ("lighting", a.scores.lighting),
            ("background", a.scores.background),
            ("technical_quality", a.scores.technicalQuality),
            ("photographic_potential", a.scores.photographicPotential),
        ]
        for (name, value) in scoreFields where !(0...100).contains(value) {
            throw AnalysisValidationError.scoreOutOfRange(name, value)
        }
        if !(0.0...1.0).contains(a.confidence) {
            throw AnalysisValidationError.confidenceOutOfRange("confidence", a.confidence)
        }

        let issue = a.mainIssue.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.verdict != .ready && issue.isEmpty {
            throw AnalysisValidationError.emptyField("main_issue")
        }
        if issue.count > maxMainIssue { throw AnalysisValidationError.tooLong("main_issue", maxMainIssue) }

        let title = a.instruction.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = a.instruction.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { throw AnalysisValidationError.emptyField("instruction.title") }
        if desc.isEmpty { throw AnalysisValidationError.emptyField("instruction.description") }
        if title.count > maxInstructionTitle { throw AnalysisValidationError.tooLong("instruction.title", maxInstructionTitle) }
        if desc.count > maxInstructionDescription { throw AnalysisValidationError.tooLong("instruction.description", maxInstructionDescription) }

        let ready = a.verdict == .ready
        if a.readyToCapture != ready {
            throw AnalysisValidationError.inconsistent("ready_to_capture must be \(ready) for verdict \(a.verdict.rawValue)")
        }

        if let opportunities = a.opportunities {
            if opportunities.count > maxOpportunities {
                throw AnalysisValidationError.inconsistent("too many opportunities (\(opportunities.count))")
            }
            for (idx, opp) in opportunities.enumerated() {
                let label = opp.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if label.isEmpty { throw AnalysisValidationError.emptyField("opportunities[\(idx)].label") }
                if label.count > maxOpportunityLabel { throw AnalysisValidationError.tooLong("opportunities[\(idx)].label", maxOpportunityLabel) }
                let fields: [(String, String)] = [
                    ("composition", opp.composition),
                    ("camera_position", opp.cameraPosition),
                    ("moment", opp.moment),
                ]
                for (name, value) in fields {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty { throw AnalysisValidationError.emptyField("opportunities[\(idx)].\(name)") }
                    if trimmed.count > maxOpportunityField { throw AnalysisValidationError.tooLong("opportunities[\(idx)].\(name)", maxOpportunityField) }
                }
                if !(0.0...1.0).contains(opp.confidence) {
                    throw AnalysisValidationError.confidenceOutOfRange("opportunities[\(idx)].confidence", opp.confidence)
                }
                if let mode = opp.mode, PhotographyMode(rawValue: mode) == nil {
                    throw AnalysisValidationError.inconsistent("opportunities[\(idx)].mode unknown: \(mode)")
                }
                if let box = opp.box {
                    if box.count != 4 { throw AnalysisValidationError.invalidType("opportunities[\(idx)].box") }
                    for v in box where !(v.isFinite) || v < -0.05 || v > 1.05 {
                        throw AnalysisValidationError.inconsistent("opportunities[\(idx)].box out of range")
                    }
                }
            }
        }
    }
}
