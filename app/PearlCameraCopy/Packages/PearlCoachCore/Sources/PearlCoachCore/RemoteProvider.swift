// Remote VLM provider: sends one resized JPEG + local context to the backend, validates the reply.
// No API keys live in the app; the backend URL/token come from Info.plist build settings.
import Foundation

public struct LocalContextPayload: Codable, Equatable {
    public var subjectType: String
    public var subjectName: String
    public var subjectConfidence: Double
    public var subjectBox: [Double]?
    public var localScores: [String: Int]
    public var issues: [String]
    public var measured: [String: Double]
    public var compositionStyle: String
    public var isFrontCamera: Bool

    enum CodingKeys: String, CodingKey {
        case subjectType = "subject_type"
        case subjectName = "subject_name"
        case subjectConfidence = "subject_confidence"
        case subjectBox = "subject_box"
        case localScores = "local_scores"
        case issues, measured
        case compositionStyle = "composition_style"
        case isFrontCamera = "is_front_camera"
    }
}

public struct CoachRequestPayload: Codable, Equatable {
    public var mode: String
    public var imageBase64: String
    public var imageWidth: Int
    public var imageHeight: Int
    public var localContext: LocalContextPayload
    public var client: String

    enum CodingKeys: String, CodingKey {
        case mode
        case imageBase64 = "image_base64"
        case imageWidth = "image_width"
        case imageHeight = "image_height"
        case localContext = "local_context"
        case client
    }

    public init(mode: String, imageBase64: String, imageWidth: Int, imageHeight: Int,
                localContext: LocalContextPayload, client: String = "pearl-camera-ios/2.0") {
        self.mode = mode
        self.imageBase64 = imageBase64
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.localContext = localContext
        self.client = client
    }
}

public enum LocalContextBuilder {
    public static func context(assessment: LocalAssessment, signals: LocalSignals,
                               mode: PhotographyMode) -> LocalContextPayload {
        let s = assessment.scores
        let scores: [String: Int] = [
            "subject": s.subject,
            "composition": s.composition,
            "lighting": s.lighting,
            "background": s.background,
            "technical_quality": s.technicalQuality,
            "photographic_potential": s.photographicPotential,
        ]
        let issues = assessment.issues.map { issue -> String in
            String(format: "%@:%.2f", issue.kind.rawValue, issue.severity)
        }
        var measured: [String: Double] = [
            "stability": assessment.stability,
            "motion_delta": signals.motionDelta,
        ]
        if let f = signals.frame {
            measured["mean_luma"] = f.whole.mean
            measured["contrast"] = f.whole.stdDev
            measured["shadow_clip"] = f.whole.shadowClip
            measured["highlight_clip"] = f.whole.highlightClip
            measured["warmth"] = f.warmth
            measured["sharpness"] = f.sharpness
            measured["edge_density"] = f.edgeDensity
            measured["subject_coverage"] = f.subjectCoverage
            if let sl = f.subjectLuma { measured["subject_luma"] = sl }
            if let bl = f.backgroundLuma { measured["background_luma"] = bl }
        }
        if let h = signals.horizonDegrees { measured["horizon_degrees"] = h }
        if let roll = signals.faceRollDegrees { measured["face_roll_degrees"] = roll }

        let box: [Double]? = assessment.subjectBox.map { [ $0.x, $0.y, $0.width, $0.height ] }

        return LocalContextPayload(
            subjectType: assessment.subjectType.rawValue,
            subjectName: signals.subjectName,
            subjectConfidence: assessment.subjectConfidence,
            subjectBox: box,
            localScores: scores,
            issues: issues,
            measured: measured,
            compositionStyle: assessment.compositionStyle.rawValue,
            isFrontCamera: signals.isFrontCamera
        )
    }

    public static func payload(assessment: LocalAssessment, signals: LocalSignals, mode: PhotographyMode,
                               jpeg: Data, jpegWidth: Int, jpegHeight: Int) -> CoachRequestPayload {
        CoachRequestPayload(
            mode: mode.rawValue,
            imageBase64: jpeg.base64EncodedString(),
            imageWidth: jpegWidth,
            imageHeight: jpegHeight,
            localContext: context(assessment: assessment, signals: signals, mode: mode)
        )
    }
}

public enum CoachProviderError: Error, Equatable {
    case notConfigured
    case invalidEndpoint
    case invalidResponse
    case httpStatus(Int)
    case timeout
    case cancelled
    case invalidAnalysis(String)
    case transport(String)
}

public protocol CoachTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionCoachTransport: CoachTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CoachProviderError.invalidResponse
        }
        return (data, http)
    }
}

public struct RemoteCoachConfig: Equatable {
    public var endpoint: URL
    public var bearerToken: String?
    public var timeout: TimeInterval
    public var maxRetries: Int
    public var retryDelayNanoseconds: UInt64

    public init(endpoint: URL, bearerToken: String? = nil, timeout: TimeInterval = 8,
                maxRetries: Int = 1, retryDelayNanoseconds: UInt64 = 400_000_000) {
        self.endpoint = endpoint
        self.bearerToken = bearerToken
        self.timeout = timeout
        self.maxRetries = maxRetries
        self.retryDelayNanoseconds = retryDelayNanoseconds
    }
}

public final class RemoteCoachProvider {
    public let config: RemoteCoachConfig
    private let transport: CoachTransport

