# Testing

Two independent test suites run in CI and locally. Both are required before the
IPA is built (`.github/workflows/build-ipa.yml`: `core-tests` and
`backend-tests` → `build`).

## 1. Swift core tests — `swift test`

Pure logic lives in `app/PearlCameraCopy/Packages/PearlCoachCore`. It has no
UIKit/Vision dependency, so it builds and tests on macOS without a simulator.

```bash
cd app/PearlCameraCopy/Packages/PearlCoachCore
swift test
```

On Windows there is no Swift toolchain; CI's `macos-15` runner runs the same
command and uploads `swift-test-log` on failure.

### Test inventory

| File | Covers |
|---|---|
| `Fixtures/scenarios.json` | 12 required photography scenarios + 4 mode-specific scenarios, shared shape with the backend fixtures |
| `ScenarioTests.swift` | the 12 scenarios (portrait, distracting background, backlit, underexposed, cluttered room, crooked horizon landscape, architecture, motion blur, close-up, low light, competing subjects, unconventional composition) + mode tests; no-subject → `not_ready`; no signals → `uncertain`; ready instruction only names supported strengths; every `IssueKind` maps to an actionable instruction; tip present for every mode/verdict; score clamping |
| `ValidationTests.swift` | strict remote response contract: all fields, types, ranges, enums, length caps, `ready_to_capture` consistency, missing/wrong-type/malformed rejection, round-trip encode |
| `PresentationTests.swift` | remote/local merge rules (hard-defect veto, low-confidence downgrade, uncertain, no-subject guard, confident remote override, score clamping), verdict debounce (3 frames ready / 2 others), instruction dedupe, presentation state for every phase, arrow suppression on ready, endpoint/config validation, camera access policy, subject type guesser, request payload contract |
| `GeometryAndMetricsTests.swift` | `NormRect` math, clamping, pixel regions, coordinate mapping (incl. mirrored front camera), pixel metrics (luma stats, sharpness, warmth, edge density, frame delta), scene signature, stability meter, scene-change gating, guide tracker reliability/hysteresis/release |
| `GuideTrackerTests.swift` | arrows only after stable tracking, hysteresis, closer flag, release after missing frames |
| `RemoteProviderTests.swift` | request shape (method, URL, headers, bearer token, timeout, body), no-token path, validation failure paths, 5xx/429 retry then success, retry exhaustion, 4xx no-retry, timeout mapping, transport retry, cancellation, insecure endpoint rejected before sending, end-to-end remote decision |
| `PerformanceTests.swift` | frame analyzer throughput and degenerate buffers, fixed 12×12 signature grid, distance symmetry/bounds, identical frames → 0 remote requests, request rate bound under continuous change, capped backoff (6/12/24/30 s), bounded failure state + recovery, cancel releases throttle, 300-cycle evaluate+decide budget, stability meter bounds, payload base64 size budget |

### Scenarios

The 12 required scenarios are in `Fixtures/scenarios.json`. Each entry
provides synthetic but physically consistent signals (subject box/type/
confidence, salient boxes, horizon, stability, luma stats, sharpness, edge
density, warmth) and expects:

- the primary issue kind (or `null`);
- the verdict;
- issues that must / must not be emitted;
- a minimum composition score;
- the instruction movement;
- the composition style.

Every scenario additionally asserts contract invariants: six scores in
0…100, non-empty instruction/tip/summary, `ready_to_capture == (verdict ==
ready)`, local confidence ≤ 0.60, source local, `main_issue` empty iff ready.

`mode_tests` run the same assertions for mode-specific behaviour (e.g. the
same frame judged differently in portrait vs. landscape vs. architecture).

## 2. Backend tests — `pytest`

```powershell
cd backend
pip install -r requirements-dev.txt
python -m pytest -q
```

| File | Covers |
|---|---|
| `tests/test_validate.py` | response validator: strict types/ranges/enums, length caps, `ready` auto-clears `main_issue`, `ready_to_capture` consistency; prompt builder replaces mode guidance and appends the current mode |
| `tests/test_api.py` | `/health`, auth (401 with `secrets.compare_digest`), request validation (422: bad base64, non-JPEG/PNG, oversize, bad subject box, unknown fields), 503 no provider, provider error mapping (429/5xx → 503, timeout → 504, other → 502), invalid model output → 502, `Cache-Control: no-store`, no image bytes in logs |
| `tests/test_provider.py` | OpenAI-compatible and Anthropic request shaping, provider error status mapping, timeout, image decoding/magic-byte checks |

All provider calls are mocked; no test hits a real VLM or needs API keys.

## 3. What is *not* covered by automated tests

- Apple Vision observations (faces, saliency, horizon, classification) and
  Core Image rendering are device/runtime behavior — they compile on CI but
  need a physical iPhone to validate.
- Front-camera mirror alignment and `layerRectConverted` are verified by the
  coordinate-mapping unit tests only; on-device smoke check required.
- Real VLM accuracy: the backend tests prove the contract and error handling,
  not image-understanding quality. Remote responses must pass validation and
  freshness checks before the UI shows them.

## 4. Manual smoke list (device)

1. Coach off → on: first frames show "Analyzing scene", then a verdict.
2. Point at a face: white dashed frame; arrows appear only when steady; box
   smooths; arrows hide when centered.
3. Deliberately tilt the horizon (landscape/architecture mode) → "Level the
   horizon"; underexpose → "Find more light"; backlight → "Turn toward the
   light"; clutter → "Clean the background".
4. A clean, steady, well-lit frame → green frame, "Hold still and capture",
   auto-zoom once (1.25×), no arrows.
5. Front camera: overlay box sits on the face; arrows move the right way.
6. Toggle mode chips: recommendation and tip change; score detail updates.
7. Settings: remote toggle disabled when no backend URL is compiled in;
   when enabled, scene changes (not every frame) trigger a remote call, a
   scene change mid-request cancels the old one, and failure falls back to
   "AI unavailable — on-device coach".
8. Capture, library, editor, filters, frames, captions, date stamps, save to
   Photos — unchanged paths still work.
