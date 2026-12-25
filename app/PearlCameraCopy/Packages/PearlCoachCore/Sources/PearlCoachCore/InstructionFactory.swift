// Turns issues into one actionable instruction at a time, plus context-matched photography tips.
import Foundation

public struct IssueContext: Equatable {
    public var subjectBox: NormRect?
    public var horizonDegrees: Double?
    public var subjectType: SubjectType

    public init(subjectBox: NormRect? = nil, horizonDegrees: Double? = nil, subjectType: SubjectType = .other) {
        self.subjectBox = subjectBox
        self.horizonDegrees = horizonDegrees
        self.subjectType = subjectType
    }
}

public enum InstructionFactory {

    public static func instruction(for issue: LocalIssue, context: IssueContext = IssueContext()) -> CoachInstruction {
        instruction(for: issue.kind, context: context)
    }

    public static func instruction(for kind: IssueKind, context: IssueContext = IssueContext()) -> CoachInstruction {
        switch kind {
        case .noSubject:
            return CoachInstruction(title: "Choose a subject",
                                    description: "I cannot identify a clear main subject. Choose what you want to photograph first.",
                                    movement: .chooseSubject)
        case .subjectTooSmall:
            return CoachInstruction(title: "Get closer",
                                    description: "The subject is too small in the frame. Step closer or zoom in slightly.",
                                    movement: .stepCloser)
        case .subjectTooLarge:
            return CoachInstruction(title: "Give it room",
                                    description: "The subject fills too much of the frame. Step back a little so it sits comfortably in the frame.",
                                    movement: .stepBack)
        case .subjectNearEdge:
            return edgeInstruction(context: context)
        case .headroomTight:
            return CoachInstruction(title: "Add headroom",
                                    description: "There is almost no space above the subject. Tilt the phone up slightly to add headroom.",
                                    movement: .moveUp)
        case .headroomExcess:
            return CoachInstruction(title: "Tighten the framing",
                                    description: "Too much empty space above the subject. Tilt the phone down a little to tighten the frame.",
                                    movement: .moveDown)
        case .backlit:
            return CoachInstruction(title: "Turn toward the light",
                                    description: "Your subject is backlit. Turn toward the light source to illuminate the face.",
                                    movement: .rotateTowardLight)
        case .underexposed:
            return CoachInstruction(title: "Find more light",
                                    description: "The scene is underexposed. Move toward a window or light source, or tap the subject to expose for it.",
                                    movement: .rotateTowardLight)
        case .overexposed:
            return CoachInstruction(title: "Tame the highlights",
                                    description: "Highlights are blown out. Tilt the camera away from the bright light or tap a brighter area to expose lower.",
                                    movement: .changeAngle)
        case .lowLight:
            return CoachInstruction(title: "Steady in low light",
                                    description: "The light is very low. Brace your elbows, hold the phone steady, or find a brighter spot.",
                                    movement: .holdSteady)
        case .harshLight:
            return CoachInstruction(title: "Soften the light",
                                    description: "The light is harsh. Turn your subject away from direct sun or step into open shade.",
                                    movement: .changeAngle)
        case .flatLight:
            return CoachInstruction(title: "Add depth",
                                    description: "The light is flat. Turn slightly toward the light to bring out shape and texture.",
                                    movement: .rotateTowardLight)
        case .colorCast:
            return CoachInstruction(title: "Fix the color",
                                    description: "There is a strong color cast. Step out of the colored light or correct white balance in the editor.",
                                    movement: .changeAngle)
        case .unstableCamera:
            return CoachInstruction(title: "Hold steady",
                                    description: "The image appears unstable. Hold your phone more steadily before capturing.",
                                    movement: .holdSteady)
        case .motionBlur:
            return CoachInstruction(title: "Stop the blur",
                                    description: "Motion blur is softening the shot. Hold steady, brace your arms, and capture once the frame is still.",
                                    movement: .holdSteady)
        case .lowSharpness:
            return CoachInstruction(title: "Lock focus",
                                    description: "The focus looks soft. Hold still and tap the subject on screen to lock focus.",
                                    movement: .holdSteady)
        case .tiltedHorizon:
            let degrees = context.horizonDegrees.map { String(format: " by about %.0f°", abs($0)) } ?? ""
            return CoachInstruction(title: "Level the horizon",
                                    description: "The horizon is tilted\(degrees). Rotate the phone slightly until the horizon is level.",
                                    movement: .steadyHorizon)
        case .clutteredBackground:
            return CoachInstruction(title: "Clean the background",
                                    description: "There are distracting objects behind your subject. Change your angle to create a cleaner background.",
                                    movement: .changeAngle)
        case .competingSubjects:
            return CoachInstruction(title: "Pick one subject",
                                    description: "Several elements compete for attention. Move closer to one subject or reframe to isolate it.",
                                    movement: .stepCloser)
        case .mergedBackground:
            return CoachInstruction(title: "Separate the subject",
                                    description: "Your subject blends into the background. Shift your angle so it stands out against a contrasting area.",
                                    movement: .changeAngle)
        }
    }

