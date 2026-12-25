// Merges validated remote VLM analysis with measured local facts into one coaching decision.
// Hard local defects can veto a remote "ready"; low confidence degrades to "uncertain".
import Foundation

public enum AnalysisSource: String, Equatable {
    case local, remote, none
}

public struct CoachDecision: Equatable {
    public var verdict: CoachVerdict
    public var sceneSummary: String
    public var subject: SubjectAssessment
    public var scores: ScoreSet
    public var mainIssue: String
    public var instruction: CoachInstruction
    public var readyToCapture: Bool
    public var confidence: Double
    public var source: AnalysisSource
    public var tip: String
    public var issues: [LocalIssue]
    public var compositionStyle: CompositionStyle
}

public enum DecisionEngine {

    public static func decide(local: LocalAssessment, remote: CoachAnalysis?, remoteIsFresh: Bool,
                              mode: PhotographyMode, signals: LocalSignals) -> CoachDecision {
        if let remote, remoteIsFresh, remote.confidence >= 0.45 {
            return merge(remote: remote, local: local, mode: mode, signals: signals)
        }
        return localDecision(local: local, signals: signals, mode: mode)
    }

    // MARK: Remote merge

    public static func merge(remote: CoachAnalysis, local: LocalAssessment,
                             mode: PhotographyMode, signals: LocalSignals) -> CoachDecision {
        let context = IssueContext(subjectBox: local.subjectBox, horizonDegrees: signals.horizonDegrees,
                                   subjectType: local.subjectType)
        var verdict = remote.verdict
        var instruction = remote.instruction
        var mainIssue = remote.mainIssue.trimmingCharacters(in: .whitespacesAndNewlines)
        var scores = remote.scores
        var subject = remote.subject
        var confidence = min(0.97, remote.confidence)

        let hard = hardLocalIssue(local: local)

        if verdict == .ready {
            if remote.confidence < 0.60 {
                verdict = .uncertain
                instruction = CoachInstruction(title: "Not sure yet",
                                               description: "Hold steady while I take another look at the scene.",
                                               movement: .holdSteady)
                mainIssue = "Confidence in this assessment is too low to call it ready."
            } else if let hard {
                verdict = .needsAdjustment
                instruction = InstructionFactory.instruction(for: hard, context: context)
                mainIssue = hard.message
            } else if local.isReliable && !local.hasClearSubject
                        && (remote.confidence < 0.75 || remote.subject.type == .other) {
                // An unsure VLM may not overrule local evidence that there is no clear subject.
                verdict = .needsAdjustment
                instruction = InstructionFactory.instruction(for: .noSubject, context: context)
                mainIssue = "No clear main subject is visible yet."
            } else if remote.confidence < 0.85, let issue = local.primaryIssue,
                        issue.severity >= 0.75, issue.kind != .noSubject {
                verdict = .needsAdjustment
                instruction = InstructionFactory.instruction(for: issue, context: context)
                mainIssue = issue.message
            }
        }

        if verdict == .ready {
            // A ready verdict always ships a capture instruction, never an adjustment leftover.
            instruction = InstructionFactory.readyInstruction(local: local)
        }

        // Keep technical/lighting scores honest against what the sensor actually measured.
        if let hard {
            switch hard.kind {
            case .unstableCamera, .motionBlur, .lowSharpness, .tiltedHorizon:
                scores.technicalQuality = min(scores.technicalQuality, max(local.scores.technicalQuality, 1))
            case .backlit, .underexposed, .overexposed, .lowLight, .harshLight:
                scores.lighting = min(scores.lighting, max(local.scores.lighting, 1))
            case .clutteredBackground, .competingSubjects, .mergedBackground:
                scores.background = min(scores.background, max(local.scores.background, 1))
            case .subjectNearEdge, .subjectTooSmall, .subjectTooLarge, .headroomTight, .headroomExcess:
                scores.composition = min(scores.composition, max(local.scores.composition, 1))
            case .noSubject:
                scores.subject = min(scores.subject, 35)
            default:
                break
            }
        }

        if local.hasClearSubject && subject.type == .other {
            subject = SubjectAssessment(type: local.subjectType,
                                        confidence: max(subject.confidence, local.subjectConfidence))
        }

        if verdict != .ready && mainIssue.isEmpty {
            mainIssue = instruction.title
        }
        if verdict == .ready {
            mainIssue = ""
        }
        let ready = verdict == .ready
        let primaryKind = hard?.kind ?? local.primaryIssue?.kind
        let tip = TipLibrary.tip(mode: mode, verdict: verdict, primaryIssue: primaryKind)

        return CoachDecision(verdict: verdict, sceneSummary: remote.sceneSummary, subject: subject,
                             scores: scores.clamped(), mainIssue: mainIssue, instruction: instruction,
                             readyToCapture: ready, confidence: confidence, source: .remote,
                             tip: tip, issues: local.issues, compositionStyle: local.compositionStyle)
    }

