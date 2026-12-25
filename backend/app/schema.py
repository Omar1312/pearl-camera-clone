# Request/response contract. Mirrors app/PearlCameraCopy/Packages/PearlCoachCore/Sources/PearlCoachCore/AnalysisModels.swift.
from __future__ import annotations

from typing import Annotated, Any, Literal

import math

from pydantic import (
    BaseModel,
    BeforeValidator,
    ConfigDict,
    Field,
    StrictBool,
    StrictFloat,
    StrictInt,
    field_validator,
    model_validator,
)


def _number_only(value: Any) -> float:
    """Reject strings/bools for confidence values; accept int or float."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError("must be a number")
    return float(value)


# Confidence fields: real numbers only, 0..1.
UnitFloat = Annotated[float, BeforeValidator(_number_only), Field(ge=0.0, le=1.0)]

PhotographyMode = Literal[
    "automatic", "portrait", "street", "landscape", "architecture", "food", "night", "pets"
]

SubjectType = Literal[
    "person", "animal", "building", "landscape", "food", "object", "plant", "vehicle", "text", "other"
]

Verdict = Literal["not_ready", "needs_adjustment", "ready", "uncertain"]

Movement = Literal[
    "rotate_toward_light", "move_left", "move_right", "move_up", "move_down",
    "step_closer", "step_back", "lower_camera", "raise_camera", "change_angle",
    "hold_steady", "steady_horizon", "simplify_background", "choose_subject",
    "wait_for_light", "none",
]

MAX_SCENE_SUMMARY = 300
MAX_MAIN_ISSUE = 240
MAX_INSTRUCTION_TITLE = 60
MAX_INSTRUCTION_DESCRIPTION = 240
MAX_OPPORTUNITIES = 6
MAX_OPPORTUNITY_FIELD = 160
MAX_OPPORTUNITY_LABEL = 32


class LocalContext(BaseModel):
    model_config = ConfigDict(extra="ignore")

    subject_type: str = "other"
    subject_name: str = ""
    subject_confidence: float = Field(default=0.0, ge=0.0, le=1.0)
    subject_box: list[float] | None = None
    local_scores: dict[str, int] = Field(default_factory=dict)
    issues: list[str] = Field(default_factory=list)
    measured: dict[str, float] = Field(default_factory=dict)
    composition_style: str = "none"
    is_front_camera: bool = False

    @field_validator("subject_box")
    @classmethod
    def _box_shape(cls, value: list[float] | None) -> list[float] | None:
        if value is None:
            return value
        if len(value) != 4:
            raise ValueError("subject_box must have 4 values")
        if any(v < -0.05 or v > 1.05 for v in value):
            raise ValueError("subject_box values must be normalized 0..1")
        return value


class AnalyzeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    mode: PhotographyMode = "automatic"
    image_base64: str = Field(min_length=1, max_length=2_100_000)
    image_width: int = Field(gt=0, le=10_000)
    image_height: int = Field(gt=0, le=10_000)
    local_context: LocalContext = Field(default_factory=LocalContext)
    client: str = Field(default="", max_length=80)


class SubjectAssessment(BaseModel):
    model_config = ConfigDict(extra="ignore")

    type: SubjectType
    confidence: UnitFloat


class Scores(BaseModel):
    model_config = ConfigDict(extra="ignore")

    subject: StrictInt = Field(ge=0, le=100)
    composition: StrictInt = Field(ge=0, le=100)
    lighting: StrictInt = Field(ge=0, le=100)
    background: StrictInt = Field(ge=0, le=100)
    technical_quality: StrictInt = Field(ge=0, le=100)
    photographic_potential: StrictInt = Field(ge=0, le=100)


class Instruction(BaseModel):
    model_config = ConfigDict(extra="ignore")

    title: str = Field(max_length=MAX_INSTRUCTION_TITLE)
    description: str = Field(max_length=MAX_INSTRUCTION_DESCRIPTION)
    movement: Movement

    @field_validator("title", "description")
    @classmethod
    def _not_blank(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("must not be blank")
        return value


class RemoteOpportunity(BaseModel):
    """Optional v3.0 multi-opportunity hint. The app reconciles it against local
    detection — it never creates a boxed local label on its own."""

    model_config = ConfigDict(extra="ignore")

    label: str = Field(max_length=MAX_OPPORTUNITY_LABEL)
    composition: str = Field(max_length=MAX_OPPORTUNITY_FIELD)
    camera_position: str = Field(max_length=MAX_OPPORTUNITY_FIELD)
    moment: str = Field(max_length=MAX_OPPORTUNITY_FIELD)
    confidence: UnitFloat
    mode: PhotographyMode | None = None
    box: list[StrictFloat] | None = None

    @field_validator("label", "composition", "camera_position", "moment", mode="before")
    @classmethod
    def _strip_text(cls, value: Any) -> Any:
        if isinstance(value, str):
            return value.strip()
        return value

    @field_validator("label", "composition", "camera_position", "moment")
    @classmethod
    def _not_blank(cls, value: str) -> str:
        if not value:
            raise ValueError("must not be blank")
        return value

    @field_validator("box")
    @classmethod
    def _box_shape(cls, value: list[StrictFloat] | None) -> list[StrictFloat] | None:
        if value is None:
            return value
        if len(value) != 4:
            raise ValueError("box must have 4 values")
        for v in value:
            if not math.isfinite(v) or v < -0.05 or v > 1.05:
                raise ValueError("box values must be normalized 0..1")
        return value


class AnalysisResponse(BaseModel):
    model_config = ConfigDict(extra="ignore")

    scene_summary: str = Field(max_length=MAX_SCENE_SUMMARY)
    subject: SubjectAssessment
    scores: Scores
    verdict: Verdict
    main_issue: str = Field(max_length=MAX_MAIN_ISSUE)
    instruction: Instruction
    ready_to_capture: StrictBool
    confidence: UnitFloat
    # Optional v3.0 multi-opportunity hints; absent/null when the model sent none.
    opportunities: list[RemoteOpportunity] | None = Field(default=None, max_length=MAX_OPPORTUNITIES)

    @field_validator("scene_summary")
    @classmethod
    def _summary_not_blank(cls, value: str) -> str:
        value = value.strip()
        if not value:
            raise ValueError("must not be blank")
        return value

    @field_validator("main_issue")
    @classmethod
    def _issue_stripped(cls, value: str) -> str:
        return value.strip()

    @model_validator(mode="after")
    def _verdict_consistency(self) -> "AnalysisResponse":
        if self.verdict == "ready":
            if not self.ready_to_capture:
                raise ValueError("ready_to_capture must be true for verdict ready")
            # A ready frame has no main issue; drop anything the model added.
            self.main_issue = ""
        else:
            if self.ready_to_capture:
                raise ValueError(f"ready_to_capture must be false for verdict {self.verdict}")
            if not self.main_issue:
                raise ValueError("main_issue is required when the verdict is not ready")
        return self
