"""Tests for Phase 9A local Virtual Try-On engine foundation."""

from __future__ import annotations

import io
import logging
import socket
import sys
import threading
from pathlib import Path
from unittest.mock import patch

import pytest
import torch
from PIL import Image
from pydantic import ValidationError

PROJECT_ROOT = Path(__file__).resolve().parents[1]
BACKEND_DIR = PROJECT_ROOT / "backend"
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from app.core.config import Settings  # noqa: E402
from ml.try_on import (  # noqa: E402
    DEFAULT_MAX_IMAGE_DIMENSION,
    DEFAULT_TRY_ON_ENGINE,
    PoseCompositeTryOnEngine,
    TryOnConfig,
    TryOnDisabledError,
    TryOnEngine,
    TryOnEngineUnavailableError,
    TryOnInferenceError,
    TryOnInvalidImageError,
    TryOnRequest,
    TryOnResult,
    clear_try_on_engine_cache,
    encode_clean_image,
    get_try_on_engine,
    list_try_on_engines,
    preprocess_image_bytes,
    register_try_on_engine,
    run_local_try_on,
)
from ml.try_on.registry import _INFERENCE_SEMAPHORE  # noqa: E402


def _make_person_bytes(
    *,
    fmt: str = "PNG",
    size: tuple[int, int] = (240, 360),
    mode: str = "RGB",
) -> bytes:
    img = Image.new(mode, size, (210, 195, 180))
    buf = io.BytesIO()
    img.save(buf, format=fmt)
    return buf.getvalue()


