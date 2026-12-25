// Orchestrates the coach: local engine per frame, remote VLM on meaningful scene changes only,
// stale-feedback invalidation, verdict debounce, instruction dedupe, auto-zoom gate.
import Foundation
import AVFoundation
import CoreVideo
import ImageIO
import PearlCoachCore

struct CoachUpdate {
    let state: CoachState
    let shouldAutoZoom: Bool
}

final class CoachController {
    private let engine = CoachEngine()
    private let callbackQueue: DispatchQueue
    private let provider: RemoteCoachProvider?
    let backendConfigured: Bool

    private var gate = SceneChangeDetector()
    private var debouncer = VerdictDebouncer()
    private var stabilizer = InstructionStabilizer()

    private var remoteAnalysis: CoachAnalysis?
    private var remoteSignature: SceneSignature?
    private var remoteMode: PhotographyMode?
    private var remoteReceivedAt: CFAbsoluteTime = -1000
    private var remoteInFlight = false
    private var inflightSignature: SceneSignature?
    private var inflightMode: PhotographyMode?
    private var remoteGeneration = 0
    private var remoteTask: Task<Void, Never>?
    private var remoteNote = ""

    private var zoomConsumed = false
    private var lastStableDecision: CoachDecision?
    private var lastSnapshot: FrameSnapshot?
    private var lastMode: PhotographyMode = .automatic

    private struct FrameSnapshot {
        let signals: LocalSignals
        let assessment: LocalAssessment
        let guide: GuideOutput
        let targetBox: NormRect
        let signature: SceneSignature?
        let mode: PhotographyMode
    }

    init(callbackQueue: DispatchQueue) {
        self.callbackQueue = callbackQueue
        let cfg = CoachConfigLoader.load(infoDictionary: Bundle.main.infoDictionary ?? [:])
        self.backendConfigured = cfg.backendURL != nil
        if let url = cfg.backendURL {
            self.provider = RemoteCoachProvider(config: RemoteCoachConfig(endpoint: url, bearerToken: cfg.backendToken))
        } else {
            self.provider = nil
        }
    }

    // MARK: Lifecycle (call on the video queue)

    func reset() {
        clearRemote()
        debouncer.reset()
        stabilizer.reset()
        lastStableDecision = nil
        lastSnapshot = nil
        zoomConsumed = false
        lastMode = .automatic
        engine.reset()
    }

    func remoteConsentChanged() {
        clearRemote()
        gate.reset()
        remoteNote = ""
        if let snap = lastSnapshot { publish(snap: snap) { _ in } }
    }

    private func clearRemote() {
        remoteGeneration += 1
        remoteTask?.cancel()
        remoteTask = nil
        remoteInFlight = false
        inflightSignature = nil
        inflightMode = nil
        remoteAnalysis = nil
        remoteSignature = nil
        remoteMode = nil
    }

    private func handleModeChange(_ newMode: PhotographyMode) {
        lastMode = newMode
        clearRemote()
        remoteNote = ""
        gate.reset()
        debouncer.reset()
        stabilizer.reset()
        lastStableDecision = nil
        zoomConsumed = false
    }

    // MARK: Per-frame processing (video queue)

    func process(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, front: Bool,
                 mode: PhotographyMode, remoteAllowed: Bool,
                 onUpdate: @escaping (CoachUpdate) -> Void) {
        let wantsRemote = remoteAllowed && provider != nil

        if lastMode != mode {
            handleModeChange(mode)
        }

        let result = engine.process(pixelBuffer: pixelBuffer, orientation: orientation, front: front,
                                    mode: mode, wantsRemoteImage: wantsRemote)
        let now = CFAbsoluteTimeGetCurrent()

        // Remote feedback that no longer describes this scene is dropped, never shown stale.
        if let rsig = remoteSignature, let sig = result.signature {
            if remoteMode != mode || sig.distance(to: rsig) >= 0.10 || now - remoteReceivedAt > 6.0 {
                remoteAnalysis = nil
                remoteSignature = nil
                remoteMode = nil
            }
        }

        let snap = FrameSnapshot(signals: result.signals, assessment: result.assessment, guide: result.guide,
                                 targetBox: result.targetBox, signature: result.signature, mode: mode)
        lastSnapshot = snap

        if wantsRemote, let sig = result.signature {
            // Cancel an obsolete in-flight request when the scene moved on or the mode switched.
            if remoteInFlight, let inSig = inflightSignature, sig.distance(to: inSig) >= 0.16 || inflightMode != mode {
                remoteTask?.cancel()
                remoteTask = nil
                remoteInFlight = false
                remoteGeneration += 1
                gate.noteCancelled()
            }
            let hasFresh = remoteAnalysis != nil
            if !remoteInFlight,
               gate.shouldRequest(signature: sig, mode: mode, now: now,
                                  hasFreshAnalysis: hasFresh, sceneChangedBySubject: result.sceneChanged),
               let jpeg = result.jpeg, !jpeg.isEmpty {
                let payload = LocalContextBuilder.payload(assessment: result.assessment, signals: result.signals,
                                                          mode: mode, jpeg: jpeg,
                                                          jpegWidth: result.jpegWidth, jpegHeight: result.jpegHeight)
                gate.markRequested(signature: sig, mode: mode, at: now)
                remoteGeneration += 1
                let gen = remoteGeneration
                remoteInFlight = true
                inflightSignature = sig
                inflightMode = mode
                remoteNote = "AI analyzing…"
                launch(payload: payload, generation: gen, signature: sig, mode: mode, onUpdate: onUpdate)
            }
        }

        publish(snap: snap, onUpdate: onUpdate)
    }

