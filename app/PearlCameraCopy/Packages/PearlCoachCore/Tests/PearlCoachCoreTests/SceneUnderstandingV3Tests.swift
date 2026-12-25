// v3.0 scene understanding: multi-subject tracking, ranking, labels, orientation and mode inference.
import XCTest
import PearlCoachCore

final class SceneUnderstandingV3Tests: XCTestCase {

    private enum Boxes {
        static let person = NormRect(x: 0.05, y: 0.30, width: 0.25, height: 0.40)
        static let dog = NormRect(x: 0.65, y: 0.30, width: 0.25, height: 0.35)
        static let facade = NormRect(x: 0.30, y: 0.05, width: 0.40, height: 0.25)
    }

    func testMultipleSubjectsTrackedWithStableIDs() {
        let observations = [
            sceneObs(.human, "person", Boxes.person, 0.95),
            sceneObs(.animal, "dog", Boxes.dog, 0.91),
            sceneObs(.rectangle, "architecture", Boxes.facade, 0.92),
        ]
        let harness = SceneHarness()
        let states = harness.feedMany(4, observations: observations, mode: .automatic)
        let state = states[states.count - 1]

        XCTAssertEqual(state.subjectCount, 3)
        XCTAssertEqual(state.understanding.subjects.count, 3)
        XCTAssertEqual(SceneHarnessIDs.sorted(state), SceneHarnessIDs.sorted(states[2]))

        let kinds = Set(state.opportunities.map { $0.kind })
        XCTAssertTrue(kinds.contains(.portrait))
        XCTAssertTrue(kinds.contains(.animal))
        XCTAssertTrue(kinds.contains(.architecture))
        XCTAssertEqual(state.opportunities.count, 3)

        // Stable ranking: every opportunity has a distinct rank starting at zero.
        XCTAssertEqual(state.opportunities.map { $0.rank }, Array(0..<state.opportunities.count))

        let labelKinds = Set(state.labels.map { $0.kind })
        XCTAssertTrue(labelKinds.contains(.portrait))
        XCTAssertTrue(labelKinds.contains(.animal))
        XCTAssertTrue(labelKinds.contains(.architecture))
        XCTAssertEqual(state.labels.filter { $0.isSelected }.count, 1)
    }

    func testCompactLabelsUseRealConfidenceOnly() {
        let harness = SceneHarness()
        let states = harness.feedMany(4, observations: [
            sceneObs(.human, "person", Boxes.person, 0.95),
            sceneObs(.rectangle, "architecture", Boxes.facade, 0.92),
        ], mode: .automatic)
        let state = states[states.count - 1]

        guard let person = state.opportunities.first(where: { $0.kind == .portrait }),
              let arch = state.opportunities.first(where: { $0.kind == .architecture }) else {
            XCTFail("expected portrait and architecture opportunities")
            return
        }
        XCTAssertEqual(person.visualLabel, "PERSON · 95%")
        XCTAssertEqual(arch.visualLabel, "ARCHITECTURE · 92%")
        XCTAssertTrue((0.0...1.0).contains(person.confidence))
        XCTAssertTrue((0.0...1.0).contains(arch.confidence))
        XCTAssertLessThanOrEqual(state.labels.count, 6)
    }

    func testReflectionsLabelUsesKindDisplayName() {
        let reflectionBox = NormRect(x: 0.20, y: 0.20, width: 0.50, height: 0.30)
        let harness = SceneHarness()
        let states = harness.feedMany(4, observations: [
            sceneObs(.objectness, "reflection", reflectionBox, 0.81),
        ])
        let state = states[states.count - 1]
        XCTAssertEqual(state.opportunities.first?.kind, .reflection)
        XCTAssertEqual(state.opportunities.first?.visualLabel, "REFLECTIONS · 81%")
    }

    func testRankingFollowsRequestedMode() {
        let observations = [
            sceneObs(.face, "person", NormRect(x: 0.20, y: 0.25, width: 0.35, height: 0.45), 0.90),
            sceneObs(.rectangle, "architecture", NormRect(x: 0.10, y: 0.05, width: 0.80, height: 0.30), 0.90),
        ]

        let portraitHarness = SceneHarness()
        let portraitStates = portraitHarness.feedMany(4, observations: observations, mode: .portrait)
        XCTAssertEqual(portraitStates.last?.opportunities.first?.kind, .portrait)

        let archHarness = SceneHarness()
        let archStates = archHarness.feedMany(4, observations: observations, mode: .architecture)
        XCTAssertEqual(archStates.last?.opportunities.first?.kind, .architecture)
    }

