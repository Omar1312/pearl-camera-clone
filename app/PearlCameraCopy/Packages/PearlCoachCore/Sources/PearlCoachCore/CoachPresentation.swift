// UI-facing state model + transition smoothing (verdict debounce, instruction dedupe).
import Foundation

public enum CoachPhase: String, Equatable {
    case idle, analyzing, guiding, needsAdjustment, ready, uncertain, notReady
}

public struct CoachState: Equatable {
    public var phase: CoachPhase = .idle
    public var verdict: CoachVerdict = .uncertain
    public var subjectBox: NormRect?
    public var targetBox: NormRect = NormRect(x: 0.19, y: 0.19, width: 0.62, height: 0.62)
    public var guide: GuideDirection = .none
    public var verticalGuide: GuideDirection?
    public var arrowReliable: Bool = false
    public var closer: Bool = false
    public var subjectName: String = ""
    public var subjectType: SubjectType = .other
    public var stateLabel: String = ""
    public var instructionTitle: String = ""
    public var instructionText: String = ""
    public var mainIssue: String = ""
    public var sceneSummary: String = ""
    public var tip: String = ""
    public var scores: ScoreSet?
    public var confidence: Double = 0
    public var source: AnalysisSource = .none
    public var isAnalyzingRemote: Bool = false
    public var remoteNote: String = ""
    public var isMirrored: Bool = false
    public var isFrontCamera: Bool = false
    public var compositionStyle: CompositionStyle = .none

    public static let idle = CoachState()
}

/// A new verdict must persist for several frames before it replaces the current one.
/// Prevents ready ↔ needs_adjustment flicker from single noisy frames.
public struct VerdictDebouncer: Equatable {
    public private(set) var current: CoachVerdict?
    private var candidate: CoachVerdict?
    private var candidateCount: Int = 0

    public init() {}

    public mutating func reset() {
        current = nil
        candidate = nil
        candidateCount = 0
    }

    public static func requiredFrames(for verdict: CoachVerdict) -> Int {
        verdict == .ready ? 3 : 2
    }

    public mutating func update(_ raw: CoachVerdict) -> CoachVerdict {
        guard let cur = current else {
            current = raw
            candidate = nil
            candidateCount = 0
            return raw
        }
        if raw == cur {
            candidate = nil
            candidateCount = 0
            return cur
        }
        if candidate == raw {
            candidateCount += 1
        } else {
            candidate = raw
            candidateCount = 1
        }
        if candidateCount >= VerdictDebouncer.requiredFrames(for: raw) {
            current = raw
            candidate = nil
            candidateCount = 0
        }
        return current ?? raw
    }
}

/// Suppresses re-announcing the same instruction while the scene has not changed.
public struct InstructionStabilizer: Equatable {
    private var lastKey: String = ""
    private var lastScene: SceneSignature?

    public init() {}

    public mutating func reset() {
        lastKey = ""
        lastScene = nil
    }

    public mutating func apply(_ instruction: CoachInstruction, scene: SceneSignature?) -> (instruction: CoachInstruction, isRepeat: Bool) {
        let key = instruction.movement.rawValue + "|" + instruction.title
        let sameScene: Bool = {
            guard let a = scene, let b = lastScene else { return false }
            return a.distance(to: b) < 0.05
        }()
        let repeatSame = key == lastKey && sameScene
        lastKey = key
        if let s = scene { lastScene = s }
        return (instruction, repeatSame)
    }
}

public enum CoachPresentation {

    public static func makeState(decision: CoachDecision?, local: LocalAssessment?, guide: GuideOutput,
                                 signals: LocalSignals, mode: PhotographyMode,
                                 isAnalyzingRemote: Bool, remoteNote: String) -> CoachState {
        var st = CoachState()
        st.targetBox = guide.targetBox
        st.subjectBox = guide.smoothedSubject ?? signals.subjectBox
        st.isMirrored = signals.isMirrored
        st.isFrontCamera = signals.isFrontCamera
        st.isAnalyzingRemote = isAnalyzingRemote
        st.remoteNote = remoteNote
        st.compositionStyle = local?.compositionStyle ?? .none
        st.subjectType = decision?.subject.type ?? local?.subjectType ?? .other
        let name = signals.subjectName.trimmingCharacters(in: .whitespacesAndNewlines)
        st.subjectName = name.isEmpty ? st.subjectType.title : name

        guard let decision else {
            st.phase = .analyzing
            st.verdict = .uncertain
            st.stateLabel = "Analyzing scene"
            st.instructionTitle = "Analyzing…"
            st.instructionText = "Reading the scene — hold steady for a moment."
            st.tip = mode.modeTip
            return st
        }

        st.verdict = decision.verdict
        st.phase = phase(for: decision.verdict)
        st.stateLabel = stateLabel(verdict: decision.verdict, local: local)
        st.instructionTitle = decision.instruction.title
        st.instructionText = decision.instruction.description
        st.mainIssue = decision.mainIssue
        st.sceneSummary = decision.sceneSummary
        st.tip = decision.tip
        st.scores = decision.scores
        st.confidence = decision.confidence
        st.source = decision.source

        let suppressArrows = decision.verdict == .ready
        st.guide = suppressArrows ? .none : guide.guide
        st.verticalGuide = suppressArrows ? nil : guide.vertical
        st.arrowReliable = guide.reliable && !suppressArrows
        st.closer = guide.closer && !suppressArrows
        return st
    }

    public static func phase(for verdict: CoachVerdict) -> CoachPhase {
        switch verdict {
        case .ready: return .ready
        case .needsAdjustment: return .needsAdjustment
        case .notReady: return .notReady
        case .uncertain: return .uncertain
        }
    }

    public static func stateLabel(verdict: CoachVerdict, local: LocalAssessment?) -> String {
        switch verdict {
        case .ready: return "Ready to capture"
        case .needsAdjustment: return "Needs adjustment"
        case .notReady:
            if let p = local?.primaryIssue, p.kind == .noSubject { return "No clear subject" }
            return "Not ready"
        case .uncertain: return "Not sure yet"
        }
    }
}