    public init(config: RemoteCoachConfig, transport: CoachTransport = URLSessionCoachTransport()) {
        self.config = config
        self.transport = transport
    }

    public func analyze(payload: CoachRequestPayload) async throws -> CoachAnalysis {
        guard RemoteEndpoint.isAllowed(config.endpoint) else {
            throw CoachProviderError.invalidEndpoint
        }
        let body: Data
        do {
            body = try JSONEncoder().encode(payload)
        } catch {
            throw CoachProviderError.transport("request encode failed")
        }

        var attempt = 0
        while true {
            if Task.isCancelled { throw CoachProviderError.cancelled }
            do {
                let (data, http) = try await transport.send(makeRequest(body: body))
                if (200...299).contains(http.statusCode) {
                    do {
                        return try CoachAnalysis.decode(from: data)
                    } catch let e as AnalysisValidationError {
                        throw CoachProviderError.invalidAnalysis(e.errorDescription ?? "invalid analysis")
                    }
                }
                throw CoachProviderError.httpStatus(http.statusCode)
            } catch let e as CoachProviderError {
                if !isRetryable(e) || attempt >= config.maxRetries { throw e }
                attempt += 1
                try await pause()
            } catch is CancellationError {
                throw CoachProviderError.cancelled
            } catch let e as URLError {
                let mapped: CoachProviderError
                switch e.code {
                case .cancelled: mapped = .cancelled
                case .timedOut: mapped = .timeout
                default: mapped = .transport(e.localizedDescription)
                }
                if !isRetryable(mapped) || attempt >= config.maxRetries { throw mapped }
                attempt += 1
                try await pause()
            } catch {
                let mapped = CoachProviderError.transport(error.localizedDescription)
                if attempt >= config.maxRetries { throw mapped }
                attempt += 1
                try await pause()
            }
        }
    }

    private func makeRequest(body: Data) -> URLRequest {
        var request = URLRequest(url: config.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = config.timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = config.bearerToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        return request
    }

    private func isRetryable(_ error: CoachProviderError) -> Bool {
        switch error {
        case .timeout, .transport:
            return true
        case .httpStatus(let code):
            return code == 429 || (500...599).contains(code)
        default:
            return false
        }
    }

    private func pause() async throws {
        if config.retryDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: config.retryDelayNanoseconds)
        }
        if Task.isCancelled { throw CoachProviderError.cancelled }
    }
}

public enum RemoteEndpoint {
    public static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "10.0.2.2"
    }

    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && isLocal(url)
    }

    /// Accepts https URLs and http only for local development hosts.
    public static func validate(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        return isAllowed(url) ? url : nil
    }
}

public struct CoachConfig: Equatable {
    public var backendURL: URL?
    public var backendToken: String?

    public init(backendURL: URL?, backendToken: String?) {
        self.backendURL = backendURL
        self.backendToken = backendToken
    }

    public static let empty = CoachConfig(backendURL: nil, backendToken: nil)
}

public enum CoachConfigLoader {
    public static let urlKey = "CoachBackendURL"
    public static let tokenKey = "CoachBackendToken"

    public static func load(infoDictionary: [String: Any]) -> CoachConfig {
        let rawURL = (infoDictionary[urlKey] as? String) ?? ""
        let rawToken = ((infoDictionary[tokenKey] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return CoachConfig(backendURL: RemoteEndpoint.validate(rawURL),
                           backendToken: rawToken.isEmpty ? nil : rawToken)
    }
}

public enum SubjectTypeGuesser {
    public static func guess(labels: [String]) -> SubjectType {
        guard !labels.isEmpty else { return .other }
        let joined = labels.map { $0.lowercased() }.joined(separator: " ")
        func has(_ words: [String]) -> Bool {
            words.contains { joined.contains($0) }
        }
        if has(["person", "people", "face", "portrait", "woman", "child", "selfie", "human", "man "]) { return .person }
        if has(["dog", "cat", "animal", "pet", "bird", "horse", "puppy", "kitten", "mammal"]) { return .animal }
        if has(["food", "dish", "pizza", "burger", "cake", "dessert", "coffee", "drink", "fruit", "meal", "plate", "bread"]) { return .food }
        if has(["building", "architecture", "house", "tower", "bridge", "skyscraper", "church", "castle", "facade"]) { return .building }
        if has(["landscape", "mountain", "sky", "beach", "forest", "ocean", "sea", "sunset", "valley", "field", "cloud"]) { return .landscape }
        if has(["flower", "plant", "tree", "leaf", "garden"]) { return .plant }
        if has(["car", "vehicle", "truck", "motorcycle", "bicycle", "boat", "train", "airplane"]) { return .vehicle }
        if has(["text", "document", "sign", "letter"]) { return .text }
        return .object
    }
}

public enum CameraAuthorizationState: Equatable {
    case authorized, notDetermined, denied, restricted
}

public enum CameraAccessDecision: Equatable {
    case start
    case requestPermission
    case showMessage(String)
}

public enum CameraAccessPolicy {
    public static let deniedMessage = "Camera access is off — enable it in iOS Settings → Privacy & Security → Camera."
    public static let restrictedMessage = "Camera access is restricted on this device."

    public static func decision(for state: CameraAuthorizationState) -> CameraAccessDecision {
        switch state {
        case .authorized: return .start
        case .notDetermined: return .requestPermission
        case .denied: return .showMessage(deniedMessage)
        case .restricted: return .showMessage(restrictedMessage)
        }
    }
}
