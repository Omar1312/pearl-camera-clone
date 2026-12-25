# VLM provider abstraction. No provider is configured by default: the endpoint returns 503
# until COACH_VLM_PROVIDER / COACH_VLM_API_KEY / COACH_VLM_MODEL are set in the environment.
from __future__ import annotations

import base64
import time
from typing import Any, Protocol

import httpx

from .config import Settings
from .prompt import build_system_prompt, build_user_prompt
from .schema import AnalyzeRequest


class ProviderError(RuntimeError):
    """Provider failure with an HTTP status hint for the API layer."""

    def __init__(self, message: str, status_code: int = 502):
        super().__init__(message)
        self.status_code = status_code


class ProviderTimeout(ProviderError):
    def __init__(self, message: str = "VLM provider timed out"):
        super().__init__(message, status_code=504)


class VLMProvider(Protocol):
    name: str

    async def analyze(self, request: AnalyzeRequest) -> str:
        """Return the raw text response from the model (expected to be a JSON object)."""
        ...


def _data_url(image_base64: str) -> str:
    return f"data:image/jpeg;base64,{image_base64}"


class OpenAICompatibleProvider:
    """Works with any OpenAI-compatible /chat/completions endpoint (OpenAI, Azure gateways, vLLM, etc.)."""

    name = "openai"

    def __init__(self, settings: Settings, client: httpx.AsyncClient | None = None):
        self.settings = settings
        self._client = client

    def _endpoint(self) -> str:
        base = self.settings.base_url.rstrip("/")
        if base.endswith("/chat/completions"):
            return base
        return f"{base}/chat/completions"

    def build_body(self, request: AnalyzeRequest) -> dict[str, Any]:
        return {
            "model": self.settings.model,
            "temperature": self.settings.temperature,
            "max_tokens": self.settings.max_output_tokens,
            "response_format": {"type": "json_object"},
            "messages": [
                {"role": "system", "content": build_system_prompt(request.mode)},
                {
                    "role": "user",
                    "content": [
                        {"type": "text", "text": build_user_prompt(request)},
                        {"type": "image_url", "image_url": {"url": _data_url(request.image_base64)}},
                    ],
                },
            ],
        }

    def build_headers(self) -> dict[str, str]:
        return {
            "Authorization": f"Bearer {self.settings.api_key}",
            "Content-Type": "application/json",
        }

    def parse_response(self, data: dict[str, Any]) -> str:
        try:
            content = data["choices"][0]["message"]["content"]
        except (KeyError, IndexError, TypeError) as exc:
            raise ProviderError("OpenAI-compatible response missing choices[0].message.content") from exc
        if isinstance(content, list):
            # Some gateways return content parts.
            text = "".join(part.get("text", "") for part in content if isinstance(part, dict))
            if text:
                return text
            raise ProviderError("OpenAI-compatible response content had no text parts")
        if not isinstance(content, str) or not content.strip():
            raise ProviderError("OpenAI-compatible response content was empty")
        return content

    async def analyze(self, request: AnalyzeRequest) -> str:
        client = self._client
        owns_client = client is None
        if client is None:
            client = httpx.AsyncClient(timeout=self.settings.request_timeout)
        try:
            try:
                response = await client.post(
                    self._endpoint(), headers=self.build_headers(), json=self.build_body(request)
                )
            except httpx.TimeoutException as exc:
                raise ProviderTimeout() from exc
            except httpx.HTTPError as exc:
                raise ProviderError(f"VLM transport error: {exc.__class__.__name__}") from exc
            if response.status_code >= 400:
                status = 503 if response.status_code in (429, 500, 502, 503, 504) else 502
                raise ProviderError(
                    f"VLM provider returned HTTP {response.status_code}", status_code=status
                )
            try:
                payload = response.json()
            except ValueError as exc:
                raise ProviderError("VLM provider returned non-JSON HTTP body") from exc
            return self.parse_response(payload)
        finally:
            if owns_client:
                await client.aclose()


