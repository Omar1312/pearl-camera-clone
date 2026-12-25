// Local six-dimension evaluator. Pure function of Vision observations + measured frame metrics.
// No network, no hidden state: every score is traceable to a signal in LocalSignals.
import Foundation

@inline(__always) func clampD(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
    min(max(v, lo), hi)
}

public enum SubjectSource: String, Equatable {
    case none, face, saliency, objectness
}

public struct LocalSignals: Equatable {
    public var subjectBox: NormRect?
    public var subjectSource: SubjectSource
    public var subjectTypeHint: SubjectType
    public var subjectName: String
    public var subjectConfidence: Double
    public var subjectStableFrames: Int
    public var faceCount: Int
    public var faceRollDegrees: Double?
    public var salientBoxes: [NormRect]
    public var classifiedLabels: [String]
    public var frame: FrameMetrics?
    public var horizonDegrees: Double?
    public var motionStability: Double
    public var motionDelta: Double
    public var isFrontCamera: Bool
    public var isMirrored: Bool
    public var sceneChanged: Bool

    public init(subjectBox: NormRect? = nil,
                subjectSource: SubjectSource = .none,
                subjectTypeHint: SubjectType = .other,
                subjectName: String = "",
                subjectConfidence: Double = 0,
                subjectStableFrames: Int = 0,
                faceCount: Int = 0,
                faceRollDegrees: Double? = nil,
                salientBoxes: [NormRect] = [],
                classifiedLabels: [String] = [],
                frame: FrameMetrics? = nil,
                horizonDegrees: Double? = nil,
                motionStability: Double = 0.5,
                motionDelta: Double = 0,
                isFrontCamera: Bool = false,
                isMirrored: Bool = false,
                sceneChanged: Bool = false) {
        self.subjectBox = subjectBox
        self.subjectSource = subjectSource
        self.subjectTypeHint = subjectTypeHint
        self.subjectName = subjectName
        self.subjectConfidence = subjectConfidence
        self.subjectStableFrames = subjectStableFrames
        self.faceCount = faceCount
        self.faceRollDegrees = faceRollDegrees
        self.salientBoxes = salientBoxes
        self.classifiedLabels = classifiedLabels
        self.frame = frame
        self.horizonDegrees = horizonDegrees
        self.motionStability = motionStability
        self.motionDelta = motionDelta
        self.isFrontCamera = isFrontCamera
        self.isMirrored = isMirrored
        self.sceneChanged = sceneChanged
    }
}

public enum IssueKind: String, Codable, CaseIterable, Equatable {
    case noSubject = "no_subject"
    case subjectTooSmall = "subject_too_small"
    case subjectTooLarge = "subject_too_large"
    case subjectNearEdge = "subject_near_edge"
    case headroomTight = "headroom_tight"
    case headroomExcess = "headroom_excess"
    case backlit
    case underexposed
    case overexposed
    case lowLight = "low_light"
    case harshLight = "harsh_light"
    case flatLight = "flat_light"
    case unstableCamera = "unstable_camera"
    case motionBlur = "motion_blur"
    case lowSharpness = "low_sharpness"
    case tiltedHorizon = "tilted_horizon"
    case clutteredBackground = "cluttered_background"
    case competingSubjects = "competing_subjects"
    case mergedBackground = "merged_background"
    case colorCast = "color_cast"
}

public struct LocalIssue: Equatable {
    public var kind: IssueKind
    public var severity: Double
    public var message: String

    public init(kind: IssueKind, severity: Double, message: String) {
        self.kind = kind
        self.severity = severity
        self.message = message
    }
}

public enum CompositionStyle: String, Equatable {
    case none, centered, ruleOfThirds = "rule_of_thirds", unconventional
}

