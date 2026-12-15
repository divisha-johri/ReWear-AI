from __future__ import annotations

import importlib
import math
import sys
from collections.abc import Mapping, Sequence
from decimal import Decimal
from pathlib import Path
from types import ModuleType
from typing import Any

from starlette.concurrency import run_in_threadpool

from app.core.config import SUPPORTED_VISION_BACKBONES, Settings, get_settings
from app.services.ml_integration import MLIntegrationError

_REPO_ROOT = Path(__file__).resolve().parents[3]
_VISION_SERVICE_MODULE = "ml.vision_service"
EMBEDDING_DIMENSION = 2048


class VisionIntegrationError(MLIntegrationError):
    """Base error raised for backend vision ML integration failures."""


class VisionServiceDisabledError(VisionIntegrationError):
    """Raised when vision inference is invoked while VISION_ENABLED is false."""


class VisionDependencyError(VisionIntegrationError):
    """Raised when vision runtime dependencies or entrypoints are unavailable."""


class VisionCheckpointError(VisionIntegrationError):
    """Raised when a required vision classifier checkpoint is missing or invalid."""


class VisionInferenceError(VisionIntegrationError):
    """Raised when synchronous vision inference fails or returns invalid data."""


def _ensure_repo_root_on_path() -> None:
    if _REPO_ROOT.is_dir():
        repo_str = str(_REPO_ROOT)
        if repo_str not in sys.path:
            sys.path.insert(0, repo_str)


def resolve_checkpoint_path(
    checkpoint_path: str | Path | None,
    *,
    backbone: str | None = None,
    settings: Settings | None = None,
) -> Path:
    """Resolve and verify an explicit or configured classifier checkpoint file."""
    resolved_settings = settings or get_settings()
    canonical_backbone: str | None = None
    if backbone is not None:
        normalized_backbone = backbone.strip().lower().replace("-", "_")
        canonical_backbone = SUPPORTED_VISION_BACKBONES.get(normalized_backbone, normalized_backbone)

    raw_path = checkpoint_path if checkpoint_path is not None else resolved_settings.VISION_CHECKPOINT_PATH
    if raw_path is None or not str(raw_path).strip():
        raise VisionCheckpointError(
            "Vision classifier checkpoint path is not configured. "
            "Set VISION_CHECKPOINT_PATH to a trained .pth checkpoint."
        )

    candidate = Path(str(raw_path).strip())
    if not candidate.is_absolute():
        candidate = _REPO_ROOT / candidate

    if checkpoint_path is None and canonical_backbone is not None:
        other_backbones = {"mobilenet_v3_large", "resnet50"} - {canonical_backbone}
        if any(other in candidate.stem.lower() for other in other_backbones):
            sibling = candidate.with_name(f"{canonical_backbone}.pth")
            repo_default = _REPO_ROOT / "ml" / "weights" / f"{canonical_backbone}.pth"
            if sibling.is_file():
                candidate = sibling
            elif repo_default.is_file():
                candidate = repo_default
            else:
                raise VisionCheckpointError(
                    f"Configured checkpoint '{candidate.name}' does not match requested "
                    f"backbone '{canonical_backbone}', and '{sibling}' was not found."
                )

    resolved_path = candidate.resolve()
    if not resolved_path.is_file():
        raise VisionCheckpointError(
            f"Vision classifier checkpoint file not found: {resolved_path}"
        )
    return resolved_path


def _load_vision_service_module() -> ModuleType:
    _ensure_repo_root_on_path()
    try:
        return importlib.import_module(_VISION_SERVICE_MODULE)
    except Exception as exc:
        raise VisionDependencyError(
            f"Unable to import vision service module '{_VISION_SERVICE_MODULE}': {exc}"
        ) from exc


