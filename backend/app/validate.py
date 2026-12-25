# Strict parsing + validation of raw VLM text into the AnalysisResponse contract.
from __future__ import annotations

import json
import re
from typing import Any

from pydantic import ValidationError

from .schema import AnalysisResponse

_FENCE = re.compile(r"^```(?:json)?\s*|\s*```$", re.IGNORECASE)


class AnalysisParseError(ValueError):
    """Raised when the model output cannot be turned into a valid AnalysisResponse."""


def extract_json_object(raw: str) -> dict[str, Any]:
    """Accept a bare JSON object or one wrapped in a markdown code fence."""
    if not isinstance(raw, str) or not raw.strip():
        raise AnalysisParseError("empty model output")
    text = raw.strip()
    if text.startswith("```"):
        text = _FENCE.sub("", text).strip()
    start = text.find("{")
    end = text.rfind("}")
    if start == -1 or end == -1 or end <= start:
        raise AnalysisParseError("no JSON object found in model output")
    candidate = text[start:end + 1]
    try:
        parsed = json.loads(candidate)
    except json.JSONDecodeError as exc:
        raise AnalysisParseError(f"invalid JSON: {exc.msg}") from exc
    if not isinstance(parsed, dict):
        raise AnalysisParseError("model output JSON is not an object")
    return parsed


def _format_pydantic_error(exc: ValidationError) -> str:
    parts: list[str] = []
    for err in exc.errors():
        loc = ".".join(str(p) for p in err.get("loc", ())) or "root"
        parts.append(f"{loc}: {err.get('msg', 'invalid')}")
    return "; ".join(parts[:4])


def parse_analysis(raw: str) -> AnalysisResponse:
    """Parse raw model text and validate every field, range and cross-field rule."""
    data = extract_json_object(raw)
    try:
        return AnalysisResponse.model_validate(data)
    except ValidationError as exc:
        raise AnalysisParseError(_format_pydantic_error(exc)) from exc


def analysis_to_dict(analysis: AnalysisResponse) -> dict[str, Any]:
    """Serialize with the exact keys the iOS app decodes.

    Optional null fields (absent opportunities, optional hint mode/box) are omitted,
    matching the Swift encoder which only writes opportunities when present.
    """
    return analysis.model_dump(exclude_none=True)
