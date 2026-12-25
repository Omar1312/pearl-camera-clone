// Geometry, coordinate mapping, pixel metrics, scene signature, stability, change gating.
import XCTest
import PearlCoachCore

final class GeometryAndMetricsTests: XCTestCase {

    // MARK: Geometry

    func testNormRectBasics() {
        let a = NormRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        XCTAssertEqual(a.area, 0.16, accuracy: 1e-9)
        XCTAssertEqual(a.midX, 0.4, accuracy: 1e-9)
        XCTAssertEqual(a.maxY, 0.6, accuracy: 1e-9)
        XCTAssertEqual(a.iou(a), 1.0, accuracy: 1e-9)
        XCTAssertEqual(a.iou(NormRect(x: 0.7, y: 0.7, width: 0.1, height: 0.1)), 0.0, accuracy: 1e-9)
        let half = NormRect(x: 0.2, y: 0.2, width: 0.2, height: 0.4)
        XCTAssertEqual(a.iou(half), 0.5, accuracy: 1e-9)
    }

    func testNormRectClampAndPixelRegion() {
        let out = NormRect(x: -0.2, y: 0.9, width: 0.5, height: 0.5).clamped()
        XCTAssertEqual(out, NormRect(x: 0, y: 0.9, width: 0.3, height: 0.1))
        let region = NormRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25).pixelRegion(width: 100, height: 100)
        XCTAssertEqual(region, PixelRegion(x: 25, y: 25, width: 50, height: 25))
        let clamped = PixelRegion(x: -5, y: 90, width: 40, height: 40).clamped(width: 100, height: 100)
        XCTAssertEqual(clamped, PixelRegion(x: 0, y: 90, width: 35, height: 10))
    }

    func testMetadataRectFlipsYAndMirrorsFrontCamera() {
        let box = NormRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        let back = CoordinateMapper.metadataRect(fromVision: box, isMirrored: false)
        XCTAssertEqual(back.x, 0.1, accuracy: 1e-9)
        XCTAssertEqual(back.y, 0.4, accuracy: 1e-9)   // 1 - maxY(0.6)
        XCTAssertEqual(back.width, 0.3, accuracy: 1e-9)
        XCTAssertEqual(back.height, 0.4, accuracy: 1e-9)

        let front = CoordinateMapper.metadataRect(fromVision: box, isMirrored: true)
        XCTAssertEqual(front.x, 0.6, accuracy: 1e-9)  // 1 - maxX(0.4)
        XCTAssertEqual(front.y, 0.4, accuracy: 1e-9)
        XCTAssertEqual(front.maxX, 0.9, accuracy: 1e-9)
    }

    func testDirectionLogic() {
        XCTAssertEqual(CoordinateMapper.direction(dx: 0.2, dy: 0.0, showThreshold: 0.065), .right)
        XCTAssertEqual(CoordinateMapper.direction(dx: -0.2, dy: 0.0, showThreshold: 0.065), .left)
        XCTAssertEqual(CoordinateMapper.direction(dx: 0.01, dy: 0.2, showThreshold: 0.065), .up)
        XCTAssertEqual(CoordinateMapper.direction(dx: 0.01, dy: -0.2, showThreshold: 0.065), .down)
        XCTAssertEqual(CoordinateMapper.direction(dx: 0.02, dy: 0.02, showThreshold: 0.065), .none)
        XCTAssertNil(CoordinateMapper.verticalDirection(dy: 0.01, showThreshold: 0.065))
        XCTAssertEqual(CoordinateMapper.verticalDirection(dy: 0.2, showThreshold: 0.065), .up)
    }

    // MARK: Pixel metrics

    private func gradientBuffer(width: Int = 64, height: Int = 64) -> RGBABuffer {
        var px = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let v = UInt8((x * 255) / max(1, width - 1))
                px[i] = v
                px[i + 1] = v
                px[i + 2] = v
            }
        }
        return RGBABuffer(width: width, height: height, pixels: px)
    }

    private func checkerBuffer(width: Int = 64, height: Int = 64, cell: Int = 8) -> RGBABuffer {
        var px = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let on = ((x / cell) + (y / cell)) % 2 == 0
                let v: UInt8 = on ? 235 : 20
                px[i] = v
                px[i + 1] = v
                px[i + 2] = v
            }
        }
        return RGBABuffer(width: width, height: height, pixels: px)
    }

    func testSolidColorStats() {
        let black = FrameAnalyzer.analyze(current: RGBABuffer.solid(width: 16, height: 16, r: 0, g: 0, b: 0),
                                          previous: nil, subjectBox: nil, subjectPresent: false)
        XCTAssertEqual(black.whole.mean, 0.0, accuracy: 1e-6)
        XCTAssertEqual(black.whole.shadowClip, 1.0, accuracy: 1e-6)
        XCTAssertEqual(black.whole.highlightClip, 0.0, accuracy: 1e-6)
        XCTAssertEqual(black.whole.stdDev, 0.0, accuracy: 1e-6)
        XCTAssertEqual(black.sharpness, 0.0, accuracy: 1e-6)

        let white = FrameAnalyzer.analyze(current: RGBABuffer.solid(width: 16, height: 16, r: 255, g: 255, b: 255),
                                          previous: nil, subjectBox: nil, subjectPresent: false)
        XCTAssertEqual(white.whole.mean, 1.0, accuracy: 1e-6)
        XCTAssertEqual(white.whole.highlightClip, 1.0, accuracy: 1e-6)

        let gray = FrameAnalyzer.analyze(current: RGBABuffer.solid(width: 16, height: 16, r: 128, g: 128, b: 128),
                                         previous: nil, subjectBox: nil, subjectPresent: false)
        XCTAssertEqual(gray.whole.mean, 128.0 / 255.0, accuracy: 1e-3)
        XCTAssertEqual(gray.whole.shadowClip, 0.0, accuracy: 1e-6)
        XCTAssertEqual(gray.whole.highlightClip, 0.0, accuracy: 1e-6)
        XCTAssertEqual(gray.warmth, 0.0, accuracy: 1e-6)
    }

    func testSharpnessAndEdgesSeparateTextureFromFlat() {
        let flat = RGBABuffer.solid(width: 64, height: 64, r: 128, g: 128, b: 128)
        let checker = checkerBuffer()
        XCTAssertEqual(FrameAnalyzer.sharpness(flat, region: nil), 0.0, accuracy: 1e-6)
        XCTAssertGreaterThan(FrameAnalyzer.sharpness(checker, region: nil), 0.5)
        XCTAssertEqual(FrameAnalyzer.edgeDensity(flat, region: nil), 0.0, accuracy: 1e-6)
        XCTAssertGreaterThan(FrameAnalyzer.edgeDensity(checker, region: nil), 0.2)
    }

    func testFrameDeltaAndWarmth() {
        let black = RGBABuffer.solid(width: 16, height: 16, r: 0, g: 0, b: 0)
        let white = RGBABuffer.solid(width: 16, height: 16, r: 255, g: 255, b: 255)
        XCTAssertEqual(FrameAnalyzer.meanAbsDiff(black, white), 1.0, accuracy: 1e-6)
        XCTAssertEqual(FrameAnalyzer.meanAbsDiff(black, black), 0.0, accuracy: 1e-6)
        XCTAssertEqual(FrameAnalyzer.meanAbsDiff(black, RGBABuffer.solid(width: 8, height: 8, r: 0, g: 0, b: 0)), 0.0)

        let red = FrameAnalyzer.analyze(current: RGBABuffer.solid(width: 8, height: 8, r: 255, g: 0, b: 0),
                                        previous: nil, subjectBox: nil, subjectPresent: false)
        XCTAssertEqual(red.warmth, 1.0, accuracy: 1e-6)
        let blue = FrameAnalyzer.analyze(current: RGBABuffer.solid(width: 8, height: 8, r: 0, g: 0, b: 255),
                                         previous: nil, subjectBox: nil, subjectPresent: false)
        XCTAssertEqual(blue.warmth, -1.0, accuracy: 1e-6)
    }

    func testSubjectVersusBackgroundLumaAndCoverage() {
        var buffer = RGBABuffer.solid(width: 40, height: 40, r: 50, g: 50, b: 50)
        buffer.fill(PixelRegion(x: 0, y: 0, width: 20, height: 40), r: 200, g: 200, b: 200)
        // Vision space is y-up; a box covering the left half is x 0...0.5, y 0...1.
        let box = NormRect(x: 0.0, y: 0.0, width: 0.5, height: 1.0)
        let m = FrameAnalyzer.analyze(current: buffer, previous: nil, subjectBox: box, subjectPresent: true)
        XCTAssertEqual(m.subjectCoverage, 0.5, accuracy: 0.03)
        XCTAssertEqual(m.subjectLuma ?? -1, 200.0 / 255.0, accuracy: 0.02)
        XCTAssertEqual(m.backgroundLuma ?? -1, 50.0 / 255.0, accuracy: 0.02)

        let none = FrameAnalyzer.analyze(current: buffer, previous: nil, subjectBox: box, subjectPresent: false)
        XCTAssertNil(none.subjectLuma)
        XCTAssertNil(none.backgroundLuma)
        XCTAssertEqual(none.subjectCoverage, 0.0, accuracy: 1e-9)
    }

    func testAnalyzeReportsDeltaBetweenFrames() {
        let a = gradientBuffer()
        let b = RGBABuffer.solid(width: 64, height: 64, r: 255, g: 255, b: 255)
        let m = FrameAnalyzer.analyze(current: b, previous: a, subjectBox: nil, subjectPresent: false)
        XCTAssertGreaterThan(m.frameDelta, 0.1)
        let same = FrameAnalyzer.analyze(current: a, previous: a, subjectBox: nil, subjectPresent: false)
        XCTAssertEqual(same.frameDelta, 0.0, accuracy: 1e-6)
    }

    // MARK: Scene signature + stability + gating

    func testSceneSignatureDistance() {
        let black = RGBABuffer.solid(width: 48, height: 48, r: 0, g: 0, b: 0)
        let white = RGBABuffer.solid(width: 48, height: 48, r: 255, g: 255, b: 255)
        var half = black
        half.fill(PixelRegion(x: 0, y: 0, width: 24, height: 48), r: 255, g: 255, b: 255)

        let sb = SceneSignature.make(from: black, grid: 6)
        let sw = SceneSignature.make(from: white, grid: 6)
        let sh = SceneSignature.make(from: half, grid: 6)
        XCTAssertEqual(sb.cells.count, 36)
        XCTAssertEqual(sb.distance(to: sb), 0.0, accuracy: 1e-9)
        XCTAssertEqual(sb.distance(to: sw), 1.0, accuracy: 1e-6)
        XCTAssertEqual(sb.distance(to: sh), 0.5, accuracy: 1e-6)
        XCTAssertEqual(sb.distance(to: SceneSignature.make(from: RGBABuffer.solid(width: 8, height: 8, r: 0, g: 0, b: 0), grid: 3)), 1.0)
    }

    func testStabilityMeterReactsToMotionAndSceneChange() {
        var meter = StabilityMeter()
        XCTAssertEqual(meter.stability, 0.5, accuracy: 1e-9)
        let still = meter.update(frameDelta: 0.0, sceneChanged: false)
        XCTAssertEqual(still, 0.675, accuracy: 1e-6)
        let shaking = meter.update(frameDelta: 0.12, sceneChanged: false)
        XCTAssertLessThan(shaking, still)
        XCTAssertEqual(shaking, 0.43875, accuracy: 1e-6)
        let reset = meter.update(frameDelta: 0.0, sceneChanged: true)
        XCTAssertLessThanOrEqual(reset, 0.5)
        meter.reset()
        XCTAssertEqual(meter.stability, 0.5, accuracy: 1e-9)
    }

    func testSceneChangeDetectorGatesRequests() {
        var gate = SceneChangeDetector(changeThreshold: 0.10, minInterval: 2.5, refreshInterval: 5.0,
                                       baseBackoff: 6.0, maxBackoff: 30.0)
        let a = SceneSignature(cells: [Double](repeating: 0.2, count: 16), grid: 4)
        let b = SceneSignature(cells: [Double](repeating: 0.9, count: 16), grid: 4)

        XCTAssertTrue(gate.shouldRequest(signature: a, mode: .automatic, now: 100, hasFreshAnalysis: false, sceneChangedBySubject: false))
        gate.markRequested(signature: a, mode: .automatic, at: 100)

        // Same scene, fresh analysis → never re-request.
        XCTAssertFalse(gate.shouldRequest(signature: a, mode: .automatic, now: 101, hasFreshAnalysis: true, sceneChangedBySubject: false))
        XCTAssertFalse(gate.shouldRequest(signature: a, mode: .automatic, now: 104, hasFreshAnalysis: true, sceneChangedBySubject: false))

        // Changed scene before minInterval → still throttled.
        XCTAssertFalse(gate.shouldRequest(signature: b, mode: .automatic, now: 101, hasFreshAnalysis: true, sceneChangedBySubject: false))
        // Changed scene after minInterval → allowed.
        XCTAssertTrue(gate.shouldRequest(signature: b, mode: .automatic, now: 103, hasFreshAnalysis: true, sceneChangedBySubject: false))

        // Mode change is allowed quickly.
        XCTAssertTrue(gate.shouldRequest(signature: a, mode: .portrait, now: 100.5, hasFreshAnalysis: true, sceneChangedBySubject: false))
        gate.markRequested(signature: a, mode: .portrait, at: 100.5)
        XCTAssertFalse(gate.shouldRequest(signature: a, mode: .portrait, now: 100.6, hasFreshAnalysis: true, sceneChangedBySubject: false))

        // Stale analysis with no scene change refreshes after refreshInterval.
        XCTAssertFalse(gate.shouldRequest(signature: a, mode: .portrait, now: 104, hasFreshAnalysis: false, sceneChangedBySubject: false))
        XCTAssertTrue(gate.shouldRequest(signature: a, mode: .portrait, now: 106, hasFreshAnalysis: false, sceneChangedBySubject: false))

        // Subject jump allows a faster re-request.
        gate.markRequested(signature: a, mode: .portrait, at: 200)
        XCTAssertTrue(gate.shouldRequest(signature: a, mode: .portrait, now: 200.9, hasFreshAnalysis: true, sceneChangedBySubject: true))
    }

    func testSceneChangeDetectorBackoffAndCancel() {
        var gate = SceneChangeDetector(baseBackoff: 6.0, maxBackoff: 30.0)
        let a = SceneSignature(cells: [Double](repeating: 0.5, count: 16), grid: 4)
        gate.markRequested(signature: a, mode: .automatic, at: 10)
        gate.markFailed(at: 10)
        XCTAssertTrue(gate.isInBackoff(now: 11))
        XCTAssertFalse(gate.isInBackoff(now: 17))
        XCTAssertEqual(gate.backoff(forFailures: 1), 6.0)
        XCTAssertEqual(gate.backoff(forFailures: 2), 12.0)
        XCTAssertEqual(gate.backoff(forFailures: 5), 30.0)
        XCTAssertFalse(gate.shouldRequest(signature: a, mode: .automatic, now: 11, hasFreshAnalysis: false, sceneChangedBySubject: true))
        gate.markFailed(at: 20)
        XCTAssertTrue(gate.isInBackoff(now: 30))
        XCTAssertFalse(gate.isInBackoff(now: 33))
        gate.markSucceeded()
        XCTAssertFalse(gate.isInBackoff(now: 20.1))

        // Cancelling an in-flight request makes the next frame eligible again.
        var g2 = SceneChangeDetector()
        g2.markRequested(signature: a, mode: .automatic, at: 50)
        XCTAssertFalse(g2.shouldRequest(signature: a, mode: .automatic, now: 50.5, hasFreshAnalysis: true, sceneChangedBySubject: false))
        g2.noteCancelled()
        XCTAssertTrue(g2.shouldRequest(signature: a, mode: .automatic, now: 50.6, hasFreshAnalysis: true, sceneChangedBySubject: false))
    }
}