def _get_vision_callable(function_name: str) -> Any:
    module = _load_vision_service_module()
    target = getattr(module, function_name, None)
    if target is None or not callable(target):
        raise VisionDependencyError(
            f"Vision service module '{_VISION_SERVICE_MODULE}' does not expose callable '{function_name}'."
        )
    return target


def _invoke_vision_function(
    function_name: str,
    /,
    *args: Any,
    settings: Settings | None = None,
    **kwargs: Any,
) -> Any:
    resolved = settings or get_settings()
    if not resolved.VISION_ENABLED:
        raise VisionServiceDisabledError(
            "Vision features are disabled. Set VISION_ENABLED=true once vision dependencies and checkpoints are configured."
        )

    fn = _get_vision_callable(function_name)
    try:
        return fn(*args, **kwargs)
    except VisionIntegrationError:
        raise
    except FileNotFoundError as exc:
        raise VisionCheckpointError(str(exc)) from exc
    except Exception as exc:
        raise VisionInferenceError(
            f"Vision inference failed in '{function_name}': {exc}"
        ) from exc


def validate_embedding_vector(
    raw_embedding: Any,
    *,
    expected_dim: int = EMBEDDING_DIMENSION,
) -> list[float]:
    """Validate and normalize a returned embedding vector into finite floats."""
    if not isinstance(raw_embedding, Sequence) or isinstance(raw_embedding, (str, bytes, bytearray)):
        raise VisionInferenceError("Vision embedding payload must be a numeric sequence.")
    if len(raw_embedding) != expected_dim:
        raise VisionInferenceError(
            f"Vision embedding dimension mismatch: expected {expected_dim}, got {len(raw_embedding)}."
        )

    validated: list[float] = []
    for value in raw_embedding:
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise VisionInferenceError("Vision embedding contains non-numeric values.")
        num = float(value)
        if not math.isfinite(num):
            raise VisionInferenceError("Vision embedding contains non-finite values.")
        validated.append(num)
    return validated


def _prepare_classifier_options(
    *,
    backbone: str | None,
    checkpoint_path: str | Path | None,
    pretrained: bool | None,
    require_checkpoint: bool,
    settings: Settings,
) -> tuple[str, str | None, bool]:
    if not settings.VISION_ENABLED:
        raise VisionServiceDisabledError(
            "Vision features are disabled. Set VISION_ENABLED=true once vision dependencies and checkpoints are configured."
        )

    effective_backbone = backbone or settings.VISION_BACKBONE
    effective_pretrained = settings.VISION_PRETRAINED if pretrained is None else pretrained
    resolved_checkpoint: str | None = None
    if require_checkpoint or checkpoint_path is not None or settings.VISION_CHECKPOINT_PATH:
        resolved_checkpoint = str(
            resolve_checkpoint_path(
                checkpoint_path,
                backbone=effective_backbone,
                settings=settings,
            )
        )
    return effective_backbone, resolved_checkpoint, effective_pretrained


async def classify_garment_image(
    image: Any,
    *,
    backbone: str | None = None,
    checkpoint_path: str | Path | None = None,
    pretrained: bool | None = None,
    require_checkpoint: bool = True,
    settings: Settings | None = None,
) -> dict[str, Any]:
    """Run lazy-loaded garment classification in a worker threadpool."""
    resolved = settings or get_settings()
    eff_backbone, eff_checkpoint, eff_pretrained = _prepare_classifier_options(
        backbone=backbone,
        checkpoint_path=checkpoint_path,
        pretrained=pretrained,
        require_checkpoint=require_checkpoint,
        settings=resolved,
    )
    return await run_in_threadpool(
        _invoke_vision_function,
        "classify_garment",
        image,
        backbone=eff_backbone,
        checkpoint_path=eff_checkpoint,
        pretrained=eff_pretrained,
        settings=resolved,
    )