    /// Local defects severe enough to block an automatic "ready", highest severity first.
    public static func hardLocalIssue(local: LocalAssessment) -> LocalIssue? {
        let blockingKinds: Set<IssueKind> = [
            .unstableCamera, .motionBlur, .backlit, .underexposed, .overexposed, .lowLight,
            .subjectNearEdge, .tiltedHorizon, .clutteredBackground, .lowSharpness, .competingSubjects,
        ]
        var best: LocalIssue?
        for issue in local.issues where blockingKinds.contains(issue.kind) {
            let threshold: Double = issue.kind == .clutteredBackground ? 0.85 : 0.6
            guard issue.severity >= threshold else { continue }
            if best == nil || issue.severity > best!.severity { best = issue }
        }
        return best
    }

    // MARK: Local-only decision

    public static func localDecision(local: LocalAssessment, signals: LocalSignals,
                                     mode: PhotographyMode) -> CoachDecision {
        let context = IssueContext(subjectBox: local.subjectBox, horizonDegrees: signals.horizonDegrees,
                                   subjectType: local.subjectType)
        let subject = SubjectAssessment(type: local.subjectType, confidence: min(1, local.subjectConfidence))

        guard local.isReliable else {
            return CoachDecision(
                verdict: .uncertain,
                sceneSummary: "Looking at the scene…",
                subject: subject,
                scores: local.scores,
                mainIssue: "Not enough visual information yet.",
                instruction: CoachInstruction(title: "Hold steady",
                                              description: "Point the camera at your subject and hold steady for a moment.",
                                              movement: .holdSteady),
                readyToCapture: false, confidence: 0.2, source: .local, tip: mode.modeTip,
                issues: local.issues, compositionStyle: local.compositionStyle
            )
        }

        let verdict = localVerdict(local: local, mode: mode)
        var instruction: CoachInstruction
        var mainIssue: String

        if verdict == .ready {
            instruction = InstructionFactory.readyInstruction(local: local)
            mainIssue = ""
        } else if let issue = local.primaryIssue {
            instruction = InstructionFactory.instruction(for: issue, context: context)
            mainIssue = issue.message
        } else {
            instruction = weakestDimensionInstruction(local: local, mode: mode)
            mainIssue = "The \(weakestDimensionName(local: local, mode: mode)) is the weakest part of this frame."
        }

        let tip = TipLibrary.tip(mode: mode, verdict: verdict,
                                 primaryIssue: verdict == .ready ? nil : local.primaryIssue?.kind)
        let summary = sceneSummary(local: local, signals: signals)
        let confidence = min(0.60, 0.30 + 0.30 * local.stability)

        return CoachDecision(verdict: verdict, sceneSummary: summary, subject: subject,
                             scores: local.scores, mainIssue: mainIssue, instruction: instruction,
                             readyToCapture: verdict == .ready, confidence: confidence, source: .local,
                             tip: tip, issues: local.issues, compositionStyle: local.compositionStyle)
    }

