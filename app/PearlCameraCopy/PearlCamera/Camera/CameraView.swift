// Main camera screen: preview + coach banner + zoom/mode/shutter controls + overlays + settings sheet.
import SwiftUI
import CoreMotion
import AVFoundation
import PearlCoachCore

// MARK: - Small overlays

struct GridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            Path { p in
                for i in 1...2 {
                    p.move(to: CGPoint(x: w * CGFloat(i) / 3, y: 0))
                    p.addLine(to: CGPoint(x: w * CGFloat(i) / 3, y: h))
                    p.move(to: CGPoint(x: 0, y: h * CGFloat(i) / 3))
                    p.addLine(to: CGPoint(x: w, y: h * CGFloat(i) / 3))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 0.7)
        }
    }
}

final class MotionModel: ObservableObject {
    @Published var roll: Double = 0
    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let m = motion else { return }
            let g = m.gravity
            self?.roll = atan2(g.x, -g.y)
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }
}

struct LevelOverlay: View {
    @StateObject private var motion = MotionModel()

    var body: some View {
        GeometryReader { geo in
            let level = abs(motion.roll) < 0.03
            ZStack {
                Rectangle()
                    .fill(level ? Color.green : Color.white.opacity(0.65))
                    .frame(width: 140, height: 2)
                    .rotationEffect(.radians(-motion.roll))
                Rectangle()
                    .fill(Color.white.opacity(0.5))
                    .frame(width: 2, height: 12)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear { motion.start() }
        .onDisappear { motion.stop() }
    }
}

// MARK: - Camera screen

struct CameraView: View {
    @EnvironmentObject var store: ShotStore
    @StateObject private var model = CameraViewModel()

    @State private var grid = false
    @State private var level = false
    @State private var ringLight = false
    @State private var showSettings = false
    @State private var showLibrary = false
    @State private var editingShot: Shot?
    @State private var showDetail = false

    private var coach: CoachState { model.coachState }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: model.session, coachState: model.coachState,
                          sessionState: model.sessionState, ringLight: ringLight)
                .ignoresSafeArea()

            if grid { GridOverlay().ignoresSafeArea() }
            if level { LevelOverlay().allowsHitTesting(false) }

            if model.shutterFlash {
                Color.white.ignoresSafeArea()
            }

            if let c = model.countdown {
                Text("\(c)")
                    .font(.system(size: 110, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(30)
                    .background(.black.opacity(0.35), in: Circle())
            }

            VStack(spacing: 0) {
                topBar
                coachBanner
                if let err = model.errorText {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(.red.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 24)
                }
                Spacer()
                momentPill
                bottomBar
            }
        }
        .statusBarHidden(true)
        .onAppear {
            model.store = store
            model.start()
        }
        .onDisappear { model.stop() }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(model: model, grid: $grid, level: $level)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showLibrary) {
            LibraryView().environmentObject(store)
        }
        .fullScreenCover(item: $editingShot) { shot in
            EditorView(shot: shot).environmentObject(store)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 16) {
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 18, weight: .semibold))
            }
            Button { showLibrary = true } label: {
                Image(systemName: "photo.stack").font(.system(size: 18, weight: .semibold))
            }
            if model.hasFlash && model.position == .back {
                Button { model.cycleFlash() } label: {
                    Image(systemName: model.flashMode.systemImage)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(model.flashMode == .off ? .white : .yellow)
                }
            }
            if model.position == .front {
                Button { ringLight.toggle() } label: {
                    Image(systemName: ringLight ? "sun.max.fill" : "sun.max")
                        .font(.system(size: 18, weight: .semibold))
                }
            }
            Spacer()
            if model.proRawAvailable {
                Button { model.proRaw.toggle() } label: {
                    Text("RAW")
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(model.proRaw ? Color.white : Color.black.opacity(0.45), in: Capsule())
                        .foregroundStyle(model.proRaw ? .black : .white)
                }
            }
            Button { model.coachEnabled.toggle() } label: {
                ZStack {
                    Circle()
                        .fill(model.coachEnabled ? Color.white : Color.black.opacity(0.45))
                        .frame(width: 46, height: 46)
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(model.coachEnabled ? .black : .white)
                }
            }
            .accessibilityLabel("Camera coach")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.top, 10)
    }

    // MARK: Coach banner

    @ViewBuilder private var coachBanner: some View {
        if model.coachEnabled || model.burstTotal > 0 {
            VStack(spacing: 8) {
                if model.burstTotal > 0 {
                    Text("\(model.burstTaken) of \(model.burstTotal)")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.black.opacity(0.55), in: Capsule())
                }
                if model.coachEnabled {
                    coachCard
                }
            }
            .padding(.top, 8)
        }
    }

    private var session: CoachSessionState? { model.sessionState }

    private var coachCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(stateColor).frame(width: 8, height: 8)
                Text(statusText)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(stateColor)
                    .textCase(.uppercase)
                Spacer(minLength: 0)
                if coach.isAnalyzingRemote {
                    ProgressView().scaleEffect(0.6).tint(.white)
                }
            }
            if let session, let opp = session.selectedOpportunity {
                HStack(spacing: 6) {
                    Text("SELECTED")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.yellow, in: Capsule())
                    Text(opp.visualLabel)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer(minLength: 0)
                }
            }
            if !instructionText.isEmpty {
                Text(instructionText)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let session, !session.guidance.momentGuidance.isEmpty,
               session.moment.state != .scanning {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(session.moment.state.title.uppercased())
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white.opacity(0.65))
                    Text(session.guidance.momentGuidance)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(momentColor(session.moment.state))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !sceneSummaryText.isEmpty {
                Text(sceneSummaryText)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !tipText.isEmpty {
                Text(tipText)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let scores = coach.scores {
                DisclosureGroup(isExpanded: $showDetail) {
                    VStack(alignment: .leading, spacing: 6) {
                        scoreRow("Subject", scores.subject)
                        scoreRow("Composition", scores.composition)
                        scoreRow("Lighting", scores.lighting)
                        scoreRow("Background", scores.background)
                        scoreRow("Technical", scores.technicalQuality)
                        scoreRow("Potential", scores.photographicPotential)
                        Text(detailFootnote)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.top, 2)
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Why this score")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .tint(.white.opacity(0.8))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 16)
        .animation(.easeInOut(duration: 0.2), value: coach.phase)
        .animation(.easeInOut(duration: 0.2), value: session?.guidance.instruction)
        .animation(.easeInOut(duration: 0.2), value: session?.moment.state)
    }

    // MARK: v3 guidance derivations (every line comes from live session state)

    private var statusText: String {
        if let line = session?.guidance.analysisStatus, !line.isEmpty { return line }
        return coach.stateLabel.isEmpty ? "Analyzing scene" : coach.stateLabel
    }

    private var instructionText: String {
        if let session {
            let line = session.guidance.instruction
            if !line.isEmpty { return line }
        }
        if !coach.instructionTitle.isEmpty { return coach.instructionTitle }
        return coach.instructionText
    }

    private var sceneSummaryText: String {
        if let text = session?.guidance.sceneSummary, !text.isEmpty { return text }
        return coach.sceneSummary
    }

    private var tipText: String {
        if let tip = session?.guidance.tip, !tip.isEmpty { return tip }
        return coach.tip
    }

    private func momentColor(_ state: MomentState) -> Color {
        switch state {
        case .readyToCapture, .momentDetected, .captured: return .green
        case .waitingForMoment, .compositionLocked: return .yellow
        default: return .white
        }
    }

    @ViewBuilder private var momentPill: some View {
        if model.coachEnabled, let session = session,
           session.moment.state != .scanning,
           !session.guidance.momentGuidance.isEmpty {
            VStack(spacing: 2) {
                Text(session.moment.state.title.uppercased())
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
                Text(session.guidance.momentGuidance)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(momentColor(session.moment.state))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
            .animation(.easeInOut(duration: 0.2), value: session.moment.state)
        }
    }

    private var stateColor: Color {
        if let state = session?.moment.state {
            switch state {
            case .readyToCapture, .momentDetected, .captured: return .green
            case .composing, .opportunityFound, .compositionLocked, .waitingForMoment: return .yellow
            case .scanning: break
            }
        }
        switch coach.phase {
        case .ready: return .green
        case .needsAdjustment, .notReady: return .yellow
        case .uncertain: return .orange
        default: return .white
        }
    }

    private var detailFootnote: String {
        var parts: [String] = []
        parts.append("Confidence \(Int((coach.confidence * 100).rounded()))%")
        switch coach.source {
        case .remote: parts.append("AI visual analysis")
        case .local: parts.append("On-device analysis")
        case .none: break
        }
        if let detail = session?.guidance.analysisDetail, !detail.isEmpty { parts.append(detail) }
        if !coach.remoteNote.isEmpty { parts.append(coach.remoteNote) }
        return parts.joined(separator: " · ")
    }

    private func scoreRow(_ name: String, _ value: Int) -> some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 84, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule().fill(Color.white.opacity(0.85))
                        .frame(width: geo.size.width * CGFloat(max(0, min(100, value))) / 100)
                }
            }
            .frame(height: 5)
            Text("\(value)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 26, alignment: .trailing)
        }
    }

    // MARK: Bottom controls

    private var bottomBar: some View {
        VStack(spacing: 14) {
            if model.coachEnabled {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(PhotographyMode.allCases) { mode in
                            Button { model.coachingMode = mode } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: mode.symbol).font(.system(size: 11, weight: .semibold))
                                    Text(mode.title).font(.system(size: 12, weight: .bold, design: .rounded))
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(model.coachingMode == mode ? Color.white : Color.black.opacity(0.45), in: Capsule())
                                .foregroundStyle(model.coachingMode == mode ? Color.black : Color.white)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                if let session = session, session.opportunities.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(session.opportunities, id: \.id) { opp in
                                let active = opp.id == session.selectedOpportunityID
                                Button { model.selectOpportunity(opp.id) } label: {
                                    Text(opp.visualLabel)
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(active ? Color.yellow : Color.black.opacity(0.45), in: Capsule())
                                        .foregroundStyle(active ? Color.black : Color.white)
                                }
                                .accessibilityLabel("Select \(opp.label)")
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            HStack(spacing: 10) {
                ForEach(model.zoomStops) { stop in
                    Button { model.setZoom(stop.logical) } label: {
                        let active = abs(model.currentZoom - stop.logical) < 0.01
                        Text(stop.label)
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .frame(width: 44, height: 44)
                            .background(active ? Color.white : Color.black.opacity(0.45), in: Circle())
                            .foregroundStyle(active ? Color.black : Color.white)
                    }
                }
            }

            HStack(spacing: 28) {
                ForEach(CaptureMode.allCases, id: \.self) { m in
                    Button { model.mode = m } label: {
                        Text(m.title)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(model.mode == m ? .yellow : .white.opacity(0.7))
                    }
                }
            }

            HStack {
                Button { openLastShot() } label: {
                    Group {
                        if let first = store.shots.first, let thumb = store.thumbnail(for: first) {
                            Image(uiImage: thumb).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 20))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 54, height: 54)
                    .background(Color.white.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                Spacer()
                Button { model.shutterPressed() } label: {
                    ZStack {
                        Circle().stroke(Color.white, lineWidth: 4).frame(width: 78, height: 78)
                        Circle().fill(model.burstRunning ? Color.red : Color.white)
                            .frame(width: 64, height: 64)
                            .scaleEffect(model.isCapturing ? 0.86 : 1)
                    }
                }
                .disabled(model.countdown != nil)
                Spacer()
                Button { model.flip() } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                }
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 16)
        }
    }

    private func openLastShot() {
        if let first = store.shots.first { editingShot = first }
    }
}

// MARK: - Settings sheet

struct SettingsSheet: View {
    @ObservedObject var model: CameraViewModel
    @Binding var grid: Bool
    @Binding var level: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    Toggle("Grid", isOn: $grid)
                    Toggle("Level", isOn: $level)
                    Picker("Timer", selection: $model.timerSeconds) {
                        Text("Off").tag(0)
                        Text("3s").tag(3)
                        Text("10s").tag(10)
                    }
                }
                Section("Burst") {
                    Stepper("Photos: \(model.burstCount)", value: $model.burstCount, in: 1...20)
                    VStack(alignment: .leading) {
                        Text("Interval: \(Int(model.burstInterval))s")
                        Slider(value: $model.burstInterval, in: 1...10, step: 1)
                    }
                }
                Section("Camera Coach") {
                    Picker("Photography mode", selection: $model.coachingMode) {
                        ForEach(PhotographyMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Text(model.coachingMode.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Toggle("Remote AI analysis", isOn: $model.remoteConsent)
                        .disabled(!model.remoteAvailable)
                    Text(Self.remoteDisclosure(available: model.remoteAvailable))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }

    static func remoteDisclosure(available: Bool) -> String {
        if !available {
            return "On-device coach is active. Remote visual analysis is not configured in this build (no backend URL set), so no images leave your phone."
        }
        return "When enabled, a resized JPEG of selected frames — never every frame — is sent over HTTPS to the analysis backend for scene understanding. The backend does not store images. You can turn this off at any time."
    }
}