    func testSubjectTrackingIsStableThenDropsAfterMisses() {
        var engine = SubjectTrackingEngine()
        let box = NormRect(x: 0.40, y: 0.40, width: 0.20, height: 0.30)
        let first = sceneObs(.human, "person", box, 0.9)

        var out: [SceneSubject] = []
        for _ in 0..<4 { out = engine.update(observations: [first]) }
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(out[0].isConfirmed)
        XCTAssertGreaterThanOrEqual(out[0].stableFrames, 3)
        let originalID = out[0].id

        // Small real movement keeps identity and produces measured motion.
        let moved = sceneObs(.human, "person", NormRect(x: 0.41, y: 0.41, width: 0.20, height: 0.30), 0.9)
        out = engine.update(observations: [moved])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].id, originalID)
        XCTAssertGreaterThan(out[0].motionMagnitude, 0)
        XCTAssertEqual(out[0].box.midX, 0.51, accuracy: 0.05)

        // Missing detections retain the track (with misses counted) then drop it after maxMisses.
        out = engine.update(observations: [])
        XCTAssertEqual(out.first?.id, originalID)
        XCTAssertEqual(out.first?.misses, 1)
        for _ in 0..<4 { out = engine.update(observations: []) }
        XCTAssertTrue(out.isEmpty)

        // A later detection is a new subject, never the dropped identity.
        out = engine.update(observations: [moved])
        XCTAssertEqual(out.count, 1)
        XCTAssertNotEqual(out.first?.id, originalID)
    }

    func testNoOpportunitiesWithoutObservations() {
        let harness = SceneHarness()
        let states = harness.feedMany(3, observations: [], mode: .automatic)
        let state = states[states.count - 1]
        XCTAssertTrue(state.opportunities.isEmpty)
        XCTAssertTrue(state.subjects.isEmpty)
        XCTAssertNil(state.selectedOpportunity)
        XCTAssertNil(state.selectedOpportunityID)
        XCTAssertEqual(state.guidance.analysisStatus, "Reading the scene...")
        XCTAssertEqual(state.moment.state, .scanning)
        XCTAssertEqual(state.effectiveMode, .automatic)
        XCTAssertFalse(state.remoteReconciled)
    }

    func testOrientationFlagsAndMirroringReachSessionState() {
        let box = NormRect(x: 0.30, y: 0.30, width: 0.30, height: 0.40)
        let harness = SceneHarness()
        let states = harness.feedMany(4, observations: [
            sceneObs(.face, "person", box, 0.9),
        ], mode: .portrait, mirrored: true, front: true)
        let state = states[states.count - 1]
        XCTAssertTrue(state.isMirrored)
        XCTAssertTrue(state.isFrontCamera)
        XCTAssertEqual(state.selectedOpportunity?.box.midX ?? -1, box.midX, accuracy: 1e-6)
        XCTAssertEqual(state.selectedOpportunity?.box.midY ?? -1, box.midY, accuracy: 1e-6)

        let mirroredMeta = CoordinateMapper.metadataRect(fromVision: box, isMirrored: true)
        XCTAssertEqual(mirroredMeta.x, 1 - box.maxX, accuracy: 1e-9)
        XCTAssertEqual(mirroredMeta.y, 1 - box.maxY, accuracy: 1e-9)
        let plainMeta = CoordinateMapper.metadataRect(fromVision: box, isMirrored: false)
        XCTAssertEqual(plainMeta.x, box.minX, accuracy: 1e-9)
        XCTAssertEqual(plainMeta.y, 1 - box.maxY, accuracy: 1e-9)
    }

    func testAutomaticModeInfersArchitectureAndNight() {
        let archBox = NormRect(x: 0.10, y: 0.20, width: 0.80, height: 0.60)
        let archHarness = SceneHarness()
        let archStates = archHarness.feedMany(4, observations: [
            sceneObs(.rectangle, "architecture", archBox, 0.92),
        ], mode: .automatic)
        let archState = archStates[archStates.count - 1]
        XCTAssertEqual(archState.effectiveMode, .architecture)
        XCTAssertTrue(archState.modeResolution.inferredFromScene)
        XCTAssertTrue(archState.modeResolution.reason.contains("Auto"))

        let nightHarness = SceneHarness()
        let nightStates = nightHarness.feedMany(4, observations: [
            sceneObs(.face, "person", NormRect(x: 0.2, y: 0.2, width: 0.4, height: 0.5), 0.9),
        ], mode: .automatic, metrics: sceneMetrics(mean: 0.10, std: 0.08))
        let nightState = nightStates[nightStates.count - 1]
        XCTAssertEqual(nightState.effectiveMode, .night)
        XCTAssertTrue(nightState.modeResolution.inferredFromScene)
    }

    func testModeProfilesAndAdviceAreDefined() {
        let expected: [(PhotographyMode, OpportunityKind)] = [
            (.automatic, .portrait), (.portrait, .portrait), (.street, .street),
            (.architecture, .architecture), (.landscape, .landscape), (.food, .food),
            (.night, .night), (.pets, .animal),
        ]
        for (mode, primary) in expected {
            XCTAssertTrue(PhotographyModeEngine.preferredKinds(for: mode).contains(primary),
                          "\(mode.rawValue) should prefer \(primary.rawValue)")
            XCTAssertFalse(PhotographyModeEngine.backgroundAdvice(for: mode).isEmpty)
            XCTAssertFalse(PhotographyModeEngine.lightingAdvice(for: mode).isEmpty)
        }
        XCTAssertEqual(PhotographyModeEngine.preferredKinds(for: .pets).first, .animal)
        XCTAssertEqual(PhotographyModeEngine.preferredKinds(for: .food).first, .food)
    }
}

private enum SceneHarnessIDs {
    static func sorted(_ state: CoachSessionState) -> [String] {
        state.understanding.subjects.map { $0.id }.sorted()
    }
}
