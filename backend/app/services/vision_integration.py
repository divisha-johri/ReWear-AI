from __future__ import annotations

import importlib
import logging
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

logger = logging.getLogger(__name__)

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
    """Raised when a required vision classifier or embedding checkpoint is missing or invalid."""


class VisionInvalidImageError(VisionIntegrationError):
    """Raised when an uploaded image payload is corrupt, truncated, or unreadable."""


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
                logger.warning(
                    "Configured vision checkpoint '%s' does not match backbone '%s', "
                    "and fallback '%s' was not found.",
                    candidate,
                    canonical_backbone,
                    sibling,
                )
                raise VisionCheckpointError(
                    "Configured vision classifier checkpoint does not match the requested backbone "
                    "and is unavailable."
                )

    resolved_path = candidate.resolve()
    if not resolved_path.is_file():
        logger.warning("Vision classifier checkpoint file not found: %s", resolved_path)
        raise VisionCheckpointError(
            "Configured vision classifier checkpoint file is unavailable."
        )
    if resolved_path.stat().st_size == 0:
        logger.warning("Vision classifier checkpoint file is empty: %s", resolved_path)
        raise VisionCheckpointError(
            "Configured vision classifier checkpoint file is invalid or empty."
        )
    return resolved_path


def _load_vision_service_module() -> ModuleType:
    _ensure_repo_root_on_path()
    try:
        return importlib.import_module(_VISION_SERVICE_MODULE)
    except Exception as exc:
        logger.warning("Unable to import vision service module '%s': %s", _VISION_SERVICE_MODULE, exc)
        raise VisionDependencyError(
            "Vision runtime dependencies or service module are unavailable."
        ) from exc


def _get_vision_callable(function_name: str) -> Any:
    module = _load_vision_service_module()
    target = getattr(module, function_name, None)
    if target is None or not callable(target):
        logger.warning(
            "Vision service module '%s' does not expose callable '%s'.",
            _VISION_SERVICE_MODULE,
            function_name,
        )
        raise VisionDependencyError(
            "Vision service entrypoint is unavailable."
        )
    return target


def _classify_vision_exception(function_name: str, exc: Exception) -> VisionIntegrationError:
    """Map synchronous ML/vision exceptions onto structured backend error types."""
    exc_type = type(exc).__name__
    msg = str(exc)
    lowered = msg.lower()
    logger.warning("Vision failure in '%s' (%s): %s", function_name, exc_type, exc)

    if exc_type in {"UnidentifiedImageError", "DecompressionBombError", "SyntaxError"} or any(
        token in lowered
        for token in (
            "cannot identify image file",
            "could not read image",
            "image file is truncated",
            "truncated file read",
            "broken data stream",
            "bad image",
        )
    ):
        return VisionInvalidImageError("Uploaded image is corrupt or unreadable.")

    if isinstance(exc, FileNotFoundError) or exc_type in {"UnpicklingError", "EOFError"} or any(
        token in lowered
        for token in (
            "checkpoint",
            "state_dict",
            "weights_only",
            "invalid load key",
            "pytorchstreamreader",
            "central directory",
            "error(s) in loading state_dict",
            "size mismatch",
            "missing key(s)",
            "unexpected key(s)",
        )
    ):
        return VisionCheckpointError("Invalid or unavailable vision checkpoint.")

    return VisionInferenceError("Vision inference failed while processing the image.")


def _ensure_similarity_weights_ready(module: ModuleType, *, pretrained: bool) -> None:
    """Prevent random untrained ResNet50 embeddings from being generated or cached offline."""
    if not pretrained:
        raise VisionCheckpointError(
            "Random untrained ResNet50 embeddings are disabled. Set VISION_PRETRAINED=true "
            "with cached ImageNet ResNet50 weights."
        )
    # Skip disk cache probe when ml.vision_service is a test double/mock without __file__.
    if getattr(module, "__file__", None):
        sim_mod = importlib.import_module("ml.similarity")
        has_cached = getattr(sim_mod, "has_cached_resnet50_weights", None)
        if callable(has_cached) and not has_cached():
            raise VisionCheckpointError(
                "Pretrained ImageNet ResNet50 weights were not found in local Torch Hub cache; "
                "refusing runtime download or random embedding fallback."
            )