    /// Conservative local verdict: "ready" demands strong evidence across every dimension.
    public static func localVerdict(local: LocalAssessment, mode: PhotographyMode) -> CoachVerdict {
        guard local.isReliable else { return .uncertain }
        guard local.hasClearSubject else { return .notReady }
        let s = local.scores
        let overall = mode.weights.overall(for: s)
        // Every locally emitted issue has severity ≥ 0.30; any of them blocks an automatic "ready".
        let blocking = local.issues.contains { $0.severity >= 0.30 }
        if !blocking && local.stability >= 0.65
            && s.subject >= 62 && s.lighting >= 55 && s.background >= 52
            && s.technicalQuality >= 62 && s.photographicPotential >= 58
            && local.subjectConfidence >= 0.5 && overall >= 68 {
            return .ready
        }
        if let p = local.primaryIssue, p.severity >= 0.7 {
            if p.kind == .noSubject { return .notReady }
            if s.subject < 40 || s.lighting < 32 || s.technicalQuality < 40 { return .notReady }
        }
        return .needsAdjustment
    }

    private static func weightedValues(local: LocalAssessment, mode: PhotographyMode) -> [(String, Double)] {
        let w = mode.weights
        let s = local.scores
        return [
            ("subject", Double(s.subject) * w.subject),
            ("composition", Double(s.composition) * w.composition),
            ("lighting", Double(s.lighting) * w.lighting),
            ("background", Double(s.background) * w.background),
            ("technical quality", Double(s.technicalQuality) * w.technical),
            ("photographic potential", Double(s.photographicPotential) * w.potential),
        ]
    }

    private static func weakestDimensionName(local: LocalAssessment, mode: PhotographyMode) -> String {
        weightedValues(local: local, mode: mode).min(by: { $0.1 < $1.1 })?.0 ?? "composition"
    }

    private static func weakestDimensionInstruction(local: LocalAssessment, mode: PhotographyMode) -> CoachInstruction {
        switch weakestDimensionName(local: local, mode: mode) {
        case "subject":
            return InstructionFactory.instruction(for: .subjectTooSmall)
        case "lighting":
            return CoachInstruction(title: "Improve the light",
                                    description: "The light is the weakest part of this frame. Turn toward the light source or step into softer light.",
                                    movement: .rotateTowardLight)
        case "background":
            return InstructionFactory.instruction(for: .clutteredBackground)
        case "technical quality":
            return InstructionFactory.instruction(for: .unstableCamera)
        case "photographic potential":
            return CoachInstruction(title: "Find a stronger moment",
                                    description: "The frame is technically fine but visually quiet. Wait for a gesture, a stronger subject or more dramatic light.",
                                    movement: .waitForLight)
        default:
            return CoachInstruction(title: "Refine the framing",
                                    description: "Shift your angle slightly to balance the subject within the frame.",
                                    movement: .changeAngle)
        }
    }

    public static func sceneSummary(local: LocalAssessment, signals: LocalSignals) -> String {
        var text: String
        if local.hasClearSubject, let box = local.subjectBox {
            let placement: String
            switch local.compositionStyle {
            case .centered: placement = "centered in the frame"
            case .ruleOfThirds: placement = "placed on a third"
            case .unconventional: placement = "placed off-center"
            case .none: placement = "in the frame"
            }
            let typeName = local.subjectType == .other ? "subject" : local.subjectType.title.lowercased()
            text = "A \(typeName) \(placement)"
            if let f = signals.frame {
                if local.issues.contains(where: { $0.kind == .backlit }) {
                    text += ", backlit by a bright background"
                } else if f.whole.mean < 0.20 {
                    text += ", in dim light"
                } else if f.whole.mean > 0.80 {
                    text += ", in very bright light"
                } else {
                    text += ", with usable light"
                }
            }
            text += "."
            _ = box
        } else {
            let labels = signals.classifiedLabels.prefix(2).joined(separator: ", ")
            if labels.isEmpty {
                text = "No clear main subject detected in the frame."
            } else {
                text = "Scene with \(labels) — no clear main subject."
            }
        }
        if text.count > CoachAnalysisValidator.maxSceneSummary {
            text = String(text.prefix(CoachAnalysisValidator.maxSceneSummary))
        }
        return text
    }
}
