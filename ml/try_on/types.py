"""Core types, dataclasses, and engine protocol for local Virtual Try-On."""

from __future__ import annotations

import base64
from dataclasses import dataclass, field
from typing import Any, Protocol, runtime_checkable


@dataclass(frozen=True, slots=True)
class TryOnRequest:
    """In-memory local try-on inference request."""

    person_image_bytes: bytes
    garment_images_bytes: tuple[bytes, ...]
    garment_categories: tuple[str | None, ...] = ()
    max_image_dimension: int = 1024
    output_format: str = "PNG"

    def __post_init__(self) -> None:
        if not self.person_image_bytes:
            raise ValueError("person_image_bytes must be non-empty.")
        if not self.garment_images_bytes:
            raise ValueError("At least one garment image must be provided.")
        if self.max_image_dimension < 64:
            raise ValueError("max_image_dimension must be at least 64 pixels.")


@dataclass(frozen=True, slots=True)
class TryOnResult:
    """Structured result produced by a local TryOnEngine implementation."""

    image_bytes: bytes
    mime_type: str
    engine_name: str
    processing_duration_ms: float
    warnings: tuple[str, ...] = field(default_factory=tuple)
    is_generative: bool = False
    width: int | None = None
    height: int | None = None

    def to_metadata_dict(self) -> dict[str, Any]:
        """Serialize non-binary metadata safely without exposing raw image contents."""
        return {
            "mime_type": self.mime_type,
            "engine_name": self.engine_name,
            "processing_duration_ms": round(self.processing_duration_ms, 2),
            "warnings": list(self.warnings),
            "is_generative": self.is_generative,
            "width": self.width,
            "height": self.height,
            "byte_length": len(self.image_bytes),
        }

    def to_dict(self, *, include_data_uri: bool = False) -> dict[str, Any]:
        """Serialize result metadata and optionally include a base64 data URI."""
        payload = self.to_metadata_dict()
        if include_data_uri:
            encoded = base64.b64encode(self.image_bytes).decode("ascii")
            payload["image_data_uri"] = f"data:{self.mime_type};base64,{encoded}"
        return payload


@runtime_checkable
class TryOnEngine(Protocol):
    """Protocol implemented by all pluggable local Virtual Try-On engines."""

    @property
    def engine_name(self) -> str:
        """Canonical engine identifier."""

    @property
    def is_generative(self) -> bool:
        """Whether outputs are synthesized by a neural generative model."""

    def warmup(self) -> None:
        """Validate readiness and warm local models without remote network calls."""

    def infer(self, request: TryOnRequest) -> TryOnResult:
        """Run CPU-safe in-memory inference and return a clean TryOnResult."""
