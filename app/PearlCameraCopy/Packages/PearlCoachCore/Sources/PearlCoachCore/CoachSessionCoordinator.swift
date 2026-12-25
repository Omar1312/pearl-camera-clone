// Session coordinator: fuses scene understanding, opportunity ranking, composition planning,
// mode resolution, moment state machine and dynamic copy into one UI-facing state.
// Opportunity switching recalculates planning/moment state without touching the camera session.
import Foundation

public struct OpportunityLabel: Equatable, Identifiable {
    public var id: String
    public var opportunityID: String
    public var label: String
    public var text: String
    public var confidence: Double
    public var box: NormRect
    public var isSelected: Bool
    public var kind: OpportunityKind
    public var subjectID: String
    public var isDynamic: Bool

    public init(id: String, opportunityID: String, label: String, text: String, confidence: Double,
                box: NormRect, isSelected: Bool, kind: OpportunityKind, subjectID: String,
                isDynamic: Bool) {
        self.id = id
        self.opportunityID = opportunityID
        self.label = label
        self.text = text
        self.confidence = confidence
        self.box = box
        self.isSelected = isSelected
        self.kind = kind
        self.subjectID = subjectID
        self.isDynamic = isDynamic
    }
}

/// Metadata stored with a captured photo so the selected opportunity/mode/scene survive capture.
public struct CaptureSceneSnapshot: Codable, Equatable, Hashable {
    public var opportunityID: String
    public var opportunityLabel: String
    public var opportunityKind: String
    public var mode: String
    public var sceneSummary: String
    public var momentState: String
    public var subjectCount: Int
    public var composition: String
    public var cameraPosition: String
    public var potentialScore: Double
    public var confidence: Double

    public init(opportunityID: String = "none", opportunityLabel: String = "",
                opportunityKind: String = "", mode: String = "automatic",
                sceneSummary: String = "", momentState: String = "SCANNING",
                subjectCount: Int = 0, composition: String = "", cameraPosition: String = "",
                potentialScore: Double = 0, confidence: Double = 0) {
        self.opportunityID = opportunityID
        self.opportunityLabel = opportunityLabel
        self.opportunityKind = opportunityKind
        self.mode = mode
        self.sceneSummary = sceneSummary
        self.momentState = momentState
        self.subjectCount = subjectCount
        self.composition = composition
        self.cameraPosition = cameraPosition
        self.potentialScore = potentialScore
        self.confidence = confidence
    }
}

public struct CoachSessionState: Equatable {
    public var guidance: GuidanceBundle
    public var understanding: SceneUnderstanding
    public var opportunities: [SceneOpportunity]
    public var labels: [OpportunityLabel]
    public var selectedOpportunity: SceneOpportunity?
    public var selectedOpportunityID: String?
    public var plan: CompositionPlan?
    public var moment: MomentOutput
    public var modeResolution: ModeResolution
    public var effectiveMode: PhotographyMode
    public var subjectCount: Int
    public var remoteReconciled: Bool
    public var snapshot: CaptureSceneSnapshot
    public var isMirrored: Bool
    public var isFrontCamera: Bool
    public var frameIndex: Int

    public init(guidance: GuidanceBundle, understanding: SceneUnderstanding,
                opportunities: [SceneOpportunity], labels: [OpportunityLabel],
                selectedOpportunity: SceneOpportunity?, selectedOpportunityID: String?,
                plan: CompositionPlan?, moment: MomentOutput, modeResolution: ModeResolution,
                effectiveMode: PhotographyMode, subjectCount: Int, remoteReconciled: Bool,
                snapshot: CaptureSceneSnapshot, isMirrored: Bool, isFrontCamera: Bool,
                frameIndex: Int) {
        self.guidance = guidance
        self.understanding = understanding
        self.opportunities = opportunities
        self.labels = labels
        self.selectedOpportunity = selectedOpportunity
        self.selectedOpportunityID = selectedOpportunityID
        self.plan = plan
        self.moment = moment
        self.modeResolution = modeResolution
        self.effectiveMode = effectiveMode
        self.subjectCount = subjectCount
        self.remoteReconciled = remoteReconciled
        self.snapshot = snapshot
        self.isMirrored = isMirrored
        self.isFrontCamera = isFrontCamera
        self.frameIndex = frameIndex
    }
}

public final class CoachSessionCoordinator {
    private var understandingEngine: SceneUnderstandingEngine
    private var planner: CompositionPlanner
    private var momentEngine: MomentDetectionEngine
    private var selectedID: String?
    private var lastState: CoachSessionState?
    public let maxVisibleLabels: Int

    public init(understandingConfig: SceneUnderstandingConfig = SceneUnderstandingConfig(),
                trackingConfig: SubjectTrackingConfig = SubjectTrackingConfig(),
                plannerConfig: CompositionPlannerConfig = CompositionPlannerConfig(),
                momentConfig: MomentDetectionConfig = MomentDetectionConfig(),
                maxVisibleLabels: Int = 6) {
        self.understandingEngine = SceneUnderstandingEngine(config: understandingConfig,
                                                           trackingConfig: trackingConfig)
        self.planner = CompositionPlanner(config: plannerConfig)
        self.momentEngine = MomentDetectionEngine(config: momentConfig)
        self.maxVisibleLabels = maxVisibleLabels
    }