class AnthropicProvider:
    name = "anthropic"

    def __init__(self, settings: Settings, client: httpx.AsyncClient | None = None):
        self.settings = settings
        self._client = client

    def _endpoint(self) -> str:
        base = self.settings.base_url.rstrip("/")
        if base.endswith("/v1/messages"):
            return base
        return f"{base}/v1/messages"

    def build_body(self, request: AnalyzeRequest) -> dict[str, Any]:
        return {
            "model": self.settings.model,
            "max_tokens": self.settings.max_output_tokens,
            "temperature": self.settings.temperature,
            "system": build_system_prompt(request.mode),
            "messages": [
                {
                    "role": "user",
                    "content": [
                        {
                            "type": "image",
                            "source": {
                                "type": "base64",
                                "media_type": "image/jpeg",
                                "data": request.image_base64,
                            },
                        },
                        {"type": "text", "text": build_user_prompt(request)},
                    ],
                }
            ],
        }

    def build_headers(self) -> dict[str, str]:
        return {
            "x-api-key": self.settings.api_key,
            "anthropic-version": "2023-06-01",
            "Content-Type": "application/json",
        }

    def parse_response(self, data: dict[str, Any]) -> str:
        try:
            blocks = data["content"]
        except (KeyError, TypeError) as exc:
            raise ProviderError("Anthropic response missing content blocks") from exc
        if not isinstance(blocks, list):
            raise ProviderError("Anthropic response content was not a list")
        text = "".join(
            block.get("text", "") for block in blocks if isinstance(block, dict) and block.get("type") == "text"
        )
        if not text.strip():
            raise ProviderError("Anthropic response contained no text block")
        return text

    async def analyze(self, request: AnalyzeRequest) -> str:
        client = self._client
        owns_client = client is None
        if client is None:
            client = httpx.AsyncClient(timeout=self.settings.request_timeout)
        try:
            try:
                response = await client.post(
                    self._endpoint(), headers=self.build_headers(), json=self.build_body(request)
                )
            except httpx.TimeoutException as exc:
                raise ProviderTimeout() from exc
            except httpx.HTTPError as exc:
                raise ProviderError(f"VLM transport error: {exc.__class__.__name__}") from exc
            if response.status_code >= 400:
                status = 503 if response.status_code in (429, 500, 502, 503, 504) else 502
                raise ProviderError(
                    f"VLM provider returned HTTP {response.status_code}", status_code=status
                )
            try:
                payload = response.json()
            except ValueError as exc:
                raise ProviderError("VLM provider returned non-JSON HTTP body") from exc
            return self.parse_response(payload)
        finally:
            if owns_client:
                await client.aclose()


def create_provider(settings: Settings, client: httpx.AsyncClient | None = None) -> VLMProvider | None:
    if not settings.configured:
        return None
    if settings.provider == "openai":
        return OpenAICompatibleProvider(settings, client)
    if settings.provider == "anthropic":
        return AnthropicProvider(settings, client)
    return None


def decode_image_bytes(image_base64: str, max_bytes: int) -> bytes:
    """Decode base64 and verify it is a JPEG/PNG. Raises ValueError on invalid input."""
    try:
        raw = base64.b64decode(image_base64, validate=True)
    except (ValueError, TypeError) as exc:
        raise ValueError("image_base64 is not valid base64") from exc
    if not raw:
        raise ValueError("image is empty")
    if len(raw) > max_bytes:
        raise ValueError(f"image exceeds {max_bytes} bytes")
    if raw.startswith(b"\xff\xd8\xff"):
        return raw
    if raw.startswith(b"\x89PNG\r\n\x1a\n"):
        return raw
    raise ValueError("image must be JPEG or PNG")


def now_ms() -> int:
    return int(time.monotonic() * 1000)


__all__ = [
    "ProviderError",
    "ProviderTimeout",
    "VLMProvider",
    "OpenAICompatibleProvider",
    "AnthropicProvider",
    "create_provider",
    "decode_image_bytes",
]
