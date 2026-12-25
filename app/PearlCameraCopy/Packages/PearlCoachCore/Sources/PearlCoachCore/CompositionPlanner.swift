// Composition planner: per-opportunity framing target, smoothed tracking, hysteresis and
// single non-contradictory movement instruction. Re-computed for whichever opportunity is selected.
import Foundation

public enum DistanceHint: String, Codable, Equatable {
    case hold, closer, farther
}

public enum AngleHint: String, Codable, Equatable {
    case level, rotateLeft, rotateRight
}

public enum FocalHint: String, Codable, Equatable {
    case keep, wider, longer
}

public struct CompositionRule: Equatable {
    public var targetHeightFraction: Double
    public var centerX: Double
    public var centerY: Double
    public var ruleName: String

    public init(targetHeightFraction: Double, centerX: Double, centerY: Double, ruleName: String) {
        self.targetHeightFraction = targetHeightFraction
        self.centerX = centerX
        self.centerY = centerY
        self.ruleName = ruleName
    }
}

public struct CompositionPlan: Equatable {
    public var opportunityID: String
    public var targetBox: NormRect
    public var horizontal: GuideDirection
    public var vertical: GuideDirection?
    public var distance: DistanceHint
    public var angle: AngleHint
    public var focal: FocalHint
    public var alignmentProgress: Double
    public var isAligned: Bool
    public var instruction: String
    public var shortStatus: String
    public var smoothedSubject: NormRect?
    public var ruleSummary: String
    public var reliability: Double

    public init(opportunityID: String, targetBox: NormRect, horizontal: GuideDirection = .none,
                vertical: GuideDirection? = nil, distance: DistanceHint = .hold,
                angle: AngleHint = .level, focal: FocalHint = .keep,
                alignmentProgress: Double = 0, isAligned: Bool = false,
                instruction: String = "", shortStatus: String = "Composing…",
                smoothedSubject: NormRect? = nil, ruleSummary: String = "",
                reliability: Double = 0) {
        self.opportunityID = opportunityID
        self.targetBox = targetBox
        self.horizontal = horizontal
        self.vertical = vertical
        self.distance = distance
        self.angle = angle
        self.focal = focal
        self.alignmentProgress = alignmentProgress
        self.isAligned = isAligned
        self.instruction = instruction
        self.shortStatus = shortStatus
        self.smoothedSubject = smoothedSubject
        self.ruleSummary = ruleSummary
        self.reliability = reliability
    }
}

public struct CompositionPlannerConfig: Equatable {
    public var showOffset: Double = 0.065
    public var hideOffset: Double = 0.035
    public var smoothing: Double = 0.35
    public var minStableFrames: Int = 3
    public var maxMotionDelta: Double = 0.055
    public var releaseFrames: Int = 4
    public var alignedTolerance: Double = 0.050
    public var minConfidence: Double = 0.35
    public var closerThreshold: Double = 0.55
    public var fartherThreshold: Double = 1.60
    public var focalLongerThreshold: Double = 0.42
    public var focalWiderThreshold: Double = 1.85
    public var alignedSizeRange: ClosedRange<Double> = 0.58...1.55

    public init(showOffset: Double = 0.065, hideOffset: Double = 0.035, smoothing: Double = 0.35,
                minStableFrames: Int = 3, maxMotionDelta: Double = 0.055, releaseFrames: Int = 4,
                alignedTolerance: Double = 0.050, minConfidence: Double = 0.35,
                closerThreshold: Double = 0.55, fartherThreshold: Double = 1.60,
                focalLongerThreshold: Double = 0.42, focalWiderThreshold: Double = 1.85,
                alignedSizeRange: ClosedRange<Double> = 0.58...1.55) {
        self.showOffset = showOffset
        self.hideOffset = hideOffset
        self.smoothing = smoothing
        self.minStableFrames = minStableFrames
        self.maxMotionDelta = maxMotionDelta
        self.releaseFrames = releaseFrames
        self.alignedTolerance = alignedTolerance
        self.minConfidence = minConfidence
        self.closerThreshold = closerThreshold
        self.fartherThreshold = fartherThreshold
        self.focalLongerThreshold = focalLongerThreshold
        self.focalWiderThreshold = focalWiderThreshold
        self.alignedSizeRange = alignedSizeRange
    }
}

public struct CompositionPlanner {
    public var config: CompositionPlannerConfig

    private struct State {
        var smoothed: NormRect?
        var seenFrames: Int = 0
        var missingFrames: Int = 0
        var horizontal: GuideDirection = .none
        var vertical: GuideDirection = .none
    }

    private var states: [String: State] = [:]

    public init(config: CompositionPlannerConfig = CompositionPlannerConfig()) {
        self.config = config
    }

    public mutating func reset() {
        states = [:]
    }

    /// Forget smoothing for one opportunity only (used when switching away/back).
    public mutating func resetOpportunity(_ id: String) {
        states.removeValue(forKey: id)
    }

    // MARK: Framing rule per opportunity kind

