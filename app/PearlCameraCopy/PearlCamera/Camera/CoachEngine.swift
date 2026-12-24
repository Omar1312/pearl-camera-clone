// On-device coach: Apple Vision replaces Pearl's cloud (Claude) scan.
// Same loop: find subject → propose frame box → guide direction → lock → tip.
import Foundation
import Vision
import CoreImage
import CoreVideo

struct CoachState: Equatable {
    enum Phase: Equatable { case idle, scanning, guiding, locked }
    enum Guide: Equatable { case none, left, right, up, down }

    var phase: Phase = .idle
    var subjectBox: CGRect = .zero      // normalized, origin bottom-left (Vision space)
    var targetBox: CGRect = .zero       // normalized, origin bottom-left
    var guide: Guide = .none
    var closer: Bool = false
    var subjectName: String = ""
    var message: String = ""
    var tip: String = ""

    static let idle = CoachState()
}

final class CoachEngine {
    private let context = CIContext()
    private let centerTol: CGFloat = 0.075
    private let unlockTol: CGFloat = 0.16
    private let lockFrames = 4
    private let minSizeRatio: CGFloat = 0.55

    private var stableCount = 0
    private var locked = false
    private var lastClassify: CFAbsoluteTime = 0
    private var lastClassifyName = ""

    func reset() {
        stableCount = 0
        locked = false
        lastClassifyName = ""
    }

    // MARK: Analyze one video frame

