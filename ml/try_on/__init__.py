"""Modular local Virtual Try-On foundation package."""

from ml.try_on.exceptions import (
    TryOnDisabledError,
    TryOnEngineUnavailableError,
    TryOnError,
    TryOnInferenceError,
    TryOnInvalidImageError,
    TryOnUnsupportedCategoryError,
)
from ml.try_on.pose_composite import (
    SUPPORTED_TRY_ON_CATEGORIES,
    PoseCompositeTryOnEngine,
    normalize_try_on_category,
)
from ml.try_on.preprocessing import (
    PreprocessedImage,
    compute_aspect_preserving_size,
    detect_supported_image_format,
    encode_clean_image,
    managed_images,
    preprocess_image_bytes,
)
from ml.try_on.registry import (
    DEFAULT_MAX_IMAGE_DIMENSION,
    DEFAULT_TRY_ON_ENGINE,
    TryOnConfig,
    clear_try_on_engine_cache,
    get_try_on_engine,
    list_try_on_engines,
    normalize_engine_name,
    register_try_on_engine,
    run_local_try_on,
)
from ml.try_on.types import TryOnEngine, TryOnRequest, TryOnResult

__all__ = [
    "DEFAULT_MAX_IMAGE_DIMENSION",
    "DEFAULT_TRY_ON_ENGINE",
    "SUPPORTED_TRY_ON_CATEGORIES",
    "PoseCompositeTryOnEngine",
    "PreprocessedImage",
    "TryOnConfig",
    "TryOnDisabledError",
    "TryOnEngine",
    "TryOnEngineUnavailableError",
    "TryOnError",
    "TryOnInferenceError",
    "TryOnInvalidImageError",
    "TryOnUnsupportedCategoryError",
    "TryOnRequest",
    "TryOnResult",
    "clear_try_on_engine_cache",
    "compute_aspect_preserving_size",
    "detect_supported_image_format",
    "encode_clean_image",
    "get_try_on_engine",
    "list_try_on_engines",
    "managed_images",
    "normalize_engine_name",
    "normalize_try_on_category",
    "preprocess_image_bytes",
    "register_try_on_engine",
    "run_local_try_on",
]