    public var currentState: CoachSessionState? { lastState }

    public func reset() {
        understandingEngine.reset()
        planner.reset()
        momentEngine.reset()
        selectedID = nil
        lastState = nil
    }

    // MARK: Per-frame update

    @discardableResult
    public func update(_ input: SceneFrameInput, requestedMode: PhotographyMode) -> CoachSessionState {
        var understanding = understandingEngine.update(input, mode: requestedMode)
        let modeResolution = PhotographyModeEngine.resolve(requested: requestedMode,
                                                           understanding: understanding,
                                                           frame: input.frame,
                                                           labels: input.classifiedLabels)
        understanding.opportunities = OpportunityRanker.rank(understanding.opportunities,
                                                             mode: modeResolution.effective)
        understanding.topKind = understanding.opportunities.first?.kind

        // Reconcile fresh remote hints against local opportunities. Remote never creates a label
        // without a local subject, and never changes detector confidence or moves hardware.
        var opportunities = understanding.opportunities
        var remoteReconciled = false
        if let hints = input.remoteOpportunities, !hints.isEmpty {
            for hint in hints {
                guard let match = Self.match(hint: hint, in: opportunities) else { continue }
                let idx = match.index
                if match.labelMatched {
                    let cleaned = hint.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty, cleaned.count <= 32,
                       cleaned.rangeOfCharacter(from: .letters) != nil {
                        opportunities[idx].label = cleaned.uppercased()
                    }
                }
                let comp = hint.composition.trimmingCharacters(in: .whitespacesAndNewlines)
                let cam = hint.cameraPosition.trimmingCharacters(in: .whitespacesAndNewlines)
                let moment = hint.moment.trimmingCharacters(in: .whitespacesAndNewlines)
                if !comp.isEmpty { opportunities[idx].suggestedComposition = comp }
                if !cam.isEmpty { opportunities[idx].suggestedCameraPosition = cam }
                if !moment.isEmpty { opportunities[idx].tip = moment }
                remoteReconciled = true
            }
            understanding.opportunities = opportunities
        }

        let previousSelected = selectedID
        let previousSubject = lastState?.selectedOpportunity?.subjectID
        if let id = selectedID, !opportunities.contains(where: { $0.id == id }) {
            // Selected opportunity's kind changed: keep the same tracked subject if it is
            // still represented, otherwise fall back to the top-ranked opportunity.
            if let sid = previousSubject, let same = opportunities.first(where: { $0.subjectID == sid }) {
                selectedID = same.id
            } else {
                selectedID = opportunities.first?.id
            }
        } else if selectedID == nil {
            selectedID = opportunities.first?.id
        }
        if previousSelected != selectedID {
            if let old = previousSelected { planner.resetOpportunity(old) }
            if let new = selectedID { planner.resetOpportunity(new) }
        }
        let selected: SceneOpportunity? = selectedID.flatMap { id in
            opportunities.first { $0.id == id }
        }

        // Composition plan for the selected opportunity only (switching recalculates it).
        var plan: CompositionPlan?
        if let opp = selected {
            var subject = understanding.subjects.first { $0.id == opp.subjectID }
            if opp.kind == .symmetry, var s = subject {
                s.box = opp.box
                subject = s
            }
            plan = planner.update(opportunity: opp, subject: subject, aspect: input.aspect,
                                  mode: modeResolution.effective, horizonDegrees: input.horizonDegrees,
                                  stability: input.stability, motionDelta: input.motionDelta,
                                  frameIndex: input.frameIndex)
        }

        let momentInput = MomentFrameInput(opportunities: opportunities,
                                           selectedOpportunity: selected,
                                           trackedSubjects: understanding.subjects,
                                           plan: plan, frame: input.frame,
                                           stability: input.stability, motionDelta: input.motionDelta,
                                           frameIndex: input.frameIndex,
                                           mode: modeResolution.effective,
                                           sceneChanged: input.sceneChanged,
                                           horizonDegrees: input.horizonDegrees)
        let moment = momentEngine.update(momentInput)

        let guidance = DynamicGuidanceEngine.bundle(
            understanding: understanding,
            selected: selected,
            plan: plan,
            moment: moment,
            modeResolution: modeResolution,
            remoteSummary: input.remoteSummary,
            remoteTip: input.remoteTip,
            remoteNote: input.remoteNote,
            isAnalyzingRemote: input.isAnalyzingRemote
        )

        let confirmedCount = understanding.confirmedSubjects.count
        let labels = makeLabels(opportunities: opportunities, selectedID: selectedID)
        let snapshot = CaptureSceneSnapshot(
            opportunityID: selected?.id ?? "none",
            opportunityLabel: selected?.label ?? "",
            opportunityKind: selected?.kind.rawValue ?? "",
            mode: modeResolution.effective.rawValue,
            sceneSummary: guidance.sceneSummary,
            momentState: moment.state.rawValue,
            subjectCount: confirmedCount,
            composition: plan?.instruction ?? "",
            cameraPosition: selected?.suggestedCameraPosition ?? "",
            potentialScore: selected?.potentialScore ?? 0,
            confidence: selected?.confidence ?? 0
        )

        let state = CoachSessionState(guidance: guidance, understanding: understanding,
                                      opportunities: opportunities, labels: labels,
                                      selectedOpportunity: selected,
                                      selectedOpportunityID: selectedID,
                                      plan: plan, moment: moment, modeResolution: modeResolution,
                                      effectiveMode: modeResolution.effective,
                                      subjectCount: confirmedCount, remoteReconciled: remoteReconciled,
                                      snapshot: snapshot, isMirrored: input.isMirrored,
                                      isFrontCamera: input.isFrontCamera, frameIndex: input.frameIndex)
        lastState = state
        return state
    }

