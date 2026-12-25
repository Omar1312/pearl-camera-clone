# Pearl Camera Coach backend — FastAPI service wrapping a remote VLM for scene understanding.
# The service is stateless: it validates one image + local context, asks the configured VLM for a
# structured analysis, validates the reply, and returns it. Images are never written to disk or logged.
from __future__ import annotations

import logging
import secrets
import time
from typing import Callable

from fastapi import FastAPI, Header, HTTPException
from fastapi.responses import JSONResponse

from .config import Settings
from .schema import AnalyzeRequest
from .validate import AnalysisParseError, analysis_to_dict, parse_analysis
from .vlm import ProviderError, ProviderTimeout, VLMProvider, create_provider, decode_image_bytes

logger = logging.getLogger("pearl_coach")


def create_app(
    settings: Settings | None = None,
    provider: VLMProvider | None = None,
    provider_factory: Callable[[Settings], VLMProvider | None] | None = None,
) -> FastAPI:
    cfg = settings if settings is not None else Settings.from_env()
    if provider is None:
        if provider_factory is not None:
            provider = provider_factory(cfg)
        else:
            provider = create_provider(cfg)

    app = FastAPI(title="Pearl Camera Coach Backend", version="2.0.0")
    app.state.settings = cfg
    app.state.provider = provider

    @app.get("/health")
    async def health() -> dict[str, object]:
        return {
            "status": "ok",
            "provider": provider.name if provider is not None else None,
            "provider_configured": provider is not None,
        }

    @app.post("/v1/analyze")
    async def analyze(request: AnalyzeRequest, authorization: str | None = Header(default=None)) -> JSONResponse:
        if cfg.backend_token:
            expected = f"Bearer {cfg.backend_token}".encode("utf-8")
            provided = (authorization or "").encode("utf-8")
            if not secrets.compare_digest(provided, expected):
                raise HTTPException(status_code=401, detail="invalid or missing bearer token")

        try:
            # Decode only to verify size and magic bytes; the bytes stay in memory for this request.
            decode_image_bytes(request.image_base64, cfg.max_image_bytes)
        except ValueError as exc:
            raise HTTPException(status_code=422, detail=str(exc))

        if provider is None:
            raise HTTPException(status_code=503, detail="no VLM provider configured")

        started = time.monotonic()
        try:
            raw_text = await provider.analyze(request)
        except ProviderTimeout:
            logger.warning("provider timeout mode=%s provider=%s", request.mode, provider.name)
            raise HTTPException(status_code=504, detail="VLM provider timed out")
        except ProviderError as exc:
            logger.warning(
                "provider error mode=%s provider=%s status=%s", request.mode, provider.name, exc.status_code
            )
            raise HTTPException(status_code=exc.status_code, detail="VLM provider unavailable")

        try:
            analysis = parse_analysis(raw_text)
        except AnalysisParseError as exc:
            logger.warning(
                "invalid model output mode=%s provider=%s reason=%s",
                request.mode,
                provider.name,
                str(exc)[:200],
            )
            raise HTTPException(status_code=502, detail="invalid model response")

        elapsed_ms = int((time.monotonic() - started) * 1000)
        logger.info(
            "analyze mode=%s provider=%s verdict=%s confidence=%.2f latency_ms=%d",
            request.mode,
            provider.name,
            analysis.verdict,
            analysis.confidence,
            elapsed_ms,
        )
        return JSONResponse(content=analysis_to_dict(analysis), headers={"Cache-Control": "no-store"})

    return app


app = create_app()
