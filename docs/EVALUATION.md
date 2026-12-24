# Pearl Camera: Camera Coach — how it works

**Evaluation date:** 2026-12-24. Method: App Store listing (id `6842379365`), the developer's site `pearl.camera`, and its privacy policy (`pearl.camera/privacy`, effective 2026-12-18). No binary reverse-engineering was done — the app's brain is server-side, so the privacy policy + listing describe the mechanism more reliably than any disassembly of the client would.

## 1. Facts

| Field | Value |
|---|---|
| Name / ID | Pearl Camera: Camera Coach — `id6842379365` |
| Seller / company | Joseph Stein / "Titanium" (bundle `dev.titanium.pearlcamera`) |
| Platform | iPhone only, iOS 18.0+, 45.4 MB, English |
| Price | Free + subscription (yearly, 3-day trial). Pro: unlimited coach scans, all film filters, all frames & captions, series of any length, Apple ProRAW |
| Version / dates | v1.0.5; first release 2026-12-09; latest 2026-12-24 · 2026 copyright · 0 ratings (brand-new) |
| Site | pearl.camera — "never guess where to aim" · Android "coming soon" |
| Stack (named in privacy policy) | Anthropic Claude (coach), RevenueCat (subs), PostHog (analytics), Apple (iCloud/purchases) |

## 2. Mechanism map

### 2.1 The coach (the actual product)
From the site + privacy policy + listing:

1. You tap **the pearl** (camera icon with sparkle, top right). The app grabs **one small JPEG of the viewfinder (~768 px wide)** and POSTs it to their server together with a RevenueCat anonymous ID.
2. Their server relays it to **Anthropic Claude** (vision) to "find the subjects and the best shot" and gets advice back. Server logs only: scan duration, number of subjects, name of subject picked (e.g. "dog").
3. The app draws the coach's **frame** and a **guide** ("Move phone left & down") over the live view. When the frame is in the middle → **shot locks** → the lens **zooms in** → a tip about light/background/moment appears.
4. The server does not keep the picture (Anthropic may hold it briefly for abuse checks). Photos you take are never sent.
5. Free-tier gating is enforced **server-side** (RevenueCat entitlement, scan counts per hour "to stop abuse").

Consequences (why it's robust and why it needs a network): subject selection is a frontier model's judgement, the guide/frames are computed client-side from the model's answer, and the scan budget is a server counter.

### 2.2 Camera (on-device — fully local)
- All iPhone lenses (front/back), photo shapes 4:3 / 3:2 / 16:9 / square, flash, timer, grid, level.
- **Ring light**: a soft glow around the screen for low-light selfies.
- **Shoot mode**: series of up to 20 photos, 1–10 s apart, every one kept.
- **Apple ProRAW** on supported iPhones.
- The viewfinder/capture is processed on-device (stated).
- **Lock Screen / Control Center / Action button** entry points (added v1.0.4/5).

### 2.3 Film look (on-device)
- **10 film filters with a strength slider.** Site thumbnails name: Ember, Gold, Dune, Haze, Rose, Chrome, Silver, Noir (+ Original). Effects visible: warm/cool shifts, fade (lifted blacks), grain, vignette, mono looks.
- **White frames** — thin / medium / instant / square prints, white paper, optional **hand-lettered caption**, **film date stamp** (glowing orange, bottom-right), optional **camera details printed on the frame** (shutter, aperture, ISO, camera model).
- **Edit any shot, any time**: originals stay in-app, edits are re-editable; **import** from library; **iCloud** sync via the user's private CloudKit DB.

### 2.4 Business + telemetry
- RevenueCat subscriptions; PostHog usage events (feature names, filter, frame, zoom, device model — no photos/captions/location); optional location written into the photo's EXIF only; feedback emails include app/iOS version + anonymous ID.

## 3. Replication map — this clone

| Pearl | Clone | Status |
|---|---|---|
| Tap-the-pearl scan | `CoachEngine` (Apple Vision: face → attention saliency → objectness saliency; `VNClassifyImageRequest` names the subject on lock) | 1:1 loop, **on-device** instead of Claude. No network, no scan quota |
| Coach frame + guide + lock + zoom | `CoachState` state machine → white dashed box + arrow, 4-frame lock → green box, `bumpZoom(1.3×)`, tip | same |
| Tips (light/background/moment) | Luma mean + subject-vs-background backlight check → string | heuristic, same UX slot |
| All lenses, 0.5–8× stops | triple/dual-wide virtual device, `videoZoomFactor` mapped through wideFactor; single-lens fallback | same |
| Photo shapes, flash, timer, grid, level | 4:3/3:2/16:9/1:1, flash modes, 3 s/10 s, grid overlay, CoreMotion level | same |
| Ring light | white glowing border layer on front camera | same |
| Series mode | Burst 1–20 shots, 1–10 s apart | same |
| ProRAW | `AVCapturePhotoSettings(rawPixelFormatType:…)` DNG, loaded with `CIRAWFilter` | same (device-dependent) |
| 10 film filters + strength | `FilterEngine` preset table (Ember, Gold, Dune, Haze, Rose, Chrome, Silver, Noir, Peach, Drift) + strength blend | same mechanism (Core Image) |
| 8 adjustment sliders + Auto | exposure/contrast/saturation/warmth/fade/grain/vignette/sharpness; Auto = mean-luma + cast → exposure/warmth | same |
| White frames, caption, date stamp, EXIF print | `FrameRenderer` (paper white, Noteworthy-Bold hand-lettering, Menlo orange glow, EXIF line) | same |
| In-app library, re-edit, import | `ShotStore` (original + `shot.json` recipe), grid, PhotosPicker import | same |
| Share / save to library | Activity sheet of rendered JPEG; Photos add | same |
| iCloud sync | **omitted** | free sideload profiles can't carry CloudKit; library is in `Documents/` and visible in Files |
| Lock Screen / Control Center | **omitted** | would need App Intents/ControlWidget targets |
| Subscription + paywall | **none** — everything unlocked | — |
| Location in photo | **omitted** | — |

## 4. Honest verification status

- This machine is Windows with no Xcode/Swift toolchain → **the Swift sources were not compiled here**. The compile check is the GitHub Actions macOS run (`.github/workflows/build-ipa.yml`, Xcode 16+, iOS 18 SDK, `xcodebuild`, unsigned). First failed build's log is uploaded as the `build-log` artifact.
- Runtime behaviors to confirm on the device (smoke list in `SIDELOAD.md`): zoom-stop mapping on virtual cameras (`wideFactor` = 2 assumption for triple/dual-wide), iPhone-16/17-style "8× crop stop" availability, front-camera Vision mirror alignment, CIRAWFilter DNG orientation, HDR exposure/focus behaviour at lock.

## 5. One-line read

Pearl Camera is a cloud-coached camera: the scan is a 768 px JPEG answered by Claude, the rest is a well-built on-device camera + film-filter suite. The clone keeps the loop, the film look and the library, and replaces the cloud brain with Apple Vision so the whole thing fits in a sideloaded unsigned IPA.