public struct LocalAssessment: Equatable {
    public var hasClearSubject: Bool
    public var subjectType: SubjectType
    public var subjectConfidence: Double
    public var subjectBox: NormRect?
    public var scores: ScoreSet
    public var issues: [LocalIssue]
    public var primaryIssue: LocalIssue?
    public var compositionStyle: CompositionStyle
    public var distinctness: Double
    public var stability: Double
    public var framingQuality: Double
    public var isReliable: Bool
    public var competingCount: Int
    public var edgeSeverity: Double

    public init(hasClearSubject: Bool, subjectType: SubjectType, subjectConfidence: Double,
                subjectBox: NormRect?, scores: ScoreSet, issues: [LocalIssue], primaryIssue: LocalIssue?,
                compositionStyle: CompositionStyle, distinctness: Double, stability: Double,
                framingQuality: Double, isReliable: Bool, competingCount: Int, edgeSeverity: Double) {
        self.hasClearSubject = hasClearSubject
        self.subjectType = subjectType
        self.subjectConfidence = subjectConfidence
        self.subjectBox = subjectBox
        self.scores = scores
        self.issues = issues
        self.primaryIssue = primaryIssue
        self.compositionStyle = compositionStyle
        self.distinctness = distinctness
        self.stability = stability
        self.framingQuality = framingQuality
        self.isReliable = isReliable
        self.competingCount = competingCount
        self.edgeSeverity = edgeSeverity
    }

    public static let unknown = LocalAssessment(
        hasClearSubject: false, subjectType: .other, subjectConfidence: 0, subjectBox: nil,
        scores: ScoreSet(subject: 0, composition: 0, lighting: 0, background: 0, technicalQuality: 0, photographicPotential: 0),
        issues: [], primaryIssue: nil, compositionStyle: .none, distinctness: 0, stability: 0,
        framingQuality: 0, isReliable: false, competingCount: 0, edgeSeverity: 0
    )
}

public enum LocalEvaluator {

    private struct Subscore {
        var score: Double
        var issues: [LocalIssue]
    }

