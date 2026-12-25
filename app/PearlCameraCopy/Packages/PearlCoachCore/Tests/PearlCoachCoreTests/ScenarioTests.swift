// 12 specified photography scenarios + mode-specific behaviour, driven by Fixtures/scenarios.json.
import XCTest
import PearlCoachCore

final class ScenarioTests: XCTestCase {

    private func assertScenario(_ f: ScenarioFixture, file: StaticString = #filePath, line: UInt = #line) {
        let mode = f.photographyMode
        let signals = f.signals()
        let assessment = LocalEvaluator.evaluate(signals, mode: mode)
        let decision = DecisionEngine.localDecision(local: assessment, signals: signals, mode: mode)
        let issueKinds = Set(assessment.issues.map { $0.kind.rawValue })

        XCTAssertEqual(assessment.primaryIssue?.kind.rawValue, f.expect.primaryIssue,
                       "\(f.id): primary issue", file: file, line: line)
        XCTAssertEqual(decision.verdict.rawValue, f.expect.verdict,
                       "\(f.id): verdict", file: file, line: line)
        for kind in f.expect.issuesContain {
            XCTAssertTrue(issueKinds.contains(kind), "\(f.id): expected issue \(kind)", file: file, line: line)
        }
        for kind in f.expect.issuesNotContain {
            XCTAssertFalse(issueKinds.contains(kind), "\(f.id): unexpected issue \(kind)", file: file, line: line)
        }
        XCTAssertGreaterThanOrEqual(assessment.scores.composition, f.expect.minComposition,
                                    "\(f.id): composition score", file: file, line: line)
        XCTAssertEqual(decision.instruction.movement.rawValue, f.expect.movement,
                       "\(f.id): movement", file: file, line: line)
        XCTAssertEqual(assessment.compositionStyle.rawValue, f.expect.compositionStyle,
                       "\(f.id): composition style", file: file, line: line)

        // Contract invariants that must hold for every scenario.
        XCTAssertEqual(decision.scores.all.count, 6)
        for v in decision.scores.all {
            XCTAssertTrue((0...100).contains(v), "\(f.id): score out of range \(v)", file: file, line: line)
        }
        XCTAssertFalse(decision.instruction.title.isEmpty, "\(f.id): empty title", file: file, line: line)
        XCTAssertFalse(decision.instruction.description.isEmpty, "\(f.id): empty description", file: file, line: line)
        XCTAssertFalse(decision.tip.isEmpty, "\(f.id): empty tip", file: file, line: line)
        XCTAssertFalse(decision.sceneSummary.isEmpty, "\(f.id): empty summary", file: file, line: line)
        XCTAssertEqual(decision.readyToCapture, decision.verdict == .ready,
                       "\(f.id): ready_to_capture must match verdict", file: file, line: line)
        XCTAssertLessThanOrEqual(decision.confidence, 0.60,
                                 "\(f.id): local-only confidence must stay capped", file: file, line: line)
        XCTAssertGreaterThanOrEqual(decision.confidence, 0.0, file: file, line: line)
        XCTAssertEqual(decision.source, .local, file: file, line: line)
        if decision.verdict == .ready {
            XCTAssertTrue(decision.mainIssue.isEmpty, "\(f.id): ready should have no main issue", file: file, line: line)
        } else {
            XCTAssertFalse(decision.mainIssue.isEmpty, "\(f.id): non-ready needs a main issue", file: file, line: line)
        }
    }

    func testTwelveSpecifiedScenarios() throws {
        let file = try FixtureLoader.load()
        XCTAssertEqual(file.scenarios.count, 12, "the 12 specified scenarios must all be present")
        let ids = Set(file.scenarios.map { $0.id })
        let required: Set<String> = [
            "portrait", "distracting_background", "backlit", "underexposed", "cluttered_room",
            "crooked_horizon_landscape", "architecture", "motion_blur", "close_up", "low_light",
            "competing_subjects", "unconventional_composition",
        ]
        XCTAssertEqual(ids, required)
        for scenario in file.scenarios {
            assertScenario(scenario)
        }
    }

    func testModeSpecificScenarios() throws {
        let file = try FixtureLoader.load()
        XCTAssertEqual(file.modeTests.count, 4)
        for scenario in file.modeTests {
            assertScenario(scenario)
        }
    }

    func testNoSubjectIsNotReadyAndAsksToChoose() {
        let signals = LocalSignals(subjectBox: nil, subjectSource: .none, subjectTypeHint: .other,
                                   subjectConfidence: 0, subjectStableFrames: 0, faceCount: 0,
                                   salientBoxes: [], frame: FrameMetrics.empty,
                                   motionStability: 0.8, motionDelta: 0.01)
        let assessment = LocalEvaluator.evaluate(signals, mode: .automatic)
        XCTAssertFalse(assessment.hasClearSubject)
        XCTAssertEqual(assessment.primaryIssue?.kind, .noSubject)
        let decision = DecisionEngine.localDecision(local: assessment, signals: signals, mode: .automatic)
        XCTAssertEqual(decision.verdict, .notReady)
        XCTAssertEqual(decision.instruction.movement, .chooseSubject)
        XCTAssertFalse(decision.readyToCapture)
    }

