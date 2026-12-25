// On-device vision layer for the coach.
// Apple Vision observations (faces, saliency, horizon, classification) + measured pixel metrics
// → LocalSignals → LocalEvaluator → GuideTracker. Runs on the camera video queue; no network here.
import Foundation
import Vision
import CoreImage
import CoreVideo
import ImageIO
import PearlCoachCore

struct CoachFrameResult {
    let signals: LocalSignals
    let assessment: LocalAssessment
    let guide: GuideOutput
    let targetBox: NormRect
    let signature: SceneSignature?
    let sceneChanged: Bool
    let jpeg: Data?
    let jpegWidth: Int
    let jpegHeight: Int
    /// v3.0: real per-frame observations (faces, humans, animals, rectangles, saliency)
    /// exported for the scene-understanding layer. Boxes are Vision normalized (bottom-left).
    let observations: [SceneObservation]
    let aspect: Double
    let frameIndex: Int
}

final class CoachEngine {
    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private var previousFrame: RGBABuffer?
    private var lastSignature: SceneSignature?
    private var stabilityMeter = StabilityMeter()
    private var tracker = GuideTracker()
    private var frameIndex = 0
    private var stableSubjectFrames = 0
    private var lastSubjectMid: (Double, Double)?
    private var lastSubjectPresent = false

    private var cachedSalientBoxes: [NormRect] = []
    private var cachedFaceCount = 0
    private var cachedFaceRoll: Double?
    private var cachedHorizon: Double?
    private var cachedLabels: [String] = []
    private var cachedTypeGuess: SubjectType = .other
    private var cachedAnimalObservations: [SceneObservation] = []
    private var cachedRectangleObservations: [SceneObservation] = []
    private var lastClassifyTime: CFAbsoluteTime = -10
    private var lastSaliencyTime: CFAbsoluteTime = -10
    private var lastHorizonTime: CFAbsoluteTime = -10
    private var lastAnimalTime: CFAbsoluteTime = -10
    private var lastRectangleTime: CFAbsoluteTime = -10

    func reset() {
        previousFrame = nil
        lastSignature = nil
        stabilityMeter.reset()
        tracker.reset()
        frameIndex = 0
        stableSubjectFrames = 0
        lastSubjectMid = nil
        lastSubjectPresent = false
        cachedSalientBoxes = []
        cachedFaceCount = 0
        cachedFaceRoll = nil
        cachedHorizon = nil
        cachedLabels = []
        cachedTypeGuess = .other
        cachedAnimalObservations = []
        cachedRectangleObservations = []
        lastClassifyTime = -10
        lastSaliencyTime = -10
        lastHorizonTime = -10
        lastAnimalTime = -10
        lastRectangleTime = -10
    }