    public static func evaluate(_ s: LocalSignals, mode: PhotographyMode) -> LocalAssessment {
        let box: NormRect? = {
            guard let b = s.subjectBox, s.subjectConfidence >= 0.25 else { return nil }
            let c = b.clamped()
            return c.area > 0.004 ? c : nil
        }()
        let hasSubject = box != nil
        let subjectType = s.subjectTypeHint

        var competitors: [NormRect] = []
        if let b = box {
            competitors = s.salientBoxes.filter { $0.iou(b) < 0.25 && $0.area >= max(0.012, 0.35 * b.area) }
        }
        var competingCount = competitors.count
        if s.subjectSource == .face && s.faceCount >= 2 {
            competingCount = max(competingCount, s.faceCount - 1)
        }
        let effectiveCompeting = max(0, competingCount - (mode.toleratesMultipleSubjects ? 2 : 0))

        let light = lighting(s, mode: mode)
        let bg = background(s, mode: mode, box: box, competitors: competitors, competingCount: effectiveCompeting)
        let tech = technical(s, mode: mode)

        var issues: [LocalIssue] = []
        issues.append(contentsOf: light.issues)
        issues.append(contentsOf: bg.issues)
        issues.append(contentsOf: tech.issues)

        var subjectScore = 15.0
        var compositionScore = 35.0
        var potentialScore = clampD(15 + light.score * 0.12, 0, 30)
        var style: CompositionStyle = .none
        var distinctness = 0.0
        var framing = 0.0
        var edgeSev = 0.0

        if let box {
            let ideal = mode.idealSubjectArea
            let area = box.area
            var sizeScore: Double
            if area < ideal.lowerBound {
                let ratio = area / ideal.lowerBound
                sizeScore = clampD(35 + 50 * ratio, 35, 85)
                if ratio < 0.55 {
                    let sev = clampD((0.55 - ratio) / 0.55, 0.3, 1)
                    issues.append(LocalIssue(kind: .subjectTooSmall, severity: sev,
                                             message: "The subject is too small in the frame."))
                }
            } else if area > ideal.upperBound {
                let over = area / ideal.upperBound
                sizeScore = clampD(100 - 120 * (over - 1), 30, 92)
                if over > 1.35 {
                    let sev = clampD((over - 1.35) / 1.0, 0.3, 0.9)
                    issues.append(LocalIssue(kind: .subjectTooLarge, severity: sev,
                                             message: "The subject fills too much of the frame."))
                }
            } else {
                let mid = (ideal.lowerBound + ideal.upperBound) / 2
                let half = max(0.0001, (ideal.upperBound - ideal.lowerBound) / 2)
                sizeScore = 100 - 12 * abs(area - mid) / half
            }

            let edge = min(box.minX, 1 - box.maxX, box.minY, 1 - box.maxY)
            if edge <= 0.015 {
                edgeSev = 0.9
            } else if edge < 0.05 {
                edgeSev = clampD((0.05 - edge) / 0.05, 0, 1) * 0.75
            }
            if edgeSev >= 0.3 {
                issues.append(LocalIssue(kind: .subjectNearEdge, severity: edgeSev,
                                         message: "The subject is too close to the edge of the frame."))
            }

            if (subjectType == .person || subjectType == .animal) && mode.prefersHeadroom {
                let topMargin = 1 - box.maxY
                if topMargin < 0.035 {
                    let sev = clampD((0.035 - topMargin) / 0.035, 0.4, 1)
                    issues.append(LocalIssue(kind: .headroomTight, severity: sev,
                                             message: "There is almost no headroom above the subject."))
                } else if topMargin > 0.55 && box.midY < 0.40 {
                    let sev = clampD((topMargin - 0.55) / 0.30, 0.3, 0.8)
                    issues.append(LocalIssue(kind: .headroomExcess, severity: sev,
                                             message: "Too much empty space above the subject."))
                }
            }

            if s.salientBoxes.isEmpty {
                distinctness = 0.6
            } else {
                let sumArea = s.salientBoxes.reduce(0.0) { $0 + $1.area }
                let compArea = competitors.reduce(0.0) { $0 + $1.area }
                distinctness = clampD(1 - compArea / max(sumArea, 0.0001), 0.2, 1.0)
            }
            if s.subjectSource == .face { distinctness = max(distinctness, 0.75) }

            let typeScore = subjectTypeInterest(subjectType)
            subjectScore = clampD(0.45 * sizeScore + 0.25 * (s.subjectConfidence * 100)
                                  + 0.15 * distinctness * 100 + 0.15 * typeScore, 0, 100)

            // Composition: thirds and center both count; unconventional placement is never penalized.
            let thirds: [(Double, Double)] = [(1.0 / 3, 1.0 / 3), (2.0 / 3, 1.0 / 3), (1.0 / 3, 2.0 / 3), (2.0 / 3, 2.0 / 3)]
            let dThirds = thirds.map { hypot(box.midX - $0.0, box.midY - $0.1) }.min() ?? 1
            let dCenter = hypot(box.midX - 0.5, box.midY - 0.5)
            if dCenter < 0.10 {
                style = .centered
            } else if dThirds < 0.08 {
                style = .ruleOfThirds
            } else {
                style = .unconventional
            }

            var comp = 72.0
            switch style {
            case .ruleOfThirds: comp += 8
            case .centered: comp += 4
            case .unconventional: comp += (distinctness > 0.65 && edgeSev < 0.2) ? 4 : 0
            case .none: break
            }
            comp -= edgeSev * 22
            if let tooSmall = issues.first(where: { $0.kind == .subjectTooSmall }) { comp -= tooSmall.severity * 14 }
            if let tooLarge = issues.first(where: { $0.kind == .subjectTooLarge }) { comp -= tooLarge.severity * 12 }
            if let tight = issues.first(where: { $0.kind == .headroomTight }) { comp -= tight.severity * 8 }
            if let excess = issues.first(where: { $0.kind == .headroomExcess }) { comp -= excess.severity * 6 }
            if let clutter = bg.issues.first(where: { $0.kind == .clutteredBackground }) { comp -= clutter.severity * 10 }
            if let compIssue = bg.issues.first(where: { $0.kind == .competingSubjects }) { comp -= compIssue.severity * 8 }
            if let merge = bg.issues.first(where: { $0.kind == .mergedBackground }) { comp -= merge.severity * 8 }
            if area < 0.025 { comp -= 8 }
            compositionScore = clampD(comp, 0, 100)

            potentialScore = 0.30 * subjectScore + 0.25 * light.score + 0.20 * compositionScore
                + 0.15 * bg.score + 0.10 * tech.score
            if style == .unconventional && distinctness > 0.6 && light.score >= 60 && edgeSev < 0.2 {
                potentialScore += 6
            }
            if mode == .street && competingCount == 1 { potentialScore += 3 }
            if subjectType == .object && distinctness > 0.8 && light.score > 70 { potentialScore += 4 }
            potentialScore = clampD(potentialScore, 0, 100)

            framing = clampD((compositionScore * 0.6 + subjectScore * 0.4) / 100, 0, 1)
        } else {
            issues.append(LocalIssue(kind: .noSubject, severity: 0.9,
                                     message: "No clear main subject."))
            style = .none
            framing = 0
        }

        // Rank issues: severity × how much the selected mode cares about that dimension.
        let ranked = issues.sorted { a, b in
            let pa = a.severity * mode.weights.weight(for: a.kind)
            let pb = b.severity * mode.weights.weight(for: b.kind)
            if pa == pb { return a.severity > b.severity }
            return pa > pb
        }

        let scores = ScoreSet(
            subject: Int(subjectScore.rounded()),
            composition: Int(compositionScore.rounded()),
            lighting: Int(clampD(light.score, 0, 100).rounded()),
            background: Int(clampD(bg.score, 0, 100).rounded()),
            technicalQuality: Int(clampD(tech.score, 0, 100).rounded()),
            photographicPotential: Int(clampD(potentialScore, 0, 100).rounded())
        )

        let reliable = s.frame != nil || hasSubject || !s.salientBoxes.isEmpty

        return LocalAssessment(
            hasClearSubject: hasSubject,
            subjectType: subjectType,
            subjectConfidence: s.subjectConfidence,
            subjectBox: box,
            scores: scores,
            issues: ranked,
            primaryIssue: ranked.first,
            compositionStyle: style,
            distinctness: distinctness,
            stability: clampD(s.motionStability, 0, 1),
            framingQuality: framing,
            isReliable: reliable,
            competingCount: effectiveCompeting,
            edgeSeverity: edgeSev
        )
    }

