// Models: one Shot = an original photo file + a non-destructive recipe (filter, adjustments, frame).
import Foundation
import CoreGraphics
import PearlCoachCore

struct Adjustments: Codable, Hashable {
    var exposure: Double = 0     // -1…1 → ±2 EV
    var contrast: Double = 0     // -1…1
    var saturation: Double = 0   // -1…1
    var warmth: Double = 0       // -1…1 (negative = cooler)
    var fade: Double = 0         // 0…1 shadow lift
    var grain: Double = 0        // 0…1
    var vignette: Double = 0     // 0…1
    var sharpness: Double = 0    // 0…1
}

struct FrameStyle: Codable, Hashable {
    var frameID: String = "none"   // none | thin | medium | instant | square
    var caption: String = ""
    var dateStamp: Bool = false
    var exifStamp: Bool = false
}

struct CaptureInfo: Codable, Hashable {
    var shutter: String?
    var aperture: String?
    var iso: String?
    var camera: String?
}

struct Shot: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var filterID: String = "none"
    var filterStrength: Double = 0.85
    var adjustments: Adjustments = Adjustments()
    var frame: FrameStyle = FrameStyle()
    var capture: CaptureInfo = CaptureInfo()
    var coachTip: String? = nil
    /// v3.0 capture context: selected opportunity, effective mode, scene info and moment state.
    var coachScene: CaptureSceneSnapshot? = nil
    var originalExt: String = "jpg"   // jpg | png | heic | dng
}

// One film look. Values are multipliers/offsets applied by FilterEngine; strength blends toward identity.
struct FilterPreset: Identifiable, Hashable {
    let id: String
    let name: String
    var exposure: Double = 0
    var contrast: Double = 1
    var saturation: Double = 1
    var warmth: Double = 0
    var fade: Double = 0
    var grain: Double = 0
    var vignette: Double = 0
    var sepia: Double = 0
    var monochrome: Bool = false

    static let all: [FilterPreset] = [
        .init(id: "none", name: "Original"),
        .init(id: "ember", name: "Ember", exposure: -0.05, contrast: 1.08, saturation: 1.06, warmth: 0.50, fade: 0.04, grain: 0.22, vignette: 0.26),
        .init(id: "gold", name: "Gold", exposure: 0.10, contrast: 1.03, saturation: 1.12, warmth: 0.36, fade: 0.06, grain: 0.18, vignette: 0.16),
        .init(id: "dune", name: "Dune", exposure: 0.05, contrast: 0.96, saturation: 0.84, warmth: 0.44, fade: 0.20, grain: 0.22, vignette: 0.10),
        .init(id: "haze", name: "Haze", exposure: 0.13, contrast: 0.86, saturation: 0.90, warmth: -0.14, fade: 0.36, grain: 0.10, vignette: 0.00),
        .init(id: "rose", name: "Rose", exposure: 0.08, contrast: 1.00, saturation: 1.04, warmth: 0.26, fade: 0.12, grain: 0.16, vignette: 0.12),
        .init(id: "chrome", name: "Chrome", exposure: 0.00, contrast: 1.16, saturation: 1.18, warmth: -0.24, fade: 0.02, grain: 0.08, vignette: 0.16),
        .init(id: "silver", name: "Silver", contrast: 1.10, fade: 0.08, grain: 0.24, vignette: 0.20, monochrome: true),
        .init(id: "noir", name: "Noir", exposure: -0.10, contrast: 1.36, fade: 0.02, grain: 0.30, vignette: 0.36, monochrome: true),
        .init(id: "peach", name: "Peach", exposure: 0.10, contrast: 0.98, saturation: 1.06, warmth: 0.40, fade: 0.14, grain: 0.12, vignette: 0.06),
        .init(id: "drift", name: "Drift", exposure: 0.02, contrast: 0.92, saturation: 0.78, warmth: -0.30, fade: 0.24, grain: 0.16, vignette: 0.08),
    ]

    static func preset(_ id: String) -> FilterPreset {
        all.first(where: { $0.id == id }) ?? all[0]
    }
}

enum FrameCatalog {
    static let all: [(id: String, name: String)] = [
        ("none", "No frame"), ("thin", "Thin"), ("medium", "Medium"),
        ("instant", "Instant"), ("square", "Square"),
    ]
}
