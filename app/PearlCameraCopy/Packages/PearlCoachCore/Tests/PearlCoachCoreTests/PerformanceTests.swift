// Performance and resource-bound tests: per-frame analysis throughput, fixed-size scene state,
// request throttling under identical frames, capped backoff, and payload size limits.
import XCTest
import PearlCoachCore

private func texturedBuffer(width: Int = 128, height: Int = 96, seed: Int = 0) -> RGBABuffer {
    var px = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            let block = ((x / 4) + (y / 4) + seed) % 2 == 0
            let base = block ? 90 : 170
            px[i] = UInt8(min(255, base + 20))
            px[i + 1] = UInt8(base)
            px[i + 2] = UInt8(max(0, base - 30))
        }
    }
    return RGBABuffer(width: width, height: height, pixels: px)
}

private func cleanPortraitSignals() -> LocalSignals {
    let whole = LumaStats(mean: 0.50, stdDev: 0.15, shadowClip: 0.01, highlightClip: 0.01,
                          p10: 0.35, p50: 0.50, p90: 0.65)
    let frame = FrameMetrics(whole: whole, subjectLuma: 0.55, backgroundLuma: 0.45,
                             subjectCoverage: 0.168, warmth: 0.02, sharpness: 0.55,
                             frameDelta: 0.01, edgeDensity: 0.15)
    return LocalSignals(subjectBox: NormRect(x: 0.30, y: 0.25, width: 0.40, height: 0.42),
                        subjectSource: .face, subjectTypeHint: .person, subjectName: "person",
                        subjectConfidence: 0.78, subjectStableFrames: 10, faceCount: 1,
                        frame: frame, motionStability: 0.90, motionDelta: 0.01)
}

final class PerformanceTests: XCTestCase {

    // MARK: Frame analysis

    func testFrameAnalyzerThroughputOnPreviewSizedBuffers() {
        let a = texturedBuffer(seed: 0)
        let b = texturedBuffer(seed: 1)
        let box = NormRect(x: 0.30, y: 0.25, width: 0.40, height: 0.42)

        // Warm up once so first-call allocation is not measured.
        _ = FrameAnalyzer.analyze(current: a, previous: nil, subjectBox: box, subjectPresent: true)

        let iterations = 12
        let start = Date()
        var last: FrameMetrics = .empty
        for i in 0..<iterations {
            last = FrameAnalyzer.analyze(current: i % 2 == 0 ? a : b, previous: a,
                                         subjectBox: box, subjectPresent: true)
        }
        let elapsed = Date().timeIntervalSince(start)

        // Debug builds on CI runners are far slower than release; the bound is deliberately loose
        // (a 128x96 frame should take single-digit milliseconds in release).
        XCTAssertLessThan(elapsed, 20.0, "12 preview frames took \(elapsed)s")
        XCTAssertTrue(last.whole.mean.isFinite)
        XCTAssertGreaterThan(last.whole.mean, 0.10)
        XCTAssertLessThan(last.whole.mean, 0.90)
        XCTAssertGreaterThan(last.sharpness, 0.05)
        XCTAssertGreaterThan(last.edgeDensity, 0.02)
        XCTAssertNotNil(last.subjectLuma)
        XCTAssertNotNil(last.backgroundLuma)
        XCTAssertEqual(last.frameDelta, FrameAnalyzer.meanAbsDiff(b, a), accuracy: 1e-9)
    }

    func testFrameAnalyzerHandlesDegenerateBuffersWithoutCrashing() {
        let invalid = RGBABuffer(width: 8, height: 8, pixels: [0, 0, 0])
        let metrics = FrameAnalyzer.analyze(current: invalid, previous: nil,
                                            subjectBox: nil, subjectPresent: false)
        XCTAssertEqual(metrics, .empty)

        let tiny = RGBABuffer.solid(width: 1, height: 1, r: 120, g: 120, b: 120)
        let tinyMetrics = FrameAnalyzer.analyze(current: tiny, previous: tiny,
                                                subjectBox: NormRect(x: 0, y: 0, width: 1, height: 1),
                                                subjectPresent: true)
        XCTAssertTrue(tinyMetrics.whole.mean.isFinite)
        XCTAssertEqual(tinyMetrics.sharpness, 0)
        XCTAssertEqual(tinyMetrics.edgeDensity, 0)
        XCTAssertEqual(tinyMetrics.frameDelta, 0, accuracy: 1e-12)

        let flat = RGBABuffer.solid(width: 16, height: 16, r: 100, g: 100, b: 100)
        let flatMetrics = FrameAnalyzer.analyze(current: flat, previous: nil,
                                                subjectBox: nil, subjectPresent: false)
        XCTAssertEqual(flatMetrics.whole.stdDev, 0, accuracy: 1e-9)
        XCTAssertEqual(flatMetrics.sharpness, 0, accuracy: 1e-9)
        XCTAssertEqual(flatMetrics.edgeDensity, 0, accuracy: 1e-9)
    }

