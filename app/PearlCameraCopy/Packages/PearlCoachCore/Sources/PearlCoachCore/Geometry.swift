// Normalized geometry helpers shared by the coach pipeline.
// Vision boxes are normalized [0,1], origin bottom-left (y-up) in the upright oriented image.
import Foundation
import CoreGraphics

public struct NormRect: Equatable, Hashable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var area: Double { max(0, width) * max(0, height) }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public static func from(_ rect: CGRect) -> NormRect {
        NormRect(x: Double(rect.origin.x), y: Double(rect.origin.y),
                 width: Double(rect.size.width), height: Double(rect.size.height))
    }

    public func clamped() -> NormRect {
        let x0 = min(max(minX, 0), 1)
        let y0 = min(max(minY, 0), 1)
        let x1 = min(max(maxX, 0), 1)
        let y1 = min(max(maxY, 0), 1)
        return NormRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    public func intersectionArea(_ other: NormRect) -> Double {
        let w = min(maxX, other.maxX) - max(minX, other.minX)
        let h = min(maxY, other.maxY) - max(minY, other.minY)
        guard w > 0, h > 0 else { return 0 }
        return w * h
    }

    public func iou(_ other: NormRect) -> Double {
        let inter = intersectionArea(other)
        guard inter > 0 else { return 0 }
        let union = area + other.area - inter
        return union > 0 ? inter / union : 0
    }

    /// Pixel region in a top-left-origin bitmap of the given size (Vision y-up → bitmap y-down).
    public func pixelRegion(width: Int, height: Int) -> PixelRegion {
        let px = Int((minX * Double(width)).rounded(.down))
        let py = Int(((1 - maxY) * Double(height)).rounded(.down))
        let pw = Int((self.width * Double(width)).rounded())
        let ph = Int((self.height * Double(height)).rounded())
        return PixelRegion(x: max(0, px), y: max(0, py), width: max(0, pw), height: max(0, ph))
    }
}

/// Pixel-space region, top-left origin.
public struct PixelRegion: Equatable, Hashable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func clamped(width w: Int, height h: Int) -> PixelRegion {
        let x0 = min(max(x, 0), w)
        let y0 = min(max(y, 0), h)
        let x1 = min(max(x + width, 0), w)
        let y1 = min(max(y + height, 0), h)
        return PixelRegion(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
}

public enum CoordinateMapper {
    /// Vision normalized box (upright, y-up, already in the orientation handed to Vision)
    /// → metadata-output rect (normalized, y-down) for `AVCaptureVideoPreviewLayer.layerRectConverted`.
    ///
    /// For a mirrored front-camera preview, Vision is given `.leftMirrored`, so its boxes live in
    /// mirrored-image space while the preview connection expects sensor-space metadata: flip x back.
    public static func metadataRect(fromVision box: NormRect, isMirrored: Bool) -> NormRect {
        let y = 1 - box.maxY
        if isMirrored {
            return NormRect(x: 1 - box.maxX, y: y, width: box.width, height: box.height)
        }
        return NormRect(x: box.minX, y: y, width: box.width, height: box.height)
    }

    /// Direction the user should move the phone so the subject travels toward the target.
    /// Works in screen space: subject right of target → move phone right (subject slides left).
    public static func direction(dx: Double, dy: Double, showThreshold: Double) -> GuideDirection {
        if abs(dx) < showThreshold && abs(dy) < showThreshold { return .none }
        if abs(dx) >= abs(dy) {
            return dx > 0 ? .right : .left
        }
        return dy > 0 ? .up : .down
    }

    public static func verticalDirection(dy: Double, showThreshold: Double) -> GuideDirection? {
        guard abs(dy) >= showThreshold else { return nil }
        return dy > 0 ? .up : .down
    }
}
