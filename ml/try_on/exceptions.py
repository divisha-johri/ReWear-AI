"""Typed exception hierarchy for local Virtual Try-On inference."""

from __future__ import annotations


class TryOnError(Exception):
    """Base exception for all local Virtual Try-On errors."""


class TryOnDisabledError(TryOnError):
    """Raised when Virtual Try-On inference is requested while TRY_ON_ENABLED is false."""


class TryOnEngineUnavailableError(TryOnError):
    """Raised when the configured try-on engine or its local artifacts are unavailable."""


class TryOnInvalidImageError(TryOnError):
    """Raised when an input image is empty, oversized, corrupt, or unsupported."""


class TryOnUnsupportedCategoryError(TryOnError, ValueError):
    """Raised when a garment category is invalid or unsupported by the engine."""


class TryOnInferenceError(TryOnError):
    """Raised when local try-on inference fails or exceeds execution safety limits."""