    // MARK: Remote request

    private func launch(payload: CoachRequestPayload, generation: Int, signature: SceneSignature,
                        mode: PhotographyMode, onUpdate: @escaping (CoachUpdate) -> Void) {
        guard let provider else { return }
        remoteTask = Task { [weak self] in
            let outcome: Result<CoachAnalysis, CoachProviderError>
            do {
                let analysis = try await provider.analyze(payload: payload)
                outcome = .success(analysis)
            } catch let e as CoachProviderError {
                outcome = .failure(e)
            } catch {
                outcome = .failure(.transport(error.localizedDescription))
            }
            guard let self else { return }
            self.callbackQueue.async {
                self.finishRemote(generation: generation, signature: signature, mode: mode,
                                  outcome: outcome, onUpdate: onUpdate)
            }
        }
    }

    private func finishRemote(generation: Int, signature: SceneSignature, mode: PhotographyMode,
                              outcome: Result<CoachAnalysis, CoachProviderError>,
                              onUpdate: @escaping (CoachUpdate) -> Void) {
        guard generation == remoteGeneration else { return }
        remoteInFlight = false
        remoteTask = nil
        let now = CFAbsoluteTimeGetCurrent()
        switch outcome {
        case .success(let analysis):
            remoteAnalysis = analysis
            remoteSignature = signature
            remoteMode = mode
            remoteReceivedAt = now
            gate.markSucceeded()
            remoteNote = "AI analysis"
        case .failure(let error):
            if error == .cancelled { return }
            gate.markFailed(at: now)
            remoteAnalysis = nil
            remoteSignature = nil
            remoteMode = nil
            remoteNote = "AI unavailable — on-device coach"
        }
        if let snap = lastSnapshot {
            publish(snap: snap, onUpdate: onUpdate)
        }
    }

    // MARK: Decision + state publication

    private func publish(snap: FrameSnapshot, onUpdate: @escaping (CoachUpdate) -> Void) {
        let now = CFAbsoluteTimeGetCurrent()
        let fresh: Bool = {
            guard let rsig = remoteSignature, remoteMode == snap.mode, let sig = snap.signature else { return false }
            return sig.distance(to: rsig) < 0.10 && now - remoteReceivedAt <= 6.0
        }()
        let raw = DecisionEngine.decide(local: snap.assessment, remote: fresh ? remoteAnalysis : nil,
                                        remoteIsFresh: fresh, mode: snap.mode, signals: snap.signals)
        let stableVerdict = debouncer.update(raw.verdict)
        let shown: CoachDecision
        if stableVerdict == raw.verdict {
            lastStableDecision = raw
            shown = raw
        } else if let prev = lastStableDecision, prev.verdict == stableVerdict {
            shown = prev
        } else {
            var d = raw
            d.verdict = stableVerdict
            d.readyToCapture = stableVerdict == .ready
            shown = d
        }
        let (stabilized, _) = stabilizer.apply(shown.instruction, scene: snap.signature)
        var decision = shown
        decision.instruction = stabilized

        let state = CoachPresentation.makeState(decision: decision, local: snap.assessment, guide: snap.guide,
                                                signals: snap.signals, mode: snap.mode,
                                                isAnalyzingRemote: remoteInFlight, remoteNote: remoteNote)

        // Auto-zoom only when the scene is ready AND the camera is steady AND confidence is real.
        let zoomNow = decision.verdict == .ready
            && snap.assessment.stability >= 0.72
            && decision.confidence >= 0.55
        var shouldZoom = false
        if zoomNow && !zoomConsumed {
            shouldZoom = true
            zoomConsumed = true
        }
        if decision.verdict == .notReady || !snap.assessment.hasClearSubject {
            zoomConsumed = false
        }
        onUpdate(CoachUpdate(state: state, shouldAutoZoom: shouldZoom))
    }
}
