// White frames, hand-lettered captions, film date stamp and EXIF print — drawn over a rendered photo.
import UIKit

enum FrameRenderer {
    static let paper = UIColor(red: 0.985, green: 0.98, blue: 0.965, alpha: 1)

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yy MM dd"
        return f
    }()

    static func compose(photo: UIImage, style: FrameStyle, capture: CaptureInfo, date: Date) -> UIImage {
        let w = photo.size.width, h = photo.size.height
        guard w > 0, h > 0 else { return photo }
        let unit = w

        var margin: CGFloat = 0
        var bottomBand: CGFloat = 0
        var canvas = CGSize(width: w, height: h)

        switch style.frameID {
        case "thin":
            margin = unit * 0.022
            canvas = CGSize(width: w + 2 * margin, height: h + 2 * margin)
        case "medium":
            margin = unit * 0.05
            canvas = CGSize(width: w + 2 * margin, height: h + 2 * margin)
        case "instant":
            margin = unit * 0.055
            bottomBand = unit * 0.24
            canvas = CGSize(width: w + 2 * margin, height: h + margin + bottomBand)
        case "square":
            margin = unit * 0.055
            let side = max(w + 2 * margin, h + 2 * margin + unit * 0.12)
            canvas = CGSize(width: side, height: side)
            bottomBand = canvas.height - margin - h
        default:
            break
        }

        let photoRect: CGRect
        if style.frameID == "square" {
            photoRect = CGRect(x: (canvas.width - w) / 2, y: margin, width: w, height: h)
        } else {
            photoRect = CGRect(x: margin, y: margin, width: w, height: h)
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = style.frameID != "none"
        let renderer = UIGraphicsImageRenderer(size: canvas, format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext

            if style.frameID != "none" {
                paper.setFill()
                cg.fill(CGRect(origin: .zero, size: canvas))
            }
            photo.draw(in: photoRect)

            // EXIF strip when there is a bottom band
            if style.exifStamp && bottomBand > 40 {
                let exif = exifLine(capture)
                if !exif.isEmpty {
                    let font = UIFont.monospacedSystemFont(ofSize: max(10, bottomBand * 0.085), weight: .medium)
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: UIColor(white: 0.35, alpha: 1),
                    ]
                    let s = NSAttributedString(string: exif, attributes: attrs)
                    let size = s.size()
                    let y = photoRect.maxY + (bottomBand - size.height) * 0.78
                    s.draw(at: CGPoint(x: (canvas.width - size.width) / 2, y: y))
                }
            }

            // Caption: hand-lettered style in the bottom band
            if style.frameID != "none" && bottomBand > 40 && !style.caption.isEmpty {
                let capFont = UIFont(name: "Noteworthy-Bold", size: max(14, bottomBand * 0.30))
                    ?? UIFont.roundedSystem(size: max(14, bottomBand * 0.28), weight: .semibold)
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: capFont,
                    .foregroundColor: UIColor(white: 0.12, alpha: 1),
                    .paragraphStyle: para,
                ]
                let cap = NSAttributedString(string: style.caption, attributes: attrs)
                let bandTop = photoRect.maxY
                let capH = cap.size().height
                let y = bandTop + max(4, (bottomBand - capH) * 0.28)
                cap.draw(in: CGRect(x: margin, y: y, width: canvas.width - 2 * margin, height: capH + 4))
            }

            // Date stamp over the photo, bottom-right, glowing orange
            if style.dateStamp {
                let text = dateFormatter.string(from: date)
                let fontSize = max(12, photoRect.height * 0.036)
                let font = UIFont(name: "Menlo-Bold", size: fontSize)
                    ?? UIFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: UIColor(red: 1.0, green: 0.56, blue: 0.16, alpha: 0.95),
                ]
                let s = NSAttributedString(string: text, attributes: attrs)
                let size = s.size()
                let pad = photoRect.width * 0.025
                let origin = CGPoint(x: photoRect.maxX - size.width - pad, y: photoRect.maxY - size.height - pad * 0.9)
                cg.saveGState()
                cg.setShadow(offset: .zero, blur: fontSize * 0.6,
                             color: UIColor(red: 1.0, green: 0.5, blue: 0.1, alpha: 0.8).cgColor)
                s.draw(at: origin)
                cg.restoreGState()
            }

            // EXIF when there is no frame band: translucent strip at the bottom of the photo
            if style.exifStamp && style.frameID == "none" {
                let exif = exifLine(capture)
                if !exif.isEmpty {
                    let stripH = max(22, h * 0.055)
                    let strip = CGRect(x: 0, y: h - stripH, width: w, height: stripH)
                    cg.setFillColor(UIColor(white: 0, alpha: 0.38).cgColor)
                    cg.fill(strip)
                    let font = UIFont.monospacedSystemFont(ofSize: stripH * 0.48, weight: .medium)
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: UIColor.white.withAlphaComponent(0.92),
                    ]
                    let s = NSAttributedString(string: exif, attributes: attrs)
                    let size = s.size()
                    s.draw(at: CGPoint(x: (w - size.width) / 2, y: h - stripH + (stripH - size.height) / 2))
                }
            }
        }
    }

    private static func exifLine(_ c: CaptureInfo) -> String {
        [c.shutter, c.aperture, c.iso, c.camera].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

private extension UIFont {
    static func roundedSystem(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let d = base.fontDescriptor.withDesign(.rounded) {
            return UIFont(descriptor: d, size: size)
        }
        return base
    }
}
