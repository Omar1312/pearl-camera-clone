# Shared test helpers. No network: providers are faked and httpx transports are mocked.
from __future__ import annotations

import base64
import pathlib
import sys
from typing import Any

BACKEND_ROOT = pathlib.Path(__file__).resolve().parents[1]
if str(BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(BACKEND_ROOT))

# Minimal JPEG magic bytes — enough for the magic-byte check, never decoded by the backend.
JPEG_BYTES = b"\xff\xd8\xff\xe0" + b"\x00" * 60


def jpeg_b64(raw: bytes | None = None) -> str:
    return base64.b64encode(raw if raw is not None else JPEG_BYTES).decode("ascii")


def local_context(**overrides: Any) -> dict[str, Any]:
    ctx: dict[str, Any] = {
        "subject_type": "person",
        "subject_name": "person",
        "subject_confidence": 0.78,
        "subject_box": [0.30, 0.25, 0.40, 0.42],
        "local_scores": {
            "subject": 84,
            "composition": 76,
            "lighting": 80,
            "background": 80,
            "technical_quality": 84,
            "photographic_potential": 80,
        },
        "issues": [],
        "measured": {"stability": 0.9, "mean_luma": 0.5, "sharpness": 0.55},
        "composition_style": "centered",
        "is_front_camera": False,
    }
    ctx.update(overrides)
    return ctx


def make_payload(mode: str = "portrait", **overrides: Any) -> dict[str, Any]:
    body: dict[str, Any] = {
        "mode": mode,
        "image_base64": jpeg_b64(),
        "image_width": 576,
        "image_height": 768,
        "local_context": local_context(),
        "client": "pearl-camera-ios/2.0",
    }
    body.update(overrides)
    return body


def valid_analysis(**overrides: Any) -> dict[str, Any]:
    analysis: dict[str, Any] = {
        "scene_summary": "A person centered in the frame with even light.",
        "subject": {"type": "person", "confidence": 0.85},
        "scores": {
            "subject": 84,
            "composition": 78,
            "lighting": 80,
            "background": 74,
            "technical_quality": 86,
            "photographic_potential": 80,
        },
        "verdict": "needs_adjustment",
        "main_issue": "The background is slightly distracting.",
        "instruction": {
            "title": "Clean the background",
            "description": "Shift a step to the side to remove the bright sign behind the subject.",
            "movement": "change_angle",
        },
        "ready_to_capture": False,
        "confidence": 0.82,
    }
    analysis.update(overrides)
    return analysis


class FakeProvider:
    name = "fake"

    def __init__(self, response: str = "", error: Exception | None = None):
        self.response = response
        self.error = error
        self.requests: list[Any] = []

    async def analyze(self, request: Any) -> str:
        self.requests.append(request)
        if self.error is not None:
            raise self.error
        return self.response
