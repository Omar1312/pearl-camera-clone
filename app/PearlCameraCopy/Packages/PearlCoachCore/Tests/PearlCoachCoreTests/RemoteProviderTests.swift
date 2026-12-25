// Remote provider behaviour against a mock transport: contract, validation, retry, timeout, cancel.
import XCTest
@testable import PearlCoachCore

private let endpointURL = URL(string: "https://coach.example.com/v1/analyze")!

private func httpResponse(_ status: Int) -> HTTPURLResponse {
    HTTPURLResponse(url: endpointURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
}

private let validAnalysisJSON = """
{
  "scene_summary": "A person centered in the frame with even light.",
  "subject": {"type": "person", "confidence": 0.85},
  "scores": {"subject": 84, "composition": 78, "lighting": 80, "background": 74, "technical_quality": 86, "photographic_potential": 80},
  "verdict": "needs_adjustment",
  "main_issue": "The background is slightly distracting.",
  "instruction": {"title": "Clean the background", "description": "Shift a step to the side to remove the bright sign behind the subject.", "movement": "change_angle"},
  "ready_to_capture": false,
  "confidence": 0.82
}
"""

private func analysisJSON(subjectScore: Int = 84, verdict: String = "needs_adjustment",
                          ready: Bool = false, movement: String = "change_angle") -> Data {
    Data("""
    {
      "scene_summary": "A person centered in the frame with even light.",
      "subject": {"type": "person", "confidence": 0.85},
      "scores": {"subject": \(subjectScore), "composition": 78, "lighting": 80, "background": 74, "technical_quality": 86, "photographic_potential": 80},
      "verdict": "\(verdict)",
      "main_issue": "The background is slightly distracting.",
      "instruction": {"title": "Clean the background", "description": "Shift a step to the side.", "movement": "\(movement)"},
      "ready_to_capture": \(ready),
      "confidence": 0.82
    }
    """.utf8)
}

private func samplePayload() -> CoachRequestPayload {
    let ctx = LocalContextPayload(
        subjectType: "person", subjectName: "person", subjectConfidence: 0.8,
        subjectBox: [0.3, 0.25, 0.4, 0.42],
        localScores: ["subject": 80, "composition": 76, "lighting": 80, "background": 80,
                      "technical_quality": 84, "photographic_potential": 80],
        issues: [], measured: ["stability": 0.9], compositionStyle: "centered", isFrontCamera: false
    )
    return CoachRequestPayload(mode: "portrait", imageBase64: "AQID", imageWidth: 576, imageHeight: 768,
                               localContext: ctx)
}

private final class MockTransport: CoachTransport {
    private let lock = NSLock()
    private var responses: [Result<(Data, HTTPURLResponse), Error>]
    private(set) var requests: [URLRequest] = []

    init(_ responses: [Result<(Data, HTTPURLResponse), Error>]) {
        self.responses = responses
    }

    var callCount: Int {
        lock.lock(); defer { lock.unlock() }
        return requests.count
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        let next: Result<(Data, HTTPURLResponse), Error>
        if responses.count > 1 {
            next = responses.removeFirst()
        } else if let only = responses.first {
            next = only
        } else {
            next = .failure(CoachProviderError.transport("mock exhausted"))
        }
        lock.unlock()
        return try next.get()
    }
}

private final class SlowTransport: CoachTransport {
    private let lock = NSLock()
    private var calls = 0

    var callCount: Int {
        lock.lock(); defer { lock.unlock() }
        return calls
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock(); calls += 1; lock.unlock()
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return (Data(validAnalysisJSON.utf8), httpResponse(200))
    }
}

private func makeProvider(_ responses: [Result<(Data, HTTPURLResponse), Error>],
                          token: String? = "test-token", maxRetries: Int = 1) -> (RemoteCoachProvider, MockTransport) {
    let mock = MockTransport(responses)
    let config = RemoteCoachConfig(endpoint: endpointURL, bearerToken: token, timeout: 3,
                                   maxRetries: maxRetries, retryDelayNanoseconds: 0)
    return (RemoteCoachProvider(config: config, transport: mock), mock)
}

private func ok(_ data: Data = Data(validAnalysisJSON.utf8)) -> Result<(Data, HTTPURLResponse), Error> {
    .success((data, httpResponse(200)))
}

final class RemoteProviderTests: XCTestCase {

    func testSuccessfulAnalyzeSendsContractAndReturnsValidatedAnalysis() async throws {
        let (provider, mock) = makeProvider([ok()])
        let payload = samplePayload()
        let analysis = try await provider.analyze(payload: payload)

        XCTAssertEqual(analysis.verdict, .needsAdjustment)
        XCTAssertEqual(analysis.scores.subject, 84)
        XCTAssertEqual(analysis.instruction.movement, .changeAngle)
        XCTAssertEqual(analysis.confidence, 0.82, accuracy: 0.0001)
        XCTAssertFalse(analysis.readyToCapture)

        XCTAssertEqual(mock.callCount, 1)
        let request = try XCTUnwrap(mock.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, endpointURL)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(request.timeoutInterval, 3)

        let body = try XCTUnwrap(request.httpBody)
        let decoded = try JSONDecoder().decode(CoachRequestPayload.self, from: body)
        XCTAssertEqual(decoded, payload)
        XCTAssertEqual(decoded.mode, "portrait")
        XCTAssertEqual(decoded.imageBase64, "AQID")
        XCTAssertEqual(decoded.imageWidth, 576)
        XCTAssertEqual(decoded.imageHeight, 768)
        XCTAssertEqual(decoded.localContext.localScores.count, 6)
    }

    func testNoTokenOmitsAuthorizationHeader() async throws {
        let (provider, mock) = makeProvider([ok()], token: nil)
        _ = try await provider.analyze(payload: samplePayload())
        let request = try XCTUnwrap(mock.requests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testInvalidJSONResponseThrowsInvalidAnalysis() async {
        let (provider, _) = makeProvider([ok(Data("not json at all".utf8))])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected invalidAnalysis")
        } catch let e as CoachProviderError {
            guard case .invalidAnalysis(let message) = e else {
                return XCTFail("expected invalidAnalysis, got \(e)")
            }
            XCTAssertFalse(message.isEmpty)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testEmptyResponseBodyThrowsInvalidAnalysis() async {
        let (provider, _) = makeProvider([ok(Data())])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected invalidAnalysis")
        } catch let e as CoachProviderError {
            guard case .invalidAnalysis = e else { return XCTFail("expected invalidAnalysis, got \(e)") }
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testOutOfRangeScoreResponseIsRejected() async {
        let (provider, mock) = makeProvider([ok(analysisJSON(subjectScore: 120))])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected invalidAnalysis")
        } catch let e as CoachProviderError {
            guard case .invalidAnalysis(let message) = e else {
                return XCTFail("expected invalidAnalysis, got \(e)")
            }
            XCTAssertTrue(message.contains("outside 0...100"), "message: \(message)")
        } catch {
            XCTFail("unexpected error \(error)")
        }
        // Validation failures are not retried.
        XCTAssertEqual(mock.callCount, 1)
    }

    func testInconsistentReadyFlagIsRejected() async {
        let (provider, mock) = makeProvider([ok(analysisJSON(verdict: "ready", ready: false))])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected invalidAnalysis")
        } catch let e as CoachProviderError {
            guard case .invalidAnalysis(let message) = e else {
                return XCTFail("expected invalidAnalysis, got \(e)")
            }
            XCTAssertTrue(message.contains("ready_to_capture"), "message: \(message)")
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(mock.callCount, 1)
    }

    func testUnknownMovementIsRejected() async {
        let (provider, _) = makeProvider([ok(analysisJSON(movement: "teleport"))])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected invalidAnalysis")
        } catch let e as CoachProviderError {
            guard case .invalidAnalysis(let message) = e else {
                return XCTFail("expected invalidAnalysis, got \(e)")
            }
            XCTAssertTrue(message.contains("teleport"), "message: \(message)")
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testServerErrorRetriesThenSucceeds() async throws {
        let (provider, mock) = makeProvider([.success((Data(), httpResponse(500))), ok()])
        let analysis = try await provider.analyze(payload: samplePayload())
        XCTAssertEqual(analysis.verdict, .needsAdjustment)
        XCTAssertEqual(mock.callCount, 2)
    }

    func testServerErrorExhaustsRetries() async {
        let (provider, mock) = makeProvider([
            .success((Data(), httpResponse(500))),
            .success((Data(), httpResponse(503))),
        ])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected httpStatus")
        } catch let e as CoachProviderError {
            XCTAssertEqual(e, .httpStatus(503))
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(mock.callCount, 2)
    }

    func testMaxRetriesZeroMakesSingleAttempt() async {
        let (provider, mock) = makeProvider([.success((Data(), httpResponse(500)))], maxRetries: 0)
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected httpStatus")
        } catch let e as CoachProviderError {
            XCTAssertEqual(e, .httpStatus(500))
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(mock.callCount, 1)
    }

    func testClientErrorIsNotRetried() async {
        let (provider, mock) = makeProvider([.success((Data(), httpResponse(400)))])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected httpStatus")
        } catch let e as CoachProviderError {
            XCTAssertEqual(e, .httpStatus(400))
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(mock.callCount, 1)
    }

    func testRateLimitIsRetried() async throws {
        let (provider, mock) = makeProvider([.success((Data(), httpResponse(429))), ok()])
        _ = try await provider.analyze(payload: samplePayload())
        XCTAssertEqual(mock.callCount, 2)
    }

    func testTimeoutIsRetriedThenSurfaces() async {
        let (provider, mock) = makeProvider([
            .failure(URLError(.timedOut)),
            .failure(URLError(.timedOut)),
        ])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected timeout")
        } catch let e as CoachProviderError {
            XCTAssertEqual(e, .timeout)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(mock.callCount, 2)
    }

    func testTransportErrorRetriesThenSucceeds() async throws {
        let (provider, mock) = makeProvider([.failure(URLError(.cannotConnectToHost)), ok()])
        _ = try await provider.analyze(payload: samplePayload())
        XCTAssertEqual(mock.callCount, 2)
    }

    func testCancelledURLerrorIsNotRetried() async {
        let (provider, mock) = makeProvider([.failure(URLError(.cancelled))])
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected cancelled")
        } catch let e as CoachProviderError {
            XCTAssertEqual(e, .cancelled)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(mock.callCount, 1)
    }

    func testInvalidEndpointRejectedBeforeSending() async {
        let mock = MockTransport([ok()])
        let config = RemoteCoachConfig(endpoint: URL(string: "http://api.example.com/v1/analyze")!,
                                       bearerToken: nil, timeout: 3, maxRetries: 0, retryDelayNanoseconds: 0)
        let provider = RemoteCoachProvider(config: config, transport: mock)
        do {
            _ = try await provider.analyze(payload: samplePayload())
            XCTFail("expected invalidEndpoint")
        } catch let e as CoachProviderError {
            XCTAssertEqual(e, .invalidEndpoint)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(mock.callCount, 0)
    }

    func testCancellingTaskDuringRequestThrowsCancelled() async {
        let slow = SlowTransport()
        let config = RemoteCoachConfig(endpoint: endpointURL, bearerToken: "tok", timeout: 10,
                                       maxRetries: 1, retryDelayNanoseconds: 0)
        let provider = RemoteCoachProvider(config: config, transport: slow)
        let payload = samplePayload()
        let task = Task { try await provider.analyze(payload: payload) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch let e as CoachProviderError {
            XCTAssertEqual(e, .cancelled)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(slow.callCount, 1)
    }

    func testRemoteDecisionFlowAfterSuccessfulAnalysis() async throws {
        let (provider, _) = makeProvider([ok(analysisJSON(verdict: "ready", ready: true))])
        let signals = LocalSignals(
            subjectBox: NormRect(x: 0.30, y: 0.25, width: 0.40, height: 0.42),
            subjectSource: .face, subjectTypeHint: .person, subjectName: "person",
            subjectConfidence: 0.78, subjectStableFrames: 10, faceCount: 1,
            frame: FrameMetrics(
                whole: LumaStats(mean: 0.50, stdDev: 0.15, shadowClip: 0.01, highlightClip: 0.01,
                                 p10: 0.35, p50: 0.50, p90: 0.65),
                subjectLuma: 0.55, backgroundLuma: 0.45, subjectCoverage: 0.168,
                warmth: 0.02, sharpness: 0.55, frameDelta: 0.01, edgeDensity: 0.15),
            horizonDegrees: nil, motionStability: 0.90, motionDelta: 0.01
        )
        let local = LocalEvaluator.evaluate(signals, mode: .portrait)
        let remote = try await provider.analyze(payload: samplePayload())
        let decision = DecisionEngine.decide(local: local, remote: remote, remoteIsFresh: true,
                                             mode: .portrait, signals: signals)
        XCTAssertEqual(decision.source, .remote)
        XCTAssertEqual(decision.verdict, .ready)
        XCTAssertTrue(decision.readyToCapture)
        XCTAssertEqual(decision.mainIssue, "")
        XCTAssertEqual(decision.instruction.movement, .holdSteady)
        XCTAssertFalse(decision.tip.isEmpty)
    }
}
