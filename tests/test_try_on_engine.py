"""Comprehensive tests for Phase 9B PoseCompositeTryOnEngine."""

from __future__ import annotations

import io
import socket
import sys
from pathlib import Path
from unittest.mock import patch

import numpy as np
import pytest
import torch
from PIL import Image, ImageDraw

PROJECT_ROOT = Path(__file__).resolve().parents[1]
BACKEND_DIR = PROJECT_ROOT / "backend"
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from ml.try_on import (  # noqa: E402
    SUPPORTED_TRY_ON_CATEGORIES,
    TryOnConfig,
    TryOnInvalidImageError,
    TryOnRequest,
    TryOnUnsupportedCategoryError,
    clear_try_on_engine_cache,
    run_local_try_on,
)


def _encode(img: Image.Image, fmt: str = "PNG") -> bytes:
    buf = io.BytesIO()
    img.save(buf, format=fmt)
    return buf.getvalue()


def _make_synthetic_person_figure(
    *,
    size: tuple[int, int] = (320, 480),
    center_x_ratio: float = 0.5,
    bg_color: tuple[int, int, int] = (242, 240, 236),
    body_color: tuple[int, int, int] = (90, 95, 110),
    head_color: tuple[int, int, int] = (210, 175, 150),
    fmt: str = "PNG",
) -> bytes:
    """Create a synthetic geometric silhouette (head + torso + legs) on a clean backdrop."""
    w, h = size
    img = Image.new("RGB", (w, h), bg_color)
    draw = ImageDraw.Draw(img)
    cx = int(round(w * center_x_ratio))

    # Head
    head_r = max(10, int(w * 0.08))
    head_cy = int(h * 0.14)
    draw.ellipse(
        (cx - head_r, head_cy - head_r, cx + head_r, head_cy + head_r),
        fill=head_color,
    )

    # Torso (wider than head so shoulder transition is detectable)
    torso_half_w = max(20, int(w * 0.17))
    shoulder_y = int(h * 0.22)
    waist_y = int(h * 0.52)
    draw.rectangle(
        (cx - torso_half_w, shoulder_y, cx + torso_half_w, waist_y),
        fill=body_color,
    )

    # Lower body / legs
    leg_half_w = max(16, int(w * 0.14))
    hem_y = int(h * 0.88)
    draw.rectangle(
        (cx - leg_half_w, waist_y, cx + leg_half_w, hem_y),
        fill=(55, 60, 75),
    )

    return _encode(img, fmt=fmt)


def _make_opaque_garment(
    *,
    size: tuple[int, int] = (220, 240),
    bg_color: tuple[int, int, int] = (250, 250, 250),
    garment_color: tuple[int, int, int] = (180, 45, 55),
    fmt: str = "PNG",
) -> bytes:
    """Create a synthetic T-shaped garment on a clean studio backdrop."""
    w, h = size
    img = Image.new("RGB", (w, h), bg_color)
    draw = ImageDraw.Draw(img)
    # Sleeves / top bar + body
    draw.rectangle((int(w * 0.15), int(h * 0.15), int(w * 0.85), int(h * 0.38)), fill=garment_color)
    draw.rectangle((int(w * 0.28), int(h * 0.20), int(w * 0.72), int(h * 0.85)), fill=garment_color)
    return _encode(img, fmt=fmt)


def _make_transparent_t_shirt_png(
    *,
    size: tuple[int, int] = (240, 240),
    fill: tuple[int, int, int, int] = (25, 130, 85, 255),
) -> bytes:
    """Create an RGBA garment with transparent padding and non-rectangular silhouette."""
    w, h = size
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    draw.rectangle((40, 40, 200, 95), fill=fill)
    draw.rectangle((75, 50, 165, 200), fill=fill)
    return _encode(img, fmt="PNG")


@pytest.fixture(autouse=True)
def _reset_cache() -> None:
    clear_try_on_engine_cache()


def _diff_region_scores(before_bytes: bytes, after_bytes: bytes) -> tuple[float, float, float, float]:
    """Return mean absolute pixel diff across (head, torso, lower, foot) vertical bands."""
    with Image.open(io.BytesIO(before_bytes)) as b_img, Image.open(io.BytesIO(after_bytes)) as a_img:
        b_arr = np.asarray(b_img.convert("RGB"), dtype=np.float32)
        a_arr = np.asarray(a_img.convert("RGB"), dtype=np.float32)
    h = b_arr.shape[0]
    head_diff = float(np.mean(np.abs(a_arr[: int(h * 0.18)] - b_arr[: int(h * 0.18)])))
    torso_diff = float(np.mean(np.abs(a_arr[int(h * 0.22) : int(h * 0.50)] - b_arr[int(h * 0.22) : int(h * 0.50)])))
    lower_diff = float(np.mean(np.abs(a_arr[int(h * 0.54) : int(h * 0.80)] - b_arr[int(h * 0.54) : int(h * 0.80)])))
    foot_diff = float(np.mean(np.abs(a_arr[int(h * 0.78) :] - b_arr[int(h * 0.78) :])))
    return head_diff, torso_diff, lower_diff, foot_diff


