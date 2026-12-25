# Provider adapters: request shape, response parsing, error mapping, config from env.
from __future__ import annotations

import asyncio
import base64
import json

import httpx
import pytest

from app.config import Settings
from app.schema import AnalyzeRequest
from app.vlm import (
    AnthropicProvider,
    OpenAICompatibleProvider,
    ProviderError,
    ProviderTimeout,
    create_provider,
    decode_image_bytes,
)
from conftest import JPEG_BYTES, make_payload, valid_analysis


def make_request() -> AnalyzeRequest:
    return AnalyzeRequest.model_validate(make_payload())


def run(coro):
    return asyncio.run(coro)


def mock_client(handler) -> httpx.AsyncClient:
    return httpx.AsyncClient(transport=httpx.MockTransport(handler))


def openai_settings(**overrides) -> Settings:
    base = dict(provider="openai", api_key="sk-test", model="gpt-test", base_url="https://api.example.com/v1")
    base.update(overrides)
    return Settings(**base)


def anthropic_settings(**overrides) -> Settings:
    base = dict(provider="anthropic", api_key="ak-test", model="claude-test", base_url="https://api.anthropic.com")
    base.update(overrides)
    return Settings(**base)


# MARK: OpenAI-compatible


def test_openai_request_shape() -> None:
    provider = OpenAICompatibleProvider(openai_settings())
    request = make_request()
    body = provider.build_body(request)
    assert body["model"] == "gpt-test"
    assert body["response_format"] == {"type": "json_object"}
    assert body["temperature"] == pytest.approx(0.2)
    system, user = body["messages"]
    assert system["role"] == "system"
    assert "JSON" in system["content"]
    assert "portrait" in system["content"].lower()
    assert user["role"] == "user"
    text_part, image_part = user["content"]
    assert text_part["type"] == "text"
    assert "portrait" in text_part["text"]
    assert "local_scores" in text_part["text"]
    assert image_part["type"] == "image_url"
    assert image_part["image_url"]["url"].startswith("data:image/jpeg;base64,")
    assert image_part["image_url"]["url"].split(",", 1)[1] == request.image_base64

    headers = provider.build_headers()
    assert headers["Authorization"] == "Bearer sk-test"
    assert headers["Content-Type"] == "application/json"


def test_openai_endpoint_appends_chat_completions() -> None:
    assert OpenAICompatibleProvider(openai_settings())._endpoint() == "https://api.example.com/v1/chat/completions"
    custom = OpenAICompatibleProvider(openai_settings(base_url="https://gw.example.com/chat/completions"))
    assert custom._endpoint() == "https://gw.example.com/chat/completions"


def test_openai_parse_response_variants() -> None:
    provider = OpenAICompatibleProvider(openai_settings())
    content = json.dumps(valid_analysis())
    assert provider.parse_response({"choices": [{"message": {"content": content}}]}) == content
    parts = {"choices": [{"message": {"content": [{"type": "text", "text": content}]}}]}
    assert provider.parse_response(parts) == content
    for bad in [
        {},
        {"choices": []},
        {"choices": [{"message": {"content": ""}}]},
        {"choices": [{"message": {"content": []}}]},
        {"choices": [{"message": {"content": None}}]},
    ]:
        with pytest.raises(ProviderError):
            provider.parse_response(bad)


def test_openai_analyze_success_over_mock_transport() -> None:
    captured: dict = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["url"] = str(request.url)
        captured["auth"] = request.headers.get("authorization")
        captured["body"] = json.loads(request.content.decode("utf-8"))
        return httpx.Response(200, json={"choices": [{"message": {"content": json.dumps(valid_analysis())}}]})

    client = mock_client(handler)
    provider = OpenAICompatibleProvider(openai_settings(), client=client)
    raw = run(provider.analyze(make_request()))
    run(client.aclose())
    assert json.loads(raw)["verdict"] == "needs_adjustment"
    assert captured["url"] == "https://api.example.com/v1/chat/completions"
    assert captured["auth"] == "Bearer sk-test"
    assert captured["body"]["model"] == "gpt-test"


def test_openai_analyze_maps_http_errors() -> None:
    for status, expected in [(500, 503), (429, 503), (503, 503), (401, 502), (400, 502)]:
        def handler(request: httpx.Request, status=status) -> httpx.Response:
            return httpx.Response(status, json={"error": "nope"})

        client = mock_client(handler)
        provider = OpenAICompatibleProvider(openai_settings(), client=client)
        with pytest.raises(ProviderError) as info:
            run(provider.analyze(make_request()))
        assert info.value.status_code == expected
        run(client.aclose())


def test_openai_analyze_maps_timeout() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        raise httpx.ReadTimeout("slow", request=request)

    client = mock_client(handler)
    provider = OpenAICompatibleProvider(openai_settings(), client=client)
    with pytest.raises(ProviderTimeout):
        run(provider.analyze(make_request()))
    run(client.aclose())


def test_openai_analyze_rejects_non_json_http_body() -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        return httpx.Response(200, text="<html>gateway</html>")

    client = mock_client(handler)
    provider = OpenAICompatibleProvider(openai_settings(), client=client)
    with pytest.raises(ProviderError):
        run(provider.analyze(make_request()))
    run(client.aclose())


# MARK: Anthropic


def test_anthropic_request_shape() -> None:
    provider = AnthropicProvider(anthropic_settings())
    request = make_request()
    body = provider.build_body(request)
    assert body["model"] == "claude-test"
    assert "JSON" in body["system"]
    assert "portrait" in body["system"].lower()
    message = body["messages"][0]
    assert message["role"] == "user"
    image_block, text_block = message["content"]
    assert image_block["type"] == "image"
    assert image_block["source"] == {
        "type": "base64",
        "media_type": "image/jpeg",
        "data": request.image_base64,
    }
    assert text_block["type"] == "text"
    assert "portrait" in text_block["text"]

    headers = provider.build_headers()
    assert headers["x-api-key"] == "ak-test"
    assert headers["anthropic-version"] == "2023-06-01"


