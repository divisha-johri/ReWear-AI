"""Shared in-memory image validation and preprocessing for local Virtual Try-On."""

from __future__ import annotations

import io
from collections.abc import Iterable
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Iterator

from PIL import Image, ImageOps, UnidentifiedImageError

from ml.try_on.exceptions import TryOnInvalidImageError

SUPPORTED_IMAGE_FORMATS: dict[str, tuple[str, str]] = {
    "JPEG": ("image/jpeg", "JPEG"),
    "PNG": ("image/png", "PNG"),
    "WEBP": ("image/webp", "WEBP"),
}

DEFAULT_MAX_INPUT_BYTES: int = 5 * 1024 * 1024
MAX_DECOMPRESSED_PIXELS: int = 25_000_000


@dataclass(frozen=True, slots=True)
class PreprocessedImage:
    """Validated, EXIF-corrected, RGB-normalized, and resized in-memory image."""

    image: Image.Image
    source_mime: str
    source_format: str
    original_size: tuple[int, int]
    processed_size: tuple[int, int]
    was_resized: bool


def detect_supported_image_format(data: bytes) -> tuple[str, str]:
    """Detect JPEG, PNG, or WebP from magic bytes or raise TryOnInvalidImageError."""
    if not data:
        raise TryOnInvalidImageError("Uploaded image payload is empty.")
    if data.startswith(b"\xff\xd8\xff"):
        return ("image/jpeg", "JPEG")
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ("image/png", "PNG")
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ("image/webp", "WEBP")
    raise TryOnInvalidImageError(
        "Unsupported image format. Allowed formats: JPEG, PNG, WebP."
    )


def compute_aspect_preserving_size(
    width: int,
    height: int,
    *,
    max_dimension: int,
) -> tuple[int, int]:
    """Scale (width, height) down proportionally if either side exceeds max_dimension."""
    if width <= 0 or height <= 0:
        raise TryOnInvalidImageError("Image dimensions must be positive.")
    if max_dimension < 64:
        raise TryOnInvalidImageError("Maximum image dimension must be at least 64.")

    longest = max(width, height)
    if longest <= max_dimension:
        return (width, height)

    scale = max_dimension / float(longest)
    new_w = max(1, int(round(width * scale)))
    new_h = max(1, int(round(height * scale)))
    return (new_w, new_h)


def preprocess_image_bytes(
    data: bytes,
    *,
    max_dimension: int = 1024,
    max_bytes: int = DEFAULT_MAX_INPUT_BYTES,
    preserve_alpha: bool = False,
) -> PreprocessedImage:
    """
    Validate raw image bytes in memory, correct EXIF orientation, normalize color space,
    and resize preserving aspect ratio up to max_dimension.
    """
    if len(data) > max_bytes:
        raise TryOnInvalidImageError(
            f"Image payload exceeds maximum allowed size of {max_bytes} bytes."
        )

    source_mime, canonical_format = detect_supported_image_format(data)

    try:
        with Image.open(io.BytesIO(data)) as raw_img:
            if raw_img.format and raw_img.format.upper() != canonical_format:
                raise TryOnInvalidImageError(
                    "Image header does not match decoded container format."
                )

            raw_w, raw_h = raw_img.size
            if raw_w <= 0 or raw_h <= 0 or (raw_w * raw_h) > MAX_DECOMPRESSED_PIXELS:
                raise TryOnInvalidImageError(
                    "Image dimensions exceed safe processing limits."
                )

            transposed = ImageOps.exif_transpose(raw_img)
            try:
                target_mode = (
                    "RGBA"
                    if preserve_alpha and ("A" in transposed.getbands())
                    else "RGB"
                )
                normalized = (
                    transposed.copy()
                    if transposed.mode == target_mode
                    else transposed.convert(target_mode)
                )
            finally:
                if transposed is not raw_img:
                    transposed.close()
    except TryOnInvalidImageError:
        raise
    except (UnidentifiedImageError, Image.DecompressionBombError, OSError, SyntaxError, ValueError) as exc:
        raise TryOnInvalidImageError("Uploaded image file is corrupt or unreadable.") from exc

    orig_w, orig_h = normalized.size
    target_size = compute_aspect_preserving_size(
        orig_w,
        orig_h,
        max_dimension=max_dimension,
    )
    was_resized = target_size != (orig_w, orig_h)
    if was_resized:
        resized = normalized.resize(target_size, Image.Resampling.LANCZOS)
        normalized.close()
        final_img = resized
    else:
        final_img = normalized

    return PreprocessedImage(
        image=final_img,
        source_mime=source_mime,
        source_format=canonical_format,
        original_size=(orig_w, orig_h),
        processed_size=final_img.size,
        was_resized=was_resized,
    )


def encode_clean_image(
    image: Image.Image,
    *,
    output_format: str = "PNG",
    quality: int = 90,
) -> tuple[bytes, str]:
    """
    Encode a PIL Image strictly from pixel data, stripping all EXIF/ICC/text metadata.
    """
    fmt_key = output_format.strip().upper()
    if fmt_key == "JPG":
        fmt_key = "JPEG"
    if fmt_key not in SUPPORTED_IMAGE_FORMATS:
        raise TryOnInvalidImageError(
            f"Unsupported output image format '{output_format}'."
        )
    mime_type, pil_format = SUPPORTED_IMAGE_FORMATS[fmt_key]

    target_mode = "RGB" if pil_format == "JPEG" else (
        "RGBA" if image.mode == "RGBA" else "RGB"
    )
    converted = image if image.mode == target_mode else image.convert(target_mode)
    # Recreate from raw pixel bytes to guarantee zero inherited EXIF/ICC/text chunks.
    clean = Image.frombytes(converted.mode, converted.size, converted.tobytes())
    if converted is not image:
        converted.close()

    buf = io.BytesIO()
    try:
        save_kwargs: dict[str, object] = {}
        if pil_format in {"JPEG", "WEBP"}:
            save_kwargs["quality"] = max(1, min(100, quality))
        clean.save(buf, format=pil_format, **save_kwargs)
        return buf.getvalue(), mime_type
    finally:
        clean.close()
        buf.close()


@contextmanager
def managed_images(images: Iterable[Image.Image]) -> Iterator[None]:
    """Ensure intermediate PIL Image buffers are explicitly closed on exit."""
    tracked = list(images)
    try:
        yield
    finally:
        for img in tracked:
            try:
                img.close()
            except Exception:
                pass
