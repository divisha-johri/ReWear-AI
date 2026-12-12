from __future__ import annotations

import uuid
from abc import ABC, abstractmethod
from pathlib import Path

from fastapi import HTTPException, UploadFile, status

from app.core.config import Settings, get_settings

ALLOWED_IMAGE_MIME_TYPES: dict[str, str] = {
    "image/jpeg": ".jpg",
    "image/png": ".png",
    "image/webp": ".webp",
}

_BACKEND_ROOT = Path(__file__).resolve().parents[2]
_LOCAL_SCHEME = "local://"


def detect_image_format(data: bytes) -> tuple[str, str] | None:
    """Detect image MIME type and canonical extension from magic bytes."""
    if data.startswith(b"\xff\xd8\xff"):
        return ("image/jpeg", ".jpg")
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ("image/png", ".png")
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ("image/webp", ".webp")
    return None


async def validate_image_upload(
    file: UploadFile,
    *,
    max_bytes: int,
) -> tuple[bytes, str, str]:
    """Validate uploaded image MIME type, size limit, and magic-byte format."""
    declared_mime = (file.content_type or "").split(";")[0].strip().lower()
    if declared_mime not in ALLOWED_IMAGE_MIME_TYPES:
        raise HTTPException(
            status_code=status.HTTP_415_UNSUPPORTED_MEDIA_TYPE,
            detail="Unsupported image MIME type. Allowed types: image/jpeg, image/png, image/webp.",
        )

    data = await file.read(max_bytes + 1)
    if not data:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Uploaded image file is empty.",
        )
    if len(data) > max_bytes:
        raise HTTPException(
            status_code=status.HTTP_413_CONTENT_TOO_LARGE,
            detail=f"Image file exceeds maximum allowed size of {max_bytes} bytes.",
        )

    detected = detect_image_format(data)
    if detected is None:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="File content is not a valid JPEG, PNG, or WebP image.",
        )

    detected_mime, canonical_ext = detected
    if detected_mime != declared_mime:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Image file signature does not match the declared MIME type.",
        )

    return data, detected_mime, canonical_ext


class ImageStorageBackend(ABC):
    """Abstract storage interface so local storage can be swapped for cloud object storage."""

    @abstractmethod
    def save_item_image(
        self,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
        data: bytes,
        extension: str,
    ) -> str:
        """Persist image bytes and return a stored database reference."""

    @abstractmethod
    def delete_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID | None = None,
        item_id: uuid.UUID | None = None,
    ) -> None:
        """Safely delete a previously stored image reference if managed by this backend."""

    @abstractmethod
    def read_item_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
    ) -> tuple[bytes, str]:
        """Safely load image bytes and media type for an owned item image reference."""


class LocalPrivateStorage(ImageStorageBackend):
    """Private filesystem image storage with path-traversal protection."""

    def __init__(self, base_dir: Path) -> None:
        self.base_dir = base_dir.resolve()

    def _safe_resolve(self, relative_key: str) -> Path:
        candidate_key = relative_key.strip().lstrip("/\\")
        if not candidate_key or ".." in Path(candidate_key).parts:
            raise ValueError("Invalid storage key.")
        resolved = (self.base_dir / candidate_key).resolve()
        if not resolved.is_relative_to(self.base_dir):
            raise ValueError("Resolved path escapes configured storage directory.")
        return resolved

    def resolve_reference(self, reference: str) -> Path:
        """Resolve a local:// storage reference to a safe path inside base_dir."""
        if not reference.startswith(_LOCAL_SCHEME):
            raise ValueError("Reference is not managed by local storage.")
        relative_key = reference.removeprefix(_LOCAL_SCHEME)
        return self._safe_resolve(relative_key)

    def save_item_image(
        self,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
        data: bytes,
        extension: str,
    ) -> str:
        clean_ext = extension if extension.startswith(".") else f".{extension}"
        if clean_ext not in ALLOWED_IMAGE_MIME_TYPES.values():
            raise ValueError("Unsupported image extension.")

        relative_key = f"users/{user_id}/items/{item_id}/{uuid.uuid4().hex}{clean_ext}"
        target_path = self._safe_resolve(relative_key)
        target_path.parent.mkdir(parents=True, exist_ok=True)
        target_path.write_bytes(data)
        return f"{_LOCAL_SCHEME}{relative_key}"

    def _resolve_owned_item_reference(
        self,
        reference: str,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
    ) -> Path:
        target_path = self.resolve_reference(reference)
        relative_key = reference.removeprefix(_LOCAL_SCHEME).strip().lstrip("/\\")
        expected_prefix = f"users/{user_id}/items/{item_id}/"
        if not relative_key.startswith(expected_prefix):
            raise ValueError("Stored image reference does not match item ownership scope.")
        return target_path

    def delete_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID | None = None,
        item_id: uuid.UUID | None = None,
    ) -> None:
        if not reference or not reference.startswith(_LOCAL_SCHEME):
            return
        try:
            if user_id is not None and item_id is not None:
                target_path = self._resolve_owned_item_reference(
                    reference,
                    user_id=user_id,
                    item_id=item_id,
                )
            else:
                target_path = self.resolve_reference(reference)
        except ValueError:
            return
        if target_path.is_file():
            target_path.unlink()

    def read_item_image(
        self,
        reference: str | None,
        *,
        user_id: uuid.UUID,
        item_id: uuid.UUID,
    ) -> tuple[bytes, str]:
        if not reference or not reference.startswith(_LOCAL_SCHEME):
            raise FileNotFoundError("No private local image stored for this item.")

        target_path = self._resolve_owned_item_reference(
            reference,
            user_id=user_id,
            item_id=item_id,
        )

        if not target_path.is_file():
            raise FileNotFoundError("Stored image file does not exist.")

        data = target_path.read_bytes()
        detected = detect_image_format(data)
        if detected is None:
            raise ValueError("Stored file is not a supported image format.")

        detected_mime, _ext = detected
        return data, detected_mime


def get_image_storage(settings: Settings | None = None) -> ImageStorageBackend:
    """Create the configured image storage backend."""
    resolved = settings or get_settings()
    backend = resolved.STORAGE_BACKEND.strip().lower()
    if backend == "local":
        configured_path = Path(resolved.MEDIA_STORAGE_DIR)
        base_dir = (
            configured_path
            if configured_path.is_absolute()
            else (_BACKEND_ROOT / configured_path)
        )
        return LocalPrivateStorage(base_dir=base_dir)
    raise RuntimeError(f"Unsupported STORAGE_BACKEND: {resolved.STORAGE_BACKEND}")
