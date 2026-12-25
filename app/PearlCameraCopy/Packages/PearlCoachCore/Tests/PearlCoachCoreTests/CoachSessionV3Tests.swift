// v3.0 session coordinator: opportunity switching, remote hint reconciliation, dynamic copy,
// label capping and automatic mode resolution from real scene evidence.
import XCTest
import PearlCoachCore

final class CoachSessionV3Tests: XCTestCase {

    // MARK: Switching

    func testOpportunitySwitchingRecalculatesPlanAndMomentWithoutRestart() {
        let harness = SceneHarness()
        let personBox = NormRect(x: 0.20, y: 0.25, width: 0.35, height: 0.45)
        let archBox = NormRect(x: 0.10, y: 0.05, width: 0.80, height: 0.30)
        let obs = [
            sceneObs(.face, "person", personBox, 0.90),
            sceneObs(.rectangle, "architecture", archBox, 0.90),
        ]
        let warm = harness.feedMany(3, observations: obs, mode: .automatic)
        let state = warm[warm.count - 1]
        XCTAssertEqual(state.subjectCount, 2)
        XCTAssertEqual(state.effectiveMode, .portrait)
        XCTAssertEqual(state.selectedOpportunity?.kind, .portrait)
        guard let portraitID = state.opportunities.first(where: { $0.kind == .portrait })?.id,
              let archID = state.opportunities.first(where: { $0.kind == .architecture })?.id else {
            XCTFail("expected portrait and architecture opportunities")
            return
        }
        XCTAssertNotEqual(portraitID, archID)
        XCTAssertEqual(state.labels.filter { $0.isSelected }.map { $0.opportunityID }, [portraitID])
        XCTAssertEqual(state.moment.state, .composing)

        // Switch to the architecture opportunity: no camera restart, fresh plan/moment.
        XCTAssertTrue(harness.coordinator.selectOpportunity(id: archID))
        let after = harness.feed(obs, mode: .automatic)
        XCTAssertEqual(after.selectedOpportunityID, archID)
        XCTAssertEqual(after.selectedOpportunity?.kind, .architecture)
        XCTAssertEqual(after.plan?.opportunityID, archID)
        XCTAssertEqual(after.labels.filter { $0.isSelected }.count, 1)
        XCTAssertEqual(after.labels.first(where: { $0.isSelected })?.opportunityID, archID)
        XCTAssertEqual(after.guidance.compositionHint, after.selectedOpportunity?.suggestedComposition)
        XCTAssertEqual(after.guidance.selectedOpportunityLine, after.selectedOpportunity?.visualLabel)
        XCTAssertTrue(after.moment.state == .composing || after.moment.state == .opportunityFound)
        XCTAssertFalse(after.moment.state == .readyToCapture)
        XCTAssertFalse(after.moment.canCaptureNow)
        XCTAssertEqual(after.subjectCount, state.subjectCount)
        XCTAssertEqual(after.understanding.subjects.map { $0.id }, state.understanding.subjects.map { $0.id })
        let expectedTarget = CompositionPlanner.targetBox(for: .architecture, mode: after.effectiveMode, aspect: 0.75)
        XCTAssertEqual(after.plan?.targetBox, expectedTarget)
        XCTAssertNotEqual(after.plan?.targetBox, CompositionPlanner.targetBox(for: .portrait, mode: after.effectiveMode, aspect: 0.75))

        // Cycling moves to the next ranked opportunity and recalculates again.
        XCTAssertTrue(harness.coordinator.cycleOpportunity())
        let cycled = harness.feed(obs, mode: .automatic)
        XCTAssertEqual(cycled.selectedOpportunityID, portraitID)
        XCTAssertEqual(cycled.plan?.opportunityID, portraitID)
        XCTAssertEqual(cycled.labels.first(where: { $0.isSelected })?.opportunityID, portraitID)
        XCTAssertFalse(harness.coordinator.selectOpportunity(id: "missing:id"))
    }

