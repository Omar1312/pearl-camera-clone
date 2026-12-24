// Library persistence: Documents/PearlCamera/Shots/<uuid>/{original.<ext>, shot.json} + rendered thumbs.
// (No iCloud sync: free-account sideload profiles cannot carry the CloudKit capability.)
import UIKit
import Combine

final class ShotStore: ObservableObject {
    @Published private(set) var shots: [Shot] = []
    @Published private(set) var thumbs: [UUID: UIImage] = [:]

    private let fm = FileManager.default
    private let root: URL
    private let shotsDir: URL

    init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        root = docs.appendingPathComponent("PearlCamera", isDirectory: true)
        shotsDir = root.appendingPathComponent("Shots", isDirectory: true)
        try? fm.createDirectory(at: shotsDir, withIntermediateDirectories: true)
        load()
    }

    private func dir(_ id: UUID) -> URL { shotsDir.appendingPathComponent(id.uuidString, isDirectory: true) }
    func originalURL(for shot: Shot) -> URL { dir(shot.id).appendingPathComponent("original.\(shot.originalExt)") }
    private func jsonURL(_ id: UUID) -> URL { dir(id).appendingPathComponent("shot.json") }

    static func guessExtension(_ data: Data) -> String {
        let h = [UInt8](data.prefix(12))
        if h.count >= 3, h[0] == 0xFF, h[1] == 0xD8 { return "jpg" }
        if h.count >= 8, h[0] == 0x89, h[1] == 0x50, h[2] == 0x4E, h[3] == 0x47 { return "png" }
        let head = String(bytes: h, encoding: .ascii) ?? ""
        if head.contains("heic") || head.contains("heix") || head.contains("mif1") { return "heic" }
        return "jpg"
    }

    // MARK: Load

    private func load() {
        guard let dirs = try? fm.contentsOfDirectory(at: shotsDir, includingPropertiesForKeys: nil) else { return }
        var loaded: [Shot] = []
        let dec = JSONDecoder()
        for d in dirs {
            let j = d.appendingPathComponent("shot.json")
            if let data = try? Data(contentsOf: j), let s = try? dec.decode(Shot.self, from: data) {
                loaded.append(s)
            }
        }
        shots = loaded.sorted { $0.createdAt > $1.createdAt }
        for s in shots { refreshThumb(s) }
    }

    // MARK: Mutate

    @discardableResult
    func add(originalData: Data, ext: String, shot: Shot) -> Shot {
        var s = shot
        s.originalExt = ext
        try? fm.createDirectory(at: dir(s.id), withIntermediateDirectories: true)
        try? originalData.write(to: originalURL(for: s), options: .atomic)
        saveJSON(s)
        shots.insert(s, at: 0)
        refreshThumb(s)
        return s
    }

    func update(_ shot: Shot) {
        saveJSON(shot)
        if let i = shots.firstIndex(where: { $0.id == shot.id }) { shots[i] = shot }
        refreshThumb(shot)
    }

    func delete(_ shot: Shot) {
        try? fm.removeItem(at: dir(shot.id))
        shots.removeAll { $0.id == shot.id }
        thumbs[shot.id] = nil
    }

    private func saveJSON(_ shot: Shot) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(shot) {
            try? data.write(to: jsonURL(shot.id), options: .atomic)
        }
    }

    // MARK: Render

    func refreshThumb(_ shot: Shot) {
        let url = originalURL(for: shot)
        let id = shot.id
        DispatchQueue.global(qos: .userInitiated).async {
            let base = FilterEngine.shared.render(shot: shot, originalURL: url, maxDimension: 480)
            var img: UIImage?
            if let base {
                img = FrameRenderer.compose(photo: base, style: shot.frame, capture: shot.capture, date: shot.createdAt)
            }
            DispatchQueue.main.async {
                if let img { self.thumbs[id] = img }
            }
        }
    }

    func thumbnail(for shot: Shot) -> UIImage? { thumbs[shot.id] }

    /// Full-size filter + frame composite.
    func rendered(shot: Shot) -> UIImage? {
        guard let base = FilterEngine.shared.render(shot: shot, originalURL: originalURL(for: shot)) else { return nil }
        return FrameRenderer.compose(photo: base, style: shot.frame, capture: shot.capture, date: shot.createdAt)
    }
}
