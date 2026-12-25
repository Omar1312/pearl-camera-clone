// Pure pixel math: exposure, contrast, sharpness, clutter, motion delta, scene signature.
// Operates on small RGBA8 buffers (the app renders an upright ~128 px copy of each frame).
import Foundation

public struct RGBABuffer: Equatable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public var isValid: Bool {
        width > 0 && height > 0 && pixels.count == width * height * 4
    }

    public static func solid(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) -> RGBABuffer {
        var px = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: px.count, by: 4) {
            px[i] = r
            px[i + 1] = g
            px[i + 2] = b
        }
        return RGBABuffer(width: width, height: height, pixels: px)
    }

    /// Fill a top-left-origin pixel region with a color (clamped to bounds).
    public mutating func fill(_ region: PixelRegion, r: UInt8, g: UInt8, b: UInt8) {
        guard isValid else { return }
        let c = region.clamped(width: width, height: height)
        guard c.width > 0, c.height > 0 else { return }
        var px = pixels
        for y in c.y..<(c.y + c.height) {
            for x in c.x..<(c.x + c.width) {
                let i = (y * width + x) * 4
                px[i] = r
                px[i + 1] = g
                px[i + 2] = b
            }
        }
        self = RGBABuffer(width: width, height: height, pixels: px)
    }
}

public struct LumaStats: Equatable {
    public var mean: Double
    public var stdDev: Double
    public var shadowClip: Double
    public var highlightClip: Double
    public var p10: Double
    public var p50: Double
    public var p90: Double

    public init(mean: Double, stdDev: Double, shadowClip: Double, highlightClip: Double,
                p10: Double, p50: Double, p90: Double) {
        self.mean = mean
        self.stdDev = stdDev
        self.shadowClip = shadowClip
        self.highlightClip = highlightClip
        self.p10 = p10
        self.p50 = p50
        self.p90 = p90
    }

    public static let empty = LumaStats(mean: 0, stdDev: 0, shadowClip: 0, highlightClip: 0, p10: 0, p50: 0, p90: 0)
}

public struct FrameMetrics: Equatable {
    public var whole: LumaStats
    public var subjectLuma: Double?
    public var backgroundLuma: Double?
    public var subjectCoverage: Double
    public var warmth: Double
    public var sharpness: Double
    public var frameDelta: Double
    public var edgeDensity: Double

    public init(whole: LumaStats, subjectLuma: Double?, backgroundLuma: Double?, subjectCoverage: Double,
                warmth: Double, sharpness: Double, frameDelta: Double, edgeDensity: Double) {
        self.whole = whole
        self.subjectLuma = subjectLuma
        self.backgroundLuma = backgroundLuma
        self.subjectCoverage = subjectCoverage
        self.warmth = warmth
        self.sharpness = sharpness
        self.frameDelta = frameDelta
        self.edgeDensity = edgeDensity
    }

    public static let empty = FrameMetrics(
        whole: .empty, subjectLuma: nil, backgroundLuma: nil, subjectCoverage: 0,
        warmth: 0, sharpness: 0, frameDelta: 0, edgeDensity: 0
    )
}

public enum FrameAnalyzer {

