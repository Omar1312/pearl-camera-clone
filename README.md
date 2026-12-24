# Pearl Camera: Camera Coach — evaluation + 1:1 clone (iOS)

Working folder: `C:\Users\omarn\Downloads\projects\Pearl Camera reverse`

## What's here

| Path | What it is |
|---|---|
| `docs/EVALUATION.md` | How Pearl Camera (id6842379365) works, mechanism by mechanism, from the listing + site + privacy policy. What is replicated 1:1 and what is substituted. |
| `docs/SIDELOAD.md` | Step-by-step: build the unsigned IPA (free, GitHub Actions — no Mac needed) and install on your iPhone **without the App Store** (Sideloadly / AltStore / TrollStore / paid account). |
| `.github/workflows/build-ipa.yml` | CI: XcodeGen → `xcodebuild` (unsigned) → `PearlCamera-unsigned.ipa` artifact. |
| `app/PearlCameraCopy/` | The app: SwiftUI + AVFoundation + Vision + Core Image, iOS 18+, ~1,500 LOC. |

## The clone in one paragraph

A native iPhone camera app that mirrors Pearl Camera's surface: tap the pearl → the coach finds the subject (Vision saliency / face detection), draws the frame to aim for, shows "Move phone left & down" with an arrow, locks green when the frame is centered, zooms in on lock and prints a light/background tip. Then: 10 film filters with a strength slider, 8 adjustment sliders + auto-balance, 5 white frame styles with hand-lettered captions, glowing film date stamp, EXIF print on the frame, non-destructive in-app library, import from Photos, share/save, all iPhone lenses, 0.5–8× zoom stops, 4 aspect ratios, grid, level, timer, shoot series (1–20 photos, 1–10 s apart), Apple ProRAW, front ring light.

**One deliberate substitution:** Pearl's coach sends a ~768 px scan JPEG to its server, which calls Anthropic Claude. The clone runs Apple Vision on-device instead — same loop, no network, unlimited scans. **Omitted:** iCloud sync (free sideload profiles cannot carry the CloudKit capability), subscriptions (there are none), Lock Screen/Control Center controls, optional location-in-photo.