    func testSwitchingDuringReadyStateResetsMomentForNewOpportunity() {
        let harness = SceneHarness()
        let target = sceneTarget(.architecture, .architecture)
        let archBox = target
        let personBox = NormRect(x: 0.25, y: 0.28, width: 0.30, height: 0.42)
        let obs = [
            sceneObs(.rectangle, "architecture", archBox, 0.92),
            sceneObs(.face, "person", personBox, 0.88),
        ]
        let warm = harness.feedMany(13, observations: obs, mode: .architecture)
        let ready = warm[warm.count - 1]
        // Architecture is requested mode's top boost winner and its box is aligned to the target.
        XCTAssertEqual(ready.selectedOpportunity?.kind, .architecture)
        XCTAssertEqual(ready.moment.state, .readyToCapture)
        XCTAssertTrue(ready.moment.canCaptureNow)

        guard let portraitID = ready.opportunities.first(where: { $0.kind == .portrait })?.id else {
            XCTFail("expected a portrait opportunity")
            return
        }
        XCTAssertTrue(harness.coordinator.selectOpportunity(id: portraitID))
        let after = harness.feed(obs, mode: .architecture)
        XCTAssertEqual(after.selectedOpportunityID, portraitID)
        XCTAssertNotEqual(after.moment.state, .readyToCapture)
        XCTAssertFalse(after.moment.canCaptureNow)
        XCTAssertEqual(after.snapshot.momentState, after.moment.state.rawValue)
        XCTAssertEqual(after.plan?.opportunityID, portraitID)
    }

    // MARK: Labels

    func testVisibleLabelsStayCompactInsideCapAndHighlightOnlySelected() {
        let harness = SceneHarness()
        var obs: [SceneObservation] = []
        for row in 0..<2 {
            for col in 0..<4 {
                let box = NormRect(x: 0.02 + Double(col) * 0.24, y: 0.05 + Double(row) * 0.45,
                                   width: 0.16, height: 0.20)
                obs.append(sceneObs(.face, "person", box, 0.80 + Double(col) * 0.01))
            }
        }
        let states = harness.feedMany(2, observations: obs, mode: .street)
        let state = states[states.count - 1]
        XCTAssertEqual(state.subjectCount, 8)
        XCTAssertEqual(state.opportunities.count, 8)
        XCTAssertEqual(state.labels.count, 6)
        XCTAssertEqual(state.labels.filter { $0.isSelected }.count, 1)
        XCTAssertTrue(state.labels.contains { $0.opportunityID == state.selectedOpportunityID })
        for label in state.labels {
            XCTAssertTrue(label.text.hasSuffix("%"), label.text)
            XCTAssertLessThan(label.text.count, 24, label.text)
            XCTAssertTrue(label.text.contains(" · "), label.text)
        }
    }

    // MARK: Remote reconciliation

    func testRemoteHintsReconcileOntoLocalOpportunitiesKeepingLocalConfidence() {
        let harness = SceneHarness()
        let target = sceneTarget(.architecture, .architecture)
        let obs = [sceneObs(.rectangle, "architecture", target, 0.92)]
        _ = harness.feedMany(3, observations: obs, mode: .architecture)
        XCTAssertFalse(harness.coordinator.currentState?.remoteReconciled ?? true)

        let hint = RemoteOpportunity(label: "building",
                                     composition: "Center the entry arch and square the facade.",
                                     cameraPosition: "Stand across the street on the center axis.",
                                     moment: "Wait for a clean gap in foot traffic.",
                                     confidence: 0.99, mode: "architecture",
                                     box: [0.1, 0.2, 0.8, 0.6])
        let state = harness.feed(obs, mode: .architecture, remote: [hint])
        XCTAssertTrue(state.remoteReconciled)
        guard let opp = state.selectedOpportunity else {
            XCTFail("expected selected opportunity")
            return
        }
        XCTAssertEqual(opp.label, "BUILDING")
        XCTAssertEqual(opp.visualLabel, "BUILDING · 92%") // detector confidence kept, not remote 0.99
        XCTAssertEqual(opp.confidence, 0.92, accuracy: 1e-6)
        XCTAssertEqual(opp.box, target)
        XCTAssertEqual(opp.suggestedComposition, "Center the entry arch and square the facade.")
        XCTAssertEqual(opp.suggestedCameraPosition, "Stand across the street on the center axis.")
        XCTAssertEqual(opp.tip, "Wait for a clean gap in foot traffic.")
        XCTAssertEqual(opp.relevantMode, .architecture)
        XCTAssertEqual(state.guidance.compositionHint, "Center the entry arch and square the facade.")
        XCTAssertEqual(state.guidance.cameraHint, "Stand across the street on the center axis.")
        XCTAssertEqual(state.opportunities.count, 1)
    }