def _invoke_vision_function(
    function_name: str,
    /,
    *args: Any,
    settings: Settings | None = None,
    require_embedding_weights: bool = False,
    **kwargs: Any,
) -> Any:
    resolved = settings or get_settings()
    if not resolved.VISION_ENABLED:
        raise VisionServiceDisabledError(
            "Vision features are disabled. Set VISION_ENABLED=true once vision dependencies and checkpoints are configured."
        )

    fn = _get_vision_callable(function_name)
    if require_embedding_weights:
        module = _load_vision_service_module()
        eff_pretrained = bool(kwargs.get("pretrained", resolved.VISION_PRETRAINED))
        _ensure_similarity_weights_ready(module, pretrained=eff_pretrained)

    try:
        return fn(*args, **kwargs)
    except VisionIntegrationError:
        raise
    except Exception as exc:
        raise _classify_vision_exception(function_name, exc) from exc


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
    if not eff_pretrained:
        raise VisionCheckpointError(
            "Random untrained ResNet50 embeddings are disabled. Set VISION_PRETRAINED=true "
            "with cached ImageNet ResNet50 weights."
        )
    raw = await run_in_threadpool(
        _invoke_vision_function,
        "extract_garment_embedding",
        image,
        pretrained=eff_pretrained,
        require_embedding_weights=True,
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
    if include_embedding and not eff_pretrained:
        raise VisionCheckpointError(
            "Random untrained ResNet50 embeddings are disabled. Set VISION_PRETRAINED=true "
            "with cached ImageNet ResNet50 weights."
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
        require_embedding_weights=include_embedding,
        settings=resolved,
    )
    if not isinstance(result, Mapping):
        raise VisionInferenceError("Vision analysis returned an invalid payload.")

    normalized = dict(result)
    if include_embedding:
        normalized["embedding"] = validate_embedding_vector(normalized.get("embedding"))
    return normalized


def _warmup_vision_sync(
    *,
    backbone: str,
    checkpoint_path: str,
    pretrained: bool,
) -> dict[str, Any]:
    module = _load_vision_service_module()
    _ensure_similarity_weights_ready(module, pretrained=pretrained)

    get_clf = getattr(module, "get_classifier", None)
    if get_clf is None or not callable(get_clf):
        raise VisionDependencyError(
            f"Vision service module '{_VISION_SERVICE_MODULE}' does not expose callable 'get_classifier'."
        )
    get_sim = getattr(module, "get_similarity_engine", None)
    if get_sim is None or not callable(get_sim):
        raise VisionDependencyError(
            f"Vision service module '{_VISION_SERVICE_MODULE}' does not expose callable 'get_similarity_engine'."
        )

    try:
        classifier = get_clf(
            backbone=backbone,
            checkpoint_path=checkpoint_path,
            pretrained=pretrained,
        )
        if not getattr(classifier, "has_trained_head", False):
            raise VisionCheckpointError(
                f"Loaded classifier '{backbone}' does not have a verified trained head."
            )

        engine = get_sim(pretrained=pretrained)
        if not getattr(engine, "has_pretrained_weights", False):
            raise VisionCheckpointError(
                "Loaded similarity engine does not have verified pretrained weights."
            )
    except VisionIntegrationError:
        raise
    except Exception as exc:
        raise _classify_vision_exception("warmup_vision_models", exc) from exc

    return {
        "status": "warmed",
        "backbone": backbone,
        "checkpoint_path": checkpoint_path,
        "pretrained": pretrained,
    }


async def warmup_vision_models(*, settings: Settings | None = None) -> dict[str, Any]:
    """Pre-warm configured classifier and similarity models at startup when vision is enabled."""
    resolved = settings or get_settings()
    if not resolved.VISION_ENABLED:
        return {"status": "skipped", "reason": "vision_disabled"}

    eff_backbone = resolved.VISION_BACKBONE
    ckpt = resolve_checkpoint_path(None, backbone=eff_backbone, settings=resolved)
    eff_pretrained = resolved.VISION_PRETRAINED
    return await run_in_threadpool(
        _warmup_vision_sync,
        backbone=eff_backbone,
        checkpoint_path=str(ckpt),
        pretrained=eff_pretrained,
    )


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
    if not eff_pretrained:
        raise VisionCheckpointError(
            "Random untrained ResNet50 embeddings are disabled. Set VISION_PRETRAINED=true "
            "with cached ImageNet ResNet50 weights."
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
        require_embedding_weights=True,
        settings=resolved,
    )
    if not isinstance(result, Mapping):
        raise VisionInferenceError("Purchase vision evaluation returned an invalid payload.")

    normalized = dict(result)
    normalized["embedding"] = validate_embedding_vector(normalized.get("embedding"))
    return normalized
