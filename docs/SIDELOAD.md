# Sideload guide — get the clone onto your iPhone without the App Store

> **Already built (v2.0).** GitHub Actions run **#51796943580** is green on commit `03960d5` — `backend-tests` (pytest, 51 passed), `core-tests` (`swift test`, PearlCoachCore), and `build` (XcodeGen + `xcodebuild` unsigned, macos-15, Xcode 16.4). The IPA is on this PC at `dist\PearlCamera-unsigned.ipa` (**523,070 bytes**, SHA-256 `A4FAB56FEF530160E1FDFC69BBA6A9528EEC490F1EAC5EC212C5A8F5B397BAF1`) and on GitHub: repo `Omar1312/pearl-camera-clone` → Actions → run 51796943580 → Artifacts → `PearlCamera-unsigned-ipa`. Info.plist inside: version `2.0`, build `2`, `CoachBackendURL`/`CoachBackendToken` empty (on-device only). The previous v1.0 IPA (run #51642008621, 275,188 bytes) has been replaced. You can skip straight to **B** below. (Section A is kept for rebuilds.)

You need: a Windows PC (this machine), your iPhone (iOS 18+), a USB cable, an Apple ID with 2-factor auth on.

There are two halves: **(A) make the IPA** — free, in the cloud, no Mac — and **(B) sign + install it** with your own Apple ID.

---

## A. Build `PearlCamera-unsigned.ipa` on GitHub Actions (free, no Mac)

1. Create a GitHub account if you don't have one, then a **new repository** (public is best: GitHub Actions is unlimited for public repos; private works too, macOS runners bill against the free 2,000 min/month at 10×, so ~200 macOS minutes — a build takes 5–10).
2. Put the contents of this folder at the **repo root**, so the repo looks like:
   ```
   .github/workflows/build-ipa.yml
   app/PearlCameraCopy/project.yml
   app/PearlCameraCopy/PearlCamera/...
   ```
   Easiest: GitHub Desktop → Add Local Repository → this folder → Publish. Or from this folder: `git init`, `git add .`, `git commit -m init`, `git branch -M main`, `git remote add origin https://github.com/<you>/<repo>.git`, `git push -u origin main`.