    func testRemoteHintWithUnknownLabelOnlyRefinesOverlappingOpportunityText() {
        let harness = SceneHarness()
        let target = sceneTarget(.architecture, .architecture)
        let obs = [sceneObs(.rectangle, "architecture", target, 0.92)]
        _ = harness.feedMany(3, observations: obs, mode: .architecture)

        let hint = RemoteOpportunity(label: "unicorn", composition: "Hold the centered axis.",
                                     cameraPosition: "One step back.", moment: "Wait for the light.",
                                     confidence: 0.80, mode: nil, box: [0.1, 0.2, 0.8, 0.6])
        let state = harness.feed(obs, mode: .architecture, remote: [hint])
        XCTAssertTrue(state.remoteReconciled)
        XCTAssertEqual(state.selectedOpportunity?.label, "ARCHITECTURE") // local label preserved
        XCTAssertEqual(state.selectedOpportunity?.suggestedComposition, "Hold the centered axis.")
        XCTAssertEqual(state.selectedOpportunity?.confidence, 0.92, accuracy: 1e-6)
    }

    func testUnmatchedRemoteHintsAreIgnored() {
        let harness = SceneHarness()
        let target = sceneTarget(.architecture, .architecture)
        let obs = [sceneObs(.rectangle, "architecture", target, 0.92)]
        let warm = harness.feedMany(3, observations: obs, mode: .architecture)
        let local = warm[warm.count - 1].selectedOpportunity

        let hint = RemoteOpportunity(label: "unicorn", composition: "Remote composition",
                                     cameraPosition: "Remote position", moment: "Remote moment",
                                     confidence: 0.95, mode: nil, box: nil)
        let state = harness.feed(obs, mode: .architecture, remote: [hint])
        XCTAssertFalse(state.remoteReconciled)
        XCTAssertEqual(state.selectedOpportunity?.label, local?.label)
        XCTAssertEqual(state.selectedOpportunity?.suggestedComposition, local?.suggestedComposition)
        XCTAssertEqual(state.selectedOpportunity?.suggestedCameraPosition, local?.suggestedCameraPosition)
        XCTAssertEqual(state.selectedOpportunity?.tip, local?.tip)
        XCTAssertEqual(state.opportunities.count, 1)
    }

    func testRemoteHintsCannotInventOpportunitiesWithoutLocalSubjects() {
        let harness = SceneHarness()
        let hint = RemoteOpportunity(label: "architecture",
                                     composition: "Center the facade.",
                                     cameraPosition: "Across the street.",
                                     moment: "Wait for the clouds.",
                                     confidence: 0.93, mode: "architecture",
                                     box: [0.1, 0.2, 0.8, 0.6])
        let state = harness.feed([], mode: .automatic, remote: [hint])
        XCTAssertTrue(state.opportunities.isEmpty)
        XCTAssertNil(state.selectedOpportunity)
        XCTAssertNil(state.plan)
        XCTAssertFalse(state.remoteReconciled)
        XCTAssertEqual(state.moment.state, .scanning)
        XCTAssertEqual(state.guidance.instruction, "Reading the scene...")
    }

    // MARK: Dynamic copy & mode

    func testGuidanceCopyIsGeneratedFromLiveCountsAndRemoteHintsNeverMoveHardware() {
        XCTAssertEqual(DynamicGuidanceEngine.subjectCountLine(0), "Reading the scene...")
        XCTAssertEqual(DynamicGuidanceEngine.subjectCountLine(1), "Found 1 subject.")
        XCTAssertEqual(DynamicGuidanceEngine.subjectCountLine(4), "Found 4 subjects.")

        let harness = SceneHarness()
        let obs = [
            sceneObs(.face, "person", NormRect(x: 0.05, y: 0.30, width: 0.25, height: 0.40), 0.95),
            sceneObs(.animal, "dog", NormRect(x: 0.65, y: 0.30, width: 0.25, height: 0.35), 0.91),
            sceneObs(.rectangle, "architecture", NormRect(x: 0.30, y: 0.05, width: 0.40, height: 0.25), 0.92),
            sceneObs(.saliency, "tree", NormRect(x: 0.02, y: 0.02, width: 0.20, height: 0.25), 0.84),
        ]
        let states = harness.feedMany(3, observations: obs, mode: .automatic)
        let state = states[states.count - 1]
        XCTAssertEqual(state.subjectCount, 4)
        XCTAssertEqual(state.guidance.analysisStatus, "Found 4 subjects.")
        XCTAssertEqual(state.guidance.selectedOpportunityLine, state.selectedOpportunity?.visualLabel)
        XCTAssertEqual(state.guidance.analysisDetail, "On-device analysis")
        XCTAssertEqual(state.guidance.compositionHint, state.selectedOpportunity?.suggestedComposition)
        XCTAssertEqual(state.guidance.cameraHint, state.selectedOpportunity?.suggestedCameraPosition)
        XCTAssertEqual(state.guidance.momentStateTitle, state.moment.state.title)

        // Remote text only changes copy; confidence, boxes and hardware targets stay local.
        let remoteState = harness.feed(obs, mode: .automatic,
                                       remoteSummary: "Four subjects layered under a bridge.",
                                       remoteTip: "Try a lower angle for the dog.",
                                       remoteNote: "Remote hint reconciled", analyzing: true)
        XCTAssertEqual(remoteState.guidance.sceneSummary, "Four subjects layered under a bridge.")
        XCTAssertEqual(remoteState.guidance.tip, "Try a lower angle for the dog.")
        XCTAssertEqual(remoteState.guidance.analysisDetail, "AI analyzing…")
        XCTAssertEqual(remoteState.selectedOpportunity?.box, state.selectedOpportunity?.box)
        XCTAssertEqual(remoteState.selectedOpportunity?.confidence, state.selectedOpportunity?.confidence)
        XCTAssertEqual(remoteState.effectiveMode, state.effectiveMode)
        XCTAssertTrue(remoteState.labels.contains { $0.text == remoteState.selectedOpportunity?.visualLabel })
    }

