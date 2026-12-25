# API-level tests: auth, image validation, provider failures, response contract, no image retention.
from __future__ import annotations

import base64
import json
import pathlib

from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app
from app.vlm import ProviderError, ProviderTimeout
from conftest import FakeProvider, JPEG_BYTES, jpeg_b64, make_payload, valid_analysis

APP_DIR = pathlib.Path(__file__).resolve().parents[1] / "app"


def configured_settings(**overrides) -> Settings:
    base = dict(
        provider="openai",
        api_key="test-key",
        model="test-model",
        base_url="https://vlm.example.com/v1",
        backend_token="",
    )
    base.update(overrides)
    return Settings(**base)


def client_with(response: str | None = None, error: Exception | None = None, **settings) -> tuple[TestClient, FakeProvider]:
    provider = FakeProvider(response if response is not None else json.dumps(valid_analysis()), error)
    app = create_app(settings=configured_settings(**settings), provider=provider)
    return TestClient(app), provider


def test_health_reports_provider_state() -> None:
    unconfigured = TestClient(create_app(settings=Settings(), provider_factory=lambda _: None))
    body = unconfigured.get("/health").json()
    assert body == {"status": "ok", "provider": None, "provider_configured": False}

    client, _ = client_with()
    body = client.get("/health").json()
    assert body["status"] == "ok"
    assert body["provider"] == "fake"
    assert body["provider_configured"] is True


def test_analyze_returns_503_when_no_provider_configured() -> None:
    app = create_app(settings=Settings(), provider_factory=lambda _: None)
    client = TestClient(app)
    response = client.post("/v1/analyze", json=make_payload())
    assert response.status_code == 503
    assert "provider" in response.json()["detail"].lower()


def test_analyze_returns_validated_analysis() -> None:
    client, provider = client_with()
    response = client.post("/v1/analyze", json=make_payload())
    assert response.status_code == 200
    body = response.json()
    assert body == valid_analysis()
    assert response.headers.get("cache-control") == "no-store"
    assert len(provider.requests) == 1
    seen = provider.requests[0]
    assert seen.mode == "portrait"
    assert seen.image_width == 576
    assert seen.image_height == 768
    assert seen.local_context.subject_type == "person"
    assert seen.local_context.local_scores["subject"] == 84
    assert base64.b64decode(seen.image_base64) == JPEG_BYTES


def test_bearer_token_is_enforced_when_configured() -> None:
    client, provider = client_with(backend_token="s3cret")
    payload = make_payload()

    missing = client.post("/v1/analyze", json=payload)
    assert missing.status_code == 401
    wrong = client.post("/v1/analyze", json=payload, headers={"Authorization": "Bearer nope"})
    assert wrong.status_code == 401
    assert provider.requests == []

    ok = client.post("/v1/analyze", json=payload, headers={"Authorization": "Bearer s3cret"})
    assert ok.status_code == 200
    assert len(provider.requests) == 1


def test_invalid_model_output_returns_502() -> None:
    for bad in ["not json", json.dumps(valid_analysis(scores={**valid_analysis()["scores"], "subject": 200}))]:
        client, _ = client_with(response=bad)
        response = client.post("/v1/analyze", json=make_payload())
        assert response.status_code == 502
        assert "invalid model response" in response.json()["detail"].lower()


def test_provider_timeout_returns_504() -> None:
    client, _ = client_with(error=ProviderTimeout())
    response = client.post("/v1/analyze", json=make_payload())
    assert response.status_code == 504


def test_provider_error_status_is_propagated() -> None:
    client, _ = client_with(error=ProviderError("rate limited", status_code=503))
    response = client.post("/v1/analyze", json=make_payload())
    assert response.status_code == 503

    client, _ = client_with(error=ProviderError("bad gateway", status_code=502))
    assert client.post("/v1/analyze", json=make_payload()).status_code == 502


def test_invalid_image_base64_is_rejected() -> None:
    client, provider = client_with()
    response = client.post("/v1/analyze", json=make_payload(image_base64="!!!not-base64!!!"))
    assert response.status_code == 422
    assert provider.requests == []


def test_non_image_bytes_are_rejected() -> None:
    client, provider = client_with()
    raw = base64.b64encode(b"this is not an image").decode()
    response = client.post("/v1/analyze", json=make_payload(image_base64=raw))
    assert response.status_code == 422
    assert provider.requests == []


def test_oversized_image_is_rejected() -> None:
    client, provider = client_with(max_image_bytes=32)
    response = client.post("/v1/analyze", json=make_payload())
    assert response.status_code == 422
    assert "exceeds" in response.json()["detail"]
    assert provider.requests == []


def test_png_image_is_accepted() -> None:
    client, provider = client_with()
    png = b"\x89PNG\r\n\x1a\n" + b"\x00" * 32
    response = client.post("/v1/analyze", json=make_payload(image_base64=jpeg_b64(png)))
    assert response.status_code == 200
    assert len(provider.requests) == 1


def test_request_schema_is_strict() -> None:
    client, provider = client_with()
    payload = make_payload()
    del payload["image_base64"]
    assert client.post("/v1/analyze", json=payload).status_code == 422

    payload = make_payload(mode="fisheye")
    assert client.post("/v1/analyze", json=payload).status_code == 422

    payload = make_payload()
    payload["unexpected"] = True
    assert client.post("/v1/analyze", json=payload).status_code == 422

    payload = make_payload(image_width=0)
    assert client.post("/v1/analyze", json=payload).status_code == 422

    payload = make_payload()
    payload["local_context"]["subject_confidence"] = 1.5
    assert client.post("/v1/analyze", json=payload).status_code == 422
    assert provider.requests == []


def test_every_mode_is_accepted() -> None:
    for mode in ["automatic", "portrait", "street", "landscape", "architecture", "food", "night", "pets"]:
        client, provider = client_with()
        response = client.post("/v1/analyze", json=make_payload(mode=mode))
        assert response.status_code == 200, mode
        assert provider.requests[0].mode == mode


def test_analyze_does_not_write_files_to_the_backend_directory() -> None:
    before = {p.relative_to(APP_DIR) for p in APP_DIR.rglob("*") if p.is_file()}
    client, _ = client_with()
    assert client.post("/v1/analyze", json=make_payload()).status_code == 200
    after = {p.relative_to(APP_DIR) for p in APP_DIR.rglob("*") if p.is_file()}
    assert before == after
