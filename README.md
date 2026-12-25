# Pearl Camera: Camera Coach — evaluation + clone (iOS)

Working folder: `C:\Users\omarn\Downloads\projects\Pearl Camera reverse`

## What's here

| Path | What it is |
|---|---|
| `docs/EVALUATION.md` | How Pearl Camera (id6842379365) works, what is replicated, and the v2.0 coach audit + upgrade. |
| `docs/ARCHITECTURE.md` | v2.0 hybrid coach: Vision + remote VLM pipeline, six dimensions, modes, decision/veto rules, guidance, privacy. |
| `docs/BACKEND.md` | Optional FastAPI backend: run it, env vars, provider setup, API contract, error mapping, no-retention policy. |
| `docs/TESTING.md` | Test suites (`swift test`, `pytest`), 12 scenarios + mode tests, manual smoke list, what is not automated. |
| `docs/SIDELOAD.md` | Build the unsigned IPA via GitHub Actions (no Mac) and install on your iPhone without the App Store. |
| `.github/workflows/build-ipa.yml` | CI: `core-tests` (Swift) + `backend-tests` (pytest) → XcodeGen → `xcodebuild` (unsigned) → IPA artifact. |
| `app/PearlCameraCopy/` | The app: SwiftUI + AVFoundation + Vision + Core Image, iOS 18+. |
| `app/PearlCameraCopy/Packages/PearlCoachCore/` | Pure coach logic + tests (local Swift package). |
| `backend/` | Optional remote analysis backend (FastAPI + provider abstraction + tests). |

## The app in one paragraph

A native iPhone camera app that mirrors Pearl Camera's surface: tap the pearl
→ the coach finds the subject, draws the frame to aim for, shows a guide
arrow when tracking is reliable, locks green only when the frame is genuinely
ready, zooms in once and prints a tip. The v2.0 coach evaluates **six
dimensions** (subject, composition, lighting, background, technical quality,
photographic potential), never auto-approves a scene, gives **one actionable
instruction at a time**, supports **eight photography modes**, and can
optionally call a **remote vision model** (validated, throttled, opt-in,
HTTPS, no keys in the app) for scene understanding while Apple Vision runs
the real-time loop on-device. Then the original Pearl surface: 10 film
filters with strength slider, 8 adjustment sliders + auto-balance, 5 white
frame styles with hand-lettered captions, glowing film date stamp, EXIF
print on the frame, non-destructive in-app library, import from Photos,
share/save, all iPhone lenses, 0.5–8× zoom stops, 4 aspect ratios, grid,
level, timer, shoot series (1–20 photos, 1–10 s apart), Apple ProRAW, front
ring light.

**Default is fully on-device.** No backend URL compiled in → no network, no
scan quota, nothing leaves the phone. Remote AI is opt-in in Settings and
requires the backend described in `docs/BACKEND.md`.

**Omitted:** iCloud sync (free sideload profiles cannot carry the CloudKit
capability), subscriptions (there are none), Lock Screen/Control Center
controls, optional location-in-photo.

## Build status

Latest green CI run: **#51796943580** (`core-tests` + `backend-tests` + `build`).
Built IPA on this PC: `dist\PearlCamera-unsigned.ipa` — 523,070 bytes,
SHA-256 `A4FAB56FEF530160E1FDFC69BBA6A9528EEC490F1EAC5EC212C5A8F5B397BAF1`
(version 2.0, build 2, on-device by default).

## Test in one line

```powershell
# backend (works on this Windows machine)
cd backend; python -m pytest -q
# Swift core (macOS / CI)
cd app/PearlCameraCopy/Packages/PearlCoachCore; swift test
```
