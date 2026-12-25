// Observable moment state machine. Every transition is driven by tracked subjects, alignment,
// stability or measured brightness — never by timers, randomness or a scripted sequence.
import Foundation

public enum MomentState: String, Codable, CaseIterable, Equatable {
    case scanning = "SCANNING"
    case opportunityFound = "OPPORTUNITY_FOUND"
    case composing = "COMPOSING"
    case compositionLocked = "COMPOSITION_LOCKED"
    case waitingForMoment = "WAITING_FOR_MOMENT"
    case momentDetected = "MOMENT_DETECTED"
    case readyToCapture = "READY_TO_CAPTURE"
    case captured = "CAPTURED"

    public var title: String {
        switch self {
        case .scanning: return "Scanning the scene"
        case .opportunityFound: return "Opportunity found"
        case .composing: return "Composing"
        case .compositionLocked: return "Composition locked"
        case .waitingForMoment: return "Waiting for the moment"
        case .momentDetected: return "Moment detected"
        case .readyToCapture: return "Ready to capture"
        case .captured: return "Captured"
        }
    }
}

public struct MomentFrameInput: Equatable {
    public var opportunities: [SceneOpportunity]
    public var selectedOpportunity: SceneOpportunity?
    public var trackedSubjects: [SceneSubject]
    public var plan: CompositionPlan?
    public var frame: FrameMetrics?
    public var stability: Double
    public var motionDelta: Double
    public var frameIndex: Int
    public var mode: PhotographyMode
    public var sceneChanged: Bool
    public var horizonDegrees: Double?

    public init(opportunities: [SceneOpportunity] = [], selectedOpportunity: SceneOpportunity? = nil,
                trackedSubjects: [SceneSubject] = [], plan: CompositionPlan? = nil,
                frame: FrameMetrics? = nil, stability: Double = 0.5, motionDelta: Double = 0,
                frameIndex: Int = 0, mode: PhotographyMode = .automatic, sceneChanged: Bool = false,
                horizonDegrees: Double? = nil) {
        self.opportunities = opportunities
        self.selectedOpportunity = selectedOpportunity
        self.trackedSubjects = trackedSubjects
        self.plan = plan
        self.frame = frame
        self.stability = stability
        self.motionDelta = motionDelta
        self.frameIndex = frameIndex
        self.mode = mode
        self.sceneChanged = sceneChanged
        self.horizonDegrees = horizonDegrees
    }
}

public struct MomentDetectionConfig: Equatable {
    public var minOpportunityConfidence: Double = 0.35
    public var minSubjectConfidence: Double = 0.30
    public var minAlignedFrames: Int = 3
    public var lockStabilityMin: Double = 0.55
    public var maxLockMotionDelta: Double = 0.06
    public var staticHoldFrames: Int = 3
    public var gestureVelocity: Double = 0.030
    public var entryNewFrames: Int = 1
    public var brightnessStep: Double = 0.030
    public var momentPersistFrames: Int = 2
    public var releaseFrames: Int = 3
    public var zonePadding: Double = 0.03

    public init(minOpportunityConfidence: Double = 0.35, minSubjectConfidence: Double = 0.30,
                minAlignedFrames: Int = 3, lockStabilityMin: Double = 0.55,
                maxLockMotionDelta: Double = 0.06, staticHoldFrames: Int = 3,
                gestureVelocity: Double = 0.030, entryNewFrames: Int = 1,
                brightnessStep: Double = 0.030, momentPersistFrames: Int = 2,
                releaseFrames: Int = 3, zonePadding: Double = 0.03) {
        self.minOpportunityConfidence = minOpportunityConfidence
        self.minSubjectConfidence = minSubjectConfidence
        self.minAlignedFrames = minAlignedFrames
        self.lockStabilityMin = lockStabilityMin
        self.maxLockMotionDelta = maxLockMotionDelta
        self.staticHoldFrames = staticHoldFrames
        self.gestureVelocity = gestureVelocity
        self.entryNewFrames = entryNewFrames
        self.brightnessStep = brightnessStep
        self.momentPersistFrames = momentPersistFrames
        self.releaseFrames = releaseFrames
        self.zonePadding = zonePadding
    }
}

public struct MomentOutput: Equatable {
    public var state: MomentState
    public var previousState: MomentState
    public var changed: Bool
    public var momentKind: MomentKind?
    public var waitingMessage: String?
    public var captureMessage: String?
    public var canCaptureNow: Bool
    public var confidence: Double
    public var frameIndex: Int
    public var transitionReason: String
    public var holdProgress: Double

