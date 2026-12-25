# Strict response parsing/validation tests for the backend contract.
from __future__ import annotations

import json

import pytest

from app.validate import AnalysisParseError, extract_json_object, parse_analysis
from conftest import valid_analysis


def test_valid_analysis_round_trips() -> None:
    raw = json.dumps(valid_analysis())
    analysis = parse_analysis(raw)
    assert analysis.scene_summary.startswith("A person")
    assert analysis.subject.type == "person"
    assert analysis.subject.confidence == pytest.approx(0.85)
    assert analysis.scores.subject == 84
    assert analysis.scores.technical_quality == 86
    assert analysis.verdict == "needs_adjustment"
    assert analysis.main_issue == "The background is slightly distracting."
    assert analysis.instruction.movement == "change_angle"
    assert analysis.ready_to_capture is False
    assert analysis.confidence == pytest.approx(0.82)
    assert set(analysis.model_dump().keys()) == {
        "scene_summary",
        "subject",
        "scores",
        "verdict",
        "main_issue",
        "instruction",
        "ready_to_capture",
        "confidence",
        "opportunities",
    }


def test_code_fenced_json_is_accepted() -> None:
    raw = "```json\n" + json.dumps(valid_analysis()) + "\n```"
    assert parse_analysis(raw).verdict == "needs_adjustment"


def test_json_with_surrounding_prose_is_extracted() -> None:
    raw = "Here is my analysis:\n" + json.dumps(valid_analysis()) + "\nHope that helps!"
    assert parse_analysis(raw).scores.lighting == 80


def test_ready_verdict_requires_true_flag_and_clears_main_issue() -> None:
    raw = json.dumps(valid_analysis(verdict="ready", ready_to_capture=True, main_issue=""))
    analysis = parse_analysis(raw)
    assert analysis.verdict == "ready"
    assert analysis.ready_to_capture is True
    assert analysis.main_issue == ""

    # A stray main_issue on a ready verdict is dropped, not surfaced to the app.
    raw_stray = json.dumps(valid_analysis(verdict="ready", ready_to_capture=True, main_issue="nothing"))
    assert parse_analysis(raw_stray).main_issue == ""


@pytest.mark.parametrize("verdict", ["not_ready", "needs_adjustment", "uncertain"])
def test_non_ready_verdict_requires_issue_and_false_flag(verdict: str) -> None:
    analysis = parse_analysis(json.dumps(valid_analysis(verdict=verdict, ready_to_capture=False)))
    assert analysis.verdict == verdict
    assert analysis.ready_to_capture is False


@pytest.mark.parametrize(
    "overrides",
    [
        {"verdict": "ready", "ready_to_capture": False, "main_issue": ""},
        {"verdict": "needs_adjustment", "ready_to_capture": True},
        {"verdict": "uncertain", "ready_to_capture": True},
        {"verdict": "not_ready", "ready_to_capture": False, "main_issue": ""},
        {"verdict": "not_ready", "ready_to_capture": False, "main_issue": "   "},
    ],
)
def test_inconsistent_verdict_and_ready_flag_are_rejected(overrides: dict) -> None:
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(**overrides)))


def test_missing_fields_are_rejected() -> None:
    for field in [
        "scene_summary",
        "subject",
        "scores",
        "verdict",
        "main_issue",
        "instruction",
        "ready_to_capture",
        "confidence",
    ]:
        data = valid_analysis()
        del data[field]
        with pytest.raises(AnalysisParseError):
            parse_analysis(json.dumps(data))


def test_invalid_enums_are_rejected() -> None:
    for overrides in [
        {"verdict": "great"},
        {"instruction": {"title": "T", "description": "D", "movement": "teleport"}},
        {"subject": {"type": "alien", "confidence": 0.5}},
    ]:
        with pytest.raises(AnalysisParseError):
            parse_analysis(json.dumps(valid_analysis(**overrides)))


def test_score_range_is_enforced() -> None:
    for field, value in [
        ("subject", 101),
        ("subject", -1),
        ("composition", 120),
        ("lighting", -5),
        ("background", 101),
        ("technical_quality", 150),
        ("photographic_potential", -2),
    ]:
        scores = valid_analysis()["scores"]
        scores[field] = value
        with pytest.raises(AnalysisParseError) as info:
            parse_analysis(json.dumps(valid_analysis(scores=scores)))
        assert field in str(info.value)


def test_score_type_is_enforced() -> None:
    scores = valid_analysis()["scores"]
    scores["subject"] = "84"
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(scores=scores)))


def test_confidence_range_is_enforced() -> None:
    for overrides in [
        {"confidence": 1.2},
        {"confidence": -0.1},
        {"subject": {"type": "person", "confidence": 1.5}},
    ]:
        with pytest.raises(AnalysisParseError):
            parse_analysis(json.dumps(valid_analysis(**overrides)))


def test_text_length_limits_are_enforced() -> None:
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(scene_summary="a" * 301)))
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(main_issue="i" * 241)))
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(instruction={"title": "t" * 61, "description": "d", "movement": "hold_steady"})))
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(instruction={"title": "t", "description": "d" * 241, "movement": "hold_steady"})))


def test_blank_text_is_rejected() -> None:
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(scene_summary="   ")))
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(instruction={"title": "  ", "description": "d", "movement": "hold_steady"})))
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(instruction={"title": "t", "description": "", "movement": "hold_steady"})))


def test_garbage_output_is_rejected() -> None:
    for raw in ["", "   ", "not json at all", "[1, 2, 3]", '{"scene_summary": "x"', "null"]:
        with pytest.raises(AnalysisParseError):
            parse_analysis(raw)


def test_extract_json_object_rejects_non_objects() -> None:
    with pytest.raises(AnalysisParseError):
        extract_json_object("[1, 2, 3]")
    assert extract_json_object('{"a": 1}') == {"a": 1}


def test_extra_fields_from_model_are_ignored() -> None:
    data = valid_analysis()
    data["notes"] = "the model added extra commentary"
    data["scores"]["bonus"] = 10
    analysis = parse_analysis(json.dumps(data))
    assert analysis.scores.subject == 84
