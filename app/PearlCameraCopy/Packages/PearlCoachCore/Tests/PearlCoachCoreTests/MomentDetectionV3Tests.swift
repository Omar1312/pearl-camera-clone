// v3.0 moment state machine: transitions driven by tracked subjects, alignment, stability,
// subject entry and measured motion — never timers or scripted sequences.
import XCTest
import PearlCoachCore

final class MomentDetectionV3Tests: XCTestCase {

    // MARK: Helpers

    private func alignedPlan(_ opp: SceneOpportunity, target: NormRect, aligned: Bool) -> CompositionPlan {
        CompositionPlan(opportunityID: opp.id, targetBox: target, isAligned: aligned,
                        instruction: aligned ? "Locked · Centered." : "Move phone left.",
                        shortStatus: aligned ? "Locked · Centered." : "Composing…",
                        reliability: aligned ? 1 : 0)
    }

    private func entryInput(_ opp: SceneOpportunity, target: NormRect, subjects: [SceneSubject],
                            frame: Int, aligned: Bool = true) -> MomentFrameInput {
        MomentFrameInput(opportunities: [opp], selectedOpportunity: opp, trackedSubjects: subjects,
                         plan: alignedPlan(opp, target: target, aligned: aligned),
                         frame: sceneMetrics(), stability: 0.8, motionDelta: 0.01,
                         frameIndex: frame, mode: .street)
    }

    // MARK: Static architecture (coordinator path)

    func testStaticCompositionFollowsDataDrivenTimelineToReadyToCapture() {
        let harness = SceneHarness()
        let target = sceneTarget(.architecture, .architecture)
        let obs = [sceneObs(.rectangle, "architecture", target, 0.92)]
        let states = harness.feedMany(13, observations: obs, mode: .architecture)

        let expected: [MomentState] = [
            .scanning, .opportunityFound, .composing, .composing, .composing,
            .compositionLocked, .waitingForMoment, .waitingForMoment, .waitingForMoment,
            .momentDetected, .momentDetected, .readyToCapture, .readyToCapture,
        ]
        XCTAssertEqual(states.map { $0.moment.state }, expected)

        // Composing shows the live composition instruction once the plan is reliable.
        XCTAssertEqual(states[3].guidance.instruction, "Locked · Centered.")
        XCTAssertFalse(states[3].moment.canCaptureNow)
        // Waiting shows the static-hold copy, not a capture prompt.
        XCTAssertEqual(states[6].moment.waitingMessage, "Hold steady — waiting for the frame to settle.")
        XCTAssertEqual(states[6].guidance.instruction, "Hold steady — waiting for the frame to settle.")
        XCTAssertFalse(states[8].moment.canCaptureNow)
        // Moment detected shows the capture prompt before the hold is confirmed.
        XCTAssertEqual(states[9].moment.transitionReason, "Steady aligned hold")
        XCTAssertEqual(states[9].guidance.instruction, MomentMessages.captureNow)
        XCTAssertFalse(states[9].moment.canCaptureNow)
        XCTAssertEqual(states[10].moment.state, .momentDetected)
        // Ready to capture only after the moment persisted over real frames.
        XCTAssertEqual(states[11].guidance.instruction, MomentMessages.captureNow)
        XCTAssertTrue(states[11].moment.canCaptureNow)
        XCTAssertTrue(states[11].guidance.isReadyToCapture)
        XCTAssertEqual(states[11].moment.captureMessage, MomentMessages.captureNow)
        XCTAssertTrue(states[12].moment.canCaptureNow)

        let snap = states[11].snapshot
        XCTAssertEqual(snap.momentState, "READY_TO_CAPTURE")
        XCTAssertEqual(snap.opportunityKind, "architecture")
        XCTAssertEqual(snap.mode, "architecture")
        XCTAssertEqual(snap.subjectCount, 1)
        XCTAssertEqual(snap.composition, "Locked · Centered.")
        XCTAssertFalse(snap.cameraPosition.isEmpty)
        XCTAssertGreaterThan(snap.potentialScore, 0)
        XCTAssertGreaterThan(snap.confidence, 0.85)
        XCTAssertTrue(snap.sceneSummary.contains("subject"))
    }