    public init(state: MomentState = .scanning, previousState: MomentState = .scanning,
                changed: Bool = false, momentKind: MomentKind? = nil,
                waitingMessage: String? = nil, captureMessage: String? = nil,
                canCaptureNow: Bool = false, confidence: Double = 0, frameIndex: Int = 0,
                transitionReason: String = "No subjects yet", holdProgress: Double = 0) {
        self.state = state
        self.previousState = previousState
        self.changed = changed
        self.momentKind = momentKind
        self.waitingMessage = waitingMessage
        self.captureMessage = captureMessage
        self.canCaptureNow = canCaptureNow
        self.confidence = confidence
        self.frameIndex = frameIndex
        self.transitionReason = transitionReason
        self.holdProgress = holdProgress
    }
}

public enum MomentMessages {
    public static let captureNow = "Perfect moment — capture now."
    public static let captured = "Captured."

    public static func waiting(kind: MomentKind?, subjectType: SubjectType) -> String? {
        guard let kind else { return nil }
        switch kind {
        case .staticAlignment:
            return "Hold steady — waiting for the frame to settle."
        case .subjectEntry:
            switch subjectType {
            case .person: return "Wait for the person to enter the frame."
            case .animal: return "Wait for the animal to enter the frame."
            case .vehicle: return "Wait for the vehicle to enter the frame."
            default: return "Wait for the subject to enter the frame."
            }
        case .gesture:
            return subjectType == .animal
                ? "Wait for your pet to make a move."
                : "Wait for a gesture — capture when it peaks."
        case .subjectSettle:
            return "Wait for the subject to settle in the frame."
        case .lightSweep:
            return "Wait for the light to sweep across the frame."
        }
    }
}

public struct MomentDetectionEngine {
    public var config: MomentDetectionConfig
    public private(set) var state: MomentState = .scanning
    public private(set) var output: MomentOutput = MomentOutput()

    private var alignedFrames = 0
    private var lockedFrames = 0
    private var waitingFrames = 0
    private var detectedFrames = 0
    private var misalignedFrames = 0
    private var missingOppFrames = 0
    private var selectedID: String?
    private var selectedSubjectID: String?
    private var pendingSwitch = false
    private var needsBaselineSeed = true

    private var previousSubjectIDs: Set<String> = []
    private var previousInZone: Set<String> = []
    private var previousVelocity: [String: Double] = [:]
    private var previousMeanLuma: Double?

    public init(config: MomentDetectionConfig = MomentDetectionConfig()) {
        self.config = config
    }

    public mutating func reset() {
        state = .scanning
        output = MomentOutput()
        alignedFrames = 0
        lockedFrames = 0
        waitingFrames = 0
        detectedFrames = 0
        misalignedFrames = 0
        missingOppFrames = 0
        selectedID = nil
        selectedSubjectID = nil
        pendingSwitch = false
        needsBaselineSeed = true
        previousSubjectIDs = []
        previousInZone = []
        previousVelocity = [:]
        previousMeanLuma = nil
    }

    /// Switch the target opportunity without restarting the camera or the engine.
    /// The next update rebinds to the new opportunity, reseeds its baseline and starts at
    /// OPPORTUNITY_FOUND so composition is recalculated for it.
    public mutating func selectOpportunity(_ id: String) {
        guard id != selectedID else { return }
        pendingSwitch = true
        resetCycleCounters()
        needsBaselineSeed = true
        transition(to: .opportunityFound, reason: "Switched opportunity")
    }

    public mutating func markCaptured() -> MomentOutput {
        let prev = state
        state = .captured
        alignedFrames = 0
        lockedFrames = 0
        waitingFrames = 0
        detectedFrames = 0
        misalignedFrames = 0
        needsBaselineSeed = true
        let opp = output.momentKind
        let out = MomentOutput(state: .captured, previousState: prev, changed: prev != .captured,
                               momentKind: opp, waitingMessage: nil,
                               captureMessage: MomentMessages.captured, canCaptureNow: false,
                               confidence: output.confidence, frameIndex: output.frameIndex,
                               transitionReason: "Captured by the photographer", holdProgress: 0)
        output = out
        return out
    }