    @inline(__always)
    public static func luma(r: UInt8, g: UInt8, b: UInt8) -> Double {
        (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255.0
    }

    public static func analyze(current: RGBABuffer, previous: RGBABuffer?,
                               subjectBox: NormRect?, subjectPresent: Bool) -> FrameMetrics {
        guard current.isValid else { return .empty }
        let whole = stats(current, region: nil)
        var subjectLuma: Double?
        var backgroundLuma: Double?
        var coverage = 0.0

        if subjectPresent, let box = subjectBox, box.area > 0.0005 {
            let region = box.pixelRegion(width: current.width, height: current.height)
                .clamped(width: current.width, height: current.height)
            if region.width >= 2 && region.height >= 2 {
                let subj = stats(current, region: region)
                subjectLuma = subj.mean
                let total = Double(current.width * current.height)
                let covered = Double(region.width * region.height)
                coverage = covered / total
                let rest = max(total - covered, 1)
                backgroundLuma = min(1, max(0, (whole.mean * total - subj.mean * covered) / rest))
            }
        }

        let sharp = sharpness(current, region: nil)
        let delta = previous.map { meanAbsDiff(current, $0) } ?? 0
        let warm = warmth(current)
        let edges = edgeDensity(current, region: nil)

        return FrameMetrics(whole: whole, subjectLuma: subjectLuma, backgroundLuma: backgroundLuma,
                            subjectCoverage: coverage, warmth: warm, sharpness: sharp,
                            frameDelta: delta, edgeDensity: edges)
    }

    public static func stats(_ buffer: RGBABuffer, region: PixelRegion?) -> LumaStats {
        guard buffer.isValid else { return .empty }
        let area: PixelRegion
        if let region {
            area = region.clamped(width: buffer.width, height: buffer.height)
        } else {
            area = PixelRegion(x: 0, y: 0, width: buffer.width, height: buffer.height)
        }
        guard area.width > 0, area.height > 0 else { return .empty }

        var histogram = [Int](repeating: 0, count: 256)
        var sum = 0.0
        var sumSq = 0.0
        var shadows = 0
        var highlights = 0
        var count = 0
        let px = buffer.pixels
        let w = buffer.width

        for y in area.y..<(area.y + area.height) {
            let row = y * w
            for x in area.x..<(area.x + area.width) {
                let i = (row + x) * 4
                let l = luma(r: px[i], g: px[i + 1], b: px[i + 2])
                sum += l
                sumSq += l * l
                if l < 0.08 { shadows += 1 }
                if l > 0.94 { highlights += 1 }
                let bin = min(255, max(0, Int(l * 255.0)))
                histogram[bin] += 1
                count += 1
            }
        }
        guard count > 0 else { return .empty }
        let n = Double(count)
        let mean = sum / n
        let variance = max(0, sumSq / n - mean * mean)

        func percentile(_ p: Double) -> Double {
            let target = Int((p * n).rounded(.up))
            var running = 0
            for (bin, c) in histogram.enumerated() {
                running += c
                if running >= target { return Double(bin) / 255.0 }
            }
            return 1.0
        }

        return LumaStats(mean: mean, stdDev: sqrt(variance),
                         shadowClip: Double(shadows) / n, highlightClip: Double(highlights) / n,
                         p10: percentile(0.10), p50: percentile(0.50), p90: percentile(0.90))
    }

    /// Normalized sharpness from the variance of a 4-neighbour Laplacian of luma.
    /// 0 = flat or blurred, 1 = crisp texture/edges.
    public static func sharpness(_ buffer: RGBABuffer, region: PixelRegion?) -> Double {
        guard buffer.isValid, buffer.width >= 3, buffer.height >= 3 else { return 0 }
        let w = buffer.width
        let h = buffer.height
        let area: PixelRegion
        if let region {
            area = region.clamped(width: w, height: h)
        } else {
            area = PixelRegion(x: 0, y: 0, width: w, height: h)
        }
        guard area.width >= 3, area.height >= 3 else { return 0 }

        let x0 = max(1, area.x)
        let y0 = max(1, area.y)
        let x1 = min(w - 1, area.x + area.width)
        let y1 = min(h - 1, area.y + area.height)
        guard x1 > x0, y1 > y0 else { return 0 }

        let px = buffer.pixels
        @inline(__always) func L(_ x: Int, _ y: Int) -> Double {
            let i = (y * w + x) * 4
            return luma(r: px[i], g: px[i + 1], b: px[i + 2])
        }
        var sum = 0.0
        var sumSq = 0.0
        var n = 0.0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let c = L(x, y)
                let lap = 4 * c - L(x - 1, y) - L(x + 1, y) - L(x, y - 1) - L(x, y + 1)
                sum += lap
                sumSq += lap * lap
                n += 1
            }
        }
        guard n > 0 else { return 0 }
        let mean = sum / n
        let variance = max(0, sumSq / n - mean * mean)
        return min(1, max(0, sqrt(variance) / 0.10))
    }

    /// Mean absolute luma difference between two same-sized buffers, 0...1.
    public static func meanAbsDiff(_ a: RGBABuffer, _ b: RGBABuffer) -> Double {
        guard a.isValid, b.isValid, a.width == b.width, a.height == b.height else { return 0 }
        var sum = 0.0
        let n = a.width * a.height
        let pa = a.pixels, pb = b.pixels
        for i in 0..<n {
            let j = i * 4
            let la = luma(r: pa[j], g: pa[j + 1], b: pa[j + 2])
            let lb = luma(r: pb[j], g: pb[j + 1], b: pb[j + 2])
            sum += abs(la - lb)
        }
        return sum / Double(n)
    }

    /// Mean (R − B) over the frame, −1...1. Positive = warm cast.
    public static func warmth(_ buffer: RGBABuffer) -> Double {
        guard buffer.isValid else { return 0 }
        var sum = 0.0
        let n = buffer.width * buffer.height
        let px = buffer.pixels
        for i in 0..<n {
            let j = i * 4
            sum += (Double(px[j]) - Double(px[j + 2])) / 255.0
        }
        return max(-1, min(1, sum / Double(n)))
    }

    /// Fraction of pixels with a strong local gradient (texture/clutter cue), 0...1.
    public static func edgeDensity(_ buffer: RGBABuffer, region: PixelRegion?) -> Double {
        guard buffer.isValid, buffer.width >= 3, buffer.height >= 3 else { return 0 }
        let w = buffer.width
        let h = buffer.height
        let area: PixelRegion
        if let region {
            area = region.clamped(width: w, height: h)
        } else {
            area = PixelRegion(x: 0, y: 0, width: w, height: h)
        }
        let x0 = max(1, area.x)
        let y0 = max(1, area.y)
        let x1 = min(w - 1, area.x + area.width)
        let y1 = min(h - 1, area.y + area.height)
        guard x1 > x0, y1 > y0 else { return 0 }
        let px = buffer.pixels
        @inline(__always) func L(_ x: Int, _ y: Int) -> Double {
            let i = (y * w + x) * 4
            return luma(r: px[i], g: px[i + 1], b: px[i + 2])
        }
        var edges = 0
        var n = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let gx = abs(L(x + 1, y) - L(x - 1, y))
                let gy = abs(L(x, y + 1) - L(x, y - 1))
                if gx + gy > 0.12 { edges += 1 }
                n += 1
            }
        }
        return n > 0 ? Double(edges) / Double(n) : 0
    }
}

