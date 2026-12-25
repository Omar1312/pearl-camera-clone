# Pearl Camera 2.0 — Coach architecture

Version 2.0 replaces the single-stage on-device heuristic coach with a hybrid
**Apple Vision + remote VLM** coaching system. All pure logic lives in the
`PearlCoachCore` Swift package (`app/PearlCameraCopy/Packages/PearlCoachCore`)
so it is testable with `swift test` on macOS without a simulator. The app
target holds only the AVFoundation / Vision / Core Image / SwiftUI glue.

## 1. Pipeline

```
AVCaptureVideoDataOutput (~4.5 Hz, videoQueue)
        │
        ▼
CoachEngine (app target, on-device)
  Vision: VNDetectFaceRectanglesRequest        every frame
          VNGenerateAttentionBasedSaliency     ≤ every 0.45 s
          VNGenerateObjectnessBasedSaliency    ≤ every 0.45 s
          VNDetectHorizonRequest               ≤ every 0.5 s
          VNClassifyImageRequest               ≤ every 1.2 s
  CIImage → 128 px RGBA buffer → FrameAnalyzer (luma stats, sharpness,
          warmth, edge density, frame delta) + SceneSignature (12×12 grid)
  → LocalSignals
        │
        ▼
LocalEvaluator.evaluate(signals, mode)      six dimension scores + LocalIssue list
GuideTracker.update(...)                    smoothed subject box, reliable arrows only
        │
        ▼
CoachController (app target, videoQueue)
  · scene-change gating (SceneChangeDetector) → remote request only on change
  · stale invalidation (signature distance, mode, 6 s age)
  · cancellation of obsolete in-flight requests
  · remote JPEG ≤ 768 px long edge, quality 0.6, only on scene change
  · VerdictDebouncer (ready needs 3 frames, others 2)
  · InstructionStabilizer (dedupe repeats in same scene)
  · DecisionEngine.decide(local:remote:remoteIsFresh:mode:signals:)
  · CoachPresentation.makeState(...) → CoachState
  · auto-zoom gate
        │
        ▼
SwiftUI: CameraPreview overlays + coach card + mode chips + detail disclosure
```

## 2. Six dimensions

Every decision carries a `ScoreSet` with six 0…100 scores:

| Field | What it measures locally |
|---|---|
| `subject` | subject presence, confidence, size, headroom, edge placement, competing subjects |
| `composition` | framing quality vs. the mode's target box, composition style (centered / thirds / unconventional), horizon |
| `lighting` | exposure (mean luma), clipping, contrast, backlit ratio (subject vs background luma), harsh/flat light, warmth cast |
| `background` | clutter (edge density), merged background (subject/background contrast), competing salient boxes |
| `technical_quality` | stability, motion delta, sharpness, tilt |
| `photographic_potential` | how close the frame is to a strong shot given subject + light + framing |

Scores are recomputed locally for every frame and are also requested from the
remote VLM. When a fresh remote analysis is shown, remote scores are used but
**clamped to the measured truth** for any hard local defect (e.g. technical
quality cannot exceed the local measurement when the frame is blurred).

## 3. Verdicts and the anti-auto-approve rules

Verdicts: `not_ready`, `needs_adjustment`, `ready`, `uncertain`.

The v1 coach said "ready" whenever the subject sat near the centre of the
frame — which is why it approved nearly every scene. v2 refuses to do that:

- **Local "ready" is conservative.** It requires *no* emitted issue at all
  (any issue blocks), stability ≥ 0.65, subject ≥ 62, lighting ≥ 55,
  background ≥ 52, technical ≥ 62, potential ≥ 58, subject confidence ≥ 0.5
  and a mode-weighted overall ≥ 68.
- **Local confidence is capped at 0.60** (`0.30 + 0.30 × stability`) so an
  on-device-only verdict never masquerades as a confident remote one.
- **Remote "ready" is gated.** It requires remote confidence ≥ 0.60 and no
  hard local defect (severity ≥ 0.6; clutter ≥ 0.85; blocking kinds exclude
  `no_subject`). A remote "ready" below 0.60 is downgraded to `uncertain`.
  A remote confidence below 0.45 falls back to the local decision entirely.
- **A remote ready never overrules strong local evidence of no subject**
  unless the remote is confident (≥ 0.75) and named a real subject type.
- **Weak local issues do not veto a remote "ready"** — only hard ones do.
- **One instruction at a time.** `InstructionFactory` maps the single primary
  issue to one title + description + movement. A ready verdict always ships
  `InstructionFactory.readyInstruction(local:)`, which only names strengths
  the local signals actually support — no leftover adjustment text, no
  invented problems.
- **Uncertain is a first-class state**: when there is not enough signal
  (no frame metrics yet, or a remote "ready" with low confidence) the coach
  says so instead of guessing.
- **Unconventional compositions are allowed.** Off-center / asymmetric
  placement is detected as `.unconventional` and not penalised as a framing
  error as long as the subject is comfortably inside the frame.