    // MARK: Bounded scene state

    func testSceneSignatureAlwaysHasFixedGridSize() {
        let preview = SceneSignature.make(from: texturedBuffer(), grid: 12)
        XCTAssertEqual(preview.cells.count, 144)
        XCTAssertEqual(preview.grid, 12)

        // Degenerate and invalid inputs still produce the same bounded grid, never a partial array.
        let onePixel = SceneSignature.make(from: RGBABuffer.solid(width: 1, height: 1, r: 0, g: 0, b: 0))
        XCTAssertEqual(onePixel.cells.count, 144)
        let invalid = SceneSignature.make(from: RGBABuffer(width: 4, height: 4, pixels: [1, 2, 3]))
        XCTAssertEqual(invalid.cells.count, 144)
        let coarse = SceneSignature.make(from: texturedBuffer(), grid: 8)
        XCTAssertEqual(coarse.cells.count, 64)
    }

    func testDistanceIsSymmetricAndBoundedForEveryPair() {
        let signatures = [
            SceneSignature.make(from: RGBABuffer.solid(width: 32, height: 24, r: 0, g: 0, b: 0)),
            SceneSignature.make(from: RGBABuffer.solid(width: 32, height: 24, r: 255, g: 255, b: 255)),
            SceneSignature.make(from: texturedBuffer()),
        ]
        for a in signatures {
            for b in signatures {
                let d = a.distance(to: b)
                XCTAssertGreaterThanOrEqual(d, 0)
                XCTAssertLessThanOrEqual(d, 1)
                XCTAssertEqual(d, b.distance(to: a), accuracy: 1e-12)
            }
            XCTAssertEqual(a.distance(to: a), 0, accuracy: 1e-12)
        }
        // Mismatched grids fail safe to the maximum distance.
        XCTAssertEqual(signatures[0].distance(to: SceneSignature.make(from: texturedBuffer(), grid: 8)), 1)
    }

    // MARK: Remote request throttling

    func testIdenticalFramesNeverTriggerRepeatedRemoteRequests() {
        var detector = SceneChangeDetector()
        let sig = SceneSignature.make(from: texturedBuffer(), grid: 12)
        var now = 100.0
        detector.markRequested(signature: sig, mode: .automatic, at: now)

        var requests = 0
        for _ in 0..<200 {
            now += 0.1
            if detector.shouldRequest(signature: sig, mode: .automatic, now: now,
                                      hasFreshAnalysis: true, sceneChangedBySubject: false) {
                requests += 1
                detector.markRequested(signature: sig, mode: .automatic, at: now)
            }
        }
        XCTAssertEqual(requests, 0, "an unchanged scene must not be re-sent to the remote model")

        // A real scene change after the minimum interval does trigger one request.
        let different = SceneSignature.make(from: RGBABuffer.solid(width: 128, height: 96, r: 240, g: 240, b: 240))
        now += 0.1
        XCTAssertTrue(detector.shouldRequest(signature: different, mode: .automatic, now: now,
                                             hasFreshAnalysis: true, sceneChangedBySubject: false))
        detector.markRequested(signature: different, mode: .automatic, at: now)
        now += 0.1
        XCTAssertFalse(detector.shouldRequest(signature: different, mode: .automatic, now: now,
                                              hasFreshAnalysis: true, sceneChangedBySubject: false))
    }

    func testRequestRateIsBoundedDuringContinuousSceneChanges() {
        var detector = SceneChangeDetector()
        var now = 0.0
        var requests = 0
        // 30 seconds of frames at 4.5 Hz where every frame looks different.
        for i in 0..<135 {
            now += 1.0 / 4.5
            let level = UInt8((i * 7) % 255)
            let sig = SceneSignature.make(from: RGBABuffer.solid(width: 32, height: 24, r: level, g: level, b: level))
            if detector.shouldRequest(signature: sig, mode: .portrait, now: now,
                                      hasFreshAnalysis: true, sceneChangedBySubject: false) {
                requests += 1
                detector.markRequested(signature: sig, mode: .portrait, at: now)
            }
        }
        // minInterval is 2.5 s → at most 30 / 2.5 + 1 requests regardless of how much the scene moves.
        XCTAssertLessThanOrEqual(requests, 13, "remote requests were not throttled: \(requests)")
        XCTAssertGreaterThanOrEqual(requests, 1)
    }