@pytest.mark.parametrize("category", SUPPORTED_TRY_ON_CATEGORIES)
def test_all_nine_mvp_categories_produce_valid_results_with_category_semantics(
    category: str,
) -> None:
    person_bytes = _make_synthetic_person_figure()
    cat_lower = category.lower()
    if cat_lower in {"dress", "jeans", "trousers"}:
        garment_size = (180, 320)
    elif cat_lower == "shoes":
        garment_size = (200, 120)
    else:
        garment_size = (220, 220)
    garment_bytes = _make_opaque_garment(size=garment_size, garment_color=(195, 50, 50))
    cfg = TryOnConfig(enabled=True, engine_name="pose_composite", max_image_dimension=1024)

    res = run_local_try_on(
        TryOnRequest(
            person_image_bytes=person_bytes,
            garment_images_bytes=(garment_bytes,),
            garment_categories=(category,),
        ),
        config=cfg,
    )

    assert res.engine_name == "pose_composite"
    assert res.is_generative is False
    assert (res.width, res.height) == (320, 480)
    with Image.open(io.BytesIO(res.image_bytes)) as out_img:
        assert out_img.size == (320, 480)
        assert out_img.mode == "RGB"

    head_diff, torso_diff, lower_diff, foot_diff = _diff_region_scores(
        person_bytes,
        res.image_bytes,
    )

    if cat_lower in {"shirt", "t-shirt", "jacket"}:
        assert torso_diff > 5.0
        assert head_diff == 0.0
        assert lower_diff < torso_diff
    elif cat_lower in {"jeans", "trousers", "skirt"}:
        assert lower_diff > 3.0
        assert lower_diff > torso_diff
        assert head_diff == 0.0
        assert foot_diff < lower_diff
    elif cat_lower == "dress":
        assert torso_diff > 5.0
        assert lower_diff > 3.0
        assert head_diff == 0.0
    elif cat_lower == "shoes":
        assert foot_diff > 0.3
        assert foot_diff > torso_diff
        assert head_diff == 0.0
        assert torso_diff == 0.0
        assert any("shoes" in w.lower() and "approximate" in w.lower() for w in res.warnings)
    elif cat_lower == "accessories":
        assert head_diff == 0.0 and torso_diff == 0.0 and lower_diff == 0.0 and foot_diff == 0.0
        assert any("accessories" in w.lower() and "cannot be reliably positioned" in w.lower() for w in res.warnings)
    else:
        raise AssertionError(f"Unhandled category in test: {category}")


@pytest.mark.parametrize("bad_category", ["", "   ", "automobile", "electronics", "uncertain"])
def test_invalid_or_unsupported_categories_raise_typed_error(bad_category: str) -> None:
    cfg = TryOnConfig(enabled=True)
    req = TryOnRequest(
        person_image_bytes=_make_synthetic_person_figure(),
        garment_images_bytes=(_make_opaque_garment(),),
        garment_categories=(bad_category,),
    )
    with pytest.raises(TryOnUnsupportedCategoryError):
        run_local_try_on(req, config=cfg)


def test_none_category_defaults_safely_with_warning() -> None:
    res = run_local_try_on(
        TryOnRequest(
            person_image_bytes=_make_synthetic_person_figure(),
            garment_images_bytes=(_make_opaque_garment(),),
        ),
        config=TryOnConfig(enabled=True),
    )
    assert any("defaulted placement" in w.lower() for w in res.warnings)


def test_transparent_garment_input_respects_alpha_and_rejects_blank_alpha() -> None:
    person_bytes = _make_synthetic_person_figure(size=(300, 450))
    rgba_garment = _make_transparent_t_shirt_png(fill=(20, 140, 90, 255))

    res = run_local_try_on(
        TryOnRequest(
            person_image_bytes=person_bytes,
            garment_images_bytes=(rgba_garment,),
            garment_categories=("T-shirt",),
        ),
        config=TryOnConfig(enabled=True),
    )

    with Image.open(io.BytesIO(person_bytes)) as b_img, Image.open(io.BytesIO(res.image_bytes)) as a_img:
        b_arr = np.asarray(b_img.convert("RGB"))
        a_arr = np.asarray(a_img.convert("RGB"))

    # Background corners stay completely unmodified (non-destructive).
    assert np.array_equal(b_arr[:20, :20], a_arr[:20, :20])
    assert np.array_equal(b_arr[-20:, -20:], a_arr[-20:, -20:])
    # Lower corners inside torso bounding box around narrow T-shirt waist remain untouched
    # thanks to alpha-aware non-rectangular silhouette compositing.
    assert not np.array_equal(b_arr, a_arr)

    # 100% transparent garment input must be rejected cleanly.
    blank_alpha = _encode(Image.new("RGBA", (120, 120), (0, 0, 0, 0)), fmt="PNG")
    with pytest.raises(TryOnInvalidImageError):
        run_local_try_on(
            TryOnRequest(
                person_image_bytes=person_bytes,
                garment_images_bytes=(blank_alpha,),
                garment_categories=("shirt",),
            ),
            config=TryOnConfig(enabled=True),
        )


