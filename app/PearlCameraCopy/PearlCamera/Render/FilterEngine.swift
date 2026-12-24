// Core Image pipeline: original image + Shot recipe → rendered UIImage.
// Also: auto-balance (mean RGB → exposure/warmth) and DNG loading via CIRAWFilter.
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

extension UIImage.Orientation {
    var cgOrientation: CGImagePropertyOrientation {
        switch self {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
}

final class FilterEngine {
    static let shared = FilterEngine()
    private let context = CIContext()

    // MARK: Load

    func loadCIImage(from url: URL) -> CIImage? {
        if url.pathExtension.lowercased() == "dng" {
            guard let raw = CIRAWFilter(imageURL: url) else { return nil }
            return raw.outputImage
        }
        guard let data = try? Data(contentsOf: url), let ui = UIImage(data: data) else { return nil }
        guard let base = CIImage(image: ui) else { return nil }
        return base.oriented(forExifOrientation: Int32(ui.imageOrientation.cgOrientation.rawValue))
    }

    // MARK: Process (filter + adjustments)

    func process(_ input: CIImage, shot: Shot) -> CIImage {
        let preset = FilterPreset.preset(shot.filterID)
        let s = max(0, min(1, shot.filterStrength))
        let adj = shot.adjustments
        var img = input
        let extent = input.extent

        // exposure: preset EV bias (×strength) + user slider (±2 EV)
        let ev = preset.exposure * s + adj.exposure * 2.0
        if abs(ev) > 0.001 {
            img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: ev])
        }

        // warmth: remap neutral 6500K toward lower (= warmer) or higher (= cooler) target
        let w = preset.warmth * s + adj.warmth
        if abs(w) > 0.001 {
            img = img.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - w * 1800, y: 0),
            ])
        }

        // contrast / saturation
        let contrast = max(0.3, 1 + (preset.contrast - 1) * s + adj.contrast * 0.6)
        let baseSat: Double = preset.monochrome ? 0 : preset.saturation
        let saturation = max(0, (1 - s) + baseSat * s + adj.saturation * 0.8)
        img = img.applyingFilter("CIColorControls", parameters: [
            kCIInputContrastKey: contrast,
            kCIInputSaturationKey: saturation,
            kCIInputBrightnessKey: 0,
        ])

        // fade: lift the shadows with a tone curve
        let fade = min(1, preset.fade * s + adj.fade)
        if fade > 0.001 {
            let lift = fade * 0.12
            let curve = CIFilter.toneCurve()
            curve.inputImage = img
            curve.point0 = CGPoint(x: 0, y: lift)
            curve.point1 = CGPoint(x: 0.25, y: 0.25 + lift * 0.4)
            curve.point2 = CGPoint(x: 0.5, y: 0.5)
            curve.point3 = CGPoint(x: 0.75, y: 0.75)
            curve.point4 = CGPoint(x: 1, y: 1)
            if let out = curve.outputImage { img = out }
        }

        // grain: random noise → mono, compressed toward 0.5 by amount, soft-light over image
        let grain = min(1, preset.grain * s + adj.grain)
        if grain > 0.001 {
            if let noise = CIFilter.randomGenerator().outputImage {
                let k = CGFloat(grain) * 0.333
                let b = 0.5 * (1 - CGFloat(grain))
                let mono = noise.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: k, y: k, z: k, w: 0),
                    "inputGVector": CIVector(x: k, y: k, z: k, w: 0),
                    "inputBVector": CIVector(x: k, y: k, z: k, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputBiasVector": CIVector(x: b, y: b, z: b, w: 0),
                ])
                let cropped = mono.cropped(to: extent)
                img = img.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: cropped])
            }
        }

        // vignette
        let vig = min(1, preset.vignette * s + adj.vignette)
        if vig > 0.001 {
            img = img.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: vig * 1.5, kCIInputRadiusKey: 1.6,
            ])
        }

        // sharpness
        if adj.sharpness > 0.001 {
            img = img.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: adj.sharpness])
        }

        // sepia
        let sep = preset.sepia * s
        if sep > 0.001 {
            img = img.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: sep])
        }

        return img.cropped(to: extent)
    }

    // MARK: Render

    func uiImage(from ci: CIImage, maxDimension: CGFloat? = nil) -> UIImage? {
        var image = ci
        if let maxDim = maxDimension {
            let m = max(ci.extent.width, ci.extent.height)
            if m > maxDim, m > 0 {
                let scale = maxDim / m
                image = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }
        let rect = image.extent.integral
        guard rect.width > 0, rect.height > 0, let cg = context.createCGImage(image, from: rect) else { return nil }
        return UIImage(cgImage: cg)
    }

    func render(shot: Shot, originalURL: URL, maxDimension: CGFloat? = nil) -> UIImage? {
        guard let base = loadCIImage(from: originalURL) else { return nil }
        return uiImage(from: process(base, shot: shot), maxDimension: maxDimension)
    }

    // MARK: Auto balance

    func meanColor(_ image: CIImage) -> SIMD4<Float>? {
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

    /// One-tap balance: push mean luminance toward 0.5 and remove red/blue cast.
    func autoAdjustments(originalURL: URL) -> Adjustments {
        guard let base = loadCIImage(from: originalURL), let mean = meanColor(base) else { return Adjustments() }
        var a = Adjustments()
        let luma = 0.2126 * mean.x + 0.7152 * mean.y + 0.0722 * mean.z
        if luma > 0.01 {
            let ev = log2(0.5 / luma) * 0.6
            a.exposure = Double(max(-1, min(1, ev / 2.0)))
        }
        let cast = Double(mean.x - mean.z)
        a.warmth = max(-1, min(1, -cast * 2.0))
        a.saturation = 0.05
        a.contrast = 0.05
        return a
    }
}
