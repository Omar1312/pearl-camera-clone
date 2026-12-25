// Shared builders for the v3.0 scene-understanding / composition / moment tests.
import Foundation
import PearlCoachCore

func sceneMetrics(mean: Double = 0.5, std: Double = 0.15) -> FrameMetrics {
    let whole = LumaStats(mean: mean, stdDev: std, shadowClip: 0.02, highlightClip: 0.02,
                          p10: max(0, mean - std), p50: mean, p90: min(1, mean + std))
    return FrameMetrics(whole: whole, subjectLuma: mean, backgroundLuma: mean,
                        subjectCoverage: 0.3, warmth: 0.1, sharpness: 0.8,
                        frameDelta: 0.01, edgeDensity: 0.12)
}

func sceneObs(_ kind: ObservationKind, _ label: String, _ box: NormRect, _ confidence: Double) -> SceneObservation {
    SceneObservation(kind: kind, label: label, box: box, confidence: confidence)
}

func sceneTarget(_ kind: OpportunityKind, _ mode: PhotographyMode, aspect: Double = 0.75) -> NormRect {
    CompositionPlanner.targetBox(for: kind, mode: mode, aspect: aspect)
}

func sceneOpportunity(kind: OpportunityKind, subjectID: String = "s1", isDynamic: Bool = false,
                      momentKind: MomentKind = .staticAlignment, confidence: Double = 0.9) -> SceneOpportunity {
    SceneOpportunity(id: "\(subjectID):\(kind.rawValue)", subjectID: subjectID, kind: kind,
                     label: kind.displayLabel, box: sceneTarget(kind, .automatic),
                     confidence: confidence, potentialScore: 80,
                     suggestedComposition: "Test composition", suggestedCameraPosition: "Test position",
                     relevantMode: .automatic, isDynamic: isDynamic, momentKind: momentKind,
                     tip: "Test tip", subjectType: .person, rank: 0)
}

func sceneSubject(id: String = "s1", box: NormRect, stableFrames: Int = 6,
                  confidence: Double = 0.9, misses: Int = 0) -> SceneSubject {
    SceneSubject(id: id, type: .person, label: "person", box: box, confidence: confidence,
                 stableFrames: stableFrames, misses: misses, velocityX: 0, velocityY: 0,
                 motionMagnitude: 0, source: .human, isConfirmed: true, ageFrames: 6)
}

final class SceneHarness {
    let coordinator: CoachSessionCoordinator
    var frameIndex = 0

    init(coordinator: CoachSessionCoordinator = CoachSessionCoordinator()) {
        self.coordinator = coordinator
    }

    @discardableResult
    func feed(_ observations: [SceneObservation], mode: PhotographyMode = .automatic,
              classified: [String] = [], horizon: Double? = nil, metrics: FrameMetrics? = nil,
              stability: Double = 0.8, motionDelta: Double = 0.01, mirrored: Bool = false,
              front: Bool = false, aspect: Double = 0.75,
              remote: [RemoteOpportunity]? = nil, remoteSummary: String? = nil,
              remoteTip: String? = nil, remoteNote: String = "", analyzing: Bool = false) -> CoachSessionState {
        frameIndex += 1
        let input = SceneFrameInput(observations: observations, classifiedLabels: classified,
                                    horizonDegrees: horizon, frame: metrics ?? sceneMetrics(),
                                    stability: stability, motionDelta: motionDelta, sceneChanged: false,
                                    isMirrored: mirrored, isFrontCamera: front, aspect: aspect,
                                    frameIndex: frameIndex, remoteOpportunities: remote,
                                    remoteSummary: remoteSummary, remoteTip: remoteTip,
                                    isAnalyzingRemote: analyzing, remoteNote: remoteNote)
        return coordinator.update(input, requestedMode: mode)
    }

    func feedMany(_ count: Int, observations: [SceneObservation], mode: PhotographyMode = .automatic,
                  classified: [String] = [], horizon: Double? = nil, metrics: FrameMetrics? = nil,
                  stability: Double = 0.8, motionDelta: Double = 0.01, mirrored: Bool = false,
                  front: Bool = false) -> [CoachSessionState] {
        var out: [CoachSessionState] = []
        for _ in 0..<count {
            out.append(feed(observations, mode: mode, classified: classified, horizon: horizon,
                            metrics: metrics, stability: stability, motionDelta: motionDelta,
                            mirrored: mirrored, front: front))
        }
        return out
    }
}
