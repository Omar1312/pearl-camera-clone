// Live preview layer + coach overlays.
// Legacy (v2) overlays: target frame, guide arrows, ring light.
// v3 overlays: opportunity labels with confidence, selected-subject highlight,
// dashed target frame with corner brackets, directional arrows, green aligned state.
import SwiftUI
import AVFoundation
import UIKit
import PearlCoachCore

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let coachState: CoachState
    let sessionState: CoachSessionState?
    let ringLight: Bool

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.apply(coach: coachState, session: sessionState, ringLight: ringLight)
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    // Legacy layers
    private let coachLayer = CAShapeLayer()
    private let arrowLayer = CAShapeLayer()
    // v3 layers
    private let v3HighlightLayer = CAShapeLayer()
    private let v3FrameLayer = CAShapeLayer()
    private let v3BracketLayer = CAShapeLayer()
    private let v3ArrowLayer = CAShapeLayer()
    private let v3LabelLayer = CALayer()
    // Ring light
    private let ringLayer = CALayer()

    private var currentCoach: CoachState = .idle
    private var currentSession: CoachSessionState?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black

        v3HighlightLayer.fillColor = UIColor.systemYellow.withAlphaComponent(0.08).cgColor
        v3HighlightLayer.strokeColor = UIColor.systemYellow.cgColor
        v3HighlightLayer.lineWidth = 2
        v3HighlightLayer.lineJoin = .round
        layer.addSublayer(v3HighlightLayer)

        v3FrameLayer.fillColor = UIColor.clear.cgColor
        v3FrameLayer.lineWidth = 2.5
        v3FrameLayer.lineJoin = .round
        layer.addSublayer(v3FrameLayer)

        v3BracketLayer.fillColor = UIColor.clear.cgColor
        v3BracketLayer.lineWidth = 3
        v3BracketLayer.lineCap = .round
        v3BracketLayer.lineJoin = .round
        layer.addSublayer(v3BracketLayer)

        v3ArrowLayer.fillColor = UIColor.clear.cgColor
        v3ArrowLayer.lineWidth = 5
        v3ArrowLayer.lineCap = .round
        v3ArrowLayer.lineJoin = .round
        layer.addSublayer(v3ArrowLayer)

        v3LabelLayer.masksToBounds = false
        layer.addSublayer(v3LabelLayer)

        coachLayer.fillColor = UIColor.clear.cgColor
        coachLayer.lineWidth = 2.5
        coachLayer.lineJoin = .round
        layer.addSublayer(coachLayer)

        arrowLayer.fillColor = UIColor.clear.cgColor
        arrowLayer.lineWidth = 5
        arrowLayer.lineCap = .round
        arrowLayer.lineJoin = .round
        layer.addSublayer(arrowLayer)

        ringLayer.backgroundColor = UIColor.clear.cgColor
        ringLayer.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
        ringLayer.borderWidth = 24
        ringLayer.shadowColor = UIColor.white.cgColor
        ringLayer.shadowOpacity = 0.95
        ringLayer.shadowRadius = 36
        ringLayer.shadowOffset = .zero
        ringLayer.isHidden = true
        layer.addSublayer(ringLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        for sub in [coachLayer, arrowLayer, v3HighlightLayer, v3FrameLayer, v3BracketLayer,
                    v3ArrowLayer, v3LabelLayer, ringLayer] {
            sub.frame = bounds
        }
        if let conn = previewLayer.connection, conn.isVideoRotationAngleSupported(90) {
            conn.videoRotationAngle = 90
        }
        if bounds.width > 0, bounds.height > 0 {
            render()
        }
    }

    /// Vision normalized (origin bottom-left, in the orientation handed to Vision) → layer points.
    /// Mirrored front-camera boxes are un-mirrored into metadata space before the layer transform.
    private func layerRect(_ norm: NormRect, mirrored: Bool) -> CGRect {
        let meta = CoordinateMapper.metadataRect(fromVision: norm, isMirrored: mirrored)
        return previewLayer.layerRectConverted(fromMetadataOutputRect: meta.cgRect)
    }

    func apply(coach: CoachState, session: CoachSessionState?, ringLight: Bool) {
        currentCoach = coach
        currentSession = session
        ringLayer.isHidden = !ringLight
        render()
    }

    private func render() {
        if let session = currentSession {
            drawV3(session)
        } else {
            clearV3()
            drawLegacy(currentCoach)
        }
    }

    // MARK: - Legacy (v2) overlays

    private func drawLegacy(_ state: CoachState) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        defer { CATransaction.commit() }

        switch state.phase {
        case .idle, .analyzing, .uncertain:
            coachLayer.path = nil
            arrowLayer.path = nil
            return
        case .notReady:
            if state.subjectBox == nil {
                coachLayer.path = nil
                arrowLayer.path = nil
                return
            }
        case .guiding, .needsAdjustment, .ready:
            break
        }

        let target = layerRect(state.targetBox, mirrored: state.isMirrored)
        let ready = state.phase == .ready
        let color: UIColor = ready ? .systemGreen : .white
        let path = UIBezierPath(roundedRect: target, cornerRadius: 16)

        coachLayer.path = path.cgPath
        coachLayer.strokeColor = color.cgColor
        coachLayer.lineWidth = ready ? 4 : 2.5
        coachLayer.lineDashPattern = ready ? nil : [10, 8]

        guard !ready, state.arrowReliable else {
            arrowLayer.path = nil
            return
        }
        drawLegacyArrows(primary: state.guide, vertical: state.verticalGuide,
                         origin: CGPoint(x: target.midX, y: target.midY), color: color)
    }

    private func drawLegacyArrows(primary: GuideDirection, vertical: GuideDirection?,
                                  origin: CGPoint, color: UIColor) {
        guard let path = arrowPath(primary: primary, vertical: vertical, origin: origin) else {
            arrowLayer.path = nil
            return
        }
        arrowLayer.strokeColor = color.cgColor
        arrowLayer.path = path.cgPath
    }

    // MARK: - v3 overlays

    private func clearV3() {
        v3HighlightLayer.path = nil
        v3FrameLayer.path = nil
        v3BracketLayer.path = nil
        v3ArrowLayer.path = nil
        for sub in v3LabelLayer.sublayers ?? [] {
            sub.removeFromSuperlayer()
        }
    }

    private func drawV3(_ state: CoachSessionState) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.16)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        defer { CATransaction.commit() }

        // Legacy layers stay empty while v3 drives the overlay.
        coachLayer.path = nil
        arrowLayer.path = nil

        let plan = state.plan
        let aligned = plan?.isAligned ?? false
        let captureReady = state.moment.canCaptureNow
            || state.moment.state == .momentDetected
            || state.moment.state == .readyToCapture
        let green = aligned || captureReady
        let tint: UIColor = green ? .systemGreen : .white

        for sub in v3LabelLayer.sublayers ?? [] {
            sub.removeFromSuperlayer()
        }

        // 1. Selected subject highlight (yellow) so the chosen opportunity reads first.
        if let selected = state.labels.first(where: { $0.isSelected }) {
            let rect = layerRect(selected.box, mirrored: state.isMirrored).insetBy(dx: -4, dy: -4)
            let hl = UIBezierPath(roundedRect: rect, cornerRadius: 10)
            v3HighlightLayer.path = hl.cgPath
            v3HighlightLayer.isHidden = false
        } else if let opp = state.selectedOpportunity {
            let rect = layerRect(opp.box, mirrored: state.isMirrored).insetBy(dx: -4, dy: -4)
            v3HighlightLayer.path = UIBezierPath(roundedRect: rect, cornerRadius: 10).cgPath
            v3HighlightLayer.isHidden = false
        } else {
            v3HighlightLayer.path = nil
            v3HighlightLayer.isHidden = true
        }

        // 2. Target composition frame + corner brackets.
        if let plan {
            let target = layerRect(plan.targetBox, mirrored: state.isMirrored)
            let rounded = UIBezierPath(roundedRect: target, cornerRadius: 14)
            v3FrameLayer.path = rounded.cgPath
            v3FrameLayer.strokeColor = tint.cgColor
            v3FrameLayer.lineWidth = aligned ? 3.5 : 2.2
            // White dashed frame while composing; solid green once aligned.
            v3FrameLayer.lineDashPattern = aligned ? nil : [9, 7]

            v3BracketLayer.path = bracketPath(rect: target).cgPath
            v3BracketLayer.strokeColor = tint.cgColor

            // 3. Directional arrows from the live plan (only while not aligned).
            if !aligned,
               let arrows = arrowPath(primary: plan.horizontal, vertical: plan.vertical,
                                      origin: CGPoint(x: target.midX, y: target.midY)) {
                v3ArrowLayer.strokeColor = tint.cgColor
                v3ArrowLayer.path = arrows.cgPath
            } else {
                v3ArrowLayer.path = nil
            }
        } else {
            v3FrameLayer.path = nil
            v3BracketLayer.path = nil
            v3ArrowLayer.path = nil
        }

        // 4. Compact tracked labels: "PERSON · 95%", selected highlighted.
        for label in state.labels {
            let rect = layerRect(label.box, mirrored: state.isMirrored)
            let layer = makeLabelLayer(label.text, selected: label.isSelected, in: rect)
            v3LabelLayer.addSublayer(layer)
        }
    }

    private func makeLabelLayer(_ text: String, selected: Bool, in rect: CGRect) -> CATextLayer {
        let font = UIFont.systemFont(ofSize: 11, weight: .heavy)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let w = min(bounds.width - 8, ceil(size.width) + 14)
        let h = ceil(size.height) + 6
        var x = rect.minX
        x = max(4, min(bounds.width - w - 4, x))
        var y = rect.minY - h - 4
        if y < 4 { y = min(bounds.height - h - 4, rect.minY + 4) }
        y = max(4, y)

        let t = CATextLayer()
        t.contentsScale = UIScreen.main.scale
        t.string = text
        t.font = font
        t.fontSize = 11
        t.alignmentMode = .center
        t.truncationMode = .end
        t.cornerRadius = 5
        t.masksToBounds = true
        t.frame = CGRect(x: x, y: y, width: w, height: h)
        if selected {
            t.backgroundColor = UIColor.systemYellow.cgColor
            t.foregroundColor = UIColor.black.cgColor
        } else {
            t.backgroundColor = UIColor.black.withAlphaComponent(0.62).cgColor
            t.foregroundColor = UIColor.white.cgColor
        }
        return t
    }

    private func bracketPath(rect: CGRect) -> UIBezierPath {
        let len = min(22, min(rect.width, rect.height) * 0.2)
        let p = UIBezierPath()
        // Top-left
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + len, y: rect.minY))
        // Top-right
        p.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))
        // Bottom-right
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - len, y: rect.maxY))
        // Bottom-left
        p.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))
        return p
    }

    // MARK: - Arrow geometry

    private func arrowPath(primary: GuideDirection, vertical: GuideDirection?,
                           origin: CGPoint) -> UIBezierPath? {
        let p = UIBezierPath()
        addArrow(to: p, guide: primary, origin: origin, length: 86)
        if let vertical, vertical != .none {
            addArrow(to: p, guide: vertical, origin: origin, length: 58)
        }
        return p.isEmpty ? nil : p
    }

    private func addArrow(to path: UIBezierPath, guide: GuideDirection, origin: CGPoint, length: CGFloat) {
        let dir: CGPoint
        switch guide {
        case .left: dir = CGPoint(x: -1, y: 0)
        case .right: dir = CGPoint(x: 1, y: 0)
        case .up: dir = CGPoint(x: 0, y: -1)
        case .down: dir = CGPoint(x: 0, y: 1)
        case .none: return
        }
        let c = origin
        let tip = CGPoint(x: c.x + dir.x * length, y: c.y + dir.y * length)
        let head: CGFloat = 22
        let perp = CGPoint(x: -dir.y, y: dir.x)

        path.move(to: c)
        path.addLine(to: tip)
        path.move(to: CGPoint(x: tip.x - dir.x * head + perp.x * head * 0.6,
                              y: tip.y - dir.y * head + perp.y * head * 0.6))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: tip.x - dir.x * head - perp.x * head * 0.6,
                                 y: tip.y - dir.y * head - perp.y * head * 0.6))
    }
}
