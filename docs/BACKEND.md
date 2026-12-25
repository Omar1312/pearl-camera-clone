# Remote coach backend (optional)

The app works fully on-device with no backend. The backend in `backend/` adds
scene understanding from a vision-capable LLM (VLM) on top of the local
Apple Vision pipeline. It is a small FastAPI service with a provider
abstraction and strict response validation.

## Run locally

```powershell
cd backend
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements-dev.txt
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

Quick check:

```powershell
curl http://localhost:8000/health
# {"status":"ok","provider_configured":false}
```

## Provider configuration (environment variables only)

No credentials live in the app or in the repository. The backend reads:

| Variable | Required | Meaning |
|---|---|---|
| `COACH_VLM_PROVIDER` | to enable remote AI | `openai` (OpenAI-compatible chat completions) or `anthropic` (Messages API). If only `COACH_VLM_API_KEY` is set, defaults to `openai` |
| `COACH_VLM_API_KEY` | with provider | provider API key |
| `COACH_VLM_MODEL` | optional | model name; defaults to `gpt-4o-mini` (openai) / `claude-3-5-sonnet-latest` (anthropic). Use a vision-capable model |
| `COACH_VLM_BASE_URL` | optional | override API base URL (defaults per provider; must be `https://`) |
| `COACH_BACKEND_TOKEN` | optional but recommended | shared bearer token the app must send; if unset, auth is disabled |
| `COACH_MAX_IMAGE_BYTES` | optional | max decoded image size in bytes, default `1_500_000` |
| `COACH_VLM_TIMEOUT` | optional | provider timeout seconds, default `20` |
| `COACH_VLM_TEMPERATURE` | optional | sampling temperature, default `0.2` |
| `COACH_VLM_MAX_TOKENS` | optional | max output tokens, default `600` |

With **no provider configured**, `POST /v1/analyze` returns `503
provider_not_configured`. The backend never fabricates an analysis — fake
responses exist only in the test suite.

Example (PowerShell):

```powershell
$env:COACH_VLM_PROVIDER = "openai"
$env:COACH_VLM_API_KEY  = "sk-..."
$env:COACH_VLM_MODEL    = "gpt-4o-mini"     # any vision-capable model
$env:COACH_BACKEND_TOKEN = "long-random-token"
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

Example (Anthropic):

```powershell
$env:COACH_VLM_PROVIDER = "anthropic"
$env:COACH_VLM_API_KEY  = "sk-ant-..."
$env:COACH_VLM_MODEL    = "claude-3-5-sonnet-latest"
```

## Point the app at the backend

The app reads two Info.plist keys that are fed from Xcode build settings:

| Info.plist key | Build setting | Notes |
|---|---|---|
| `CoachBackendURL` | `COACH_BACKEND_URL` | full endpoint, e.g. `https://coach.example.com/v1/analyze`. Must be `https://` (or `http://localhost…` for development). Empty → on-device only. |
| `CoachBackendToken` | `COACH_BACKEND_TOKEN` | optional bearer token, must match the backend's `COACH_BACKEND_TOKEN`. |

Set them in CI/build without editing source, e.g.:

```bash
xcodebuild ... COACH_BACKEND_URL="https://coach.example.com/v1/analyze" COACH_BACKEND_TOKEN="long-random-token"
```

Or in GitHub: repository → Settings → Secrets and variables → Actions → add
`COACH_BACKEND_URL` / `COACH_BACKEND_TOKEN` and pass them to `xcodebuild` as
build settings. Do not commit real values into `project.yml`.

On the iPhone, open **Settings → Camera Coach** in the app and enable
**Remote AI analysis** (consent is off by default). The toggle is disabled when
no backend URL is compiled in.

For local development from a physical iPhone, run the backend on a PC on the
same Wi-Fi and use its `https://` URL (or `http://localhost` with a tunnel);
`NSAllowsLocalNetworking` is enabled for local testing.

## Endpoints

### `GET /health`

```json
{"status": "ok", "provider": "openai", "provider_configured": true}
```

### `POST /v1/analyze`

Request (`extra="forbid"` — unknown top-level fields are rejected):

```json
{
  "mode": "portrait",
  "image_base64": "<base64 JPEG or PNG, ≤ 768 px recommended>",
  "image_width": 576,
  "image_height": 768,
  "local_context": {
    "subject_type": "person",
    "subject_name": "person",
    "subject_confidence": 0.78,
    "subject_box": [0.30, 0.25, 0.40, 0.42],
    "local_scores": {
      "subject": 84, "composition": 78, "lighting": 80,
      "background": 74, "technical_quality": 86, "photographic_potential": 80
    },
    "issues": ["merged_background:0.42"],
    "measured": {"stability": 0.9, "mean_luma": 0.5},
    "composition_style": "centered",
    "is_front_camera": false
  },
  "client": "pearl-camera-ios/2.0"
}
```

`local_context` ignores unknown fields. `subject_box`, when present, must be
exactly four normalized numbers.

Response (validated, `extra="ignore"`):

```json
{
  "scene_summary": "A person centered in the frame with even light.",
  "subject": {"type": "person", "confidence": 0.85},
  "scores": {
    "subject": 84, "composition": 78, "lighting": 80,
    "background": 74, "technical_quality": 86, "photographic_potential": 80
  },
  "verdict": "needs_adjustment",
  "main_issue": "The background is slightly distracting.",
  "instruction": {
    "title": "Clean the background",
    "description": "Shift a step to the side to remove the bright sign behind the subject.",
    "movement": "change_angle"
  },
  "ready_to_capture": false,
  "confidence": 0.82
}
```

Rules enforced on the response:

- all fields required, correct JSON types (scores are strict integers 0…100,
  confidence strict floats 0…1, `ready_to_capture` strict boolean);
- `verdict` ∈ `not_ready | needs_adjustment | ready | uncertain`;
- `subject.type` ∈ `person | animal | building | landscape | food | object |
  plant | vehicle | text | other`;
- `instruction.movement` ∈ the fixed movement set in
  `backend/app/schema.py` / `PearlCoachCore/AnalysisModels.swift`;
- non-empty text with length caps (summary 300, main issue 240, title 60,
  description 240);
- `main_issue` is required non-empty unless verdict is `ready`, in which case
  it is auto-cleared; `ready_to_capture` must equal `verdict == "ready"`;
- model output is re-validated; invalid output → `502`.

Error mapping:

| Condition | HTTP |
|---|---|
| missing/invalid bearer token | `401` |
| invalid request body, bad base64, non-JPEG/PNG, oversize image | `422` |
| no provider configured | `503` |
| provider 429 / 500 / 502 / 503 / 504 | `503` |
| provider timeout | `504` |
| other provider error ≥ 400 | `502` |
| invalid model output | `502` |

Responses carry `Cache-Control: no-store`.

## Privacy

- **No image retention.** The image is decoded in memory, sent to the
  configured provider for one request, and discarded. The backend writes no
  image to disk and keeps no request history. Logs never include image data.
- The provider's own retention policy applies to what the provider receives;
  choose a provider/account whose policy you accept.
- The app only sends selected frames (scene changes, throttled), never every
  frame, and only after the user enables consent.
- Photos the user captures are never sent.

## Tests

```powershell
cd backend
python -m pytest -q
```

`tests/test_api.py` covers auth, request validation, provider error mapping,
response validation, no-store header, and the no-provider 503 path.
`tests/test_validate.py` covers the response validator and prompt builder.
`tests/test_provider.py` covers provider request shaping and error mapping
against a mocked HTTP layer. No test calls a real provider.