async def extract_garment_image_colors(
    image: Any,
    *,
    k: int = 3,
    settings: Settings | None = None,
) -> dict[str, Any]:
    """Run lazy-loaded dominant color extraction in a worker threadpool."""
    resolved = settings or get_settings()
    return await run_in_threadpool(
        _invoke_vision_function,
        "extract_garment_colors",
        image,
        k=k,
        settings=resolved,
    )


async def extract_garment_image_embedding(
    image: Any,
    *,
    pretrained: bool | None = None,
    settings: Settings | None = None,
) -> list[float]:
    """Extract and validate a 2048-d garment embedding in a worker threadpool."""
    resolved = settings or get_settings()
    eff_pretrained = resolved.VISION_PRETRAINED if pretrained is None else pretrained
    raw = await run_in_threadpool(
        _invoke_vision_function,
        "extract_garment_embedding",
        image,
        pretrained=eff_pretrained,
        settings=resolved,
    )
    return validate_embedding_vector(raw)


async def analyze_wardrobe_item_image(
    image: Any,
    *,
    backbone: str | None = None,
    checkpoint_path: str | Path | None = None,
    include_embedding: bool = True,
    color_clusters: int = 3,
    pretrained: bool | None = None,
    require_checkpoint: bool = True,
    settings: Settings | None = None,
) -> dict[str, Any]:
    """Analyze a wardrobe image for category, dominant colors, and 2048-d embedding."""
    resolved = settings or get_settings()
    eff_backbone, eff_checkpoint, eff_pretrained = _prepare_classifier_options(
        backbone=backbone,
        checkpoint_path=checkpoint_path,
        pretrained=pretrained,
        require_checkpoint=require_checkpoint,
        settings=resolved,
    )
    result = await run_in_threadpool(
        _invoke_vision_function,
        "analyze_wardrobe_item",
        image,
        backbone=eff_backbone,
        checkpoint_path=eff_checkpoint,
        include_embedding=include_embedding,
        color_clusters=color_clusters,
        pretrained=eff_pretrained,
        settings=resolved,
    )
    if not isinstance(result, Mapping):
        raise VisionInferenceError("Vision analysis returned an invalid payload.")

    normalized = dict(result)
    if include_embedding:
        normalized["embedding"] = validate_embedding_vector(normalized.get("embedding"))
    return normalized


async def evaluate_purchase_candidate_image(
    image: Any,
    wardrobe_embeddings: Mapping[str, Sequence[float]] | Sequence[tuple[str, Sequence[float]]],
    *,
    item_name: str = "Prospective Item",
    category: str | None = None,
    brand: str | None = None,
    price: Decimal | float | None = None,
    image_url: str | None = None,
    backbone: str | None = None,
    checkpoint_path: str | Path | None = None,
    similarity_threshold: float = 0.82,
    color_clusters: int = 3,
    pretrained: bool | None = None,
    require_checkpoint: bool = True,
    settings: Settings | None = None,
) -> dict[str, Any]:
    """Evaluate a prospective purchase image against owned wardrobe embeddings."""
    resolved = settings or get_settings()
    eff_backbone, eff_checkpoint, eff_pretrained = _prepare_classifier_options(
        backbone=backbone,
        checkpoint_path=checkpoint_path,
        pretrained=pretrained,
        require_checkpoint=require_checkpoint,
        settings=resolved,
    )
    result = await run_in_threadpool(
        _invoke_vision_function,
        "evaluate_purchase_candidate",
        image,
        wardrobe_embeddings,
        item_name=item_name,
        category=category,
        brand=brand,
        price=price,
        image_url=image_url,
        backbone=eff_backbone,
        checkpoint_path=eff_checkpoint,
        similarity_threshold=similarity_threshold,
        color_clusters=color_clusters,
        pretrained=eff_pretrained,
        settings=resolved,
    )
    if not isinstance(result, Mapping):
        raise VisionInferenceError("Purchase vision evaluation returned an invalid payload.")

    normalized = dict(result)
    normalized["embedding"] = validate_embedding_vector(normalized.get("embedding"))
    return normalized