    public mutating func update(_ input: MomentFrameInput) -> MomentOutput {
        let prevState = state
        var reason = output.transitionReason

        let opp = input.selectedOpportunity
        let hasOpps = input.opportunities.contains { $0.confidence >= config.minOpportunityConfidence }

        if needsBaselineSeed {
            seedBaseline(input)
            needsBaselineSeed = false
        }

        if opp == nil {
            if state != .scanning {
                missingOppFrames += 1
                if missingOppFrames >= config.releaseFrames || !hasOpps {
                    resetCycleCounters()
                    state = .scanning
                    reason = hasOpps ? "Selected opportunity lost" : "No opportunity in view"
                }
            } else {
                reason = "No opportunity in view"
            }
            output = makeOutput(input, previous: prevState, reason: reason)
            updateBaseline(input)
            return output
        }

        missingOppFrames = 0

        // Bind / rebind the selected opportunity.
        if pendingSwitch {
            // Explicit user switch: fresh cycle for the new target, baseline from this frame.
            pendingSwitch = false
            selectedID = opp.id
            selectedSubjectID = opp.subjectID
            resetCycleCounters()
            seedBaseline(input)
            needsBaselineSeed = false
        } else if selectedID == nil {
            // First opportunity binds here; the state machine emits OPPORTUNITY_FOUND below.
            selectedID = opp.id
            selectedSubjectID = opp.subjectID
            resetCycleCounters()
            seedBaseline(input)
            needsBaselineSeed = false
        } else if selectedID != opp.id {
            if selectedSubjectID == opp.subjectID {
                // Same tracked subject, only kind/rank changed (e.g. one person became two).
                // Keep counters and the previous-frame baseline so real entry/gesture
                // transitions still fire against the new opportunity.
                selectedID = opp.id
                selectedSubjectID = opp.subjectID
            } else {
                // A different subject took over underneath: rebind and restart the cycle.
                selectedID = opp.id
                selectedSubjectID = opp.subjectID
                resetCycleCounters()
                seedBaseline(input)
                needsBaselineSeed = false
                state = .opportunityFound
                reason = "Selected opportunity changed"
            }
        }

        guard opp.confidence >= config.minOpportunityConfidence else {
            state = .scanning
            reason = "Opportunity confidence too low"
            output = makeOutput(input, previous: prevState, reason: reason)
            updateBaseline(input)
            return output
        }

        if state == .captured {
            resetCycleCounters()
            state = .opportunityFound
            reason = "New cycle after capture"
            seedBaseline(input)
        }

        switch state {
        case .scanning, .captured:
            state = .opportunityFound
            reason = "Opportunity found: \(opp.label)"
            resetCycleCounters()

        case .opportunityFound:
            if input.plan != nil {
                state = .composing
                reason = "Composing \(opp.label.lowercased())"
                resetCycleCounters()
            } else {
                reason = "Waiting for composition data"
            }

        case .composing:
            guard let plan = input.plan else {
                alignedFrames = 0
                reason = "Waiting for composition data"
                break
            }
            if plan.isAligned && input.stability >= config.lockStabilityMin {
                alignedFrames += 1
                if alignedFrames >= config.minAlignedFrames {
                    state = .compositionLocked
                    alignedFrames = 0
                    lockedFrames = 0
                    reason = "Composition aligned and steady"
                } else {
                    reason = "Alignment holding (\(alignedFrames)/\(config.minAlignedFrames))"
                }
            } else {
                alignedFrames = 0
                reason = plan.instruction
            }

        case .compositionLocked:
            guard let plan = input.plan, plan.isAligned else {
                misalignedFrames += 1
                if misalignedFrames >= 2 {
                    state = .composing
                    misalignedFrames = 0
                    alignedFrames = 0
                    reason = "Framing drifted"
                }
                break
            }
            misalignedFrames = 0
            lockedFrames += 1
            waitingFrames = 0
            state = .waitingForMoment
            reason = waitingReason(input)
            lockedFrames = 0

        case .waitingForMoment:
            guard let plan = input.plan else {
                waitingFrames = 0
                misalignedFrames += 1
                if misalignedFrames >= 2 {
                    state = .composing
                    misalignedFrames = 0
                    alignedFrames = 0
                    reason = "Framing drifted while waiting"
                }
                break
            }
            let tolerant = dynamicTolerance(opp) && subjectInTarget(input, target: plan.targetBox)
            guard plan.isAligned || tolerant else {
                waitingFrames = 0
                misalignedFrames += 1
                if misalignedFrames >= 2 {
                    state = .composing
                    misalignedFrames = 0
                    alignedFrames = 0
                    reason = "Framing drifted while waiting"
                }
                break
            }
            misalignedFrames = 0
            waitingFrames += 1
            if let detected = detectMoment(input, plan: plan) {
                state = .momentDetected
                detectedFrames = 0
                reason = detected
            } else {
                reason = waitingReason(input)
            }

        case .momentDetected:
            if let plan = input.plan, !plan.isAligned {
                misalignedFrames += 1
                if misalignedFrames >= config.releaseFrames {
                    state = .composing
                    misalignedFrames = 0
                    alignedFrames = 0
                    reason = "Moment passed — reframing"
                }
            } else {
                misalignedFrames = 0
                detectedFrames += 1
                if detectedFrames >= config.momentPersistFrames {
                    state = .readyToCapture
                    reason = "Moment held — ready to capture"
                }
            }

        case .readyToCapture:
            if let plan = input.plan, !plan.isAligned {
                misalignedFrames += 1
                if misalignedFrames >= config.releaseFrames {
                    state = .composing
                    misalignedFrames = 0
                    alignedFrames = 0
                    reason = "Framing drifted — moment passed"
                }
            } else {
                misalignedFrames = 0
                reason = "Ready — capture now"
            }

        case .captured:
            break
        }

        output = makeOutput(input, previous: prevState, reason: reason)
        updateBaseline(input)
        return output
    }