    func testMisalignedSubjectStallsInComposingAndGuidesDirection() {
        let harness = SceneHarness()
        let target = sceneTarget(.architecture, .architecture)
        let offBox = NormRect(x: 0.0, y: 0.20, width: 0.70, height: 0.60)
        let obs = [sceneObs(.rectangle, "architecture", offBox, 0.92)]
        let states = harness.feedMany(30, observations: obs, mode: .architecture)

        // No timer can advance the machine: a real, persistent misalignment stays in composing.
        for state in states.dropFirst(3) {
            XCTAssertEqual(state.moment.state, .composing)
            XCTAssertFalse(state.moment.canCaptureNow)
            XCTAssertEqual(state.plan?.horizontal, .left)
            XCTAssertEqual(state.guidance.instruction, "Move phone left.")
        }
        XCTAssertEqual(states[states.count - 1].selectedOpportunity?.kind, .architecture)
        XCTAssertEqual(states[states.count - 1].plan?.isAligned, false)
    }

    // MARK: Direct entry transitions

    func testPersonEnteringFrameTriggersMomentFromTrackedSubjects() {
        var engine = MomentDetectionEngine()
        let opp = sceneOpportunity(kind: .street, subjectID: "s1", isDynamic: true, momentKind: .subjectEntry)
        let target = sceneTarget(.street, .street)
        let s1 = sceneSubject(id: "s1", box: NormRect(x: 0.30, y: 0.25, width: 0.25, height: 0.40))
        let s2 = sceneSubject(id: "s2", box: NormRect(x: 0.55, y: 0.28, width: 0.18, height: 0.33))

        var out: MomentOutput = MomentOutput()
        let preStates: [MomentState] = [
            .opportunityFound, .composing, .composing, .composing, .compositionLocked,
            .waitingForMoment, .waitingForMoment, .waitingForMoment, .waitingForMoment,
            .waitingForMoment, .waitingForMoment, .waitingForMoment,
        ]
        for (i, expected) in preStates.enumerated() {
            out = engine.update(entryInput(opp, target: target, subjects: [s1], frame: i + 1))
            XCTAssertEqual(out.state, expected, "frame \(i + 1)")
            XCTAssertFalse(out.canCaptureNow, "frame \(i + 1)")
        }
        XCTAssertEqual(out.waitingMessage, "Wait for the person to enter the frame.")
        XCTAssertEqual(out.momentKind, .subjectEntry)

        // The new confirmed subject arrives inside the frame: real data drives the transition.
        out = engine.update(entryInput(opp, target: target, subjects: [s1, s2], frame: 13))
        XCTAssertEqual(out.state, .momentDetected)
        XCTAssertTrue(out.changed)
        XCTAssertEqual(out.previousState, .waitingForMoment)
        XCTAssertEqual(out.transitionReason, "Person entered the frame")
        XCTAssertEqual(out.captureMessage, MomentMessages.captureNow)
        XCTAssertFalse(out.canCaptureNow) // persist frames still required

        out = engine.update(entryInput(opp, target: target, subjects: [s1, s2], frame: 14))
        XCTAssertEqual(out.state, .momentDetected)
        out = engine.update(entryInput(opp, target: target, subjects: [s1, s2], frame: 15))
        XCTAssertEqual(out.state, .readyToCapture)
        XCTAssertTrue(out.canCaptureNow)

        // Sustained misalignment releases the ready state after the configured release frames.
        out = engine.update(entryInput(opp, target: target, subjects: [s1, s2], frame: 16, aligned: false))
        XCTAssertEqual(out.state, .readyToCapture)
        out = engine.update(entryInput(opp, target: target, subjects: [s1, s2], frame: 17, aligned: false))
        XCTAssertEqual(out.state, .readyToCapture)
        out = engine.update(entryInput(opp, target: target, subjects: [s1, s2], frame: 18, aligned: false))
        XCTAssertEqual(out.state, .composing)
        XCTAssertFalse(out.canCaptureNow)
    }