    // MARK: Opportunity switching (camera session untouched)

    @discardableResult
    public func selectOpportunity(id: String) -> Bool {
        guard let state = lastState, state.opportunities.contains(where: { $0.id == id }) else {
            return false
        }
        guard id != selectedID else { return true }
        selectedID = id
        planner.resetOpportunity(id)
        momentEngine.selectOpportunity(id)
        return true
    }

    @discardableResult
    public func cycleOpportunity() -> Bool {
        guard let state = lastState, !state.opportunities.isEmpty else { return false }
        let currentIdx = state.opportunities.firstIndex { $0.id == selectedID } ?? 0
        let next = state.opportunities[(currentIdx + 1) % state.opportunities.count]
        return selectOpportunity(id: next.id)
    }

    /// Explicit user capture only. Records the selected opportunity/mode/scene with the shot.
    @discardableResult
    public func markCaptured() -> CaptureSceneSnapshot? {
        guard let state = lastState else { return nil }
        let out = momentEngine.markCaptured()
        var snap = state.snapshot
        snap.momentState = out.state.rawValue
        var updated = state
        updated.moment = out
        updated.guidance.instruction = MomentMessages.captured
        updated.guidance.momentGuidance = MomentMessages.captured
        updated.guidance.isReadyToCapture = false
        updated.snapshot = snap
        lastState = updated
        return snap
    }

    // MARK: Helpers

    private func makeLabels(opportunities: [SceneOpportunity], selectedID: String?) -> [OpportunityLabel] {
        var chosen = Array(opportunities.prefix(maxVisibleLabels))
        if let selectedID, !chosen.contains(where: { $0.id == selectedID }),
           let sel = opportunities.first(where: { $0.id == selectedID }) {
            if chosen.count >= maxVisibleLabels { chosen.removeLast() }
            chosen.append(sel)
        }
        return chosen.map { o in
            OpportunityLabel(id: o.id, opportunityID: o.id, label: o.label, text: o.visualLabel,
                             confidence: o.confidence, box: o.box, isSelected: o.id == selectedID,
                             kind: o.kind, subjectID: o.subjectID, isDynamic: o.isDynamic)
        }
    }

    private static func match(hint: RemoteOpportunity,
                              in opportunities: [SceneOpportunity]) -> (index: Int, labelMatched: Bool)? {
        let raw = hint.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !raw.isEmpty else { return nil }
        if let exact = opportunities.firstIndex(where: { $0.label.lowercased() == raw }) {
            return (exact, true)
        }
        let inferred = OpportunityKind.infer(from: raw)
        var candidates: [Int] = []
        for (idx, o) in opportunities.enumerated() {
            let localLabel = o.label.lowercased()
            if localLabel.contains(raw) || raw.contains(localLabel) || o.kind == inferred {
                candidates.append(idx)
            }
        }
        guard !candidates.isEmpty else {
            // Fallback: a remote hint anchored to a box that overlaps a local opportunity may
            // refine its text, never rename it and never invent a subject.
            guard let box = hint.box, box.count == 4 else { return nil }
            let r = NormRect(x: box[0], y: box[1], width: box[2], height: box[3]).clamped()
            var bestIdx: Int?
            var bestIoU = 0.35
            for (idx, o) in opportunities.enumerated() {
                let overlap = o.box.iou(r)
                if overlap > bestIoU {
                    bestIoU = overlap
                    bestIdx = idx
                }
            }
            return bestIdx.map { ($0, false) }
        }
        if candidates.count == 1 { return (candidates[0], true) }
        if let box = hint.box, box.count == 4 {
            let r = NormRect(x: box[0], y: box[1], width: box[2], height: box[3]).clamped()
            let best = candidates.min { a, b in
                let da = hypot(opportunities[a].box.midX - r.midX, opportunities[a].box.midY - r.midY)
                let db = hypot(opportunities[b].box.midX - r.midX, opportunities[b].box.midY - r.midY)
                return da < db
            }
            return (best ?? candidates[0], true)
        }
        return (candidates[0], true)
    }
}