    // MARK: Dimension scorers

    private static func lighting(_ s: LocalSignals, mode: PhotographyMode) -> Subscore {
        guard let f = s.frame else { return Subscore(score: 50, issues: []) }
        let w = f.whole
        var issues: [LocalIssue] = []

        let underSev = clampD((mode.underexposedMean - w.mean) / max(0.02, mode.underexposedMean * 0.85), 0, 1)
        // Low light is scaled to 0.6 so a clearly underexposed frame ranks "find more light" first.
        let lowLightSev = clampD((mode.lowLightMean - w.mean) / max(0.02, mode.lowLightMean * 0.8), 0, 1) * 0.6
        let overSev = max(clampD((w.highlightClip - 0.08) / 0.25, 0, 1),
                          clampD((w.mean - 0.80) / 0.15, 0, 1))

        var backlitSev = 0.0
        if let subj = f.subjectLuma, let bg = f.backgroundLuma {
            let diff = bg - subj
            let threshold = mode == .street ? 0.24 : 0.16
            if bg > 0.42 && diff > threshold {
                backlitSev = clampD((diff - 0.14) / 0.28, 0, 1)
            }
        }

        var harshSev = 0.0
        if w.highlightClip > 0.03 && w.stdDev > mode.harshStdThreshold {
            harshSev = clampD((w.stdDev - mode.harshStdThreshold) / 0.18, 0, 1)
                * clampD(w.highlightClip / 0.10, 0.4, 1)
        }
        var flatSev = 0.0
        if w.stdDev < 0.05 {
            flatSev = clampD((0.05 - w.stdDev) / 0.05, 0, 1) * 0.7
        }
        var castSev = 0.0
        if abs(f.warmth) > 0.30 && mode != .night && mode != .street {
            castSev = clampD((abs(f.warmth) - 0.30) / 0.35, 0, 1)
        }

        if underSev >= 0.30 {
            issues.append(LocalIssue(kind: .underexposed, severity: underSev,
                                     message: "The scene is underexposed."))
        }
        if lowLightSev >= 0.30 {
            issues.append(LocalIssue(kind: .lowLight, severity: lowLightSev,
                                     message: "The light is very low."))
        }
        if overSev >= 0.3 {
            issues.append(LocalIssue(kind: .overexposed, severity: overSev,
                                     message: "The highlights are overexposed."))
        }
        if backlitSev >= 0.3 {
            issues.append(LocalIssue(kind: .backlit, severity: backlitSev,
                                     message: "The subject is backlit and falls into shadow."))
        }
        if harshSev >= 0.35 {
            issues.append(LocalIssue(kind: .harshLight, severity: harshSev,
                                     message: "The light is harsh and contrasty."))
        }
        if flatSev >= 0.35 {
            issues.append(LocalIssue(kind: .flatLight, severity: flatSev,
                                     message: "The light is flat with little contrast."))
        }
        if castSev >= 0.35 {
            issues.append(LocalIssue(kind: .colorCast, severity: castSev,
                                     message: "The white balance has a strong color cast."))
        }

        var score = 82.0
        score -= underSev * 55
        score -= max(0, lowLightSev - underSev * 0.5) * 55
        score -= overSev * 55
        score -= backlitSev * 38
        score -= harshSev * 20
        score -= flatSev * 18
        score -= castSev * 12

        let wellExposed = w.mean >= 0.25 && w.mean <= 0.75 && w.stdDev >= 0.10 && w.stdDev <= 0.25
            && backlitSev < 0.3 && overSev < 0.2
        if wellExposed { score += 12 }
        if wellExposed && w.mean >= 0.36 && w.mean <= 0.58 && w.stdDev >= 0.11 && w.stdDev <= 0.20 {
            score += 6
        }
        return Subscore(score: clampD(score, 0, 100), issues: issues)
    }

