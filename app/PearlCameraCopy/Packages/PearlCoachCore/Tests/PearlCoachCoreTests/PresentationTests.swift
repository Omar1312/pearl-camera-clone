// Decision merging, verdict debounce, instruction stabilisation, presentation state, config, access policy.
import XCTest
@testable import PearlCoachCore

final class PresentationTests: XCTestCase {

    // MARK: Helpers

    private func cleanSignals(mode: PearlCoachCore.PhotographyMode = .portrait) -> LocalSignals {
        LocalSignals(
            subjectBox: NormRect(x: 0.30, y: 0.25, width: 0.40, height: 0.42),
            subjectSource: .face, subjectTypeHint: .person, subjectName: "person",
            subjectConfidence: 0.78, subjectStableFrames: 10, faceCount: 1,
            salientBoxes: [],
            frame: FrameMetrics(
                whole: LumaStats(mean: 0.50, stdDev: 0.15, shadowClip: 0.01, highlightClip: 0.01,
                                 p10: 0.35, p50: 0.50, p90: 0.65),
                subjectLuma: 0.55, backgroundLuma: 0.45, subjectCoverage: 0.168,
                warmth: 0.02, sharpness: 0.55, frameDelta: 0.01, edgeDensity: 0.15),
            horizonDegrees: nil, motionStability: 0.90, motionDelta: 0.01
        )
    }

    private func blurredSignals() -> LocalSignals {
        LocalSignals(
            subjectBox: NormRect(x: 0.30, y: 0.25, width: 0.40, height: 0.42),
            subjectSource: .saliency, subjectTypeHint: .person, subjectName: "",
            subjectConfidence: 0.55, subjectStableFrames: 1, faceCount: 0,
            salientBoxes: [NormRect(x: 0.30, y: 0.25, width: 0.40, height: 0.42)],
            frame: FrameMetrics(
                whole: LumaStats(mean: 0.50, stdDev: 0.15, shadowClip: 0.01, highlightClip: 0.01,
                                 p10: 0.35, p50: 0.50, p90: 0.65),
                subjectLuma: 0.55, backgroundLuma: 0.45, subjectCoverage: 0.168,
                warmth: 0.02, sharpness: 0.10, frameDelta: 0.14, edgeDensity: 0.20),
            horizonDegrees: nil, motionStability: 0.25, motionDelta: 0.14
        )
    }

    private func noSubjectSignals() -> LocalSignals {
        LocalSignals(
            subjectBox: nil, subjectSource: .none, subjectTypeHint: .other, subjectName: "",
            subjectConfidence: 0, subjectStableFrames: 0, faceCount: 0, salientBoxes: [],
            frame: FrameMetrics(
                whole: LumaStats(mean: 0.50, stdDev: 0.15, shadowClip: 0.01, highlightClip: 0.01,
                                 p10: 0.35, p50: 0.50, p90: 0.65),
                subjectLuma: nil, backgroundLuma: nil, subjectCoverage: 0,
                warmth: 0.02, sharpness: 0.55, frameDelta: 0.01, edgeDensity: 0.15),
            horizonDegrees: nil, motionStability: 0.90, motionDelta: 0.01
        )
    }

    private func remote(verdict: CoachVerdict, confidence: Double, subjectType: SubjectType = .person,
                        movement: Movement = .changeAngle, mainIssue: String = "The background is distracting.",
                        instructionTitle: String = "Clean the background") -> CoachAnalysis {
        CoachAnalysis(
            sceneSummary: "A person in a room with a bright sign behind them.",
            subject: SubjectAssessment(type: subjectType, confidence: 0.8),
            scores: ScoreSet(subject: 82, composition: 70, lighting: 78, background: 58,
                             technicalQuality: 84, photographicPotential: 76),
            verdict: verdict,
            mainIssue: verdict == .ready ? "" : mainIssue,
            instruction: CoachInstruction(title: instructionTitle,
                                          description: "Shift a step to the side to remove the bright sign.",
                                          movement: movement),
            readyToCapture: verdict == .ready,
            confidence: confidence
        )
    }

    // MARK: Decision merging