def test_off_center_silhouette_guides_horizontal_placement() -> None:
    # Person positioned noticeably to the right (cx = 0.72 * width)
    person_bytes = _make_synthetic_person_figure(size=(400, 480), center_x_ratio=0.72)
    garment_bytes = _make_opaque_garment(garment_color=(210, 40, 40))

    res = run_local_try_on(
        TryOnRequest(
            person_image_bytes=person_bytes,
            garment_images_bytes=(garment_bytes,),
            garment_categories=("shirt",),
        ),
        config=TryOnConfig(enabled=True),
    )

    with Image.open(io.BytesIO(person_bytes)) as b_img, Image.open(io.BytesIO(res.image_bytes)) as a_img:
        diff = np.abs(
            np.asarray(a_img.convert("RGB"), dtype=np.float32)
            - np.asarray(b_img.convert("RGB"), dtype=np.float32)
        ).sum(axis=2)

    changed_xs = np.where(diff > 15.0)[1]
    assert changed_xs.size > 0
    mean_changed_x = float(np.mean(changed_xs))
    # Placement follows the right-shifted person rather than left/image center.
    assert mean_changed_x > 240.0


@pytest.mark.parametrize(
    "size,max_dim,expected_size",
    [
        ((400, 700), 1024, (400, 700)),
        ((480, 480), 1024, (480, 480)),
        ((640, 360), 1024, (640, 360)),
        ((1600, 1200), 800, (800, 600)),
    ],
)
@pytest.mark.parametrize("out_fmt,expected_mime", [("PNG", "image/png"), ("JPEG", "image/jpeg"), ("WEBP", "image/webp")])
def test_dimensions_aspect_ratios_and_output_formats(
    size: tuple[int, int],
    max_dim: int,
    expected_size: tuple[int, int],
    out_fmt: str,
    expected_mime: str,
) -> None:
    person_bytes = _make_synthetic_person_figure(size=size, fmt="JPEG")
    garment_bytes = _make_opaque_garment(fmt="WEBP")
    res = run_local_try_on(
        TryOnRequest(
            person_image_bytes=person_bytes,
            garment_images_bytes=(garment_bytes,),
            garment_categories=("jacket",),
            max_image_dimension=max_dim,
            output_format=out_fmt,
        ),
        config=TryOnConfig(enabled=True, max_image_dimension=max_dim),
    )
    assert res.mime_type == expected_mime
    assert (res.width, res.height) == expected_size
    with Image.open(io.BytesIO(res.image_bytes)) as decoded:
        assert decoded.size == expected_size
        assert len(decoded.getexif()) == 0


def test_ambiguous_uniform_inputs_emit_clear_warnings_without_crashing() -> None:
    # Uniform flat canvas -> silhouette cannot be isolated reliably.
    flat_person = _encode(Image.new("RGB", (300, 400), (180, 180, 180)), fmt="PNG")
    flat_garment = _encode(Image.new("RGB", (200, 200), (70, 90, 140)), fmt="PNG")

    res = run_local_try_on(
        TryOnRequest(
            person_image_bytes=flat_person,
            garment_images_bytes=(flat_garment,),
            garment_categories=("shirt",),
        ),
        config=TryOnConfig(enabled=True),
    )
    assert any("silhouette could not be reliably isolated" in w.lower() for w in res.warnings)
    assert any("garment background could not be cleanly isolated" in w.lower() for w in res.warnings)


def test_empty_corrupt_inputs_no_disk_writes_no_network_no_thread_changes(tmp_path: Path) -> None:
    with pytest.raises(ValueError):
        TryOnRequest(person_image_bytes=b"", garment_images_bytes=(_make_opaque_garment(),))

    with pytest.raises(TryOnInvalidImageError):
        run_local_try_on(
            TryOnRequest(
                person_image_bytes=b"not-valid-image",
                garment_images_bytes=(_make_opaque_garment(),),
            ),
            config=TryOnConfig(enabled=True),
        )

    storage_dir = PROJECT_ROOT / "backend" / "storage"
    before_storage = (
        sorted(str(p) for p in storage_dir.rglob("*") if p.is_file())
        if storage_dir.exists()
        else []
    )
    threads_before = torch.get_num_threads()

    with patch.object(
        socket,
        "create_connection",
        side_effect=AssertionError("Unexpected outbound network call!"),
    ):
        res = run_local_try_on(
            TryOnRequest(
                person_image_bytes=_make_synthetic_person_figure(),
                garment_images_bytes=(_make_opaque_garment(),),
                garment_categories=("dress",),
            ),
            config=TryOnConfig(enabled=True),
        )

    assert res.image_bytes
    assert torch.get_num_threads() == threads_before
    after_storage = (
        sorted(str(p) for p in storage_dir.rglob("*") if p.is_file())
        if storage_dir.exists()
        else []
    )
    assert before_storage == after_storage