    func testSubjectsPresentFromTheStartNeverTriggerEntryMoment() {
        var engine = MomentDetectionEngine()
        let opp = sceneOpportunity(kind: .street, subjectID: "s1", isDynamic: true, momentKind: .subjectEntry)
        let target = sceneTarget(.street, .street)
        let s1 = sceneSubject(id: "s1", box: NormRect(x: 0.30, y: 0.25, width: 0.25, height: 0.40))
        let s2 = sceneSubject(id: "s2", box: NormRect(x: 0.55, y: 0.28, width: 0.18, height: 0.33))

        var outputs: [MomentOutput] = []
        for i in 1...24 {
            outputs.append(engine.update(entryInput(opp, target: target, subjects: [s1, s2], frame: i)))
        }
        XCTAssertEqual(outputs.last?.state, .waitingForMoment)
        XCTAssertFalse(outputs.contains { $0.state == .momentDetected || $0.state == .readyToCapture })
        XCTAssertTrue(outputs.contains { $0.waitingMessage == "Wait for the person to enter the frame." })
    }

    func testSubjectMovingIntoCompositionZoneTriggersMoment() {
        var engine = MomentDetectionEngine()
        let opp = sceneOpportunity(kind: .street, subjectID: "s1", isDynamic: true, momentKind: .subjectEntry)
        let target = sceneTarget(.street, .street)
        let outside = sceneSubject(id: "s1", box: NormRect(x: 0.0, y: 0.25, width: 0.10, height: 0.30))
        let inside = sceneSubject(id: "s1", box: NormRect(x: 0.30, y: 0.25, width: 0.25, height: 0.40))

        var out: MomentOutput = MomentOutput()
        var seenStates: [MomentState] = []
        for i in 1...8 {
            out = engine.update(entryInput(opp, target: target, subjects: [outside], frame: i))
            seenStates.append(out.state)
        }
        XCTAssertEqual(out.state, .waitingForMoment)
        XCTAssertEqual(seenStates[0], .opportunityFound)
        XCTAssertEqual(seenStates[1], .composing)
        XCTAssertFalse(seenStates.contains(.momentDetected))

        out = engine.update(entryInput(opp, target: target, subjects: [inside], frame: 9))
        XCTAssertEqual(out.state, .momentDetected)
        XCTAssertEqual(out.transitionReason, "Subject entered the composition zone")
        XCTAssertEqual(out.captureMessage, MomentMessages.captureNow)
    }

    // MARK: Gesture path (coordinator + tracker + planner + moment)

    func testDynamicGestureWaitsIndefinitelyWhenSubjectIsStill() {
        let harness = SceneHarness()
        let box = NormRect(x: 0.22, y: 0.27, width: 0.48, height: 0.40)
        let obs = [sceneObs(.animal, "dog", box, 0.90)]
        let states = harness.feedMany(40, observations: obs, mode: .automatic)

        XCTAssertEqual(states[1].effectiveMode, .pets)
        XCTAssertEqual(states[1].selectedOpportunity?.kind, .animal)
        XCTAssertEqual(states[1].moment.momentKind, .gesture)
        for state in states.dropFirst(7) {
            XCTAssertEqual(state.moment.state, .waitingForMoment)
            XCTAssertFalse(state.moment.canCaptureNow)
        }
        XCTAssertFalse(states.contains { $0.moment.state == .momentDetected })
        XCTAssertFalse(states.contains { $0.moment.state == .readyToCapture })
    }