3. The push starts **Actions → build-ipa** automatically (or click it → *Run workflow*). It runs three jobs: `core-tests` (`swift test` in `Packages/PearlCoachCore`), `backend-tests` (`pytest` in `backend/`), then `build` (XcodeGen + `xcodebuild` unsigned + IPA). Wait for the green check (~10–15 min).
4. Open the run → scroll to **Artifacts** → download **PearlCamera-unsigned-ipa** (a zip) → unzip → you have `PearlCamera-unsigned.ipa`. (If a test or build fails, download `swift-test-log`, `build-log`, or read the failed job's log.)

> No Mac needed. If you do have a Mac with Xcode: `brew install xcodegen && cd app/PearlCameraCopy && xcodegen generate && open PearlCameraCopy.xcodeproj`, pick your iPhone, set your Team in Signing & Capabilities, Run. That installs directly.

---

## B. Sign + install on the iPhone

### B1. Sideloadly (Windows, simplest)

1. Install Apple's device driver: **Apple Devices** from the Microsoft Store (or iTunes from apple.com — *not* the Microsoft Store iTunes). This provides the Apple Mobile Device service Sideloadly talks to.
2. Download Sideloadly from **sideloadly.io** and install it. Run it as administrator.
3. On the iPhone: plug in via USB → tap **Trust This Computer** → enter the passcode.
4. On the iPhone (iOS 16+): **Settings → Privacy & Security → Developer Mode → On**, then restart and confirm when prompted. (The toggle appears after your first sideload attempt or right away on iOS 17+; if it's missing, do the Sideloadly step once, then look again.)
5. In Sideloadly:
   - Drag `PearlCamera-unsigned.ipa` into the IPA box.
   - **Apple account:** your Apple ID email.
   - Make sure your iPhone is the selected device.
   - Click **Start**.
   - Enter your Apple ID password. With 2FA you'll be asked for the 6-digit code; some setups ask for an **app-specific password** instead — create one at account.apple.com → Sign-In & Security → App-Specific Passwords, and paste it as the password.
6. Wait for "Done". On the iPhone: **Settings → General → VPN & Device Management → Developer App: Apple Development: you@… → Trust**.
7. Open **Pearl Camera** from the home screen. Allow Camera (and Motion for the level).

**Free Apple ID limits (know these before you start):**
- The signature expires after **7 days** — the app stops launching until you re-sign.
- Re-sign: repeat step 5 with the same IPA and Apple ID. Same bundle ID → iOS treats it as the same app; your library stays in the app's Documents folder (also visible in **Files → On My iPhone → Pearl Camera** — back up anything precious).
- Max **3 sideloaded apps** per device simultaneously; 10 App IDs per 7 days.

### B2. Auto-refresh so you don't re-sign weekly — AltStore

- Install **AltStore Classic** (altstore.io) + **AltServer** on this same Windows PC. AltServer refreshes the app over local Wi-Fi in the background every few days while your PC is on and on the same network.
- In AltStore → My Apps → `+` → pick `PearlCamera-unsigned.ipa` → sign in with your Apple ID. Same 7-day signature under the hood, but automatic.

### B3. Permanent (no expiry) — only if your iOS version qualifies: TrollStore

- TrollStore installs apps permanently using a CoreTrust bug. Supported ranges: **iOS 14.0–16.6.1, 17.0** (and 17.0.1 on some devices) — check the official TrollStore compatibility list before counting on it.
- Our app targets **iOS 18** for a few newer APIs, so out of the box it is not a TrollStore candidate. If you want this path, lower `IPHONEOS_DEPLOYMENT_TARGET` in `project.yml` and replace the iOS 17/18-only calls (see "Porting to iOS 16/17" below), rebuild, then open the IPA with TrollStore → Install.

### B4. Paid Apple Developer Program ($99/yr)

- One-year certificate instead of 7-day — sign once with Sideloadly using the same Apple ID (enrolled in the Developer Program) and it lasts a year. Same steps.

---

## Smoke test after install

1. App opens → camera view → allow Camera when prompted.
2. Top-right **sparkles** toggles the coach. Point at a scene → after a moment the card shows a state ("Needs adjustment", "Ready to capture", "Not sure yet"…), a scene summary, one instruction and one tip. White dashed frame + arrows appear only when tracking is steady; move the phone until the frame turns green, arrows hide, the lens zooms in once (1.25×) and the card says "Hold still and capture".
3. Try a deliberately bad shot: cover the light (underexposed → "Find more light"), shoot toward a window with a face in front (backlit → "Turn toward the light"), clutter the background ("Clean the background"), tilt the horizon in Landscape/Arch mode ("Level the horizon"), shake the phone ("Hold steady"). The coach must not say ready on these.
4. Switch mode chips (Auto / Portrait / Street / Landscape / Arch / Food / Night / Pets) → advice and tip change. Tap "Why this score" → six scores, confidence, source.
5. Shutter → white flash → bottom-left thumbnail fills in. Tap the thumbnail → editor.
6. Editor: pick **Gold**, nudge Exposure, tap the wand (auto), pick **Instant** frame, type a caption, toggle **Date stamp** → Done. Tap the **square.and.arrow.down** button → Save to Photos.
7. Top-left gear → Settings: grid/level/timer; Burst mode: switch PHOTO→BURST, set 5 shots / 2 s, press the shutter and let it run. "Remote AI analysis" is disabled when no backend URL is compiled in; with a backend it shows the disclosure and sends only selected frames (see `BACKEND.md`).
8. Top-left **photo.stack** → Library: all shots, import via `+`, context-menu delete/save.

---

## Porting to iOS 16/17 (only for the TrollStore path)

- `project.yml`: `IPHONEOS_DEPLOYMENT_TARGET` → `16.0`, `CFBundleShortVersionString` unchanged.
- `CameraViewModel.attach(...)`: replace `connection.isVideoRotationAngleSupported(90)` / `connection.videoRotationAngle = 90` with `connection.isVideoOrientationSupported` / `connection.videoOrientation = .portrait`.
- `PreviewUIView.layoutSubviews()`: same swap for the preview layer connection.
- `EditorView`: `.onChange(of:) { _, new in }` → `.onChange(of:) { new in }`.
- Re-run the GitHub Actions build.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| Sideloadly: "Device not found" | Install **Apple Devices** (Microsoft Store) or non-Store iTunes; replug; trust the computer; try another USB port/cable. |
| "This app cannot be installed because its integrity could not be verified" | Trust the developer profile: Settings → General → VPN & Device Management. |
| Developer Mode toggle missing | Do one Sideloadly attempt (it will say Developer Mode required), then Settings → Privacy & Security → Developer Mode appears. |
| App opens but camera is black | Settings → Privacy & Security → Camera → Pearl Camera ON, relaunch. |
| Build fails with Swift errors | Read `build-log` artifact; most likely CI Xcode version drift — the project targets iOS 18 SDK (`macos-latest` ships it). |
| App stopped launching after a week | 7-day signature expired: re-sign with Sideloadly (B1 step 5) or AltStore refresh. |
