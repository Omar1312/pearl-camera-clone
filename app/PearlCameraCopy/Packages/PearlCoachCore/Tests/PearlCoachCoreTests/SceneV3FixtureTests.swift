// Fixture-driven v3.0 scene scenarios: street, portrait, architecture, landscape, food, nature.
// Good scenarios must surface a real opportunity, reach ready-to-capture on measured data and
// emit the right waiting copy; poor scenarios must stay empty (no invented opportunities).
import XCTest
import PearlCoachCore

final class SceneV3FixtureTests: XCTestCase {

    func testFixtureFileHasGoodAndPoorScenariosPerCategory() throws {
        let file = try SceneV3FixtureLoader.load()
        XCTAssertEqual(file.version, 1)
        XCTAssertGreaterThanOrEqual(file.scenarios.count, 12)

        let categories = Set(file.scenarios.map { $0.category })
        for expected in ["street", "portrait", "architecture", "landscape", "food", "nature"] {
            XCTAssertTrue(categories.contains(expected), "missing category \(expected)")
            let inCategory = file.scenarios.filter { $0.category == expected }
            XCTAssertTrue(inCategory.contains { $0.expect.hasOpportunity }, "\(expected) needs a good scenario")
            XCTAssertTrue(inCategory.contains { !$0.expect.hasOpportunity }, "\(expected) needs a poor scenario")
        }
        // Every fixture observation must decode to a real ObservationKind + 4-number box.
        for scenario in file.scenarios {
            for obs in scenario.observations {
                XCTAssertNotNil(obs.sceneObservation, "\(scenario.id) bad observation \(obs.kind)")
            }
            if let entrant = scenario.entrant {
                XCTAssertNotNil(entrant.sceneObservation, "\(scenario.id) bad entrant")
            }
        }
    }

    func testScenariosBehaveFromTrackedSceneDataOnly() throws {
        let file = try SceneV3FixtureLoader.load()
        for scenario in file.scenarios {
            let mode = PhotographyMode(rawValue: scenario.mode) ?? .automatic
            let base = scenario.observations.compactMap { $0.sceneObservation }
            let entrant = scenario.entrant?.sceneObservation
            let harness = SceneHarness()
            let metrics = sceneMetrics(mean: scenario.lumaMean, std: scenario.lumaStd)

            var sawOpportunity = false
            var topKinds: Set<String> = []
            var effectiveModes: Set<String> = []
            var waitingMessages: Set<String> = []
            var sawReady = false
            var sawCapturePrompt = false
            var sawEntryDetection = false

            for frame in 1...20 {
                var observations = base
                if let entrant, frame > (scenario.entrant?.afterFrames ?? Int.max) {
                    observations.append(entrant)
                }
                let state = harness.feed(observations, mode: mode,
                                         classified: scenario.classifiedLabels,
                                         horizon: scenario.horizonDegrees,
                                         metrics: metrics,
                                         stability: scenario.stability,
                                         motionDelta: scenario.motionDelta)
                if !state.opportunities.isEmpty {
                    sawOpportunity = true
                    if let top = state.opportunities.first { topKinds.insert(top.kind.rawValue) }
                    effectiveModes.insert(state.effectiveMode.rawValue)
                }
                if let msg = state.moment.waitingMessage, !msg.isEmpty {
                    waitingMessages.insert(msg)
                }
                if state.moment.state == .readyToCapture && state.moment.canCaptureNow {
                    sawReady = true
                }
                if state.guidance.instruction == MomentMessages.captureNow {
                    sawCapturePrompt = true
                }
                if state.moment.transitionReason.contains("entered the frame") {
                    sawEntryDetection = true
                }
                XCTAssertNotEqual(state.moment.state, .captured,
                                  "\(scenario.id) frame \(frame) captured without user action")
            }

            XCTAssertEqual(sawOpportunity, scenario.expect.hasOpportunity,
                           "\(scenario.id): opportunity presence")
            if let kind = scenario.expect.topKind {
                XCTAssertTrue(topKinds.contains(kind),
                              "\(scenario.id): expected top kind \(kind), saw \(topKinds)")
            }
            if let effective = scenario.expect.effectiveMode {
                XCTAssertTrue(effectiveModes.contains(effective),
                              "\(scenario.id): expected effective mode \(effective), saw \(effectiveModes)")
            }
            XCTAssertEqual(sawReady, scenario.expect.expectReady,
                           "\(scenario.id): ready-to-capture state")
            if let waiting = scenario.expect.expectWaitingMessage {
                XCTAssertTrue(waitingMessages.contains(waiting),
                              "\(scenario.id): waiting copy \(waitingMessages)")
            }
            if entrant != nil {
                XCTAssertTrue(sawEntryDetection,
                              "\(scenario.id): entering subject must drive the moment transition")
                XCTAssertTrue(sawCapturePrompt,
                              "\(scenario.id): detected entry must surface the capture prompt")
            }
        }
    }

    func testPoorScenariosNeverEmitCompositionInstructions() throws {
        let file = try SceneV3FixtureLoader.load()
        let poor = file.scenarios.filter { !$0.expect.hasOpportunity }
        XCTAssertGreaterThanOrEqual(poor.count, 6)
        for scenario in poor {
            let mode = PhotographyMode(rawValue: scenario.mode) ?? .automatic
            let base = scenario.observations.compactMap { $0.sceneObservation }
            let harness = SceneHarness()
            let metrics = sceneMetrics(mean: scenario.lumaMean, std: scenario.lumaStd)
            for _ in 0..<10 {
                let state = harness.feed(base, mode: mode, classified: scenario.classifiedLabels,
                                         horizon: scenario.horizonDegrees, metrics: metrics,
                                         stability: scenario.stability, motionDelta: scenario.motionDelta)
                XCTAssertTrue(state.opportunities.isEmpty, scenario.id)
                XCTAssertNil(state.selectedOpportunity, scenario.id)
                XCTAssertTrue(state.labels.isEmpty, scenario.id)
                XCTAssertFalse(state.moment.canCaptureNow, scenario.id)
                XCTAssertEqual(state.moment.state, .scanning, scenario.id)
                XCTAssertNil(state.plan, scenario.id)
                XCTAssertEqual(state.guidance.instruction, "Reading the scene...", scenario.id)
            }
        }
    }
}