    func testRemoteReadyAcceptedWhenLocalIsClean() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let d = DecisionEngine.decide(local: local, remote: remote(verdict: .ready, confidence: 0.90),
                                      remoteIsFresh: true, mode: .portrait, signals: signals)
        XCTAssertEqual(d.verdict, .ready)
        XCTAssertTrue(d.readyToCapture)
        XCTAssertEqual(d.source, .remote)
        XCTAssertEqual(d.mainIssue, "")
        XCTAssertEqual(d.confidence, 0.90, accuracy: 1e-9)
        XCTAssertFalse(d.tip.isEmpty)
    }

    func testRemoteReadyVetoedByHardLocalDefect() {
        let signals = blurredSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .automatic)
        let d = DecisionEngine.decide(local: local, remote: remote(verdict: .ready, confidence: 0.90),
                                      remoteIsFresh: true, mode: .automatic, signals: signals)
        XCTAssertEqual(d.verdict, .needsAdjustment)
        XCTAssertFalse(d.readyToCapture)
        XCTAssertEqual(d.source, .remote)
        XCTAssertEqual(d.instruction.movement, .holdSteady)
        XCTAssertLessThanOrEqual(d.scores.technicalQuality, local.scores.technicalQuality)
        XCTAssertFalse(d.mainIssue.isEmpty)
    }

    func testRemoteReadyDowngradedToUncertainWhenConfidenceLow() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let d = DecisionEngine.decide(local: local, remote: remote(verdict: .ready, confidence: 0.52),
                                      remoteIsFresh: true, mode: .portrait, signals: signals)
        XCTAssertEqual(d.verdict, .uncertain)
        XCTAssertFalse(d.readyToCapture)
        XCTAssertEqual(d.instruction.movement, .holdSteady)
        XCTAssertEqual(d.source, .remote)
    }

    func testTooLowConfidenceRemoteFallsBackToLocal() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let d = DecisionEngine.decide(local: local, remote: remote(verdict: .ready, confidence: 0.30),
                                      remoteIsFresh: true, mode: .portrait, signals: signals)
        XCTAssertEqual(d.source, .local)
    }

    func testStaleRemoteIsIgnored() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let d = DecisionEngine.decide(local: local, remote: remote(verdict: .needsAdjustment, confidence: 0.9),
                                      remoteIsFresh: false, mode: .portrait, signals: signals)
        XCTAssertEqual(d.source, .local)
    }

    func testRemoteNeedsAdjustmentIsPreserved() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let r = remote(verdict: .needsAdjustment, confidence: 0.82)
        let d = DecisionEngine.decide(local: local, remote: r, remoteIsFresh: true, mode: .portrait, signals: signals)
        XCTAssertEqual(d.verdict, .needsAdjustment)
        XCTAssertEqual(d.source, .remote)
        XCTAssertEqual(d.mainIssue, "The background is distracting.")
        XCTAssertEqual(d.instruction, r.instruction)
        XCTAssertEqual(d.scores, r.scores.clamped())
        XCTAssertFalse(d.readyToCapture)
    }

    func testRemoteUnknownSubjectIsFilledFromLocal() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let r = remote(verdict: .needsAdjustment, confidence: 0.8, subjectType: .other)
        let d = DecisionEngine.decide(local: local, remote: r, remoteIsFresh: true, mode: .portrait, signals: signals)
        XCTAssertEqual(d.subject.type, .person)
    }

    func testUnsureRemoteCannotDeclareReadyWithoutLocalSubject() {
        let signals = noSubjectSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .automatic)
        XCTAssertFalse(local.hasClearSubject)
        let d = DecisionEngine.decide(local: local, remote: remote(verdict: .ready, confidence: 0.70),
                                      remoteIsFresh: true, mode: .automatic, signals: signals)
        XCTAssertEqual(d.verdict, .needsAdjustment)
        XCTAssertEqual(d.instruction.movement, .chooseSubject)
        XCTAssertFalse(d.readyToCapture)
    }

    func testConfidentRemoteCanAcceptSubjectLocalMissed() {
        let signals = noSubjectSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .automatic)
        let d = DecisionEngine.decide(local: local, remote: remote(verdict: .ready, confidence: 0.80),
                                      remoteIsFresh: true, mode: .automatic, signals: signals)
        XCTAssertEqual(d.verdict, .ready)
        XCTAssertTrue(d.readyToCapture)
        XCTAssertEqual(d.source, .remote)
    }

    func testRemoteScoresAreClampedToValidRange() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let r = CoachAnalysis(
            sceneSummary: "Scene.",
            subject: SubjectAssessment(type: .person, confidence: 0.8),
            scores: ScoreSet(subject: 140, composition: -10, lighting: 50, background: 50,
                             technicalQuality: 50, photographicPotential: 50),
            verdict: .needsAdjustment, mainIssue: "Issue.",
            instruction: CoachInstruction(title: "T", description: "D", movement: .changeAngle),
            readyToCapture: false, confidence: 0.8)
        let d = DecisionEngine.decide(local: local, remote: r, remoteIsFresh: true, mode: .portrait, signals: signals)
        XCTAssertEqual(d.scores.subject, 100)
        XCTAssertEqual(d.scores.composition, 0)
    }

    func testLocalDecisionNeverAutoApprovesProblems() {
        let signals = blurredSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .automatic)
        let d = DecisionEngine.localDecision(local: local, signals: signals, mode: .automatic)
        XCTAssertNotEqual(d.verdict, .ready)
        XCTAssertFalse(d.readyToCapture)
        XCTAssertEqual(d.source, .local)
        XCTAssertLessThanOrEqual(d.confidence, 0.60)
    }

    // MARK: Debounce + stabilisation

    func testVerdictDebouncerRequiresPersistence() {
        var d = VerdictDebouncer()
        XCTAssertEqual(d.update(.needsAdjustment), .needsAdjustment)
        XCTAssertEqual(d.update(.ready), .needsAdjustment)
        XCTAssertEqual(d.update(.ready), .needsAdjustment)
        XCTAssertEqual(d.update(.ready), .ready)          // 3 consecutive ready frames
        XCTAssertEqual(d.update(.needsAdjustment), .ready)
        XCTAssertEqual(d.update(.ready), .ready)          // flapping resets the candidate
        XCTAssertEqual(d.update(.needsAdjustment), .ready)
        XCTAssertEqual(d.update(.needsAdjustment), .needsAdjustment) // 2 consecutive
        d.reset()
        XCTAssertEqual(d.update(.uncertain), .uncertain)
        XCTAssertEqual(VerdictDebouncer.requiredFrames(for: .ready), 3)
        XCTAssertEqual(VerdictDebouncer.requiredFrames(for: .needsAdjustment), 2)
    }

    func testInstructionStabilizerSuppressesRepeatsInSameScene() {
        var s = InstructionStabilizer()
        let scene = SceneSignature(cells: [Double](repeating: 0.5, count: 16), grid: 4)
        let other = SceneSignature(cells: [Double](repeating: 0.9, count: 16), grid: 4)
        let instr = CoachInstruction(title: "Clean the background", description: "d", movement: .changeAngle)

        XCTAssertFalse(s.apply(instr, scene: scene).isRepeat)
        XCTAssertTrue(s.apply(instr, scene: scene).isRepeat)
        XCTAssertFalse(s.apply(instr, scene: other).isRepeat)
        XCTAssertTrue(s.apply(instr, scene: other).isRepeat)
        let different = CoachInstruction(title: "Hold steady", description: "d", movement: .holdSteady)
        XCTAssertFalse(s.apply(different, scene: other).isRepeat)
        XCTAssertTrue(s.apply(different, scene: other).isRepeat)
        s.reset()
        XCTAssertFalse(s.apply(different, scene: other).isRepeat)
    }

    func testInstructionStabilizerWithNilSceneNeverRepeats() {
        var s = InstructionStabilizer()
        let instr = CoachInstruction(title: "Hold steady", description: "d", movement: .holdSteady)
        XCTAssertFalse(s.apply(instr, scene: nil).isRepeat)
        XCTAssertFalse(s.apply(instr, scene: nil).isRepeat)
    }

    // MARK: Presentation

    private var sampleGuide: GuideOutput {
        GuideOutput(guide: .right, vertical: .up, reliable: true, closer: true,
                    smoothedSubject: NormRect(x: 0.55, y: 0.55, width: 0.2, height: 0.2),
                    targetBox: NormRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6),
                    offsetX: 0.3, offsetY: 0.2, sizeRatio: 0.7, confidence: 0.9)
    }

    func testReadyStateSuppressesArrows() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let decision = CoachDecision(
            verdict: .ready, sceneSummary: "A person centered in the frame.", subject: SubjectAssessment(type: .person, confidence: 0.8),
            scores: local.scores, mainIssue: "", instruction: InstructionFactory.readyInstruction(local: local),
            readyToCapture: true, confidence: 0.8, source: .remote, tip: "Tip", issues: local.issues,
            compositionStyle: local.compositionStyle)
        let st = CoachPresentation.makeState(decision: decision, local: local, guide: sampleGuide,
                                             signals: signals, mode: .portrait,
                                             isAnalyzingRemote: false, remoteNote: "AI analysis")
        XCTAssertEqual(st.phase, .ready)
        XCTAssertEqual(st.guide, .none)
        XCTAssertNil(st.verticalGuide)
        XCTAssertFalse(st.arrowReliable)
        XCTAssertFalse(st.closer)
        XCTAssertEqual(st.stateLabel, "Ready to capture")
        XCTAssertEqual(st.source, .remote)
        XCTAssertEqual(st.subjectName, "person")
        XCTAssertEqual(st.subjectBox, sampleGuide.smoothedSubject)
        XCTAssertEqual(st.scores, local.scores)
        XCTAssertEqual(st.instructionTitle, decision.instruction.title)
    }

    func testNeedsAdjustmentKeepsReliableArrows() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let decision = CoachDecision(
            verdict: .needsAdjustment, sceneSummary: "A person off to the right.",
            subject: SubjectAssessment(type: .person, confidence: 0.8), scores: local.scores,
            mainIssue: "Move the subject toward the center.", instruction: CoachInstruction(title: "Reframe", description: "Move right.", movement: .moveRight),
            readyToCapture: false, confidence: 0.7, source: .local, tip: "Tip", issues: local.issues,
            compositionStyle: local.compositionStyle)
        let st = CoachPresentation.makeState(decision: decision, local: local, guide: sampleGuide,
                                             signals: signals, mode: .portrait,
                                             isAnalyzingRemote: false, remoteNote: "")
        XCTAssertEqual(st.phase, .needsAdjustment)
        XCTAssertEqual(st.guide, .right)
        XCTAssertEqual(st.verticalGuide, .up)
        XCTAssertTrue(st.arrowReliable)
        XCTAssertTrue(st.closer)
        XCTAssertEqual(st.stateLabel, "Needs adjustment")
    }

    func testNoDecisionIsAnalyzingNotReady() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let st = CoachPresentation.makeState(decision: nil, local: local, guide: sampleGuide,
                                             signals: signals, mode: .portrait,
                                             isAnalyzingRemote: true, remoteNote: "AI analyzing…")
        XCTAssertEqual(st.phase, .analyzing)
        XCTAssertEqual(st.verdict, .uncertain)
        XCTAssertEqual(st.stateLabel, "Analyzing scene")
        XCTAssertEqual(st.instructionTitle, "Analyzing…")
        XCTAssertTrue(st.isAnalyzingRemote)
        XCTAssertFalse(st.arrowReliable)
        XCTAssertNil(st.scores)
        XCTAssertFalse(st.tip.isEmpty)
    }

    func testStateLabelsForEveryVerdict() {
        XCTAssertEqual(CoachPresentation.stateLabel(verdict: .ready, local: nil), "Ready to capture")
        XCTAssertEqual(CoachPresentation.stateLabel(verdict: .needsAdjustment, local: nil), "Needs adjustment")
        XCTAssertEqual(CoachPresentation.stateLabel(verdict: .notReady, local: nil), "Not ready")
        XCTAssertEqual(CoachPresentation.stateLabel(verdict: .uncertain, local: nil), "Not sure yet")
        let signals = noSubjectSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .automatic)
        XCTAssertEqual(CoachPresentation.stateLabel(verdict: .notReady, local: local), "No clear subject")
        XCTAssertEqual(CoachPresentation.phase(for: .ready), .ready)
        XCTAssertEqual(CoachPresentation.phase(for: .needsAdjustment), .needsAdjustment)
        XCTAssertEqual(CoachPresentation.phase(for: .notReady), .notReady)
        XCTAssertEqual(CoachPresentation.phase(for: .uncertain), .uncertain)
    }

    // MARK: Config + endpoint + access policy + type guess

    func testCoachConfigLoader() {
        let cfg = CoachConfigLoader.load(infoDictionary: [
            "CoachBackendURL": "https://coach.example.com/v1/analyze",
            "CoachBackendToken": "  tok  ",
        ])
        XCTAssertEqual(cfg.backendURL?.absoluteString, "https://coach.example.com/v1/analyze")
        XCTAssertEqual(cfg.backendToken, "tok")

        let empty = CoachConfigLoader.load(infoDictionary: ["CoachBackendURL": "", "CoachBackendToken": ""])
        XCTAssertNil(empty.backendURL)
        XCTAssertNil(empty.backendToken)

        let missing = CoachConfigLoader.load(infoDictionary: [:])
        XCTAssertNil(missing.backendURL)
        XCTAssertNil(missing.backendToken)

        let insecure = CoachConfigLoader.load(infoDictionary: ["CoachBackendURL": "http://evil.example.com/v1/analyze"])
        XCTAssertNil(insecure.backendURL)

        let local = CoachConfigLoader.load(infoDictionary: ["CoachBackendURL": "http://localhost:8000/v1/analyze"])
        XCTAssertNotNil(local.backendURL)
    }

    func testEndpointValidation() {
        XCTAssertNotNil(RemoteEndpoint.validate("https://api.example.com/v1/analyze"))
        XCTAssertNotNil(RemoteEndpoint.validate("http://localhost:8000/v1/analyze"))
        XCTAssertNotNil(RemoteEndpoint.validate("http://127.0.0.1:8000/v1/analyze"))
        XCTAssertNotNil(RemoteEndpoint.validate("  https://api.example.com/v1/analyze  "))
        XCTAssertNil(RemoteEndpoint.validate("http://api.example.com/v1/analyze"))
        XCTAssertNil(RemoteEndpoint.validate("ftp://host/x"))
        XCTAssertNil(RemoteEndpoint.validate(""))
        XCTAssertNil(RemoteEndpoint.validate("   "))
        XCTAssertNil(RemoteEndpoint.validate("not a url"))
        XCTAssertNil(RemoteEndpoint.validate("https://"))
    }

    func testCameraAccessPolicy() {
        XCTAssertEqual(CameraAccessPolicy.decision(for: .authorized), .start)
        XCTAssertEqual(CameraAccessPolicy.decision(for: .notDetermined), .requestPermission)
        XCTAssertEqual(CameraAccessPolicy.decision(for: .denied), .showMessage(CameraAccessPolicy.deniedMessage))
        XCTAssertEqual(CameraAccessPolicy.decision(for: .restricted), .showMessage(CameraAccessPolicy.restrictedMessage))
        XCTAssertTrue(CameraAccessPolicy.deniedMessage.contains("Settings"))
    }

    func testSubjectTypeGuesser() {
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["portrait", "person", "smile"]), .person)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["dog", "pet", "puppy"]), .animal)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["pizza", "dish", "food"]), .food)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["skyscraper", "building"]), .building)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["mountain", "landscape", "sky"]), .landscape)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["flower", "plant"]), .plant)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["car", "vehicle"]), .vehicle)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["document", "text"]), .text)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: ["blur", "abstract"]), .object)
        XCTAssertEqual(SubjectTypeGuesser.guess(labels: []), .other)
    }

    func testLocalContextBuilderProducesExpectedContract() {
        let signals = cleanSignals()
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let ctx = LocalContextBuilder.context(assessment: local, signals: signals, mode: .portrait)
        XCTAssertEqual(ctx.subjectType, "person")
        XCTAssertEqual(ctx.localScores.count, 6)
        XCTAssertEqual(ctx.localScores["technical_quality"], local.scores.technicalQuality)
        XCTAssertEqual(ctx.compositionStyle, local.compositionStyle.rawValue)
        XCTAssertEqual(ctx.issues.count, local.issues.count)
        XCTAssertNotNil(ctx.measured["stability"])
        XCTAssertNotNil(ctx.measured["mean_luma"])
        XCTAssertNotNil(ctx.measured["sharpness"])
        XCTAssertEqual(ctx.subjectBox?.count, 4)

        let payload = LocalContextBuilder.payload(assessment: local, signals: signals, mode: .portrait,
                                                  jpeg: Data([1, 2, 3]), jpegWidth: 576, jpegHeight: 768)
        XCTAssertEqual(payload.mode, "portrait")
        XCTAssertEqual(payload.imageBase64, "AQID")
        XCTAssertEqual(payload.imageWidth, 576)
        XCTAssertEqual(payload.imageHeight, 768)
        let encoded = try? JSONEncoder().encode(payload)
        XCTAssertNotNil(encoded)
        if let encoded,
           let obj = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] {
            XCTAssertNotNil(obj["image_base64"])
            XCTAssertNotNil(obj["image_width"])
            XCTAssertNotNil(obj["image_height"])
            XCTAssertNotNil(obj["local_context"])
            let lc = obj["local_context"] as? [String: Any]
            XCTAssertNotNil(lc?["subject_type"])
            XCTAssertNotNil(lc?["local_scores"])
            XCTAssertNotNil(lc?["composition_style"])
            XCTAssertNotNil(lc?["is_front_camera"])
        } else {
            XCTFail("payload did not encode to a JSON object")
        }
    }
}
