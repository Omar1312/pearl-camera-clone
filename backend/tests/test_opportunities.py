# Optional v3.0 multi-opportunity hints: schema, validation and prompt coverage.
from __future__ import annotations

import json

import pytest

from app.prompt import build_system_prompt, build_user_prompt
from app.schema import AnalyzeRequest
from app.validate import AnalysisParseError, analysis_to_dict, parse_analysis
from conftest import make_payload, valid_analysis


def opportunity(**overrides):
    item = {
        "label": "ARCHITECTURE",
        "composition": "Center the entry arch and square the facade.",
        "camera_position": "Stand across the street on the center axis.",
        "moment": "Wait for a clean gap in foot traffic.",
        "confidence": 0.91,
    }
    item.update(overrides)
    return item


def test_opportunities_are_optional_and_null_is_accepted() -> None:
    assert parse_analysis(json.dumps(valid_analysis())).opportunities is None
    assert parse_analysis(json.dumps(valid_analysis(opportunities=None))).opportunities is None
    assert parse_analysis(json.dumps(valid_analysis(opportunities=[]))).opportunities == []


def test_valid_opportunities_round_trip_with_optional_fields() -> None:
    data = valid_analysis(
        opportunities=[
            opportunity(),
            opportunity(
                label="REFLECTIONS",
                composition="Lower the phone to include the wet pavement reflection.",
                camera_position="One step closer to the curb.",
                moment="Wait for the puddle to settle.",
                confidence=0.81,
                mode="street",
                box=[0.12, 0.48, 0.60, 0.30],
            ),
        ]
    )
    analysis = parse_analysis(json.dumps(data))
    assert analysis.opportunities is not None
    assert len(analysis.opportunities) == 2
    first = analysis.opportunities[0]
    assert first.label == "ARCHITECTURE"
    assert first.composition == "Center the entry arch and square the facade."
    assert first.camera_position == "Stand across the street on the center axis."
    assert first.moment == "Wait for a clean gap in foot traffic."
    assert first.confidence == pytest.approx(0.91)
    assert first.mode is None
    assert first.box is None
    second = analysis.opportunities[1]
    assert second.mode == "street"
    assert second.box == [0.12, 0.48, 0.60, 0.30]

    dumped = analysis_to_dict(analysis)
    assert dumped["opportunities"][0]["camera_position"] == (
        "Stand across the street on the center axis."
    )
    assert dumped["opportunities"][1]["box"] == [0.12, 0.48, 0.60, 0.30]


def test_opportunity_fields_are_stripped_and_extra_keys_ignored() -> None:
    hint = opportunity(
        label="  REFLECTIONS  ",
        composition="  Lower the phone.  ",
        camera_position="  Step closer.  ",
        moment="  Wait for calm water.  ",
        notes="model added commentary",
    )
    analysis = parse_analysis(json.dumps(valid_analysis(opportunities=[hint])))
    opp = analysis.opportunities[0]
    assert opp.label == "REFLECTIONS"
    assert opp.composition == "Lower the phone."
    assert opp.camera_position == "Step closer."
    assert opp.moment == "Wait for calm water."
    assert not hasattr(opp, "notes")


def test_missing_required_opportunity_fields_are_rejected() -> None:
    for field in ["label", "composition", "camera_position", "moment", "confidence"]:
        hint = opportunity()
        del hint[field]
        with pytest.raises(AnalysisParseError):
            parse_analysis(json.dumps(valid_analysis(opportunities=[hint])))


@pytest.mark.parametrize(
    "overrides",
    [
        {"label": ""},
        {"label": "   "},
        {"label": "P" * 33},
        {"composition": ""},
        {"composition": "   "},
        {"composition": "c" * 161},
        {"camera_position": ""},
        {"camera_position": "p" * 161},
        {"moment": ""},
        {"moment": "m" * 161},
        {"confidence": 1.2},
        {"confidence": -0.1},
        {"confidence": True},
        {"confidence": "0.9"},
        {"mode": "cinematic"},
        {"box": [0.1, 0.2, 0.3]},
        {"box": [0.1, 0.2, 0.3, 1.5]},
        {"box": [0.1, 0.2, 0.3, -0.5]},
        {"box": ["0.1", 0.2, 0.3, 0.4]},
    ],
)
def test_invalid_opportunity_values_are_rejected(overrides: dict) -> None:
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(opportunities=[opportunity(**overrides)])))


def test_opportunity_count_is_capped() -> None:
    ok = [opportunity(label=f"SUBJECT {i}") for i in range(6)]
    analysis = parse_analysis(json.dumps(valid_analysis(opportunities=ok)))
    assert len(analysis.opportunities) == 6
    too_many = [opportunity(label=f"SUBJECT {i}") for i in range(7)]
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(opportunities=too_many)))


def test_opportunities_must_be_an_object_list() -> None:
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(opportunities="ARCHITECTURE")))
    with pytest.raises(AnalysisParseError):
        parse_analysis(json.dumps(valid_analysis(opportunities=["ARCHITECTURE"])))


def test_prompt_requests_multi_opportunity_hints() -> None:
    system = build_system_prompt("architecture")
    for key in ("opportunities", "label", "composition", "camera_position", "moment", "confidence"):
        assert key in system
    assert "never invent" in system
    assert "strongest first" in system
    request = AnalyzeRequest.model_validate(make_payload(mode="architecture"))
    user = build_user_prompt(request)
    assert "Phone mode: architecture" in user