    func testBackoffIsCappedAfterManyFailures() {
        let detector = SceneChangeDetector()
        XCTAssertEqual(detector.backoff(forFailures: 0), 0)
        XCTAssertEqual(detector.backoff(forFailures: 1), 6.0, accuracy: 1e-9)
        XCTAssertEqual(detector.backoff(forFailures: 2), 12.0, accuracy: 1e-9)
        XCTAssertEqual(detector.backoff(forFailures: 3), 24.0, accuracy: 1e-9)
        XCTAssertEqual(detector.backoff(forFailures: 4), 30.0, accuracy: 1e-9)
        XCTAssertEqual(detector.backoff(forFailures: 100_000), 30.0, accuracy: 1e-9)
    }

    func testFailureStateIsBoundedAndRecovers() {
        var detector = SceneChangeDetector()
        let sig = SceneSignature.make(from: texturedBuffer(), grid: 12)
        var now = 0.0
        for _ in 0..<500 {
            now += 1.0
            detector.markRequested(signature: sig, mode: .automatic, at: now)
            detector.markFailed(at: now)
        }
        // Still in a capped backoff window, never a runaway delay or an unlocked retry loop.
        XCTAssertTrue(detector.isInBackoff(now: now + 1.0))
        XCTAssertFalse(detector.isInBackoff(now: now + 31.0))
        XCTAssertFalse(detector.shouldRequest(signature: sig, mode: .automatic, now: now + 1.0,
                                              hasFreshAnalysis: false, sceneChangedBySubject: true))

        detector.markSucceeded()
        XCTAssertFalse(detector.isInBackoff(now: now + 1.0))
    }

    func testCancelledRequestReleasesThrottleImmediately() {
        var detector = SceneChangeDetector()
        let sig = SceneSignature.make(from: texturedBuffer(), grid: 12)
        detector.markRequested(signature: sig, mode: .automatic, at: 10.0)
        XCTAssertFalse(detector.shouldRequest(signature: sig, mode: .automatic, now: 10.1,
                                              hasFreshAnalysis: true, sceneChangedBySubject: false))
        detector.noteCancelled()
        XCTAssertTrue(detector.shouldRequest(signature: sig, mode: .automatic, now: 10.1,
                                             hasFreshAnalysis: false, sceneChangedBySubject: false))
    }

    // MARK: Evaluator / decision loop

    func testEvaluatorAndDecisionLoopThroughput() {
        let signals = cleanPortraitSignals()
        let modes = PhotographyMode.allCases

        // Warm up.
        _ = DecisionEngine.decide(local: LocalEvaluator.evaluate(signals, mode: .portrait), remote: nil,
                                  remoteIsFresh: false, mode: .portrait, signals: signals)

        let iterations = 300
        let start = Date()
        var lastDecision: CoachDecision?
        for i in 0..<iterations {
            let mode = modes[i % modes.count]
            let local = LocalEvaluator.evaluate(signals, mode: mode)
            let decision = DecisionEngine.decide(local: local, remote: nil, remoteIsFresh: false,
                                                 mode: mode, signals: signals)
            XCTAssertTrue(decision.scores.all.allSatisfy { (0...100).contains($0) })
            lastDecision = decision
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 10.0, "\(iterations) evaluate+decide cycles took \(elapsed)s")
        XCTAssertNotNil(lastDecision)
        XCTAssertFalse(lastDecision?.tip.isEmpty ?? true)
        XCTAssertFalse(lastDecision?.instruction.title.isEmpty ?? true)
    }

    func testStabilityMeterStaysBoundedUnderExtremeInput() {
        var meter = StabilityMeter()
        for delta in [0.0, 0.01, 0.12, 1.0, 50.0, -3.0, 0.0001] {
            let value = meter.update(frameDelta: delta, sceneChanged: false)
            XCTAssertTrue(value.isFinite)
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThanOrEqual(value, 1)
        }
        for _ in 0..<1000 {
            let value = meter.update(frameDelta: 0, sceneChanged: true)
            XCTAssertLessThanOrEqual(value, 0.5)
            XCTAssertGreaterThanOrEqual(value, 0)
        }
    }

    // MARK: Payload size

    func testPayloadStaysUnderBackendBase64LimitForPreviewJpeg() {
        // The app sends a small preview JPEG (~576 px long edge, ~100–160 KB). Base64 inflates by 4/3.
        let jpeg = Data(repeating: 0xAB, count: 120_000)
        let assessment = LocalEvaluator.evaluate(cleanPortraitSignals(), mode: .portrait)
        let payload = LocalContextBuilder.payload(assessment: assessment, signals: cleanPortraitSignals(),
                                                  mode: .portrait, jpeg: jpeg, jpegWidth: 576, jpegHeight: 768)
        // 2_100_000 is the backend's max image_base64 length (see backend/app/schema.py).
        XCTAssertLessThan(payload.imageBase64.count, 2_100_000)
        XCTAssertEqual(payload.imageBase64.count, ((120_000 + 2) / 3) * 4)
        XCTAssertEqual(Data(base64Encoded: payload.imageBase64), jpeg)
    }
}
