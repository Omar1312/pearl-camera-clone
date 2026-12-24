// Editor: filter strip, 8 adjustments, auto balance, white frames, caption, date stamp, EXIF print.
// Edits are a recipe (Shot) stored next to the original — change later, nothing is destructive.
import SwiftUI
import UIKit

final class EditorRenderer: ObservableObject {
    @Published var preview: UIImage?

    private let queue = DispatchQueue(label: "pearl.editor", qos: .userInitiated)
    private var pending: (Shot, URL, Bool)?
    private var scheduled = false

    func render(shot: Shot, url: URL, includeFrame: Bool) {
        queue.async {
            self.pending = (shot, url, includeFrame)
            if !self.scheduled {
                self.scheduled = true
                self.queue.asyncAfter(deadline: .now() + 0.08) { self.tick() }
            }
        }
    }

    private func tick() {
        guard let job = pending else { scheduled = false; return }
        pending = nil
        let base = FilterEngine.shared.render(shot: job.0, originalURL: job.1, maxDimension: 900)
        var out = base
        if job.2, let base {
            out = FrameRenderer.compose(photo: base, style: job.0.frame, capture: job.0.capture, date: job.0.createdAt)
        }
        DispatchQueue.main.async { self.preview = out }
        if pending != nil {
            queue.asyncAfter(deadline: .now() + 0.08) { self.tick() }
        } else {
            scheduled = false
        }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct EditorView: View {
    @EnvironmentObject var store: ShotStore
    @Environment(\.dismiss) private var dismiss
    @State var draft: Shot
    @StateObject private var renderer = EditorRenderer()
    @State private var showShare = false
    @State private var shareURL: URL?
    @State private var toast: String?

    init(shot: Shot) {
        _draft = State(initialValue: shot)
    }

    private var originalURL: URL { store.originalURL(for: draft) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    previewView
                    filterSection
                    adjustSection
                    frameSection
                    metaSection
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 24)
            }
            .navigationTitle("Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        store.update(draft)
                        dismiss()
                    }
                    .bold()
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { autoBalance() } label: { Image(systemName: "wand.and.stars") }
                    Button { saveToPhotos() } label: { Image(systemName: "square.and.arrow.down") }
                    Button { share() } label: { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
        .onAppear { renderer.render(shot: draft, url: originalURL, includeFrame: true) }
        .onChange(of: draft) { _, newValue in
            renderer.render(shot: newValue, url: originalURL, includeFrame: true)
        }
        .sheet(isPresented: $showShare) {
            if let url = shareURL {
                ActivityView(items: [url])
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.footnote.bold())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.75), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(.bottom, 20)
            }
        }
    }

    // MARK: Preview

    private var previewView: some View {
        Group {
            if let img = renderer.preview {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.black.opacity(0.25))
                    .frame(height: 320)
                    .overlay(ProgressView())
            }
        }
        .frame(maxHeight: 460)
    }

    // MARK: Filters

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FILM FILTERS").font(.caption.bold()).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FilterPreset.all) { preset in
                        Button {
                            draft.filterID = preset.id
                        } label: {
                            Text(preset.name)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(draft.filterID == preset.id ? Color.white : Color.white.opacity(0.12),
                                            in: Capsule())
                                .foregroundStyle(draft.filterID == preset.id ? .black : .white)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if draft.filterID != "none" {
                HStack {
                    Text("Strength").font(.caption)
                    Slider(value: $draft.filterStrength, in: 0...1)
                    Text("\(Int(draft.filterStrength * 100))")
                        .font(.caption.monospacedDigit())
                        .frame(width: 32, alignment: .trailing)
                }
            }
        }
    }

    // MARK: Adjustments

    private var adjustSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ADJUST").font(.caption.bold()).foregroundStyle(.secondary)
            sliderRow("Exposure", \.exposure)
            sliderRow("Contrast", \.contrast)
            sliderRow("Saturation", \.saturation)
            sliderRow("Warmth", \.warmth)
            sliderRow("Fade", \.fade, range: 0...1)
            sliderRow("Grain", \.grain, range: 0...1)
            sliderRow("Vignette", \.vignette, range: 0...1)
            sliderRow("Sharpness", \.sharpness, range: 0...1)
        }
    }

    private func sliderRow(_ title: String, _ kp: WritableKeyPath<Adjustments, Double>,
                           range: ClosedRange<Double> = -1...1) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 78, alignment: .leading)
            Slider(value: Binding(
                get: { draft.adjustments[keyPath: kp] },
                set: { draft.adjustments[keyPath: kp] = $0 }
            ), in: range)
            Text(String(format: "%.2f", draft.adjustments[keyPath: kp]))
                .font(.caption2.monospacedDigit())
                .frame(width: 40, alignment: .trailing)
        }
    }

    private func autoBalance() {
        draft.adjustments = FilterEngine.shared.autoAdjustments(originalURL: originalURL)
    }

    // MARK: Frames

    private var frameSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FRAME").font(.caption.bold()).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FrameCatalog.all, id: \.id) { item in
                        Button {
                            draft.frame.frameID = item.id
                        } label: {
                            Text(item.name)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(draft.frame.frameID == item.id ? Color.white : Color.white.opacity(0.12),
                                            in: Capsule())
                                .foregroundStyle(draft.frame.frameID == item.id ? .black : .white)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            TextField("Caption (hand-lettered on the frame)", text: $draft.frame.caption)
                .textFieldStyle(.roundedBorder)
            Toggle("Date stamp", isOn: $draft.frame.dateStamp)
            Toggle("Print camera details on frame", isOn: $draft.frame.exifStamp)
        }
    }

    // MARK: Meta

    private var metaSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            let line = [draft.capture.shutter, draft.capture.aperture, draft.capture.iso, draft.capture.camera]
                .compactMap { $0 }.joined(separator: "  ·  ")
            if !line.isEmpty {
                Text(line)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            if let tip = draft.coachTip, !tip.isEmpty {
                Text("Coach tip: \(tip)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Export

    private func renderFull() -> UIImage? {
        guard let base = FilterEngine.shared.render(shot: draft, originalURL: originalURL) else { return nil }
        return FrameRenderer.compose(photo: base, style: draft.frame, capture: draft.capture, date: draft.createdAt)
    }

    private func saveToPhotos() {
        guard let img = renderFull() else { return }
        PhotoExport.saveToPhotos(img)
        showToast("Saved to Photos")
    }

    private func share() {
        guard let img = renderFull(), let url = PhotoExport.writeTempJPEG(img) else { return }
        shareURL = url
        showShare = true
    }

    private func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { toast = nil }
    }
}
