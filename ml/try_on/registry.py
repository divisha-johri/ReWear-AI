"""Configuration, lazy registry, and CPU concurrency guard for local Try-On engines."""

from __future__ import annotations

import logging
import threading
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

from ml.try_on.exceptions import (
    TryOnDisabledError,
    TryOnEngineUnavailableError,
    TryOnInferenceError,
)
from ml.try_on.pose_composite import PoseCompositeTryOnEngine
from ml.try_on.types import TryOnEngine, TryOnRequest, TryOnResult

logger = logging.getLogger(__name__)

DEFAULT_TRY_ON_ENGINE = "pose_composite"
DEFAULT_MAX_IMAGE_DIMENSION = 1024

EngineFactory = Callable[[], TryOnEngine]

_ENGINE_REGISTRY: dict[str, EngineFactory] = {
    "pose_composite": PoseCompositeTryOnEngine,
}
_ENGINE_INSTANCES: dict[str, TryOnEngine] = {}
_REGISTRY_LOCK = threading.Lock()
_INFERENCE_SEMAPHORE = threading.BoundedSemaphore(1)


@dataclass(frozen=True, slots=True)
class TryOnConfig:
    """Runtime configuration for local Virtual Try-On inference."""

    enabled: bool = False
    engine_name: str = DEFAULT_TRY_ON_ENGINE
    max_image_dimension: int = DEFAULT_MAX_IMAGE_DIMENSION

    @classmethod
    def from_settings(cls, settings: Any) -> TryOnConfig:
        """Construct TryOnConfig from backend Settings or compatible attribute object."""
        return cls(
            enabled=bool(getattr(settings, "TRY_ON_ENABLED", False)),
            engine_name=normalize_engine_name(
                str(getattr(settings, "TRY_ON_ENGINE", DEFAULT_TRY_ON_ENGINE))
            ),
            max_image_dimension=int(
                getattr(
                    settings,
                    "TRY_ON_MAX_IMAGE_DIMENSION",
                    DEFAULT_MAX_IMAGE_DIMENSION,
                )
            ),
        )


def normalize_engine_name(engine_name: str) -> str:
    """Canonicalize engine identifier names."""
    normalized = engine_name.strip().lower().replace("-", "_")
    if not normalized:
        raise TryOnEngineUnavailableError("Try-On engine name must not be empty.")
    return normalized


def list_try_on_engines() -> tuple[str, ...]:
    """Return sorted names of registered local Try-On engines."""
    with _REGISTRY_LOCK:
        return tuple(sorted(_ENGINE_REGISTRY.keys()))


def register_try_on_engine(name: str, factory: EngineFactory) -> None:
    """Register an additional local TryOnEngine implementation by canonical name."""
    canonical = normalize_engine_name(name)
    with _REGISTRY_LOCK:
        _ENGINE_REGISTRY[canonical] = factory
        _ENGINE_INSTANCES.pop(canonical, None)


def clear_try_on_engine_cache() -> None:
    """Clear cached TryOnEngine instances (primarily for tests)."""
    with _REGISTRY_LOCK:
        _ENGINE_INSTANCES.clear()


def get_try_on_engine(
    engine_name: str = DEFAULT_TRY_ON_ENGINE,
    *,
    warmup: bool = True,
) -> TryOnEngine:
    """Resolve and lazily instantiate a registered local TryOnEngine."""
    canonical = normalize_engine_name(engine_name)
    with _REGISTRY_LOCK:
        cached = _ENGINE_INSTANCES.get(canonical)
        if cached is not None:
            return cached

        factory = _ENGINE_REGISTRY.get(canonical)
        if factory is None:
            available = ", ".join(sorted(_ENGINE_REGISTRY.keys())) or "none"
            raise TryOnEngineUnavailableError(
                f"Unknown or unavailable try-on engine '{canonical}'. "
                f"Registered engines: {available}."
            )

        instance = factory()
        if warmup:
            instance.warmup()
        _ENGINE_INSTANCES[canonical] = instance
        return instance


def run_local_try_on(
    request: TryOnRequest,
    *,
    config: TryOnConfig | None = None,
    acquire_timeout_seconds: float = 30.0,
) -> TryOnResult:
    """
    Execute local CPU-safe Virtual Try-On inference under bounded concurrency.

    Raises TryOnDisabledError when TRY_ON_ENABLED is false without loading models
    or touching input images.
    """
    resolved = config or TryOnConfig()
    if not resolved.enabled:
        raise TryOnDisabledError(
            "Virtual Try-On is disabled. Set TRY_ON_ENABLED=true to enable local inference."
        )

    bounded_request = TryOnRequest(
        person_image_bytes=request.person_image_bytes,
        garment_images_bytes=request.garment_images_bytes,
        garment_categories=request.garment_categories,
        max_image_dimension=min(
            request.max_image_dimension,
            resolved.max_image_dimension,
        ),
        output_format=request.output_format,
    )

    engine = get_try_on_engine(resolved.engine_name, warmup=True)

    acquired = _INFERENCE_SEMAPHORE.acquire(timeout=acquire_timeout_seconds)
    if not acquired:
        raise TryOnInferenceError(
            "Local try-on worker is busy. Please retry shortly."
        )
    try:
        result = engine.infer(bounded_request)
    finally:
        _INFERENCE_SEMAPHORE.release()

    # Log only safe non-image operational telemetry.
    logger.info(
        "Local try-on completed: engine=%s generative=%s dims=%sx%s duration_ms=%.2f",
        result.engine_name,
        result.is_generative,
        result.width,
        result.height,
        result.processing_duration_ms,
    )
    return result