def _make_garment_bytes(
    *,
    fmt: str = "PNG",
    size: tuple[int, int] = (160, 180),
    bg: tuple[int, int, int] = (255, 255, 255),
    fg: tuple[int, int, int] = (30, 80, 160),
) -> bytes:
    img = Image.new("RGB", size, bg)
    w, h = size
    center = Image.new("RGB", (w // 2, h // 2), fg)
    img.paste(center, (w // 4, h // 4))
    buf = io.BytesIO()
    img.save(buf, format=fmt)
    return buf.getvalue()


@pytest.fixture(autouse=True)
def _reset_engine_cache() -> None:
    clear_try_on_engine_cache()


def test_settings_defaults_and_validation() -> None:
    settings = Settings(_env_file=None)
    assert settings.TRY_ON_ENABLED is False
    assert settings.TRY_ON_ENGINE == DEFAULT_TRY_ON_ENGINE == "pose_composite"
    assert settings.TRY_ON_MAX_IMAGE_DIMENSION == DEFAULT_MAX_IMAGE_DIMENSION == 1024

    with pytest.raises(ValidationError):
        Settings(_env_file=None, TRY_ON_ENGINE="nonexistent_engine")

    with pytest.raises(ValidationError):
        Settings(_env_file=None, TRY_ON_MAX_IMAGE_DIMENSION=32)

    with pytest.raises(ValidationError):
        Settings(_env_file=None, TRY_ON_MAX_IMAGE_DIMENSION=8192)


def test_engine_protocol_registry_and_swappability() -> None:
    assert "pose_composite" in list_try_on_engines()
    engine = get_try_on_engine("pose_composite")
    assert isinstance(engine, TryOnEngine)
    assert engine.engine_name == "pose_composite"
    assert engine.is_generative is False

    with pytest.raises(TryOnEngineUnavailableError):
        get_try_on_engine("missing_engine")

    class _MockFutureVtonEngine:
        @property
        def engine_name(self) -> str:
            return "mock_future_vton"

        @property
        def is_generative(self) -> bool:
            return True

        def warmup(self) -> None:
            return None

        def infer(self, request: TryOnRequest) -> TryOnResult:
            return TryOnResult(
                image_bytes=request.person_image_bytes,
                mime_type="image/png",
                engine_name=self.engine_name,
                processing_duration_ms=12.5,
                warnings=("Experimental future engine.",),
                is_generative=True,
                width=240,
                height=360,
            )

    register_try_on_engine("mock_future_vton", _MockFutureVtonEngine)
    res = run_local_try_on(
        TryOnRequest(
            person_image_bytes=_make_person_bytes(),
            garment_images_bytes=(_make_garment_bytes(),),
        ),
        config=TryOnConfig(enabled=True, engine_name="mock_future_vton"),
    )
    assert res.engine_name == "mock_future_vton"
    assert res.is_generative is True


def test_try_on_result_serialization_and_metadata() -> None:
    raw_bytes = _make_person_bytes()
    result = TryOnResult(
        image_bytes=raw_bytes,
        mime_type="image/png",
        engine_name="pose_composite",
        processing_duration_ms=42.3456,
        warnings=("Preview only.",),
        is_generative=False,
        width=240,
        height=360,
    )

    meta = result.to_metadata_dict()
    assert meta["mime_type"] == "image/png"
    assert meta["engine_name"] == "pose_composite"
    assert meta["processing_duration_ms"] == 42.35
    assert meta["warnings"] == ["Preview only."]
    assert meta["is_generative"] is False
    assert meta["width"] == 240
    assert meta["height"] == 360
    assert meta["byte_length"] == len(raw_bytes)
    assert "image_bytes" not in meta
    assert "image_data_uri" not in meta

    full = result.to_dict(include_data_uri=True)
    assert full["image_data_uri"].startswith("data:image/png;base64,")


@pytest.mark.parametrize("fmt,expected_mime", [("JPEG", "image/jpeg"), ("PNG", "image/png"), ("WEBP", "image/webp")])
def test_preprocessing_supports_jpeg_png_webp_and_rgb_normalization(fmt: str, expected_mime: str) -> None:
    raw_img = Image.new("L", (300, 150), 140)
    buf = io.BytesIO()
    raw_img.save(buf, format=fmt)

    prep = preprocess_image_bytes(buf.getvalue(), max_dimension=1024)
    try:
        assert prep.source_mime == expected_mime
        assert prep.image.mode == "RGB"
        assert prep.processed_size == (300, 150)
        assert prep.was_resized is False
    finally:
        prep.image.close()


def test_preprocessing_applies_exif_orientation_and_strips_output_metadata() -> None:
    # Create a 200x100 JPEG where top half is red and bottom half is blue,
    # tagged with EXIF Orientation=6 (rotate 90 CW -> expected 100x200).
    src = Image.new("RGB", (200, 100), (220, 20, 20))
    src.paste(Image.new("RGB", (200, 50), (20, 40, 220)), (0, 50))
    exif = Image.Exif()
    exif[0x0112] = 6  # Orientation = Rotate 90 CW
    exif[0x0131] = "SecretCameraApp"
    buf = io.BytesIO()
    src.save(buf, format="JPEG", exif=exif.tobytes())

    prep = preprocess_image_bytes(buf.getvalue(), max_dimension=1024)
    try:
        assert prep.processed_size == (100, 200)
        # Verify EXIF metadata was stripped when re-encoded.
        clean_bytes, out_mime = encode_clean_image(prep.image, output_format="JPEG")
        assert out_mime == "image/jpeg"
        with Image.open(io.BytesIO(clean_bytes)) as reloaded:
            assert len(reloaded.getexif()) == 0
    finally:
        prep.image.close()


def test_preprocessing_enforces_max_dimension_preserving_aspect_ratio() -> None:
    img = Image.new("RGB", (2048, 1024), (100, 150, 200))
    buf = io.BytesIO()
    img.save(buf, format="PNG")

    prep = preprocess_image_bytes(buf.getvalue(), max_dimension=1024)
    try:
        assert prep.original_size == (2048, 1024)
        assert prep.processed_size == (1024, 512)
        assert prep.was_resized is True
    finally:
        prep.image.close()


def test_preprocessing_rejects_invalid_images() -> None:
    with pytest.raises(TryOnInvalidImageError):
        preprocess_image_bytes(b"")

    with pytest.raises(TryOnInvalidImageError):
        preprocess_image_bytes(b"plain text is not an image")

    with pytest.raises(TryOnInvalidImageError):
        preprocess_image_bytes(b"\xff\xd8\xffcorrupt-jpeg-body")

    bmp_buf = io.BytesIO()
    Image.new("RGB", (64, 64), (0, 0, 0)).save(bmp_buf, format="BMP")
    with pytest.raises(TryOnInvalidImageError):
        preprocess_image_bytes(bmp_buf.getvalue())

    with pytest.raises(TryOnInvalidImageError):
        preprocess_image_bytes(_make_person_bytes(), max_bytes=16)


def test_disabled_by_default_blocks_processing_and_never_touches_network() -> None:
    settings = Settings(_env_file=None)
    config = TryOnConfig.from_settings(settings)
    request = TryOnRequest(
        person_image_bytes=_make_person_bytes(),
        garment_images_bytes=(_make_garment_bytes(),),
    )

    with pytest.raises(TryOnDisabledError):
        run_local_try_on(request, config=config)


def test_local_inference_runs_without_network_downloads_or_torch_thread_mutation(
    caplog: pytest.LogCaptureFixture,
) -> None:
    threads_before = torch.get_num_threads()
    interop_before = torch.get_num_interop_threads()

    request = TryOnRequest(
        person_image_bytes=_make_person_bytes(fmt="JPEG", size=(1400, 1000)),
        garment_images_bytes=(_make_garment_bytes(fmt="WEBP", size=(400, 500)),),
        garment_categories=("shirt",),
        max_image_dimension=1024,
        output_format="PNG",
    )
    config = TryOnConfig(enabled=True, engine_name="pose_composite", max_image_dimension=768)

    with caplog.at_level(logging.INFO, logger="ml.try_on.registry"), patch.object(
        socket,
        "create_connection",
        side_effect=AssertionError("Network access is forbidden during local try-on!"),
    ):
        result = run_local_try_on(request, config=config)

    assert result.engine_name == "pose_composite"
    assert result.is_generative is False
    assert result.mime_type == "image/png"
    assert result.width is not None and result.height is not None
    assert max(result.width, result.height) <= 768
    assert result.processing_duration_ms >= 0.0
    assert any("non-generative" in w.lower() for w in result.warnings)
    assert torch.get_num_threads() == threads_before
    assert torch.get_num_interop_threads() == interop_before

    # Verify telemetry logs contain no raw image bytes/base64 payloads.
    log_text = "\n".join(rec.getMessage() for rec in caplog.records)
    assert "data:image" not in log_text
    assert "iVBOR" not in log_text


def test_bounded_concurrency_prevents_parallel_memory_exhaustion() -> None:
    acquired = _INFERENCE_SEMAPHORE.acquire(blocking=False)
    assert acquired is True
    try:
        req = TryOnRequest(
            person_image_bytes=_make_person_bytes(),
            garment_images_bytes=(_make_garment_bytes(),),
        )
        with pytest.raises(TryOnInferenceError, match="busy"):
            run_local_try_on(
                req,
                config=TryOnConfig(enabled=True),
                acquire_timeout_seconds=0.05,
            )
    finally:
        _INFERENCE_SEMAPHORE.release()

    # Also verify sequential release allows subsequent call cleanly.
    done = threading.Event()
    res_holder: list[TryOnResult] = []

    def _worker() -> None:
        res_holder.append(
            run_local_try_on(
                TryOnRequest(
                    person_image_bytes=_make_person_bytes(),
                    garment_images_bytes=(_make_garment_bytes(),),
                ),
                config=TryOnConfig(enabled=True),
            )
        )
        done.set()

    t = threading.Thread(target=_worker)
    t.start()
    assert done.wait(timeout=10.0)
    t.join()
    assert len(res_holder) == 1
    assert isinstance(PoseCompositeTryOnEngine(), TryOnEngine)
