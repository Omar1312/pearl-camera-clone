# Pearl Camera Coach backend — runtime config comes from environment variables only.
from __future__ import annotations

import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    provider: str = ""            # "openai" (OpenAI-compatible) or "anthropic"; empty = not configured
    api_key: str = ""
    model: str = ""
    base_url: str = ""
    backend_token: str = ""       # optional shared secret the iOS app sends as Bearer token
    request_timeout: float = 20.0
    max_image_bytes: int = 1_500_000
    max_image_base64_chars: int = 2_100_000
    temperature: float = 0.2
    max_output_tokens: int = 600

    @property
    def configured(self) -> bool:
        return bool(self.provider and self.api_key and self.model)

    @staticmethod
    def from_env() -> "Settings":
        def get(name: str, default: str = "") -> str:
            return (os.environ.get(name) or default).strip()

        provider = get("COACH_VLM_PROVIDER").lower()
        api_key = get("COACH_VLM_API_KEY")
        if not provider and api_key:
            provider = "openai"
        model = get("COACH_VLM_MODEL")
        if not model:
            model = {"openai": "gpt-4o-mini", "anthropic": "claude-3-5-sonnet-latest"}.get(provider, "")
        base_url = get("COACH_VLM_BASE_URL")
        if not base_url:
            base_url = {
                "openai": "https://api.openai.com/v1",
                "anthropic": "https://api.anthropic.com",
            }.get(provider, "")

        def get_float(name: str, default: float) -> float:
            raw = get(name)
            try:
                value = float(raw) if raw else default
            except ValueError:
                return default
            return value if value > 0 else default

        def get_int(name: str, default: int) -> int:
            raw = get(name)
            try:
                value = int(raw) if raw else default
            except ValueError:
                return default
            return value if value > 0 else default

        return Settings(
            provider=provider,
            api_key=api_key,
            model=model,
            base_url=base_url,
            backend_token=get("COACH_BACKEND_TOKEN"),
            request_timeout=get_float("COACH_VLM_TIMEOUT", 20.0),
            max_image_bytes=get_int("COACH_MAX_IMAGE_BYTES", 1_500_000),
            temperature=get_float("COACH_VLM_TEMPERATURE", 0.2),
            max_output_tokens=get_int("COACH_VLM_MAX_TOKENS", 600),
        )