/// Compact luma thumbnail of a frame; distance drives remote-analysis gating and stale-feedback checks.
public struct SceneSignature: Equatable {
    public let cells: [Double]
    public let grid: Int

    public init(cells: [Double], grid: Int) {
        self.cells = cells
        self.grid = grid
    }

    public static func make(from buffer: RGBABuffer, grid: Int = 12) -> SceneSignature {
        let g = max(1, grid)
        guard buffer.isValid else {
            return SceneSignature(cells: [Double](repeating: 0, count: g * g), grid: g)
        }
        var sums = [Double](repeating: 0, count: g * g)
        var counts = [Int](repeating: 0, count: g * g)
        let w = buffer.width, h = buffer.height
        let px = buffer.pixels
        for y in 0..<h {
            let cy = min(g - 1, (y * g) / h)
            for x in 0..<w {
                let cx = min(g - 1, (x * g) / w)
                let i = (y * w + x) * 4
                let l = FrameAnalyzer.luma(r: px[i], g: px[i + 1], b: px[i + 2])
                sums[cy * g + cx] += l
                counts[cy * g + cx] += 1
            }
        }
        var cells = [Double](repeating: 0, count: g * g)
        for i in 0..<(g * g) where counts[i] > 0 {
            cells[i] = sums[i] / Double(counts[i])
        }
        return SceneSignature(cells: cells, grid: g)
    }

    public func distance(to other: SceneSignature) -> Double {
        guard cells.count == other.cells.count, !cells.isEmpty else { return 1 }
        var s = 0.0
        for i in 0..<cells.count { s += abs(cells[i] - other.cells[i]) }
        return s / Double(cells.count)
    }
}