    // MARK: Moment detection signals (all from real tracked data)

    private func detectMoment(_ input: MomentFrameInput, plan: CompositionPlan) -> String? {
        guard let opp = input.selectedOpportunity else { return nil }
        let confirmed = input.trackedSubjects.filter {
            $0.isConfirmed && $0.misses == 0 && $0.confidence >= config.minSubjectConfidence
        }
        let currentIDs = Set(confirmed.map { $0.id })
        let currentInZone = Set(confirmed.filter { inZone($0.box, target: plan.targetBox) }.map { $0.id })

        switch opp.momentKind {
        case .staticAlignment, .subjectSettle:
            let steady = input.stability >= config.lockStabilityMin
                && input.motionDelta <= config.maxLockMotionDelta
            if waitingFrames >= config.staticHoldFrames && steady {
                return opp.momentKind == .subjectSettle
                    ? "Subject settled in the frame"
                    : "Steady aligned hold"
            }
            return nil

        case .subjectEntry:
            let newSubjects = currentIDs.subtracting(previousSubjectIDs)
            if !newSubjects.isEmpty,
               let s = confirmed.first(where: { newSubjects.contains($0.id) && $0.ageFrames >= config.entryNewFrames }) {
                return "\(s.label.capitalized) entered the frame"
            }
            let newInZone = currentInZone.subtracting(previousInZone)
            if !newInZone.isEmpty {
                return "Subject entered the composition zone"
            }
            return nil

        case .gesture:
            for s in confirmed {
                let prev = previousVelocity[s.id] ?? 0
                let inArea = inZone(s.box, target: plan.targetBox)
                    || expandedTarget(plan.targetBox, pad: 0.12).intersects(s.box)
                if inArea && s.motionMagnitude >= config.gestureVelocity && prev < config.gestureVelocity {
                    return "\(s.label.capitalized) gesture detected"
                }
            }
            return nil

        case .lightSweep:
            if let mean = input.frame?.whole.mean {
                if let prevMean = previousMeanLuma {
                    let delta = abs(mean - prevMean)
                    if delta >= config.brightnessStep && input.stability >= config.lockStabilityMin {
                        return "Light changed across the frame"
                    }
                }
            }
            if waitingFrames >= config.staticHoldFrames
                && input.stability >= config.lockStabilityMin
                && input.motionDelta <= config.maxLockMotionDelta {
                return "Light settled on the aligned frame"
            }
            return nil
        }
    }

    private func dynamicTolerance(_ opp: SceneOpportunity) -> Bool {
        opp.isDynamic || opp.momentKind == .subjectEntry || opp.momentKind == .gesture
    }

    private func subjectInTarget(_ input: MomentFrameInput, target: NormRect) -> Bool {
        let confirmed = input.trackedSubjects.filter {
            $0.isConfirmed && $0.misses == 0 && $0.confidence >= config.minSubjectConfidence
        }
        return confirmed.contains { inZone($0.box, target: target) }
    }

    private func waitingReason(_ input: MomentFrameInput) -> String {
        guard let opp = input.selectedOpportunity else { return "Waiting for a subject" }
        return MomentMessages.waiting(kind: opp.momentKind, subjectType: opp.subjectType)
            ?? "Waiting for the moment"
    }