    func testAutomaticModeInfersStreetFromUrbanLabelsAndFoodFromDishSubject() {
        let urbanHarness = SceneHarness()
        let urbanStates = urbanHarness.feedMany(3, observations: [
            sceneObs(.face, "person", NormRect(x: 0.30, y: 0.25, width: 0.30, height: 0.45), 0.9),
        ], mode: .automatic, classified: ["street", "city"])
        let urban = urbanStates[urbanStates.count - 1]
        XCTAssertEqual(urban.selectedOpportunity?.kind, .street)
        XCTAssertEqual(urban.effectiveMode, .street)
        XCTAssertTrue(urban.modeResolution.inferredFromScene)
        XCTAssertEqual(urban.moment.momentKind, .subjectEntry)
        XCTAssertEqual(urban.moment.waitingMessage, nil) // not waiting yet this early
        XCTAssertEqual(urban.guidance.tip, urban.selectedOpportunity?.tip)

        let foodHarness = SceneHarness()
        let foodStates = foodHarness.feedMany(3, observations: [
            sceneObs(.objectness, "food", NormRect(x: 0.20, y: 0.20, width: 0.55, height: 0.45), 0.9),
        ], mode: .automatic)
        let food = foodStates[foodStates.count - 1]
        XCTAssertEqual(food.selectedOpportunity?.kind, .food)
        XCTAssertEqual(food.effectiveMode, .food)
        XCTAssertTrue(food.modeResolution.inferredFromScene)
        XCTAssertTrue(food.modeResolution.reason.contains("Auto"))

        // Explicit mode is never overridden by inference.
        let explicit = urbanHarness.feed([
            sceneObs(.face, "person", NormRect(x: 0.30, y: 0.25, width: 0.30, height: 0.45), 0.9),
        ], mode: .portrait, classified: ["street", "city"])
        XCTAssertEqual(explicit.effectiveMode, .portrait)
        XCTAssertFalse(explicit.modeResolution.inferredFromScene)
    }

    func testMirroringAndOrientationSurviveSessionState() {
        let box = NormRect(x: 0.30, y: 0.30, width: 0.30, height: 0.40)
        let harness = SceneHarness()
        let states = harness.feedMany(3, observations: [sceneObs(.face, "person", box, 0.9)],
                                      mode: .portrait, mirrored: true, front: true)
        let state = states[states.count - 1]
        XCTAssertTrue(state.isMirrored)
        XCTAssertTrue(state.isFrontCamera)
        XCTAssertEqual(state.selectedOpportunity?.box.midX ?? -1, 0.45, accuracy: 1e-6)
        XCTAssertEqual(state.selectedOpportunity?.box.midY ?? -1, 0.50, accuracy: 1e-6)
        XCTAssertEqual(state.snapshot.momentState, state.moment.state.rawValue)

        let backHarness = SceneHarness()
        let backStates = backHarness.feedMany(3, observations: [sceneObs(.face, "person", box, 0.9)],
                                              mode: .portrait, mirrored: false, front: false)
        let back = backStates[backStates.count - 1]
        XCTAssertFalse(back.isMirrored)
        XCTAssertFalse(back.isFrontCamera)
        XCTAssertEqual(back.selectedOpportunity?.box, state.selectedOpportunity?.box)
    }
}