    func testGestureMomentDetectsRealSubjectAcceleration() {
        let harness = SceneHarness()
        let staticBox = NormRect(x: 0.22, y: 0.27, width: 0.48, height: 0.40)
        let staticStates = harness.feedMany(10, observations: [
            sceneObs(.animal, "dog", staticBox, 0.90),
        ], mode: .automatic)
        XCTAssertEqual(staticStates.last?.moment.state, .waitingForMoment)
        XCTAssertEqual(staticStates.last?.selectedOpportunity?.kind, .animal)
        XCTAssertEqual(staticStates.last?.plan?.isAligned, true)

        // Small measured movement below the gesture threshold keeps waiting.
        let move1 = harness.feed([sceneObs(.animal, "dog", NormRect(x: 0.26, y: 0.27, width: 0.48, height: 0.40), 0.90)],
                                 mode: .automatic)
        XCTAssertEqual(move1.moment.state, .waitingForMoment)

        // Second measured movement crosses the velocity threshold: real motion fires the moment.
        let move2Box = NormRect(x: 0.30, y: 0.27, width: 0.48, height: 0.40)
        let move2 = harness.feed([sceneObs(.animal, "dog", move2Box, 0.90)], mode: .automatic)
        XCTAssertEqual(move2.moment.state, .momentDetected)
        XCTAssertTrue(move2.moment.transitionReason.contains("gesture detected"))
        XCTAssertEqual(move2.moment.momentKind, .gesture)
        XCTAssertEqual(move2.guidance.instruction, MomentMessages.captureNow)
        XCTAssertFalse(move2.moment.canCaptureNow)

        // Holding the new framed position lets the detected moment persist to ready.
        let hold1 = harness.feed([sceneObs(.animal, "dog", move2Box, 0.90)], mode: .automatic)
        XCTAssertEqual(hold1.moment.state, .momentDetected)
        let hold2 = harness.feed([sceneObs(.animal, "dog", move2Box, 0.90)], mode: .automatic)
        XCTAssertEqual(hold2.moment.state, .readyToCapture)
        XCTAssertTrue(hold2.moment.canCaptureNow)
        XCTAssertTrue(hold2.guidance.isReadyToCapture)
    }

    // MARK: Capture lifecycle

    func testCaptureRecordsSelectedOpportunityAndNeverAutoCaptures() {
        let harness = SceneHarness()
        let target = sceneTarget(.architecture, .architecture)
        let obs = [sceneObs(.rectangle, "architecture", target, 0.92)]
        let states = harness.feedMany(12, observations: obs, mode: .architecture)
        let ready = states[states.count - 1]
        XCTAssertEqual(ready.moment.state, .readyToCapture)
        XCTAssertTrue(ready.moment.canCaptureNow)
        XCTAssertFalse(states.contains { $0.moment.state == .captured })

        guard let snap = harness.coordinator.markCaptured() else {
            XCTFail("expected a capture snapshot")
            return
        }
        XCTAssertEqual(snap.momentState, "CAPTURED")
        XCTAssertEqual(snap.opportunityID, ready.selectedOpportunityID)
        XCTAssertEqual(snap.opportunityKind, "architecture")
        XCTAssertEqual(snap.mode, "architecture")
        XCTAssertEqual(snap.subjectCount, 1)
        XCTAssertEqual(snap.composition, "Locked · Centered.")
        XCTAssertFalse(snap.cameraPosition.isEmpty)
        XCTAssertGreaterThan(snap.potentialScore, 0)
        XCTAssertGreaterThan(snap.confidence, 0.85)

        let captured = harness.coordinator.currentState
        XCTAssertEqual(captured?.moment.state, .captured)
        XCTAssertEqual(captured?.guidance.instruction, MomentMessages.captured)
        XCTAssertFalse(captured?.guidance.isReadyToCapture ?? true)

        // The next frame starts a fresh cycle; nothing captures itself.
        let next = harness.feed(obs, mode: .architecture)
        XCTAssertNotEqual(next.moment.state, .captured)
        XCTAssertTrue(next.moment.state == .composing || next.moment.state == .opportunityFound)
        XCTAssertNotEqual(next.snapshot.momentState, "CAPTURED")
        XCTAssertNil(SceneHarness().coordinator.markCaptured())
    }
}