    public static func rule(for kind: OpportunityKind) -> CompositionRule {
        switch kind {
        case .architecture: return CompositionRule(targetHeightFraction: 0.58, centerX: 0.50, centerY: 0.50, ruleName: "Centered architecture")
        case .symmetry: return CompositionRule(targetHeightFraction: 0.62, centerX: 0.50, centerY: 0.50, ruleName: "Centered symmetry")
        case .geometric: return CompositionRule(targetHeightFraction: 0.58, centerX: 0.50, centerY: 0.50, ruleName: "Square geometry")
        case .leadingLines: return CompositionRule(targetHeightFraction: 0.52, centerX: 0.50, centerY: 0.46, ruleName: "Leading lines")
        case .portrait: return CompositionRule(targetHeightFraction: 0.62, centerX: 0.50, centerY: 0.48, ruleName: "Centered portrait")
        case .people: return CompositionRule(targetHeightFraction: 0.56, centerX: 0.50, centerY: 0.46, ruleName: "Layered people")
        case .street: return CompositionRule(targetHeightFraction: 0.56, centerX: 0.52, centerY: 0.46, ruleName: "Street frame")
        case .lighting: return CompositionRule(targetHeightFraction: 0.54, centerX: 0.50, centerY: 0.55, ruleName: "Upper-third lights")
        case .reflection: return CompositionRule(targetHeightFraction: 0.54, centerX: 0.50, centerY: 0.46, ruleName: "Reflection balance")
        case .landscape: return CompositionRule(targetHeightFraction: 0.50, centerX: 0.50, centerY: 0.48, ruleName: "Horizon depth")
        case .food: return CompositionRule(targetHeightFraction: 0.60, centerX: 0.50, centerY: 0.46, ruleName: "Food hero")
        case .animal: return CompositionRule(targetHeightFraction: 0.60, centerX: 0.50, centerY: 0.47, ruleName: "Eye-level subject")
        case .plant: return CompositionRule(targetHeightFraction: 0.55, centerX: 0.50, centerY: 0.48, ruleName: "Isolated subject")
        case .vehicle: return CompositionRule(targetHeightFraction: 0.55, centerX: 0.50, centerY: 0.46, ruleName: "Three-quarter vehicle")
        case .detail: return CompositionRule(targetHeightFraction: 0.58, centerX: 0.50, centerY: 0.50, ruleName: "Filled detail")
        case .night: return CompositionRule(targetHeightFraction: 0.54, centerX: 0.50, centerY: 0.48, ruleName: "Steady night frame")
        }
    }

    public static func targetBox(for kind: OpportunityKind, mode: PhotographyMode, aspect: Double) -> NormRect {
        let r = rule(for: kind)
        let a = max(0.30, min(aspect, 3.0))
        var h = r.targetHeightFraction
        if mode == .portrait && kind == .portrait { h = max(h, 0.64) }
        if mode == .architecture && kind == .architecture { h = max(h, 0.60) }
        let w = min(0.92, h / a)
        let x = min(max(r.centerX - w / 2, 0), max(0, 1 - w))
        let y = min(max(r.centerY - h / 2, 0), max(0, 1 - h))
        return NormRect(x: x, y: y, width: w, height: h)
    }

    // MARK: Per-frame update