## 4. Photography modes

`PhotographyMode`: `automatic`, `portrait`, `street`, `landscape`,
`architecture`, `food`, `night`, `pets`.

Each mode changes:

- dimension weights (`PhotographyMode.weights`) used for the weighted overall
  and for choosing the weakest dimension;
- the framing target box (`FramingTarget.targetBox(mode:aspect:)`);
- horizon tolerance (architecture 2.0°, landscape 2.2°, automatic 3.5°,
  others 12°);
- mode-specific issue thresholds (e.g. subject size, headroom, food/street
  emphasis);
- the tip line (`PhotographyMode.modeTip`, `TipLibrary.tip`);
- the remote prompt (`backend/app/prompt.py` `build_system_prompt(mode)`).

The mode is persisted in `UserDefaults` (`pearl.coach.mode`) and changing it
invalidates any in-flight remote request and cached remote analysis.

## 5. Real-time guidance

- **White dashed frame** while adjusting; **green solid frame** on ready.
- **Arrows only when movement is reliable.** `GuideTracker` requires
  ≥ 3 stable tracking frames, ≥ 3 stable subject frames, low motion delta and
  subject confidence ≥ 0.5 before it reports `reliable = true`. Hysteresis
  (show 0.065 / hide 0.035) prevents arrow flicker. Arrows are suppressed on a
  ready verdict.
- **Smoothing**: exponential smoothing of the subject box, reset when the
  subject jumps; verdict debounce and instruction dedupe keep the UI calm.
- **Front-camera mirroring**: Vision is handed `.leftMirrored` for the front
  camera; `CoordinateMapper.metadataRect(fromVision:isMirrored:)` flips x back
  into sensor metadata space before `layerRectConverted`.
- **Auto-zoom** fires at most once per lock cycle and only when the verdict is
  `ready`, stability ≥ 0.72 and confidence ≥ 0.55. It resets on `notReady` or
  when the subject disappears. The AI never controls camera hardware; zoom is
  always a local `device.videoZoomFactor` ramp (1.25×).

## 6. Privacy and performance

- **On-device by default.** No backend URL → `RemoteCoachProvider` is never
  created; the coach runs entirely on-device and no image leaves the phone.
- **Remote is opt-in.** The user must toggle "Remote AI analysis" in Settings
  (stored in `UserDefaults` `pearl.coach.remoteConsent`). Settings shows a
  plain disclosure of what is sent.
- **Not every frame.** Remote requests are gated by `SceneChangeDetector`:
  identical frames never trigger a request; a scene change needs ≥ 0.10
  signature distance and ≥ 2.5 s since the last request; subject jumps can
  request after 0.8 s; a stale refresh is allowed after 5 s. In-flight
  requests are cancelled when the scene moves on or the mode changes, and
  stale feedback (signature distance ≥ 0.10, mode mismatch, or older than
  6 s) is dropped, never displayed.
- **Failures are bounded.** Backoff after failures: 6 s, 12 s, 24 s, capped
  at 30 s. A failed remote call falls back to the local coach; the UI says
  "AI unavailable — on-device coach". A cancelled request releases the
  throttle immediately.
- **Transport.** HTTPS only for remote endpoints; `http` is accepted only
  for local development hosts (`localhost`, `127.0.0.1`, `::1`, `10.0.2.2`).
  Requests are JSON `POST /v1/analyze` with optional `Authorization: Bearer`
  from `CoachBackendToken` (never hardcoded in source).
- **No image retention** server-side by default (`docs/BACKEND.md`).
- **Payload budget.** JPEG ≤ 768 px long edge, quality 0.6, base64 under the
  backend's 2,100,000-character limit.
- **Bounded state.** Scene signature is always a fixed 12×12 grid; stability
  meter is clamped 0…1; frame analysis runs on ≤ 128 px buffers.

## 7. UI states

`CoachState` is the single view model for the coach UI:

| Phase | Meaning | Overlay |
|---|---|---|
| `idle` | coach off | none |
| `analyzing` | first frames / waiting for a reliable read | none |
| `notReady` | no usable subject | frame only if a subject box exists |
| `guiding` | subject tracked, arrows available | dashed frame + arrows |
| `needsAdjustment` | one specific issue to fix | dashed frame + arrows |
| `ready` | capture now | green frame, arrows hidden |
| `uncertain` | not enough signal | none |

The coach card shows **one primary instruction + one tip** and a short scene
summary. Six scores are hidden behind a "Why this score" disclosure, along
with confidence, source (`On-device analysis` / `AI visual analysis`) and the
remote status note. The Pearl identity (dark glass card, white controls,
sparkles toggle) is preserved.

## 8. What stayed the same

Camera session and lens/zoom stops, capture path (JPEG + ProRAW DNG), burst,
timer, grid, level, ring light, library, editor, 10 film filters, adjustments,
frames, captions, date stamps, EXIF print, share/save to Photos — unchanged.