/// Exponential stability estimate from frame-to-frame luma change. 1 = rock steady, 0 = shaking.
public struct StabilityMeter: Equatable {
    public private(set) var stability: Double
    public var maxDelta: Double
    public var alpha: Double

    public init(stability: Double = 0.5, maxDelta: Double = 0.12, alpha: Double = 0.35) {
        self.stability = stability
        self.maxDelta = maxDelta
        self.alpha = alpha
    }

    public mutating func reset() {
        stability = 0.5
    }

    public mutating func update(frameDelta: Double, sceneChanged: Bool) -> Double {
        let instantaneous = min(1, max(0, 1 - frameDelta / max(0.0001, maxDelta)))
        stability = min(1, max(0, (1 - alpha) * stability + alpha * instantaneous))
        if sceneChanged { stability = min(stability, 0.5) }
        return stability
    }
}

/// Throttles remote VLM calls: only on meaningful scene change, mode change, or stale refresh,
/// with exponential backoff after failures. Identical frames never trigger a request.
public struct SceneChangeDetector: Equatable {
    public var changeThreshold: Double
    public var minInterval: TimeInterval
    public var refreshInterval: TimeInterval
    public var baseBackoff: TimeInterval
    public var maxBackoff: TimeInterval

    private var lastRequestSignature: SceneSignature?
    private var lastRequestMode: PhotographyMode?
    private var lastRequestTime: TimeInterval = -Double.infinity
    private var lastFailureTime: TimeInterval = -Double.infinity
    private var consecutiveFailures: Int = 0

    public init(changeThreshold: Double = 0.10, minInterval: TimeInterval = 2.5,
                refreshInterval: TimeInterval = 5.0, baseBackoff: TimeInterval = 6.0,
                maxBackoff: TimeInterval = 30.0) {
        self.changeThreshold = changeThreshold
        self.minInterval = minInterval
        self.refreshInterval = refreshInterval
        self.baseBackoff = baseBackoff
        self.maxBackoff = maxBackoff
    }

    public mutating func reset() {
        lastRequestSignature = nil
        lastRequestMode = nil
        lastRequestTime = -Double.infinity
        lastFailureTime = -Double.infinity
        consecutiveFailures = 0
    }

    /// Called when an in-flight request is cancelled because the scene moved on; the next frame may re-request.
    public mutating func noteCancelled() {
        lastRequestSignature = nil
        lastRequestMode = nil
        lastRequestTime = -Double.infinity
    }

    public func backoff(forFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        let value = baseBackoff * pow(2.0, Double(failures - 1))
        return min(maxBackoff, value)
    }

    public func isInBackoff(now: TimeInterval) -> Bool {
        guard consecutiveFailures > 0 else { return false }
        return now - lastFailureTime < backoff(forFailures: consecutiveFailures)
    }

    public func shouldRequest(signature: SceneSignature, mode: PhotographyMode, now: TimeInterval,
                              hasFreshAnalysis: Bool, sceneChangedBySubject: Bool) -> Bool {
        if isInBackoff(now: now) { return false }
        guard let lastSig = lastRequestSignature, let lastMode = lastRequestMode else { return true }

        if lastMode != mode {
            return now - lastRequestTime >= 0.4
        }
        if sceneChangedBySubject && now - lastRequestTime >= 0.8 {
            return true
        }
        if signature.distance(to: lastSig) >= changeThreshold && now - lastRequestTime >= minInterval {
            return true
        }
        if !hasFreshAnalysis && now - lastRequestTime >= refreshInterval {
            return true
        }
        return false
    }

    public mutating func markRequested(signature: SceneSignature, mode: PhotographyMode, at now: TimeInterval) {
        lastRequestSignature = signature
        lastRequestMode = mode
        lastRequestTime = now
    }

    public mutating func markSucceeded() {
        consecutiveFailures = 0
        lastFailureTime = -Double.infinity
    }

    public mutating func markFailed(at now: TimeInterval) {
        consecutiveFailures += 1
        lastFailureTime = now
    }
}