    private static func background(_ s: LocalSignals, mode: PhotographyMode, box: NormRect?,
                                   competitors: [NormRect], competingCount: Int) -> Subscore {
        var issues: [LocalIssue] = []
        var score = 80.0
        let tight = mode == .portrait || mode == .pets || mode == .food

        let others = s.salientBoxes.filter { b in
            guard let box else { return true }
            return b.iou(box) < 0.25
        }
        let othersThreshold = tight ? 3 : 4
        let edgeThreshold = tight ? 0.22 : 0.30
        let othersSev = clampD(Double(others.count - (othersThreshold - 1)) / 4.0, 0, 1)
        let edge = s.frame?.edgeDensity ?? 0
        let edgeSev = clampD((edge - edgeThreshold) / 0.20, 0, 1)
        let clutterSev = max(othersSev, edgeSev)
        if clutterSev >= 0.35 {
            issues.append(LocalIssue(kind: .clutteredBackground, severity: clutterSev,
                                     message: "The background is cluttered."))
        }

        var competingSev = 0.0
        if competingCount == 1 { competingSev = 0.55 }
        else if competingCount == 2 { competingSev = 0.75 }
        else if competingCount >= 3 { competingSev = 0.9 }
        if competingSev > 0 {
            issues.append(LocalIssue(kind: .competingSubjects, severity: competingSev,
                                     message: "Several elements compete for attention."))
        }

        var mergeSev = 0.0
        var separationBonus = 0.0
        if let f = s.frame, let subj = f.subjectLuma, let bg = f.backgroundLuma {
            // Contrast relative to scene brightness so a dark-but-clean night scene is not "merged".
            let diff = abs(subj - bg) / max(0.20, f.whole.mean * 0.6)
            if diff < 0.06 {
                mergeSev = clampD((0.06 - diff) / 0.06, 0, 1) * 0.75
            }
            if diff >= 0.12 { separationBonus = 8 }
        }
        if mergeSev >= 0.3 {
            issues.append(LocalIssue(kind: .mergedBackground, severity: mergeSev,
                                     message: "The subject blends into the background."))
        }

        score -= clutterSev * 34
        score -= competingSev * 18
        score -= mergeSev * 22
        score += separationBonus
        if box == nil { score = min(score, 55) }
        _ = competitors
        return Subscore(score: clampD(score, 0, 100), issues: issues)
    }

