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

---

## 6. Upgrade to v2.0 — audit, plan, implementation

### 6.1 Audit — why the v1 coach approved almost every scene

The v1 coach (`CoachEngine` → `CoachState`) had one decision rule: find a
subject box (face → attention saliency → objectness saliency), compare its
centre to a fixed target box, and lock green once the box stayed within
tolerance for a few frames. Everything else was decoration:

1. **No negative evidence existed.** The evaluator never measured lighting,
   exposure, clipping, background clutter, subject/background separation,
   horizon tilt, sharpness, motion blur, subject size, headroom, edge
   proximity or competing subjects. With nothing to fail, the only possible
   verdict was "ready" as soon as any box sat near the centre.
2. **The saliency fallback always finds *something*.** Attention/objectness
   saliency returns the most visually salient region of any frame — a lamp, a
   chair, a patch of wall. The coach then centred *that* and declared the shot
   right. That is why a cluttered room, a blurry frame or a backlit scene all
   looked "ready".
3. **Confidence was not modelled.** Face detection carried no confidence into
   the decision; saliency boxes were trusted at a flat 0.55; there was no
   `uncertain` state, so the UI could never say "I can't tell yet".
4. **The framing target was mode-independent and centre-only.** Off-centre
   compositions (rule of thirds, deliberate asymmetry) were "wrong", while a
   subject dead-centre with a blown-out background was "right".
5. **Guidance had no reliability gate.** Arrows could appear from a single
   unstable frame, and the subject box jittered.
6. **No remote understanding.** On-device heuristics alone cannot judge
   whether a scene tells a story or whether a background distracts in
   context; the clone's substitution of Vision for Claude was a loop match,
   not an intelligence match.
7. **No tests.** Nothing pinned the behaviour, so the "approve everything"
   rule was invisible.

### 6.2 Implementation plan

1. Extract pure logic into a local Swift package (`PearlCoachCore`) so it is
   unit-testable with `swift test` without a simulator.
2. Add a six-dimension local evaluator (`subject`, `composition`, `lighting`,
   `background`, `technical_quality`, `photographic_potential`) over measured
   pixel metrics + Vision observations, emitting typed issues with severity.
3. Add a structured analysis contract (`scene_summary`, `subject`, `scores`,
   `verdict`, `main_issue`, `instruction`, `ready_to_capture`, `confidence`)
   with strict validation on both sides (Swift + Python).
4. Add the hybrid remote path: on-device per frame; resized JPEG + local
   context to a FastAPI backend wrapping a VLM only on meaningful scene
   changes; cancel obsolete requests; drop stale feedback; validate replies;
   fall back to local on failure; no keys in the app; consent toggle.
5. Make the coach conservative: no auto-approve, one instruction at a time,
   no invented problems, allow unconventional composition, support
   `uncertain`, remote "ready" gated by confidence and hard local defects.
6. Rework guidance: arrows only when tracking is reliable, hysteresis,
   smoothing, front-camera mirror mapping, auto-zoom only when ready and
   steady.
7. Add eight photography modes that shift weights, framing targets, horizon
   tolerance, advice and the remote prompt.
8. Upgrade the UI: clear states, one primary instruction + one tip, hidden
   six-score detail behind "Why this score".
9. Add the test suites (12 scenarios + modes, validation, merge rules,
   guidance, geometry/metrics, provider behaviour, performance/privacy
   bounds, backend API/provider/validator) and wire them into CI before the
   IPA build.

### 6.3 What shipped

| Area | v1 | v2.0 |
|---|---|---|
| Decision inputs | subject box position | 6 scores, typed issues, stability, horizon, clutter, exposure, separation, subject count |
| Verdicts | ready / not | `not_ready`, `needs_adjustment`, `ready`, `uncertain` |
| "Ready" rule | box near centre | no emitted issues + threshold gates locally; remote ready requires confidence ≥ 0.60 and no hard local defect |
| Guidance | arrows on any frame | reliable tracking only (≥3 stable frames, low motion, confidence ≥ 0.5), hysteresis, smoothing |
| Auto-zoom | on lock | ready + stability ≥ 0.72 + confidence ≥ 0.55, once per lock cycle |
| Modes | none | automatic, portrait, street, landscape, architecture, food, night, pets |
| Remote AI | none | optional validated VLM via FastAPI backend; opt-in; scene-change gated; HTTPS; no retention; no keys in app |
| UI | banner + arrows | state chip, scene summary, one instruction, one tip, expandable score detail, mode chips, consent disclosure |
| Tests | none | `swift test` (8 files) + `pytest` (3 files) + 12 scenario fixtures + mode tests |

Details: `docs/ARCHITECTURE.md` (pipeline, rules, privacy),
`docs/BACKEND.md` (running the backend, env vars, endpoints),
`docs/TESTING.md` (test inventory, how to run, manual smoke list).

### 6.4 Verification status

- Backend suite runs locally on this Windows machine: `pytest` → **51 passed**
  (mocked providers; no real credentials).
- GitHub Actions run **#51796943580** (commit `03960d5`, repo
  `Omar1312/pearl-camera-clone`) is **green**: `backend-tests` (pytest on
  ubuntu-latest, Python 3.12), `core-tests` (`swift test` in
  `Packages/PearlCoachCore` on macos-15), and `build` (XcodeGen →
  `xcodebuild` unsigned Release for `generic/platform=iOS` on Xcode 16.4).
  One packaging fix was needed along the way: `Package.swift` now uses the
  string platform form `.iOS("18.0")` / `.macOS("14.0")` so the
  `swift-tools-version:5.9` manifest resolves under Xcode's package loader.
- Built IPA: `dist/PearlCamera-unsigned.ipa` — 523,070 bytes, SHA-256
  `A4FAB56FEF530160E1FDFC69BBA6A9528EEC490F1EAC5EC212C5A8F5B397BAF1`;
  Info.plist version `2.0` / build `2`, `CoachBackendURL` and
  `CoachBackendToken` empty, `NSAllowsLocalNetworking` present.
- Device-only checks (Vision observations, mirror alignment, zoom mapping,
  ProRAW, real VLM quality) remain manual — see `docs/TESTING.md` §3–4.
- Remote VLM credentials/deployment are not configured in this repo; the
  local on-device coach is the default working path and remote is activated
  with env vars + build settings as documented in `docs/BACKEND.md`.