    func analyze(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> CoachState {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        let facesReq = VNDetectFaceRectanglesRequest()
        let attentionReq = VNGenerateAttentionBasedSaliencyImageRequest()
        let objectReq = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? handler.perform([facesReq])
        try? handler.perform([attentionReq])
        try? handler.perform([objectReq])

        // Upright frame size (what the user sees)
        let bw = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let bh = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        let upright: CGSize
        switch orientation {
        case .left, .right, .leftMirrored, .rightMirrored: upright = CGSize(width: bh, height: bw)
        default: upright = CGSize(width: bw, height: bh)
        }

        // 1) Pick the subject: biggest face → attention salient → objectness salient
        var subject: CGRect?
        var name = "subject"

        if let faces = facesReq.results, !faces.isEmpty {
            if let best = faces.max(by: { area($0.boundingBox) < area($1.boundingBox) }) {
                subject = best.boundingBox
                name = "person"
            }
        }
        if subject == nil, let objs = attentionReq.results?.first?.salientObjects,
           let best = objs.max(by: { area($0.boundingBox) < area($1.boundingBox) }) {
            subject = best.boundingBox
        }
        if subject == nil, let objs = objectReq.results?.first?.salientObjects,
           let best = objs.max(by: { area($0.boundingBox) < area($1.boundingBox) }) {
            subject = best.boundingBox
        }

        guard let subjectBox = subject, subjectBox.width > 0.02, subjectBox.height > 0.02 else {
            return CoachState(phase: .scanning, message: "Scanning…")
        }

        // 2) Target box: centered, physically square, ~62% of frame height
        let target = targetRect(upright: upright)

        // 3) Offsets (Vision y-up). Positive dx = subject right of target → move phone right.
        let dx = subjectBox.midX - target.midX
        let dy = subjectBox.midY - target.midY
        let centered = abs(dx) < centerTol && abs(dy) < centerTol
        let sizeRatio = max(subjectBox.width / max(target.width, 0.0001),
                            subjectBox.height / max(target.height, 0.0001))
        let inPlace = centered && sizeRatio >= minSizeRatio

        // 4) Lock state machine
        if !locked {
            if inPlace {
                stableCount += 1
                if stableCount >= lockFrames { locked = true }
            } else {
                stableCount = 0
            }
        } else {
            if abs(dx) > unlockTol || abs(dy) > unlockTol || sizeRatio < 0.3 {
                locked = false
                stableCount = 0
            }
        }

        // 5) Guidance
        var guide: CoachState.Guide = .none
        var parts: [String] = []
        if abs(dx) >= centerTol {
            if dx < 0 { guide = .left; parts.append("left") } else { guide = .right; parts.append("right") }
        }
        if abs(dy) >= centerTol {
            if dy < 0 {
                if guide == .none { guide = .down }
                parts.append("down")
            } else {
                if guide == .none { guide = .up }
                parts.append("up")
            }
        }
        let closer = sizeRatio < minSizeRatio

        // 6) Name the subject on lock (classifier on a throttle — it is the expensive request)
        if locked && CFAbsoluteTimeGetCurrent() - lastClassify > 1.2 {
            lastClassify = CFAbsoluteTimeGetCurrent()
            let classifyReq = VNClassifyImageRequest()
            try? handler.perform([classifyReq])
            if let top = classifyReq.results?.first, top.confidence >= 0.35 {
                lastClassifyName = top.identifier.replacingOccurrences(of: "_", with: " ")
            }
        }
        if locked && !lastClassifyName.isEmpty { name = lastClassifyName }

        // 7) Message + tip
        var state = CoachState()
        state.subjectBox = subjectBox
        state.targetBox = target
        state.guide = guide
        state.closer = closer
        state.subjectName = locked ? name : ""

        if locked {
            state.phase = .locked
            state.message = "Shot is right — hold still"
            state.tip = makeTip(pixelBuffer: pixelBuffer, orientation: orientation, subject: subjectBox, upright: upright)
        } else {
            state.phase = .guiding
            if parts.isEmpty {
                state.message = closer ? "Step closer" : "Almost…"
            } else {
                state.message = "Move phone " + parts.joined(separator: " & ")
            }
            if closer && !parts.isEmpty { state.message += " · closer" }
        }
        return state
    }

    // MARK: Helpers

    private func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    /// Centered, physically square target frame inside the upright image.
    private func targetRect(upright: CGSize) -> CGRect {
        let aspect = upright.width / max(upright.height, 1)   // portrait: < 1
        let sidePx = min(0.62 * upright.height, 0.82 * upright.width)
        let normW = sidePx / upright.width
        let normH = sidePx / upright.height
        let _ = aspect
        return CGRect(x: 0.5 - normW / 2, y: 0.5 - normH / 2, width: normW, height: normH)
    }

    private func meanColor(_ image: CIImage) -> SIMD4<Float>? {
        let f = CIFilter.areaAverage()
        f.inputImage = image
        f.extent = image.extent
        guard let out = f.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        px.withUnsafeMutableBytes { buf in
            context.render(out, toBitmap: buf.baseAddress!, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        return SIMD4(Float(px[0]) / 255, Float(px[1]) / 255, Float(px[2]) / 255, Float(px[3]) / 255)
    }

    private func luma(_ c: SIMD4<Float>) -> Float {
        0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
    }

    private func makeTip(pixelBuffer: CVPixelBuffer,
                         orientation: CGImagePropertyOrientation,
                         subject: CGRect,
                         upright: CGSize) -> String {
        let ci = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        guard let whole = meanColor(ci) else { return "Hold steady and take the shot." }
        let wholeL = luma(whole)

        var subjectL: Float = wholeL
        var bgL = wholeL
        let W = ci.extent.width, H = ci.extent.height
        let subjRect = CGRect(x: subject.minX * W, y: subject.minY * H,
                              width: subject.width * W, height: subject.height * H).intersection(ci.extent)
        if !subjRect.isEmpty, let sm = meanColor(ci.cropped(to: subjRect)) {
            subjectL = luma(sm)
            let sa = subjRect.width * subjRect.height
            let total = ci.extent.width * ci.extent.height
            let rest = max(total - sa, 1)
            let restSum = wholeL * Float(total) - subjectL * Float(sa)
            bgL = restSum / Float(rest)
        }

        if bgL - subjectL > 0.28 && bgL > 0.5 {
            return "Backlit — turn so the light falls on the subject."
        }
        if wholeL < 0.22 {
            return "Low light — hold steady, or try the ring light on selfies."
        }
        if wholeL > 0.85 {
            return "Bright light — watch the highlights."
        }
        if wholeL < 0.38 {
            return "Soft light — nice for skin tones. Take the shot."
        }
        return "Good light — the moment is now. Take the shot."
    }
}