    private static func technical(_ s: LocalSignals, mode: PhotographyMode) -> Subscore {
        var issues: [LocalIssue] = []
        let stability = clampD(s.motionStability, 0, 1)
        let sharpness = s.frame?.sharpness ?? 0.5
        let delta = s.frame?.frameDelta ?? s.motionDelta

        let unstableSev = clampD((0.55 - stability) / 0.45, 0, 1)
        if unstableSev >= 0.3 {
            issues.append(LocalIssue(kind: .unstableCamera, severity: unstableSev,
                                     message: "The camera is moving."))
        }

        let motionSev = clampD((delta - 0.045) / 0.08, 0, 1)
        let sharpSev = clampD((0.28 - sharpness) / 0.28, 0, 1)
        let blurSev = (sharpness < 0.30 && motionSev > 0.2)
            ? clampD((0.30 - sharpness) / 0.22, 0.35, 1) * max(0.6, motionSev)
            : 0
        if blurSev >= 0.35 {
            issues.append(LocalIssue(kind: .motionBlur, severity: blurSev,
                                     message: "Motion blur is softening the image."))
        } else if sharpSev >= 0.35 {
            issues.append(LocalIssue(kind: .lowSharpness, severity: sharpSev,
                                     message: "The image looks soft and out of focus."))
        }

        var horizonSev = 0.0
        if let deg = s.horizonDegrees, abs(deg) > mode.horizonToleranceDegrees {
            horizonSev = clampD((abs(deg) - mode.horizonToleranceDegrees) / 4.0, 0.25, 1)
            issues.append(LocalIssue(kind: .tiltedHorizon, severity: horizonSev,
                                     message: "The horizon is tilted."))
        }

        let rollScore: Double = {
            guard let roll = s.faceRollDegrees, roll > 12 else { return 1 }
            return clampD(1 - (roll - 12) / 30, 0.2, 1)
        }()
        let stabilityScore = stability
        let sharpnessScore = clampD(sharpness / 0.6, 0, 1)
        let horizonScore: Double = {
            guard let deg = s.horizonDegrees, mode.prefersHorizonLevel else { return 1 }
            return clampD(1 - abs(deg) / 8.0, 0, 1)
        }()
        let score = 100 * (0.40 * stabilityScore + 0.30 * sharpnessScore
                           + 0.15 * horizonScore + 0.15 * rollScore)
        return Subscore(score: clampD(score, 0, 100), issues: issues)
    }

    private static func subjectTypeInterest(_ t: SubjectType) -> Double {
        switch t {
        case .person: return 90
        case .animal: return 88
        case .food: return 82
        case .landscape: return 80
        case .building: return 78
        case .plant: return 75
        case .vehicle: return 72
        case .object: return 65
        case .text: return 55
        case .other: return 60
        }
    }
}