    func process(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, front: Bool,
                 mode: PhotographyMode, wantsRemoteImage: Bool) -> CoachFrameResult {
        let now = CFAbsoluteTimeGetCurrent()
        frameIndex += 1

        let oriented = Self.orientedNormalized(CIImage(cvPixelBuffer: pixelBuffer), orientation: orientation)
        let extent = oriented.extent
        let uprightW = max(1, extent.width)
        let uprightH = max(1, extent.height)
        let aspect = Double(uprightW / uprightH)

        // Small upright RGBA copy (≤128 px on the long edge) for exposure/sharpness/motion math.
        let small = Self.downscale(oriented, maxDimension: 128)
        let buffer: RGBABuffer? = Self.renderRGBA(small, context: context, colorSpace: colorSpace)

        // MARK: Vision requests (cheap ones every frame, expensive ones throttled)

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])

        let facesReq = VNDetectFaceRectanglesRequest()
        let humansReq = VNDetectHumanRectanglesRequest()
        try? handler.perform([facesReq, humansReq])
        let faces = facesReq.results ?? []
        let humans = humansReq.results ?? []
        cachedFaceCount = faces.count
        let bestFace = faces.max {
            ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height)
        }
        if let bestFace {
            cachedFaceRoll = abs(Double(bestFace.roll?.doubleValue ?? 0)) * 180.0 / .pi
        } else {
            cachedFaceRoll = nil
        }

        if now - lastSaliencyTime >= 0.45 {
            lastSaliencyTime = now
            let attention = VNGenerateAttentionBasedSaliencyImageRequest()
            let objectness = VNGenerateObjectnessBasedSaliencyImageRequest()
            try? handler.perform([attention, objectness])
            var boxes: [NormRect] = []
            if let obs = attention.results?.first, let objs = obs.salientObjects {
                boxes.append(contentsOf: objs.map { NormRect.from($0.boundingBox).clamped() })
            }
            if let obs = objectness.results?.first, let objs = obs.salientObjects {
                for o in objs {
                    let b = NormRect.from(o.boundingBox).clamped()
                    if !boxes.contains(where: { $0.iou(b) > 0.5 }) { boxes.append(b) }
                }
            }
            cachedSalientBoxes = boxes
        }

        if now - lastHorizonTime >= 0.5 {
            lastHorizonTime = now
            let horizonReq = VNDetectHorizonRequest()
            try? handler.perform([horizonReq])
            if let obs = horizonReq.results?.first {
                cachedHorizon = Double(obs.angle) * 180.0 / .pi
            } else {
                cachedHorizon = nil
            }
        }

        if now - lastClassifyTime >= 1.2 {
            lastClassifyTime = now
            let classify = VNClassifyImageRequest()
            try? handler.perform([classify])
            let top = (classify.results ?? []).filter { $0.confidence >= 0.25 }.prefix(5)
            cachedLabels = top.map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
            cachedTypeGuess = SubjectTypeGuesser.guess(labels: cachedLabels)
        }

        // Animal + rectangle detectors run on their own throttles; cached between runs.
        if now - lastAnimalTime >= 0.6 {
            lastAnimalTime = now
            let animalsReq = VNRecognizeAnimalsRequest()
            try? handler.perform([animalsReq])
            var found: [SceneObservation] = []
            for obs in animalsReq.results ?? [] {
                let box = NormRect.from(obs.boundingBox).clamped()
                guard box.area >= 0.002 else { continue }
                let best = obs.labels.max { $0.confidence < $1.confidence }
                let label = (best?.identifier ?? "animal")
                    .replacingOccurrences(of: "_", with: " ").lowercased()
                let conf = max(0.5, Double(best?.confidence ?? obs.confidence))
                found.append(SceneObservation(kind: .animal, label: label, box: box, confidence: conf))
            }
            cachedAnimalObservations = found
        }

        if now - lastRectangleTime >= 0.7 {
            lastRectangleTime = now
            let rectReq = VNDetectRectanglesRequest()
            rectReq.maximumObservations = 4
            rectReq.minimumConfidence = 0.55
            rectReq.minimumSize = 0.12
            rectReq.minimumAspectRatio = 0.35
            rectReq.maximumAspectRatio = 3.0
            rectReq.quadratureTolerance = 20
            try? handler.perform([rectReq])
            cachedRectangleObservations = (rectReq.results ?? []).map { obs in
                SceneObservation(kind: .rectangle, label: "architecture",
                                 box: NormRect.from(obs.boundingBox).clamped(),
                                 confidence: max(0.5, Double(obs.confidence)))
            }
        }

        // MARK: Subject selection: biggest face → attention saliency → objectness saliency

        var subjectBox: NormRect?
        var source: SubjectSource = .none
        var confidence = 0.0
        var typeHint: SubjectType = cachedTypeGuess == .other ? .object : cachedTypeGuess
        var name = ""

        if let face = bestFace {
            subjectBox = NormRect.from(face.boundingBox).clamped()
            source = .face
            confidence = max(0.78, Double(face.confidence))
            typeHint = .person
            name = "person"
        } else if let best = cachedSalientBoxes.max(by: { $0.area < $1.area }), best.area > 0.008 {
            subjectBox = best
            source = .saliency
            confidence = 0.55
            typeHint = cachedTypeGuess == .other ? .object : cachedTypeGuess
            name = cachedLabels.first ?? "subject"
        }
        let hasSubject = subjectBox != nil

        // MARK: Temporal tracking + scene signature + metrics

        var subjectJump = false
        if let box = subjectBox {
            if lastSubjectPresent, let prev = lastSubjectMid {
                let jump = hypot(box.midX - prev.0, box.midY - prev.1)
                if jump > 0.18 {
                    subjectJump = true
                    stableSubjectFrames = 1
                } else if jump <= 0.06 {
                    stableSubjectFrames += 1
                } else {
                    stableSubjectFrames = 1
                }
            } else {
                stableSubjectFrames = 1
            }
            lastSubjectMid = (box.midX, box.midY)
            lastSubjectPresent = true
        } else {
            stableSubjectFrames = 0
            lastSubjectMid = nil
            lastSubjectPresent = false
        }

        var metrics: FrameMetrics?
        var signature: SceneSignature?
        var sceneChanged = false
        if let buf = buffer {
            metrics = FrameAnalyzer.analyze(current: buf, previous: previousFrame,
                                            subjectBox: subjectBox, subjectPresent: hasSubject)
            let sig = SceneSignature.make(from: buf, grid: 12)
            if let last = lastSignature {
                sceneChanged = sig.distance(to: last) >= 0.10 || subjectJump
            } else {
                sceneChanged = true
            }
            signature = sig
            _ = stabilityMeter.update(frameDelta: metrics?.frameDelta ?? 0, sceneChanged: sceneChanged)
            previousFrame = buf
            lastSignature = sig
        }

        let mirrored = Self.isMirrored(orientation)
        let signals = LocalSignals(
            subjectBox: subjectBox,
            subjectSource: source,
            subjectTypeHint: typeHint,
            subjectName: name,
            subjectConfidence: confidence,
            subjectStableFrames: stableSubjectFrames,
            faceCount: cachedFaceCount,
            faceRollDegrees: cachedFaceRoll,
            salientBoxes: cachedSalientBoxes,
            classifiedLabels: cachedLabels,
            frame: metrics,
            horizonDegrees: cachedHorizon,
            motionStability: stabilityMeter.stability,
            motionDelta: metrics?.frameDelta ?? 0,
            isFrontCamera: front,
            isMirrored: mirrored,
            sceneChanged: sceneChanged
        )

        let assessment = LocalEvaluator.evaluate(signals, mode: mode)
        let target = FramingTarget.targetBox(mode: mode, aspect: aspect)
        let guide = tracker.update(subject: hasSubject ? subjectBox : nil, target: target,
                                   stableFrames: stableSubjectFrames,
                                   motionDelta: metrics?.frameDelta ?? 0,
                                   subjectConfidence: confidence)

        var jpeg: Data?
        var jw = 0
        var jh = 0
        if wantsRemoteImage && sceneChanged, let encoded = remoteJPEG(oriented: oriented) {
            jpeg = encoded.data
            jw = encoded.width
            jh = encoded.height
        }

        // v3.0: export every real observation for the scene-understanding layer.
        var observations: [SceneObservation] = []
        for face in faces {
            let box = NormRect.from(face.boundingBox).clamped()
            let roll = face.roll.map { abs(Double($0.doubleValue)) * 180.0 / .pi }
            observations.append(SceneObservation(kind: .face, label: "person", box: box,
                                                 confidence: max(0.78, Double(face.confidence)),
                                                 angleDegrees: roll))
        }
        for human in humans {
            let box = NormRect.from(human.boundingBox).clamped()
            observations.append(SceneObservation(kind: .human, label: "person", box: box,
                                                 confidence: max(0.62, Double(human.confidence))))
        }
        observations.append(contentsOf: cachedAnimalObservations)
        observations.append(contentsOf: cachedRectangleObservations)
        let salientLabel = cachedLabels.first ?? "subject"
        for box in cachedSalientBoxes {
            observations.append(SceneObservation(kind: .saliency, label: salientLabel, box: box,
                                                 confidence: 0.55))
        }

        return CoachFrameResult(signals: signals, assessment: assessment, guide: guide, targetBox: target,
                                signature: signature, sceneChanged: sceneChanged,
                                jpeg: jpeg, jpegWidth: jw, jpegHeight: jh,
                                observations: observations, aspect: aspect, frameIndex: frameIndex)
    }

    // MARK: Image helpers

    private static func isMirrored(_ o: CGImagePropertyOrientation) -> Bool {
        switch o {
        case .upMirrored, .downMirrored, .leftMirrored, .rightMirrored: return true
        default: return false
        }
    }

    private static func orientedNormalized(_ image: CIImage, orientation: CGImagePropertyOrientation) -> CIImage {
        let o = image.oriented(orientation)
        let e = o.extent
        if e.origin == .zero { return o }
        return o.transformed(by: CGAffineTransform(translationX: -e.origin.x, y: -e.origin.y))
    }

    private static func downscale(_ image: CIImage, maxDimension: CGFloat) -> CIImage {
        let e = image.extent
        let maxDim = max(e.width, e.height)
        guard maxDim > maxDimension, maxDim > 0 else { return image }
        let scale = maxDimension / maxDim
        return image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    private static func renderRGBA(_ image: CIImage, context: CIContext, colorSpace: CGColorSpace) -> RGBABuffer? {
        let e = image.extent
        let w = Int(e.width.rounded())
        let h = Int(e.height.rounded())
        guard w >= 2, h >= 2, w <= 512, h <= 512 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            context.render(image, toBitmap: base, rowBytes: w * 4,
                           bounds: CGRect(x: 0, y: 0, width: w, height: h),
                           format: .RGBA8, colorSpace: colorSpace)
        }
        return RGBABuffer(width: w, height: h, pixels: px)
    }

    /// Resized JPEG for remote analysis: ≤768 px long edge, quality 0.6. Never called for every frame.
    private func remoteJPEG(oriented: CIImage) -> (data: Data, width: Int, height: Int)? {
        let extent = oriented.extent
        let maxDim = max(extent.width, extent.height)
        guard maxDim > 0 else { return nil }
        let scale = min(1.0, 768.0 / maxDim)
        let scaled = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let qualityKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        let options: [CIImageRepresentationOption: Any] = [qualityKey: 0.6]
        guard let data = context.jpegRepresentation(of: scaled, colorSpace: colorSpace, options: options) else {
            return nil
        }
        return (data, Int(scaled.extent.width.rounded()), Int(scaled.extent.height.rounded()))
    }
}
