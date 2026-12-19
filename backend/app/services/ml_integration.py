from __future__ import annotations

import importlib
import logging
import sys
from collections.abc import Mapping, Sequence
from datetime import datetime
from pathlib import Path
from types import ModuleType
from typing import Any

from starlette.concurrency import run_in_threadpool

from app.core.config import Settings, get_settings

logger = logging.getLogger(__name__)

_REPO_ROOT = Path(__file__).resolve().parents[3]
_ML_SERVICE_MODULE = "ml.service"


class MLIntegrationError(RuntimeError):
    """Base error raised for backend ML integration failures."""


class MLServiceDisabledError(MLIntegrationError):
    """Raised when ML inference is invoked while ML_ENABLED is false."""


class MLDependencyError(MLIntegrationError):
    """Raised when required ML modules or entrypoints are unavailable."""


class MLInferenceError(MLIntegrationError):
    """Raised when synchronous ML inference fails during execution."""


def _ensure_repo_root_on_path() -> None:
    if _REPO_ROOT.is_dir():
        repo_str = str(_REPO_ROOT)
        if repo_str not in sys.path:
            sys.path.insert(0, repo_str)


def _load_ml_service_module() -> ModuleType:
    _ensure_repo_root_on_path()
    try:
        return importlib.import_module(_ML_SERVICE_MODULE)
    except Exception as exc:
        logger.warning("Unable to import ML service module '%s': %s", _ML_SERVICE_MODULE, exc)
        raise MLDependencyError("ML service dependencies or module are unavailable.") from exc


def _get_ml_callable(function_name: str) -> Any:
    module = _load_ml_service_module()
    target = getattr(module, function_name, None)
    if target is None or not callable(target):
        logger.warning(
            "ML service module '%s' does not expose callable '%s'.",
            _ML_SERVICE_MODULE,
            function_name,
        )
        raise MLDependencyError("ML service entrypoint is unavailable.")
    return target


def _invoke_ml_function(
    function_name: str,
    /,
    *args: Any,
    settings: Settings | None = None,
    **kwargs: Any,
) -> Any:
    resolved = settings or get_settings()
    if not resolved.ML_ENABLED:
        raise MLServiceDisabledError(
            "ML features are disabled. Set ML_ENABLED=true to enable ML inference."
        )

    fn = _get_ml_callable(function_name)
    try:
        return fn(*args, **kwargs)
    except MLIntegrationError:
        raise
    except Exception as exc:
        logger.warning("ML inference failure in '%s' (%s): %s", function_name, type(exc).__name__, exc)
        raise MLInferenceError("ML inference failed.") from exc


async def recommend_outfits(
    items: Sequence[Any],
    wear_logs: Sequence[Any],
    *,
    outfit_items: Mapping[Any, Sequence[Any]] | None = None,
    user: Any | None = None,
    occasion: str | None = "casual",
    season: str | None = None,
    weather_condition: str | None = None,
    temperature_c: float | None = None,
    gender_preference: str | None = None,
    top_k: int = 3,
    reference_time: datetime | str | None = None,
    weights: Mapping[str, float] | None = None,
    fallback_uncertain_to_predicted: bool = False,
    settings: Settings | None = None,
) -> list[dict[str, Any]]:
    """Run pure-Python outfit recommendation inference in a worker threadpool."""
    return await run_in_threadpool(
        _invoke_ml_function,
        "recommend_outfits_from_records",
        items,
        wear_logs,
        outfit_items=outfit_items,
        user=user,
        occasion=occasion,
        season=season,
        weather_condition=weather_condition,
        temperature_c=temperature_c,
        gender_preference=gender_preference,
        top_k=top_k,
        reference_time=reference_time,
        weights=weights,
        fallback_uncertain_to_predicted=fallback_uncertain_to_predicted,
        settings=settings,
    )


async def predict_usage(
    user_id: Any,
    items: Sequence[Any],
    wear_logs: Sequence[Any],
    *,
    outfit_items: Mapping[Any, Sequence[Any]] | None = None,
    mode: str = "ml",
    cutoff_time: datetime | str | None = None,
    guard: Any | None = None,
    thresholds: Any | None = None,
    settings: Settings | None = None,
) -> dict[str, Any]:
    """Run pure-Python usage prediction inference in a worker threadpool."""
    return await run_in_threadpool(
        _invoke_ml_function,
        "predict_usage_from_records",
        user_id,
        items,
        wear_logs,
        outfit_items=outfit_items,
        mode=mode,
        cutoff_time=cutoff_time,
        guard=guard,
        thresholds=thresholds,
        settings=settings,
    )


async def score_purchase_compatibility(
    candidate_item: Any,
    wardrobe_items: Sequence[Any],
    *,
    wear_logs: Sequence[Any] | None = None,
    outfit_items: Mapping[Any, Sequence[Any]] | None = None,
    user: Any | None = None,
    occasion: str | None = "casual",
    season: str | None = None,
    weather_condition: str | None = None,
    temperature_c: float | None = None,
    top_k: int = 3,
    reference_time: datetime | str | None = None,
    weights: Mapping[str, float] | None = None,
    fallback_uncertain_to_predicted: bool = False,
    settings: Settings | None = None,
) -> dict[str, Any]:
    """Run pure-Python purchase compatibility scoring in a worker threadpool."""
    return await run_in_threadpool(
        _invoke_ml_function,
        "score_purchase_compatibility",
        candidate_item,
        wardrobe_items,
        wear_logs=wear_logs,
        outfit_items=outfit_items,
        user=user,
        occasion=occasion,
        season=season,
        weather_condition=weather_condition,
        temperature_c=temperature_c,
        top_k=top_k,
        reference_time=reference_time,
        weights=weights,
        fallback_uncertain_to_predicted=fallback_uncertain_to_predicted,
        settings=settings,
    )
