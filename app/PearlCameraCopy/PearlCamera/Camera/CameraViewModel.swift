// Camera session + capture + coach driver.
// Capture path: AVCaptureSession(.photo) → photoOutput(JPEG | Apple ProRAW DNG) → ShotStore.add.
// Coach path:   videoOutput frames (~4.5 Hz) → CoachEngine (Vision) → published CoachState.
import AVFoundation
import UIKit
import Combine
import ImageIO
import PearlCoachCore

enum CaptureMode: String, CaseIterable {
    case photo, burst
    var title: String { self == .photo ? "PHOTO" : "BURST" }
}

struct ZoomStop: Identifiable, Hashable {
    let id = UUID()
    let logical: Double
    var label: String {
        if logical == logical.rounded() { return "\(Int(logical))×" }
        return String(format: "%.1f×", logical)
    }
}

final class CameraViewModel: NSObject, ObservableObject {

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "pearl.session")
    private let videoQueue = DispatchQueue(label: "pearl.video", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var currentDevice: AVCaptureDevice?
    private var currentInput: AVCaptureDeviceInput?
    private var wideFactor: CGFloat = 1
    private var configured = false

    private var coachController: CoachController!
    private var lastCoachTime: CFAbsoluteTime = 0
    private var lastCoachPhase: CoachPhase = .idle
    private var lastTip: String = ""

    private struct CoachSettingsSnapshot {
        var mode: PhotographyMode = .automatic
        var remoteAllowed = false
    }
    private let settingsLock = NSLock()
    private var coachSettings = CoachSettingsSnapshot()

    static let modeKey = "pearl.coach.mode"
    static let consentKey = "pearl.coach.remoteConsent"

    private let sceneSnapshotLock = NSLock()
    private var latestSceneSnapshot: CaptureSceneSnapshot?
    private var pendingCaptureScene: CaptureSceneSnapshot?

    private var rawFlags: [Int64: Bool] = [:]
    private let rawFlagsLock = NSLock()
    private var capturing = false

    private var countdownTimer: Timer?
    private var burstTimer: Timer?

    weak var store: ShotStore?

    // MARK: Published UI state

    @Published var isReady = false
    @Published var coachEnabled = false {
        didSet {
            if !coachEnabled {
                lastCoachPhase = .idle
                DispatchQueue.main.async {
                    self.coachState = .idle
                    self.sessionState = nil
                }
                sceneSnapshotLock.lock()
                latestSceneSnapshot = nil
                pendingCaptureScene = nil
                sceneSnapshotLock.unlock()
                videoQueue.async { self.coachController.reset() }
            }
        }
    }
    @Published var coachState: CoachState = .idle
    /// v3.0 live session state: ranked opportunities, labels, plan, moment machine, guidance.
    @Published var sessionState: CoachSessionState?
    @Published var coachingMode: PhotographyMode = .automatic {
        didSet {
            guard oldValue != coachingMode else { return }
            UserDefaults.standard.set(coachingMode.rawValue, forKey: Self.modeKey)
            updateCoachSettings()
        }
    }
    @Published var remoteConsent: Bool = false {
        didSet {
            guard oldValue != remoteConsent else { return }
            UserDefaults.standard.set(remoteConsent, forKey: Self.consentKey)
            updateCoachSettings()
            videoQueue.async { self.coachController.remoteConsentChanged() }
        }
    }
    @Published var remoteAvailable = false
    @Published var zoomStops: [ZoomStop] = [ZoomStop(logical: 1)]
    @Published var currentZoom: Double = 1
    @Published var position: AVCaptureDevice.Position = .back
    @Published var hasFlash = false
    @Published var flashMode: FlashMode = .auto
    @Published var proRaw = false
    @Published var proRawAvailable = false
    @Published var isCapturing = false
    @Published var shutterFlash = false
    @Published var errorText: String?
    @Published var timerSeconds: Int = 0
    @Published var mode: CaptureMode = .photo
    @Published var burstCount: Int = 5
    @Published var burstInterval: Double = 2
    @Published var countdown: Int?
    @Published var burstTaken: Int = 0
    @Published var burstTotal: Int = 0
    @Published var lastSaved: Shot?

    enum FlashMode: String, CaseIterable {
        case auto = "AUTO", on = "ON", off = "OFF"
        var next: FlashMode { self == .auto ? .on : (self == .on ? .off : .auto) }
        var systemImage: String {
            switch self {
            case .auto: return "bolt.badge.a.fill"
            case .on: return "bolt.fill"
            case .off: return "bolt.slash.fill"
            }
        }
        var avFlash: AVCaptureDevice.FlashMode {
            switch self {
            case .auto: return .auto
            case .on: return .on
            case .off: return .off
            }
        }
    }

    // MARK: Lifecycle

    override init() {
        super.init()
        coachController = CoachController(callbackQueue: videoQueue)
        remoteAvailable = coachController.backendConfigured
        if let raw = UserDefaults.standard.string(forKey: Self.modeKey),
           let saved = PhotographyMode(rawValue: raw) {
            coachingMode = saved
        }
        remoteConsent = UserDefaults.standard.bool(forKey: Self.consentKey)
        updateCoachSettings()
    }

    private func updateCoachSettings() {
        settingsLock.lock()
        coachSettings = CoachSettingsSnapshot(mode: coachingMode, remoteAllowed: remoteConsent && remoteAvailable)
        settingsLock.unlock()
    }

    private func currentCoachSettings() -> (PhotographyMode, Bool) {
        settingsLock.lock()
        defer { settingsLock.unlock() }
        return (coachSettings.mode, coachSettings.remoteAllowed)
    }

    func start() {
        let state: CameraAuthorizationState
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: state = .authorized
        case .notDetermined: state = .notDetermined
        case .restricted: state = .restricted
        default: state = .denied
        }
        switch CameraAccessPolicy.decision(for: state) {
        case .start:
            sessionQueue.async {
                self.configureIfNeeded()
                if !self.session.isRunning { self.session.startRunning() }
            }
        case .requestPermission:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.start()
                } else {
                    DispatchQueue.main.async { self?.errorText = CameraAccessPolicy.deniedMessage }
                }
            }
        case .showMessage(let message):
            DispatchQueue.main.async { self.errorText = message }
        }
    }

    func stop() {
        sessionQueue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true
        session.beginConfiguration()
        session.sessionPreset = .photo

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
            if photoOutput.isAppleProRAWSupported { photoOutput.isAppleProRAWEnabled = true }
        }

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }

        if let device = preferredDevice(position: .back) { attach(device) }
        session.commitConfiguration()
        DispatchQueue.main.async { self.isReady = true }
        refreshZoomUI()
    }

    // MARK: Devices

    private func preferredDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
            : [.builtInTrueDepthCamera, .builtInWideAngleCamera]
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: position).devices
        for type in types {
            if let match = devices.first(where: { $0.deviceType == type }) { return match }
        }
        return devices.first
    }

    /// Call on sessionQueue, inside an open beginConfiguration/commitConfiguration pair.
    private func attach(_ device: AVCaptureDevice) {
        do {
            let input = try AVCaptureDeviceInput(device: device)
            if let old = currentInput { session.removeInput(old) }
            guard session.canAddInput(input) else { return }
            session.addInput(input)
            currentInput = input
            currentDevice = device
            wideFactor = (device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera) ? 2 : 1
            if let connection = photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        } catch {
            DispatchQueue.main.async { self.errorText = error.localizedDescription }
        }
    }

    private func refreshZoomUI() {
        guard let device = currentDevice else { return }
        let minLogical = Double(1 / wideFactor)
        let maxLogical = Double(min(device.maxAvailableVideoZoomFactor, 15) / wideFactor)
        let candidates: [Double] = wideFactor > 1 ? [0.5, 1, 2, 5, 8] : [1, 2, 3]
        var stops = candidates.filter { $0 >= minLogical - 0.001 && $0 <= maxLogical + 0.001 }
        if stops.isEmpty { stops = [1] }
        let flash = device.hasFlash
        let pos = device.position
        let rawAvailable = photoOutput.isAppleProRAWSupported && pos == .back
        DispatchQueue.main.async {
            self.zoomStops = stops.map { ZoomStop(logical: $0) }
            self.currentZoom = 1
            self.hasFlash = flash
            self.position = pos
            self.proRawAvailable = rawAvailable
            if !rawAvailable { self.proRaw = false }
        }
    }

    func cycleFlash() { flashMode = flashMode.next }

    func setZoom(_ logical: Double) {
        sessionQueue.async {
            guard let device = self.currentDevice else { return }
            do {
                try device.lockForConfiguration()
                let raw = CGFloat(logical) * self.wideFactor
                device.videoZoomFactor = max(1, min(raw, device.maxAvailableVideoZoomFactor))
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.currentZoom = logical }
            } catch {}
        }
    }

    private func bumpZoom(factor: CGFloat) {
        sessionQueue.async {
            guard let device = self.currentDevice else { return }
            do {
                try device.lockForConfiguration()
                let raw = max(1, min(device.videoZoomFactor * factor, device.maxAvailableVideoZoomFactor))
                device.ramp(toVideoZoomFactor: raw, withRate: 4)
                device.unlockForConfiguration()
                DispatchQueue.main.async { self.currentZoom = Double(raw / self.wideFactor) }
            } catch {}
        }
    }

    func flip() {
        sessionQueue.async {
            let next: AVCaptureDevice.Position = (self.currentDevice?.position == .back) ? .front : .back
            guard let device = self.preferredDevice(position: next) else { return }
            self.session.beginConfiguration()
            self.attach(device)
            self.session.commitConfiguration()
            self.videoQueue.async { self.coachController.reset() }
            self.refreshZoomUI()
        }
    }

    // MARK: Shutter / timer / burst

    var burstRunning: Bool { burstTotal > 0 }

    func shutterPressed() {
        if burstTotal > 0 { cancelBurst(); return }
        if countdown != nil { cancelCountdown(); return }
        if timerSeconds > 0 {
            startCountdown(timerSeconds)
        } else {
            beginSequence()
        }
    }

    private func startCountdown(_ from: Int) {
        DispatchQueue.main.async {
            self.countdown = from
            self.countdownTimer?.invalidate()
            self.countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
                guard let self else { t.invalidate(); return }
                if let c = self.countdown, c > 1 {
                    self.countdown = c - 1
                } else {
                    t.invalidate()
                    self.countdownTimer = nil
                    self.countdown = nil
                    self.beginSequence()
                }
            }
        }
    }

    private func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdown = nil
    }

    private func beginSequence() {
        if mode == .photo {
            _ = capturePhoto()
            return
        }
        let total = max(1, min(20, burstCount))
        burstTotal = total
        burstTaken = 0
        fireBurstShot()
        burstTimer?.invalidate()
        burstTimer = Timer.scheduledTimer(withTimeInterval: max(1, burstInterval), repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            if self.burstTaken >= self.burstTotal {
                self.finishBurst()
                return
            }
            self.fireBurstShot()
        }
    }

    private func fireBurstShot() {
        if capturePhoto() {
            burstTaken += 1
            if burstTaken >= burstTotal { finishBurst() }
        }
    }

    private func finishBurst() {
        burstTimer?.invalidate()
        burstTimer = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.burstTotal = 0
            self.burstTaken = 0
        }
    }

    private func cancelBurst() {
        burstTimer?.invalidate()
        burstTimer = nil
        burstTotal = 0
        burstTaken = 0
    }

    // MARK: Opportunity selection (recalculates plan + moment in place)

    func selectOpportunity(_ id: String) {
        videoQueue.async { [weak self] in
            guard let self, let state = self.coachController.selectOpportunity(id: id) else { return }
            DispatchQueue.main.async {
                guard self.coachEnabled else { return }
                self.sessionState = state
            }
        }
    }

    func cycleOpportunity() {
        videoQueue.async { [weak self] in
            guard let self, let state = self.coachController.cycleOpportunity() else { return }
            DispatchQueue.main.async {
                guard self.coachEnabled else { return }
                self.sessionState = state
            }
        }
    }

    // MARK: Photo capture

    /// Marks the user's explicit capture in the moment state machine (video queue owns controller state).
    private func notifyCoachCaptured() {
        guard coachEnabled else { return }
        videoQueue.async { [weak self] in
            guard let self else { return }
            let state = self.coachController.markCaptured()
            DispatchQueue.main.async {
                guard self.coachEnabled else { return }
                self.sessionState = state
            }
        }
    }

    @discardableResult
    func capturePhoto() -> Bool {
        rawFlagsLock.lock()
        if capturing {
            rawFlagsLock.unlock()
            return false
        }
        capturing = true
        rawFlagsLock.unlock()

        // Preserve the selected opportunity / mode / scene / moment at the moment of capture.
        sceneSnapshotLock.lock()
        pendingCaptureScene = latestSceneSnapshot
        sceneSnapshotLock.unlock()

        sessionQueue.async {
            guard let device = self.currentDevice else {
                self.finishCapture()
                return
            }
            let rawOK = self.proRaw && self.photoOutput.isAppleProRAWEnabled
                && !self.photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
                && device.position == .back
            let settings: AVCapturePhotoSettings
            if rawOK {
                settings = AVCapturePhotoSettings(
                    rawPixelFormatType: self.photoOutput.availableRawPhotoPixelFormatTypes[0],
                    processedFormat: nil)
            } else {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            }
            if device.hasFlash { settings.flashMode = self.flashMode.avFlash }
            settings.photoQualityPrioritization = .quality

            self.rawFlagsLock.lock()
            self.rawFlags[settings.uniqueID] = rawOK
            self.rawFlagsLock.unlock()

            self.photoOutput.capturePhoto(with: settings, delegate: self)
            DispatchQueue.main.async {
                self.isCapturing = true
                self.flashShutter()
            }
        }
        return true
    }

    private func finishCapture() {
        rawFlagsLock.lock()
        capturing = false
        rawFlagsLock.unlock()
    }

    private func flashShutter() {
        shutterFlash = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.shutterFlash = false
        }
    }

    static func captureInfo(from metadata: [String: Any]) -> CaptureInfo {
        var info = CaptureInfo()
        if let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            if let et = exif[kCGImagePropertyExifExposureTime as String] as? Double, et > 0 {
                info.shutter = String(format: "1/%.0f", 1.0 / et)
            }
            if let fn = exif[kCGImagePropertyExifFNumber as String] as? Double, fn > 0 {
                info.aperture = String(format: "ƒ%.1f", fn)
            }
            if let arr = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let iso = arr.first {
                info.iso = "ISO \(iso.intValue)"
            }
        }
        if let tiff = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            info.camera = tiff[kCGImagePropertyTIFFModel as String] as? String
        }
        return info
    }
}

