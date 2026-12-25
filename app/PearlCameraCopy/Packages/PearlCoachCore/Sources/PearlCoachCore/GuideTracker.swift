// Real-time framing guidance: smoothed subject box, hysteresis, reliability gating.
// Arrows are only reported when tracking is stable and camera motion is low.
import Foundation

public enum GuideDirection: String, Codable, Equatable {
    case none, left, right, up, down
}

public struct GuideConfig: Equatable {
    public var showOffset: Double = 0.065
    public var hideOffset: Double = 0.035
    public var minStableFrames: Int = 3
    public var maxMotionDelta: Double = 0.055
    public var smoothing: Double = 0.35
    public var releaseFrames: Int = 4
    public var minConfidence: Double = 0.5
    public var closerThreshold: Double = 0.55

    public init(showOffset: Double = 0.065, hideOffset: Double = 0.035, minStableFrames: Int = 3,
                maxMotionDelta: Double = 0.055, smoothing: Double = 0.35, releaseFrames: Int = 4,
                minConfidence: Double = 0.5, closerThreshold: Double = 0.55) {
        self.showOffset = showOffset
        self.hideOffset = hideOffset
        self.minStableFrames = minStableFrames
        self.maxMotionDelta = maxMotionDelta
        self.smoothing = smoothing
        self.releaseFrames = releaseFrames
        self.minConfidence = minConfidence
        self.closerThreshold = closerThreshold
    }
}

public struct GuideOutput: Equatable {
    public var guide: GuideDirection
    public var vertical: GuideDirection?
    public var reliable: Bool
    public var closer: Bool
    public var smoothedSubject: NormRect?
    public var targetBox: NormRect
    public var offsetX: Double
    public var offsetY: Double
    public var sizeRatio: Double
    public var confidence: Double

    public static func empty(target: NormRect) -> GuideOutput {
        GuideOutput(guide: .none, vertical: nil, reliable: false, closer: false, smoothedSubject: nil,
                    targetBox: target, offsetX: 0, offsetY: 0, sizeRatio: 0, confidence: 0)
    }
}

public struct GuideTracker {
    public var config: GuideConfig
    private var smoothed: NormRect?
    private var missingFrames = 0
    private var seenFrames = 0
    private var currentHorizontal: GuideDirection = .none
    private var currentVertical: GuideDirection = .none

    public init(config: GuideConfig = GuideConfig()) {
        self.config = config
    }

    public mutating func reset() {
        smoothed = nil
        missingFrames = 0
        seenFrames = 0
        currentHorizontal = .none
        currentVertical = .none
    }

    public mutating func update(subject: NormRect?, target: NormRect, stableFrames: Int,
                                motionDelta: Double, subjectConfidence: Double,
                                minSizeRatio: Double = 0.55) -> GuideOutput {
        guard let subject else {
            missingFrames += 1
            if missingFrames > config.releaseFrames {
                smoothed = nil
                seenFrames = 0
                currentHorizontal = .none
                currentVertical = .none
            }
            return GuideOutput(guide: .none, vertical: nil, reliable: false, closer: false,
                               smoothedSubject: smoothed, targetBox: target,
                               offsetX: 0, offsetY: 0, sizeRatio: 0, confidence: 0)
        }
        missingFrames = 0
        let incoming = subject.clamped()

        if let prev = smoothed, prev.iou(incoming) > 0.15 || hypot(prev.midX - incoming.midX, prev.midY - incoming.midY) < 0.25 {
            let a = clampD(config.smoothing, 0.05, 1.0)
            smoothed = NormRect(x: (1 - a) * prev.x + a * incoming.x,
                                y: (1 - a) * prev.y + a * incoming.y,
                                width: (1 - a) * prev.width + a * incoming.width,
                                height: (1 - a) * prev.height + a * incoming.height)
            seenFrames += 1
        } else {
            smoothed = incoming
            seenFrames = 1
            currentHorizontal = .none
            currentVertical = .none
        }

        let cur = smoothed ?? incoming
        let dx = cur.midX - target.midX
        let dy = cur.midY - target.midY
        let sizeRatio = max(cur.width / max(target.width, 0.0001), cur.height / max(target.height, 0.0001))

        let reliable = seenFrames >= config.minStableFrames
            && stableFrames >= config.minStableFrames
            && motionDelta <= config.maxMotionDelta
            && subjectConfidence >= config.minConfidence

        if reliable {
            currentHorizontal = axis(current: currentHorizontal, offset: dx, positive: .right, negative: .left)
            currentVertical = axis(current: currentVertical, offset: dy, positive: .up, negative: .down)
        } else {
            currentHorizontal = .none
            currentVertical = .none
        }

        let guide: GuideDirection = reliable ? currentHorizontal : .none
        let vertical: GuideDirection? = (reliable && currentVertical != .none) ? currentVertical : nil
        let closer = reliable && sizeRatio < minSizeRatio
        let frameProgress = min(1, Double(seenFrames) / Double(max(1, config.minStableFrames)))
        let confidence = reliable ? clampD(subjectConfidence * frameProgress, 0, 1) : 0

        return GuideOutput(guide: guide, vertical: vertical, reliable: reliable, closer: closer,
                           smoothedSubject: smoothed, targetBox: target, offsetX: dx, offsetY: dy,
                           sizeRatio: sizeRatio, confidence: confidence)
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
}
