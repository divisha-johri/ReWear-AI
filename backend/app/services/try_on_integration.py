from __future__ import annotations

import functools
import importlib
import sys
from pathlib import Path
from types import ModuleType
from typing import Any

import anyio

from app.core.config import Settings, get_settings

_REPO_ROOT = Path(__file__).resolve().parents[3]
_TRY_ON_MODULE = "ml.try_on"


class TryOnIntegrationError(RuntimeError):
    """Base error raised for backend local Virtual Try-On integration failures."""


class TryOnServiceDisabledError(TryOnIntegrationError):
    """Raised when Virtual Try-On is invoked while TRY_ON_ENABLED is false."""


class TryOnEngineError(TryOnIntegrationError):
    """Raised when the configured try-on engine or runtime dependency is unavailable."""


class TryOnBadImageError(TryOnIntegrationError):
    """Raised when an input image is invalid, corrupt, or exceeds processing bounds."""


class TryOnBadCategoryError(TryOnIntegrationError):
    """Raised when the requested garment category is invalid or unsupported."""


class TryOnExecutionError(TryOnIntegrationError):
    """Raised when local try-on inference fails unexpectedly."""


class TryOnTimeoutError(TryOnIntegrationError):
    """Raised when local try-on inference exceeds the configured timeout."""


def _ensure_repo_root_on_path() -> None:
    if _REPO_ROOT.is_dir():
        repo_str = str(_REPO_ROOT)
        if repo_str not in sys.path:
            sys.path.insert(0, repo_str)


def _load_try_on_module() -> ModuleType:
    """Lazy-load ml.try_on only when inference is enabled and invoked."""
    _ensure_repo_root_on_path()
    try:
        return importlib.import_module(_TRY_ON_MODULE)
    except ImportError as exc:
        raise TryOnEngineError(
            "Local Virtual Try-On dependencies are unavailable. Ensure ml.try_on "
            "and required image-processing packages are installed."
        ) from exc


def _run_try_on_sync(
    *,
    person_image_bytes: bytes,
    garment_image_bytes: bytes,
    garment_category: str | None,
    output_format: str,
    settings: Settings,
    acquire_timeout_seconds: float,
) -> dict[str, Any]:
    module = _load_try_on_module()

    try_on_disabled_cls = getattr(module, "TryOnDisabledError")
    try_on_unavail_cls = getattr(module, "TryOnEngineUnavailableError")
    try_on_bad_img_cls = getattr(module, "TryOnInvalidImageError")
    try_on_bad_cat_cls = getattr(module, "TryOnUnsupportedCategoryError")
    try_on_inf_cls = getattr(module, "TryOnInferenceError")

    try_on_config_cls = getattr(module, "TryOnConfig")
    try_on_request_cls = getattr(module, "TryOnRequest")
    run_local = getattr(module, "run_local_try_on")

    config = try_on_config_cls.from_settings(settings)
    try:
        req = try_on_request_cls(
            person_image_bytes=person_image_bytes,
            garment_images_bytes=(garment_image_bytes,),
            garment_categories=(garment_category,),
            max_image_dimension=settings.TRY_ON_MAX_IMAGE_DIMENSION,
            output_format=output_format,
        )
        result = run_local(
            req,
            config=config,
            acquire_timeout_seconds=acquire_timeout_seconds,
        )
        return result.to_dict(include_data_uri=True)
    except try_on_disabled_cls as exc:
        raise TryOnServiceDisabledError(str(exc)) from exc
    except try_on_unavail_cls as exc:
        raise TryOnEngineError(str(exc)) from exc
    except try_on_bad_img_cls as exc:
        raise TryOnBadImageError(str(exc)) from exc
    except try_on_bad_cat_cls as exc:
        raise TryOnBadCategoryError(str(exc)) from exc
    except try_on_inf_cls as exc:
        raise TryOnExecutionError(str(exc)) from exc
    except ValueError as exc:
        raise TryOnBadImageError(str(exc)) from exc
    except Exception as exc:
        raise TryOnExecutionError(
            f"Unexpected local try-on failure: {type(exc).__name__}"
        ) from exc


async def generate_try_on_preview(
    *,
    person_image_bytes: bytes,
    garment_image_bytes: bytes,
    garment_category: str | None = None,
    output_format: str = "PNG",
    settings: Settings | None = None,
    timeout_seconds: float | None = None,
) -> dict[str, Any]:
    """
    Execute local Virtual Try-On inference in a worker thread with a hard timeout
    and strict disabled-feature guard.
    """
    resolved = settings or get_settings()
    if not resolved.TRY_ON_ENABLED:
        raise TryOnServiceDisabledError(
            "Virtual Try-On is disabled. Set TRY_ON_ENABLED=true to enable local inference."
        )

    effective_timeout = (
        float(timeout_seconds)
        if timeout_seconds is not None
        else float(resolved.TRY_ON_TIMEOUT_SECONDS)
    )

    try:
        worker_call = functools.partial(
            _run_try_on_sync,
            person_image_bytes=person_image_bytes,
            garment_image_bytes=garment_image_bytes,
            garment_category=garment_category,
            output_format=output_format,
            settings=resolved,
            acquire_timeout_seconds=min(effective_timeout, 30.0),
        )
        with anyio.fail_after(effective_timeout):
            payload = await anyio.to_thread.run_sync(
                worker_call,
                abandon_on_cancel=True,
            )
    except TimeoutError as exc:
        raise TryOnTimeoutError(
            f"Local virtual try-on timed out after {effective_timeout:.1f}s."
        ) from exc

    if not isinstance(payload, dict) or not payload.get("image_data_uri"):
        raise TryOnExecutionError("Local virtual try-on returned an invalid payload.")
    return payload