// MARK: - Video frames → coach

extension CameraViewModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard coachEnabled, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastCoachTime > 0.22 else { return }
        lastCoachTime = now

        let front = currentDevice?.position == .front
        let orientation: CGImagePropertyOrientation = front ? .leftMirrored : .right
        let (mode, remoteAllowed) = currentCoachSettings()

        coachController.process(pixelBuffer: pb, orientation: orientation, front: front,
                                mode: mode, remoteAllowed: remoteAllowed) { [weak self] update in
            guard let self else { return }
            let state = update.state
            if state.phase != self.lastCoachPhase {
                self.lastCoachPhase = state.phase
            }
            DispatchQueue.main.async {
                guard self.coachEnabled else { return }
                self.coachState = state
                self.sessionState = update.session
                if !state.tip.isEmpty { self.lastTip = state.tip }
                if let snap = update.session?.snapshot {
                    self.sceneSnapshotLock.lock()
                    self.latestSceneSnapshot = snap
                    self.sceneSnapshotLock.unlock()
                }
            }
            if update.shouldAutoZoom {
                self.bumpZoom(factor: 1.25)
            }
        }
    }
}

// MARK: - Photo delegate

extension CameraViewModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let uid = photo.resolvedSettings.uniqueID
        rawFlagsLock.lock()
        let isRaw = rawFlags.removeValue(forKey: uid) ?? false
        rawFlagsLock.unlock()
        finishCapture()
        notifyCoachCaptured()

        if let error {
            DispatchQueue.main.async {
                self.isCapturing = false
                self.errorText = error.localizedDescription
            }
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            DispatchQueue.main.async { self.isCapturing = false }
            return
        }

        var shot = Shot()
        shot.capture = Self.captureInfo(from: photo.metadata)
        let tip = lastTip
        shot.coachTip = tip.isEmpty ? nil : tip
        sceneSnapshotLock.lock()
        let sceneSnapshot = pendingCaptureScene
        pendingCaptureScene = nil
        sceneSnapshotLock.unlock()
        shot.coachScene = sceneSnapshot
        let ext = isRaw ? "dng" : "jpg"

        DispatchQueue.main.async {
            self.isCapturing = false
            if let store = self.store {
                let saved = store.add(originalData: data, ext: ext, shot: shot)
                self.lastSaved = saved
            }
        }
    }
}
