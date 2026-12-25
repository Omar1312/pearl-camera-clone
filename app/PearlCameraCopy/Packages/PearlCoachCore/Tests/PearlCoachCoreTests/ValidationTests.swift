// Strict validation of the structured AI response contract.
import XCTest
import PearlCoachCore

final class ValidationTests: XCTestCase {

    private func json(
        summary: String = "A person centered in the frame with even light.",
        verdict: String = "needs_adjustment",
        mainIssue: String = "The background is slightly distracting.",
        movement: String = "change_angle",
        title: String = "Clean the background",
        description: String = "Shift a step to the side to remove the bright sign behind the subject.",
        ready: Bool = false,
        confidence: Double = 0.78,
        subjectType: String = "person",
        subjectConfidence: Double = 0.82,
        subjectScore: Int = 84,
        omitField: String? = nil,
        scoreAsString: Bool = false
    ) -> Data {
        let scoreValue = scoreAsString ? "\"\(subjectScore)\"" : "\(subjectScore)"
        var fields: [String: String] = [
            "scene_summary": "\"\(summary)\"",
            "subject": "{\"type\":\"\(subjectType)\",\"confidence\":\(subjectConfidence)}",
            "scores": "{\"subject\":\(scoreValue),\"composition\":78,\"lighting\":76,\"background\":72,\"technical_quality\":88,\"photographic_potential\":80}",
            "verdict": "\"\(verdict)\"",
            "main_issue": "\"\(mainIssue)\"",
            "instruction": "{\"title\":\"\(title)\",\"description\":\"\(description)\",\"movement\":\"\(movement)\"}",
            "ready_to_capture": "\(ready)",
            "confidence": "\(confidence)",
        ]
        if let omit = omitField { fields.removeValue(forKey: omit) }
        let body = fields.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",")
        return Data("{\(body)}".utf8)
    }

    private func assertThrows(_ data: Data, _ expected: AnalysisValidationError,
                              file: StaticString = #filePath, line: UInt = #line) {
        do {
            _ = try CoachAnalysis.decode(from: data)
            XCTFail("expected \(expected) but decode succeeded", file: file, line: line)
        } catch let e as AnalysisValidationError {
            XCTAssertEqual(e, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected error type: \(error)", file: file, line: line)
        }
    }

    func testValidResponseDecodesAllFields() throws {
        let a = try CoachAnalysis.decode(from: json())
        XCTAssertEqual(a.sceneSummary, "A person centered in the frame with even light.")
        XCTAssertEqual(a.subject.type, .person)
        XCTAssertEqual(a.subject.confidence, 0.82, accuracy: 0.0001)
        XCTAssertEqual(a.scores.subject, 84)
        XCTAssertEqual(a.scores.composition, 78)
        XCTAssertEqual(a.scores.lighting, 76)
        XCTAssertEqual(a.scores.background, 72)
        XCTAssertEqual(a.scores.technicalQuality, 88)
        XCTAssertEqual(a.scores.photographicPotential, 80)
        XCTAssertEqual(a.verdict, .needsAdjustment)
        XCTAssertEqual(a.mainIssue, "The background is slightly distracting.")
        XCTAssertEqual(a.instruction.title, "Clean the background")
        XCTAssertEqual(a.instruction.movement, .changeAngle)
        XCTAssertFalse(a.readyToCapture)
        XCTAssertEqual(a.confidence, 0.78, accuracy: 0.0001)
    }

    func testReadyVerdictWithEmptyMainIssueIsValid() throws {
        let a = try CoachAnalysis.decode(from: json(verdict: "ready", mainIssue: "", ready: true))
        XCTAssertEqual(a.verdict, .ready)
        XCTAssertTrue(a.readyToCapture)
    }

    func testRoundTripEncodeDecode() throws {
        let a = try CoachAnalysis.decode(from: json())
        let data = try JSONEncoder().encode(a)
        let b = try CoachAnalysis.decode(from: data)
        XCTAssertEqual(a, b)
    }

    func testMissingFieldsAreRejected() {
        for field in ["scene_summary", "subject", "scores", "verdict", "main_issue",
                      "instruction", "ready_to_capture", "confidence"] {
            let data = json(omitField: field)
            do {
                _ = try CoachAnalysis.decode(from: data)
                XCTFail("missing \(field) should fail")
            } catch let e as AnalysisValidationError {
                XCTAssertEqual(e, .missingField(field), "wrong error for missing \(field)")
            } catch {
                XCTFail("unexpected error for missing \(field): \(error)")
            }
        }
    }

    func testInvalidEnumsAreRejected() {
        assertThrows(json(verdict: "great"), .invalidVerdict("great"))
        assertThrows(json(movement: "jump"), .invalidMovement("jump"))
        assertThrows(json(subjectType: "alien"), .invalidSubjectType("alien"))
    }

    func testScoreOutOfRangeIsRejected() {
        assertThrows(json(subjectScore: 101), .scoreOutOfRange("subject", 101))
        assertThrows(json(subjectScore: -1), .scoreOutOfRange("subject", -1))
    }

    func testConfidenceOutOfRangeIsRejected() {
        assertThrows(json(confidence: 1.5), .confidenceOutOfRange("confidence", 1.5))
        assertThrows(json(confidence: -0.2), .confidenceOutOfRange("confidence", -0.2))
        assertThrows(json(subjectConfidence: 1.2), .confidenceOutOfRange("subject.confidence", 1.2))
    }

    func testInconsistentReadyFlagIsRejected() {
        assertThrows(json(verdict: "ready", ready: false), .inconsistent("ready_to_capture must be true for verdict ready"))
        assertThrows(json(verdict: "needs_adjustment", ready: true),
                     .inconsistent("ready_to_capture must be false for verdict needs_adjustment"))
    }

    func testEmptyRequiredTextIsRejected() {
        assertThrows(json(summary: "   "), .emptyField("scene_summary"))
        assertThrows(json(mainIssue: "  "), .emptyField("main_issue"))
        assertThrows(json(title: ""), .emptyField("instruction.title"))
        assertThrows(json(description: "  "), .emptyField("instruction.description"))
    }

    func testOverlongTextIsRejected() {
        let longSummary = String(repeating: "a", count: 301)
        assertThrows(json(summary: longSummary), .tooLong("scene_summary", 300))
        let longTitle = String(repeating: "t", count: 61)
        assertThrows(json(title: longTitle), .tooLong("instruction.title", 60))
        let longDesc = String(repeating: "d", count: 241)
        assertThrows(json(description: longDesc), .tooLong("instruction.description", 240))
        let longIssue = String(repeating: "i", count: 241)
        assertThrows(json(mainIssue: longIssue), .tooLong("main_issue", 240))
    }

    func testWrongScoreTypeIsRejected() {
        // The outer `scores` container reports the type mismatch on itself.
        assertThrows(json(scoreAsString: true), .invalidType("scores"))
    }

    func testMalformedJSONIsRejected() {
        do {
            _ = try CoachAnalysis.decode(from: Data("not json at all".utf8))
            XCTFail("expected malformed")
        } catch let e as AnalysisValidationError {
            if case .malformed = e { return }
            XCTFail("expected malformed, got \(e)")
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testUnknownVerdictValuesAreAllAcceptedWhenWellFormed() throws {
        for raw in ["not_ready", "needs_adjustment", "ready", "uncertain"] {
            let isReady = raw == "ready"
            let a = try CoachAnalysis.decode(from: json(verdict: raw, mainIssue: isReady ? "" : "Something to fix.",
                                                        ready: isReady))
            XCTAssertEqual(a.verdict.rawValue, raw)
        }
    }

    func testValidatorRejectsDirectlyConstructedInvalidAnalysis() {
        let bad = CoachAnalysis(
            sceneSummary: "ok",
            subject: SubjectAssessment(type: .person, confidence: 0.5),
            scores: ScoreSet(subject: 10, composition: 10, lighting: 10, background: 10,
                             technicalQuality: 10, photographicPotential: 120),
            verdict: .needsAdjustment,
            mainIssue: "issue",
            instruction: CoachInstruction(title: "T", description: "D", movement: .changeAngle),
            readyToCapture: false,
            confidence: 0.5
        )
        XCTAssertThrowsError(try CoachAnalysisValidator.validate(bad)) { error in
            XCTAssertEqual(error as? AnalysisValidationError,
                           .scoreOutOfRange("photographic_potential", 120))
        }
    }
}