    private static func edgeInstruction(context: IssueContext) -> CoachInstruction {
        guard let box = context.subjectBox else {
            return CoachInstruction(title: "Give it breathing room",
                                    description: "The subject is positioned too close to the edge. Move slightly to give the subject more breathing room.",
                                    movement: .moveLeft)
        }
        let midX = box.midX
        let midY = box.midY
        if midX < 0.35 {
            return CoachInstruction(title: "Give it breathing room",
                                    description: "The subject is positioned too close to the left edge. Move slightly to your left to give the subject more breathing room.",
                                    movement: .moveLeft)
        }
        if midX > 0.65 {
            return CoachInstruction(title: "Give it breathing room",
                                    description: "The subject is positioned too close to the right edge. Move slightly to your right to give the subject more breathing room.",
                                    movement: .moveRight)
        }
        if midY < 0.35 {
            return CoachInstruction(title: "Give it breathing room",
                                    description: "The subject is positioned too close to the bottom edge. Tilt the phone down slightly to give the subject more breathing room.",
                                    movement: .moveDown)
        }
        return CoachInstruction(title: "Give it breathing room",
                                description: "The subject is positioned too close to the top edge. Tilt the phone up slightly to give the subject more breathing room.",
                                movement: .moveUp)
    }

    /// Evidence-based "ready" instruction: only names strengths that the local signals support.
    public static func readyInstruction(local: LocalAssessment) -> CoachInstruction {
        let kinds = Set(local.issues.map { $0.kind })
        var strengths: [String] = []
        if local.scores.background >= 70 && !kinds.contains(.mergedBackground) && !kinds.contains(.clutteredBackground) {
            strengths.append("subject separation")
        }
        if local.scores.lighting >= 70 && !kinds.contains(.backlit) && !kinds.contains(.underexposed) && !kinds.contains(.overexposed) {
            strengths.append("balanced lighting")
        }
        if !kinds.contains(.clutteredBackground) && !kinds.contains(.competingSubjects) && !kinds.contains(.mergedBackground) {
            strengths.append("a clean background")
        }
        if local.scores.technicalQuality >= 70 {
            strengths.append("steady framing")
        }
        let desc: String
        if strengths.isEmpty {
            desc = "The scene is balanced. Hold still and capture the shot."
        } else if strengths.count == 1 {
            desc = "Good \(strengths[0]). Hold still and capture the shot."
        } else {
            let head = strengths.dropLast().joined(separator: ", ")
            desc = "Good \(head), and \(strengths[strengths.count - 1]). Hold still and capture the shot."
        }
        return CoachInstruction(title: "Hold still and capture", description: desc, movement: .holdSteady)
    }
}

public enum TipLibrary {
    public static func tip(mode: PhotographyMode, verdict: CoachVerdict, primaryIssue: IssueKind?) -> String {
        if verdict == .ready || primaryIssue == nil {
            return mode.modeTip
        }
        switch primaryIssue! {
        case .noSubject:
            return "Tip: look for a strong shape, a face or a splash of color — then build the frame around it."
        case .subjectTooSmall:
            return "Tip: fill about a third to half of the frame with your subject."
        case .subjectTooLarge:
            return "Tip: leave a little breathing room between the subject and the frame edges."
        case .subjectNearEdge:
            return "Tip: give the subject space to look or move into."
        case .headroomTight, .headroomExcess:
            return "Tip: keep a small margin of space above a head — enough to feel comfortable."
        case .backlit:
            return "Tip: side light gives faces shape without turning them into silhouettes."
        case .underexposed, .lowLight:
            return "Tip: brace your elbows against your body to shoot slower without blur."
        case .overexposed:
            return "Tip: tap the brightest important part of the scene to expose for the highlights."
        case .harshLight:
            return "Tip: open shade gives softer, more even light than direct sun."
        case .flatLight:
            return "Tip: wait for a shaft of light or use a doorway to add depth."
        case .unstableCamera, .motionBlur, .lowSharpness:
            return "Tip: squeeze the shutter gently instead of tapping it."
        case .tiltedHorizon:
            return "Tip: turn on the level in Settings for a live horizon line."
        case .clutteredBackground:
            return "Tip: a lower angle puts more sky behind your subject and less clutter."
        case .competingSubjects:
            return "Tip: one clear subject beats several half-subjects."
        case .mergedBackground:
            return "Tip: a slight step to the side separates subject from background."
        case .colorCast:
            return "Tip: mixed light is hard to fix — move to a single light source."
        }
    }
}