    func testNoSignalsIsUncertainNeverReady() {
        let signals = LocalSignals()
        let assessment = LocalEvaluator.evaluate(signals, mode: .automatic)
        XCTAssertFalse(assessment.isReliable)
        let decision = DecisionEngine.localDecision(local: assessment, signals: signals, mode: .automatic)
        XCTAssertEqual(decision.verdict, .uncertain)
        XCTAssertFalse(decision.readyToCapture)
        XCTAssertEqual(decision.source, .local)
    }

    func testReadyInstructionOnlyNamesSupportedStrengths() {
        // A frame with real problems must not be praised.
        let kinds: [(IssueKind, Double)] = [
            (.backlit, 0.8), (.clutteredBackground, 0.7), (.competingSubjects, 0.6),
            (.mergedBackground, 0.6), (.unstableCamera, 0.7),
        ]
        let issues = kinds.map { LocalIssue(kind: $0.0, severity: $0.1, message: $0.0.rawValue) }
        let bad = LocalAssessment(
            hasClearSubject: true, subjectType: .person, subjectConfidence: 0.8,
            subjectBox: NormRect(x: 0.3, y: 0.25, width: 0.4, height: 0.42),
            scores: ScoreSet(subject: 80, composition: 60, lighting: 40, background: 30,
                             technicalQuality: 40, photographicPotential: 55),
            issues: issues, primaryIssue: issues.first, compositionStyle: .centered,
            distinctness: 0.5, stability: 0.5, framingQuality: 0.6,
            isReliable: true, competingCount: 1, edgeSeverity: 0
        )
        let badText = InstructionFactory.readyInstruction(local: bad).description.lowercased()
        XCTAssertFalse(badText.contains("balanced lighting"))
        XCTAssertFalse(badText.contains("good subject separation"))
        XCTAssertFalse(badText.contains("clean background"))
        XCTAssertFalse(badText.contains("steady framing"))
        XCTAssertTrue(badText.contains("capture"))

        // A clean, well-lit frame gets evidence-based praise.
        let good = LocalAssessment(
            hasClearSubject: true, subjectType: .person, subjectConfidence: 0.8,
            subjectBox: NormRect(x: 0.3, y: 0.25, width: 0.4, height: 0.42),
            scores: ScoreSet(subject: 84, composition: 78, lighting: 86, background: 80,
                             technicalQuality: 88, photographicPotential: 82),
            issues: [], primaryIssue: nil, compositionStyle: .centered,
            distinctness: 0.8, stability: 0.9, framingQuality: 0.8,
            isReliable: true, competingCount: 0, edgeSeverity: 0
        )
        let goodText = InstructionFactory.readyInstruction(local: good).description.lowercased()
        XCTAssertTrue(goodText.contains("balanced lighting"))
        XCTAssertTrue(goodText.contains("clean background"))
        XCTAssertTrue(goodText.contains("steady framing"))
        XCTAssertTrue(goodText.contains("capture"))
    }

    func testEachIssueKindMapsToActionableInstruction() {
        for kind in IssueKind.allCases {
            let instruction = InstructionFactory.instruction(for: kind)
            XCTAssertFalse(instruction.title.isEmpty, "\(kind.rawValue) title")
            XCTAssertFalse(instruction.description.isEmpty, "\(kind.rawValue) description")
            XCTAssertNotEqual(instruction.movement, .none, "\(kind.rawValue) must ask for a concrete movement")
            XCTAssertLessThanOrEqual(instruction.title.count, CoachAnalysisValidator.maxInstructionTitle)
            XCTAssertLessThanOrEqual(instruction.description.count, CoachAnalysisValidator.maxInstructionDescription)
        }
    }

    func testTipAlwaysPresentForEveryModeAndVerdict() {
        for mode in PhotographyMode.allCases {
            for verdict in CoachVerdict.allCases {
                let tip = TipLibrary.tip(mode: mode, verdict: verdict, primaryIssue: .backlit)
                XCTAssertFalse(tip.isEmpty)
            }
        }
    }

    func testScoreSetOverallAndClamping() {
        let s = ScoreSet(subject: 80, composition: 60, lighting: 40, background: 100,
                         technicalQuality: 20, photographicPotential: 80)
        XCTAssertEqual(s.overall, 63)
        let clamped = ScoreSet(subject: 140, composition: -5, lighting: 50, background: 50,
                               technicalQuality: 50, photographicPotential: 50).clamped()
        XCTAssertEqual(clamped.subject, 100)
        XCTAssertEqual(clamped.composition, 0)
    }
}
