// Dynamic coaching copy. Every line is generated from live scene/plan/moment state —
// no hardcoded scripted sequence, no invented facts.
import Foundation

public struct GuidanceBundle: Equatable {
    public var analysisStatus: String
    public var instruction: String
    public var momentGuidance: String
    public var sceneSummary: String
    public var tip: String
    public var analysisDetail: String
    public var selectedOpportunityLine: String
    public var compositionHint: String
    public var cameraHint: String
    public var momentStateTitle: String
    public var isReadyToCapture: Bool

    public init(analysisStatus: String = "Reading the scene...", instruction: String = "Reading the scene...",
                momentGuidance: String = "", sceneSummary: String = "", tip: String = "",
                analysisDetail: String = "", selectedOpportunityLine: String = "",
                compositionHint: String = "", cameraHint: String = "",
                momentStateTitle: String = "", isReadyToCapture: Bool = false) {
        self.analysisStatus = analysisStatus
        self.instruction = instruction
        self.momentGuidance = momentGuidance
        self.sceneSummary = sceneSummary
        self.tip = tip
        self.analysisDetail = analysisDetail
        self.selectedOpportunityLine = selectedOpportunityLine
        self.compositionHint = compositionHint
        self.cameraHint = cameraHint
        self.momentStateTitle = momentStateTitle
        self.isReadyToCapture = isReadyToCapture
    }
}

public enum DynamicGuidanceEngine {

    public static func subjectCountLine(_ count: Int) -> String {
        if count <= 0 { return "Reading the scene..." }
        return count == 1 ? "Found 1 subject." : "Found \(count) subjects."
    }

    public static func opportunityLine(_ opportunity: SceneOpportunity) -> String {
        opportunity.visualLabel
    }

    /// Builds the top/middle/bottom text for the current frame from actual local state.
    public static func bundle(understanding: SceneUnderstanding,
                              selected: SceneOpportunity?,
                              plan: CompositionPlan?,
                              moment: MomentOutput,
                              modeResolution: ModeResolution,
                              remoteSummary: String?,
                              remoteTip: String?,
                              remoteNote: String?,
                              isAnalyzingRemote: Bool) -> GuidanceBundle {
        let confirmedCount = understanding.confirmedSubjects.count
        let status = subjectCountLine(confirmedCount > 0 ? confirmedCount : understanding.opportunities.isEmpty ? 0 : 1)

        var instruction: String
        if selected == nil {
            if confirmedCount == 0 {
                instruction = "Reading the scene..."
            } else if understanding.opportunities.isEmpty {
                instruction = "Look for a strong subject or detail to frame."
            } else {
                instruction = plan?.instruction ?? "Hold steady — lining up the frame."
            }
        } else if moment.state == .captured {
            instruction = MomentMessages.captured
        } else if moment.state == .readyToCapture || moment.state == .momentDetected {
            instruction = MomentMessages.captureNow
        } else if moment.state == .waitingForMoment {
            instruction = moment.waitingMessage ?? "Wait for the moment."
        } else if let plan {
            instruction = plan.instruction
        } else {
            instruction = "Hold steady — lining up the frame."
        }

        var momentGuidance = ""
        switch moment.state {
        case .scanning:
            momentGuidance = "Scanning for subjects…"
        case .opportunityFound:
            momentGuidance = selected.map { "Opportunity found · \($0.suggestedComposition)" } ?? "Opportunity found."
        case .composing:
            momentGuidance = plan.map { $0.shortStatus + " " + $0.ruleSummary + "." } ?? "Composing…"
        case .compositionLocked:
            momentGuidance = (plan?.shortStatus ?? "Locked.") + " Wait for the moment."
        case .waitingForMoment:
            momentGuidance = moment.waitingMessage ?? "Wait for the moment."
        case .momentDetected, .readyToCapture:
            momentGuidance = MomentMessages.captureNow
        case .captured:
            momentGuidance = MomentMessages.captured
        }

        let remoteSummaryTrim = remoteSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let summary = remoteSummaryTrim.isEmpty ? understanding.summary : remoteSummaryTrim
        let remoteTipTrim = remoteTip?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tip = !remoteTipTrim.isEmpty ? remoteTipTrim
            : (selected?.tip ?? modeResolution.effective.modeTip)
        let note = remoteNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detail: String = {
            if isAnalyzingRemote { return "AI analyzing…" }
            if !note.isEmpty { return note }
            return "On-device analysis"
        }()
        let selectedLine = selected?.visualLabel ?? "No opportunity yet"

        return GuidanceBundle(
            analysisStatus: status,
            instruction: instruction,
            momentGuidance: momentGuidance,
            sceneSummary: summary,
            tip: tip,
            analysisDetail: detail,
            selectedOpportunityLine: selectedLine,
            compositionHint: selected?.suggestedComposition ?? "",
            cameraHint: selected?.suggestedCameraPosition ?? "",
            momentStateTitle: moment.state.title,
            isReadyToCapture: moment.canCaptureNow
        )
    }
}