    public mutating func update(opportunity: SceneOpportunity, subject: SceneSubject?, aspect: Double,
                                mode: PhotographyMode, horizonDegrees: Double?, stability: Double,
                                motionDelta: Double, frameIndex: Int) -> CompositionPlan {
        let target = Self.targetBox(for: opportunity.kind, mode: mode, aspect: aspect)
        let rule = Self.rule(for: opportunity.kind)
        var st = states[opportunity.id] ?? State()
        let horizonTol = mode.horizonToleranceDegrees

        guard let subject else {
            st.missingFrames += 1
            if st.missingFrames > config.releaseFrames { st = State() }
            states[opportunity.id] = st
            return CompositionPlan(opportunityID: opportunity.id, targetBox: target,
                                   instruction: "Hold steady — lining up the frame.",
                                   shortStatus: "Composing…", smoothedSubject: st.smoothed,
                                   ruleSummary: rule.ruleName, reliability: 0)
        }
        st.missingFrames = 0
        let incoming = subject.box.clamped()
        if let prev = st.smoothed,
           prev.iou(incoming) > 0.15 || hypot(prev.midX - incoming.midX, prev.midY - incoming.midY) < 0.25 {
            let a = clampD(config.smoothing, 0.05, 1.0)
            st.smoothed = NormRect(x: (1 - a) * prev.x + a * incoming.x,
                                   y: (1 - a) * prev.y + a * incoming.y,
                                   width: (1 - a) * prev.width + a * incoming.width,
                                   height: (1 - a) * prev.height + a * incoming.height).clamped()
            st.seenFrames += 1
        } else {
            st.smoothed = incoming
            st.seenFrames = 1
            st.horizontal = .none
            st.vertical = .none
        }
        let cur = st.smoothed ?? incoming
        let dx = cur.midX - target.midX
        let dy = cur.midY - target.midY
        let sizeRatio = max(cur.width / max(target.width, 0.0001), cur.height / max(target.height, 0.0001))

        let stableNeeded = opportunity.isDynamic ? 1 : config.minStableFrames
        let reliable = st.seenFrames >= config.minStableFrames
            && subject.stableFrames >= stableNeeded
            && motionDelta <= config.maxMotionDelta
            && subject.confidence >= config.minConfidence
            && subject.misses == 0

        if reliable {
            st.horizontal = axis(current: st.horizontal, offset: dx, positive: .right, negative: .left)
            st.vertical = axis(current: st.vertical, offset: dy, positive: .up, negative: .down)
        } else {
            st.horizontal = .none
            st.vertical = .none
        }
        states[opportunity.id] = st

        var distance: DistanceHint = .hold
        var focal: FocalHint = .keep
        var angle: AngleHint = .level
        if reliable {
            if sizeRatio < config.focalLongerThreshold {
                focal = .longer
            } else if sizeRatio < config.closerThreshold {
                distance = .closer
            } else if sizeRatio > config.focalWiderThreshold {
                focal = .wider
            } else if sizeRatio > config.fartherThreshold {
                distance = .farther
            }
            if let deg = horizonDegrees, abs(deg) > horizonTol {
                angle = deg > 0 ? .rotateLeft : .rotateRight
            }
        }

        let horizontal: GuideDirection = reliable ? st.horizontal : .none
        let vertical: GuideDirection? = (reliable && st.vertical != .none) ? st.vertical : nil

        let aligned = reliable
            && horizontal == .none
            && vertical == nil
            && distance == .hold
            && focal == .keep
            && angle == .level
            && abs(dx) <= config.alignedTolerance
            && abs(dy) <= config.alignedTolerance
            && sizeRatio >= config.alignedSizeRange.lowerBound
            && sizeRatio <= config.alignedSizeRange.upperBound

        var progress = 0.0
        if reliable {
            let xP = min(1, abs(dx) / 0.25)
            let yP = min(1, abs(dy) / 0.25)
            let sP = min(1, abs(sizeRatio - 1) / 0.60)
            let hP: Double = horizonDegrees.map { min(1, abs($0) / max(horizonTol * 2, 1)) } ?? 0
            progress = clampD(1 - (xP + yP + sP + hP) / 4, 0, 1)
            if aligned { progress = max(progress, 0.90) }
        }

        let instruction = Self.instruction(horizontal: horizontal, vertical: vertical,
                                           distance: distance, focal: focal, angle: angle,
                                           isAligned: aligned, target: target)
        let status = aligned ? (Self.isCentered(target) ? "Locked · Centered." : "Locked · Framed.") : "Composing…"
        return CompositionPlan(opportunityID: opportunity.id, targetBox: target,
                               horizontal: horizontal, vertical: vertical,
                               distance: distance, angle: angle, focal: focal,
                               alignmentProgress: progress, isAligned: aligned,
                               instruction: instruction, shortStatus: status,
                               smoothedSubject: cur, ruleSummary: rule.ruleName,
                               reliability: reliable ? clampD(Double(st.seenFrames) / Double(max(1, config.minStableFrames)), 0, 1) : 0)
    }

    private func axis(current: GuideDirection, offset: Double, positive: GuideDirection, negative: GuideDirection) -> GuideDirection {
        if abs(offset) >= config.showOffset {
            return offset > 0 ? positive : negative
        }
        if current != .none && abs(offset) >= config.hideOffset {
            return current
        }
        return .none
    }

    private static func isCentered(_ target: NormRect) -> Bool {
        abs(target.midX - 0.5) <= 0.03 && abs(target.midY - 0.5) <= 0.08
    }

    /// One instruction at a time, priority order, so directions never contradict each other.
    public static func instruction(horizontal: GuideDirection, vertical: GuideDirection?,
                                   distance: DistanceHint, focal: FocalHint, angle: AngleHint,
                                   isAligned: Bool, target: NormRect) -> String {
        let hWord: String? = {
            switch horizontal {
            case .left: return "left"
            case .right: return "right"
            default: return nil
            }
        }()
        let vWord: String? = {
            switch vertical {
            case .up: return "up"
            case .down: return "down"
            default: return nil
            }
        }()
        if let hWord, let vWord {
            return "Move phone \(hWord) and \(vWord)."
        }
        if let hWord { return "Move phone \(hWord)." }
        if let vWord { return "Move phone \(vWord)." }
        switch distance {
        case .closer: return "Step closer."
        case .farther: return "Step back."
        case .hold: break
        }
        switch focal {
        case .longer: return "Zoom in slightly."
        case .wider: return "Use a wider lens."
        case .keep: break
        }
        switch angle {
        case .rotateLeft: return "Rotate the phone left to level the frame."
        case .rotateRight: return "Rotate the phone right to level the frame."
        case .level: break
        }
        if isAligned {
            return isCentered(target) ? "Locked · Centered." : "Locked · Framed."
        }
        return "Hold steady — lining up the frame."
    }
}