def test_anthropic_endpoint() -> None:
    assert AnthropicProvider(anthropic_settings())._endpoint() == "https://api.anthropic.com/v1/messages"
    custom = AnthropicProvider(anthropic_settings(base_url="https://proxy.example.com/v1/messages"))
    assert custom._endpoint() == "https://proxy.example.com/v1/messages"


def test_anthropic_parse_response() -> None:
    provider = AnthropicProvider(anthropic_settings())
    content = json.dumps(valid_analysis())
    assert provider.parse_response({"content": [{"type": "text", "text": content}]}) == content
    joined = provider.parse_response(
        {"content": [{"type": "text", "text": '{"a":'}, {"type": "text", "text": "1}"}]}
    )
    assert joined == '{"a":1}'
    for bad in [{}, {"content": []}, {"content": [{"type": "image"}]}, {"content": "text"}]:
        with pytest.raises(ProviderError):
            provider.parse_response(bad)


def test_anthropic_analyze_over_mock_transport() -> None:
    captured: dict = {}

    def handler(request: httpx.Request) -> httpx.Response:
        captured["url"] = str(request.url)
        captured["key"] = request.headers.get("x-api-key")
        captured["body"] = json.loads(request.content.decode("utf-8"))
        return httpx.Response(200, json={"content": [{"type": "text", "text": json.dumps(valid_analysis())}]})

    client = mock_client(handler)
    provider = AnthropicProvider(anthropic_settings(), client=client)
    raw = run(provider.analyze(make_request()))
    run(client.aclose())
    assert json.loads(raw)["confidence"] == pytest.approx(0.82)
    assert captured["url"] == "https://api.anthropic.com/v1/messages"
    assert captured["key"] == "ak-test"
    assert captured["body"]["messages"][0]["content"][0]["source"]["media_type"] == "image/jpeg"


# MARK: factory + settings


def test_create_provider_requires_full_configuration() -> None:
    assert create_provider(Settings()) is None
    assert create_provider(Settings(provider="openai", api_key="", model="m")) is None
    assert create_provider(Settings(provider="openai", api_key="k", model="")) is None
    assert isinstance(create_provider(openai_settings()), OpenAICompatibleProvider)
    assert isinstance(create_provider(anthropic_settings()), AnthropicProvider)
    assert create_provider(Settings(provider="mystery", api_key="k", model="m")) is None


def test_settings_from_env(monkeypatch: pytest.MonkeyPatch) -> None:
    for name in [
        "COACH_VLM_PROVIDER", "COACH_VLM_API_KEY", "COACH_VLM_MODEL", "COACH_VLM_BASE_URL",
        "COACH_BACKEND_TOKEN", "COACH_VLM_TIMEOUT", "COACH_MAX_IMAGE_BYTES", "COACH_VLM_TEMPERATURE",
        "COACH_VLM_MAX_TOKENS",
    ]:
        monkeypatch.delenv(name, raising=False)

    empty = Settings.from_env()
    assert empty.configured is False
    assert empty.provider == ""

    # An API key alone selects the OpenAI-compatible default.
    monkeypatch.setenv("COACH_VLM_API_KEY", "sk-abc")
    detected = Settings.from_env()
    assert detected.provider == "openai"
    assert detected.model == "gpt-4o-mini"
    assert detected.base_url == "https://api.openai.com/v1"
    assert detected.configured is True

    monkeypatch.setenv("COACH_VLM_PROVIDER", "anthropic")
    monkeypatch.setenv("COACH_VLM_MODEL", "claude-x")
    monkeypatch.setenv("COACH_BACKEND_TOKEN", " tok ")
    monkeypatch.setenv("COACH_VLM_TIMEOUT", "not-a-number")
    monkeypatch.setenv("COACH_MAX_IMAGE_BYTES", "12345")
    monkeypatch.setenv("COACH_VLM_TEMPERATURE", "0.1")
    monkeypatch.setenv("COACH_VLM_MAX_TOKENS", "700")
    configured = Settings.from_env()
    assert configured.provider == "anthropic"
    assert configured.model == "claude-x"
    assert configured.base_url == "https://api.anthropic.com"
    assert configured.backend_token == "tok"
    assert configured.request_timeout == 20.0  # invalid value falls back to default
    assert configured.max_image_bytes == 12345
    assert configured.temperature == pytest.approx(0.1)
    assert configured.max_output_tokens == 700


# MARK: image decoding


def test_decode_image_bytes_accepts_jpeg_and_png() -> None:
    jpeg = base64.b64encode(JPEG_BYTES).decode()
    assert decode_image_bytes(jpeg, 10_000) == JPEG_BYTES
    png = base64.b64encode(b"\x89PNG\r\n\x1a\n" + b"\x00" * 16).decode()
    assert decode_image_bytes(png, 10_000).startswith(b"\x89PNG")


def test_decode_image_bytes_rejects_bad_input() -> None:
    with pytest.raises(ValueError):
        decode_image_bytes("not base64 !!", 10_000)
    with pytest.raises(ValueError):
        decode_image_bytes(base64.b64encode(b"GIF89a....").decode(), 10_000)
    with pytest.raises(ValueError):
        decode_image_bytes("", 10_000)
    with pytest.raises(ValueError):
        decode_image_bytes(base64.b64encode(JPEG_BYTES).decode(), 10)
