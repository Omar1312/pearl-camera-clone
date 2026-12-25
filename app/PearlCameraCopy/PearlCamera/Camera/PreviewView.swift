// Live preview layer + coach overlays (target frame, guide arrows, ring light).
import SwiftUI
import AVFoundation
import UIKit
import PearlCoachCore

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let coachState: CoachState
    let ringLight: Bool

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.setCoach(coachState)
        uiView.setRingLight(ringLight)
    }
}

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    private let coachLayer = CAShapeLayer()
    private let arrowLayer = CAShapeLayer()
    private let ringLayer = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black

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
        coachLayer.frame = bounds
        arrowLayer.frame = bounds
        ringLayer.frame = bounds
        if let conn = previewLayer.connection, conn.isVideoRotationAngleSupported(90) {
            conn.videoRotationAngle = 90
        }
    }

    /// Vision normalized (origin bottom-left, in the orientation handed to Vision) → layer points.
    /// Mirrored front-camera boxes are un-mirrored into metadata space before the layer transform.
    private func layerRect(_ norm: NormRect, mirrored: Bool) -> CGRect {
        let meta = CoordinateMapper.metadataRect(fromVision: norm, isMirrored: mirrored)
        return previewLayer.layerRectConverted(fromMetadataOutputRect: meta.cgRect)
    }

    func setRingLight(_ on: Bool) {
        ringLayer.isHidden = !on
    }

    func setCoach(_ state: CoachState) {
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
        drawArrows(primary: state.guide, vertical: state.verticalGuide, origin: CGPoint(x: target.midX, y: target.midY), color: color)
    }

    private func drawArrows(primary: GuideDirection, vertical: GuideDirection?, origin: CGPoint, color: UIColor) {
        let p = UIBezierPath()
        addArrow(to: p, guide: primary, origin: origin, length: 86)
        if let vertical, vertical != .none {
            addArrow(to: p, guide: vertical, origin: origin, length: 58)
        }
        guard !p.isEmpty else {
            arrowLayer.path = nil
            return
        }
        arrowLayer.strokeColor = color.cgColor
        arrowLayer.path = p.cgPath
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