    // MARK: Baseline bookkeeping

    private func seedBaseline(_ input: MomentFrameInput) {
        let confirmed = input.trackedSubjects.filter {
            $0.isConfirmed && $0.misses == 0 && $0.confidence >= config.minSubjectConfidence
        }
        previousSubjectIDs = Set(confirmed.map { $0.id })
        if let target = input.plan?.targetBox {
            previousInZone = Set(confirmed.filter { inZone($0.box, target: target) }.map { $0.id })
        } else {
            previousInZone = []
        }
        var vel: [String: Double] = [:]
        for s in confirmed { vel[s.id] = s.motionMagnitude }
        previousVelocity = vel
        previousMeanLuma = input.frame?.whole.mean
    }

    private func updateBaseline(_ input: MomentFrameInput) {
        let confirmed = input.trackedSubjects.filter {
            $0.isConfirmed && $0.misses == 0 && $0.confidence >= config.minSubjectConfidence
        }
        previousSubjectIDs = Set(confirmed.map { $0.id })
        if let target = input.plan?.targetBox {
            previousInZone = Set(confirmed.filter { inZone($0.box, target: target) }.map { $0.id })
        }
        var vel: [String: Double] = [:]
        for s in confirmed { vel[s.id] = s.motionMagnitude }
        previousVelocity = vel
        previousMeanLuma = input.frame?.whole.mean
    }

    private func resetCycleCounters() {
        alignedFrames = 0
        lockedFrames = 0
        waitingFrames = 0
        detectedFrames = 0
        misalignedFrames = 0
    }

    private func transition(to newState: MomentState, reason: String) {
        state = newState
        output = MomentOutput(state: newState, previousState: output.state, changed: output.state != newState,
                              momentKind: output.momentKind, waitingMessage: nil, captureMessage: nil,
                              canCaptureNow: false, confidence: output.confidence, frameIndex: output.frameIndex,
                              transitionReason: reason, holdProgress: 0)
    }

    private func makeOutput(_ input: MomentFrameInput, previous: MomentState, reason: String) -> MomentOutput {
        let opp = input.selectedOpportunity
        let kind = opp?.momentKind
        var waiting: String?
        var capture: String?
        if state == .waitingForMoment {
            waiting = MomentMessages.waiting(kind: kind, subjectType: opp?.subjectType ?? .other)
        }
        if state == .momentDetected || state == .readyToCapture {
            capture = MomentMessages.captureNow
        }
        let base = opp?.confidence ?? 0
        let align = input.plan?.alignmentProgress ?? 0
        let conf = clampD(base * (0.5 + 0.5 * align), 0, 1)
        var progress = 0.0
        switch state {
        case .composing: progress = clampD(align, 0, 1)
        case .compositionLocked: progress = 0.8
        case .waitingForMoment:
            switch kind {
            case .staticAlignment, .subjectSettle, .lightSweep:
                progress = clampD(Double(waitingFrames) / Double(max(1, config.staticHoldFrames)), 0, 1)
            default:
                progress = 0.5
            }
        case .momentDetected: progress = clampD(Double(detectedFrames) / Double(max(1, config.momentPersistFrames)), 0, 1)
        case .readyToCapture, .captured: progress = 1
        case .scanning, .opportunityFound: progress = 0
        }
        return MomentOutput(state: state, previousState: previous, changed: state != previous,
                            momentKind: kind, waitingMessage: waiting, captureMessage: capture,
                            canCaptureNow: state == .readyToCapture, confidence: conf,
                            frameIndex: input.frameIndex, transitionReason: reason, holdProgress: progress)
    }

    // MARK: Geometry helpers

    private func inZone(_ box: NormRect, target: NormRect) -> Bool {
        let expanded = expandedTarget(target, pad: config.zonePadding)
        if box.iou(target) > 0.05 { return true }
        let cx = box.midX, cy = box.midY
        return cx >= expanded.minX && cx <= expanded.maxX && cy >= expanded.minY && cy <= expanded.maxY
    }

    private func expandedTarget(_ rect: NormRect, pad: Double) -> NormRect {
        NormRect(x: rect.x - pad, y: rect.y - pad, width: rect.width + pad * 2, height: rect.height + pad * 2).clamped()
    }
}

extension NormRect {
    func intersects(_ other: NormRect) -> Bool {
        intersectionArea(other) > 0
    }
}
