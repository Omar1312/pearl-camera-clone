// Live preview layer + coach overlays (target frame, guide arrow, ring light).
import SwiftUI
import AVFoundation
import UIKit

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

    /// Vision normalized (origin bottom-left) → layer points.
    private func layerRect(_ norm: CGRect) -> CGRect {
        let meta = CGRect(x: norm.minX, y: 1 - norm.maxY, width: norm.width, height: norm.height)
        return previewLayer.layerRectConverted(fromMetadataOutputRect: meta)
    }

    func setRingLight(_ on: Bool) {
        ringLayer.isHidden = !on
    }

    func setCoach(_ state: CoachState) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        defer { CATransaction.commit() }

        switch state.phase {
        case .idle, .scanning:
            coachLayer.path = nil
            arrowLayer.path = nil
            return
        case .guiding, .locked:
            break
        }

        let target = layerRect(state.targetBox)
        let locked = state.phase == .locked
        let color: UIColor = locked ? .systemGreen : .white
        let path = UIBezierPath(roundedRect: target, cornerRadius: 16)

        coachLayer.path = path.cgPath
        coachLayer.strokeColor = color.cgColor
        coachLayer.lineWidth = locked ? 4 : 2.5
        coachLayer.lineDashPattern = locked ? nil : [10, 8]

        guard !locked else {
            arrowLayer.path = nil
            return
        }
        drawArrow(state.guide, color: color)
    }

    private func drawArrow(_ guide: CoachState.Guide, color: UIColor) {
        let dir: CGPoint
        switch guide {
        case .left: dir = CGPoint(x: -1, y: 0)
        case .right: dir = CGPoint(x: 1, y: 0)
        case .up: dir = CGPoint(x: 0, y: -1)
        case .down: dir = CGPoint(x: 0, y: 1)
        case .none:
            arrowLayer.path = nil
            return
        }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let len: CGFloat = 86
        let tip = CGPoint(x: c.x + dir.x * len, y: c.y + dir.y * len)
        let head: CGFloat = 22
        let perp = CGPoint(x: -dir.y, y: dir.x)

        let p = UIBezierPath()
        p.move(to: c)
        p.addLine(to: tip)
        p.move(to: CGPoint(x: tip.x - dir.x * head + perp.x * head * 0.6,
                           y: tip.y - dir.y * head + perp.y * head * 0.6))
        p.addLine(to: tip)
        p.addLine(to: CGPoint(x: tip.x - dir.x * head - perp.x * head * 0.6,
                              y: tip.y - dir.y * head - perp.y * head * 0.6))
        arrowLayer.strokeColor = color.cgColor
        arrowLayer.path = p.cgPath
    }
}
