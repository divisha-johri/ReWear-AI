"""Lightweight CPU-only 2D garment fitting preview engine (non-generative)."""

from __future__ import annotations

import gc
import time
from dataclasses import dataclass

import cv2
import numpy as np
from PIL import Image

from ml.try_on.exceptions import (
    TryOnInferenceError,
    TryOnInvalidImageError,
    TryOnUnsupportedCategoryError,
)
from ml.try_on.preprocessing import (
    encode_clean_image,
    managed_images,
    preprocess_image_bytes,
)
from ml.try_on.types import TryOnRequest, TryOnResult

NON_GENERATIVE_WARNING = (
    "Lightweight non-generative fitting preview generated locally via 2D "
    "silhouette estimation and alpha-blended overlay; realistic fabric drape, "
    "lighting, shadows, and occluded body geometry are not synthesized."
)

SUPPORTED_TRY_ON_CATEGORIES: tuple[str, ...] = (
    "shirt",
    "t-shirt",
    "jeans",
    "trousers",
    "dress",
    "skirt",
    "jacket",
    "shoes",
    "accessories",
)

_CATEGORY_ALIASES: dict[str, str] = {
    "shirt": "shirt",
    "shirts": "shirt",
    "top": "shirt",
    "tops": "shirt",
    "t-shirt": "t-shirt",
    "t-shirts": "t-shirt",
    "tshirt": "t-shirt",
    "tshirts": "t-shirt",
    "tee": "t-shirt",
    "jeans": "jeans",
    "denim": "jeans",
    "trousers": "trousers",
    "trouser": "trousers",
    "pants": "trousers",
    "bottoms": "trousers",
    "dress": "dress",
    "dresses": "dress",
    "skirt": "skirt",
    "skirts": "skirt",
    "jacket": "jacket",
    "jackets": "jacket",
    "outerwear": "jacket",
    "coat": "jacket",
    "blazer": "jacket",
    "shoes": "shoes",
    "shoe": "shoes",
    "footwear": "shoes",
    "accessories": "accessories",
    "accessory": "accessories",
}


def normalize_try_on_category(category: str | None) -> tuple[str, bool]:
    """
    Validate and map a garment category onto the supported MVP try-on set.

    Returns `(canonical_category, defaulted_from_none)`.
    Raises `TryOnUnsupportedCategoryError` if an explicit non-None category
    string is blank or unrecognized.
    """
    if category is None:
        return ("shirt", True)

    cleaned = category.strip().lower().replace("_", "-")
    cleaned = " ".join(cleaned.split())
    canonical = _CATEGORY_ALIASES.get(cleaned)
    if canonical is None:
        supported = ", ".join(SUPPORTED_TRY_ON_CATEGORIES)
        raise TryOnUnsupportedCategoryError(
            f"Unsupported or invalid garment category {category!r}. "
            f"Supported categories: {supported}."
        )
    return (canonical, False)


@dataclass(frozen=True, slots=True)
class _PersonPlacementMetrics:
    person_w: int
    person_h: int
    silhouette_detected: bool
    torso_cx: int
    shoulder_y: int
    waist_y: int
    torso_w: int
    hip_cx: int
    hip_w: int
    hem_y: int
    foot_y: int


def _border_connected_fg_mask(rgb: np.ndarray, *, base_delta_e: float = 20.0) -> np.ndarray:
    """
    Estimate a foreground binary mask (0 or 255) by suppressing only connected
    background components that touch the image border in CIE Lab space.
    """
    h, w, _ = rgb.shape
    lab = cv2.cvtColor(rgb, cv2.COLOR_RGB2LAB).astype(np.float32)
    border = np.concatenate(
        [
            lab[0, :, :],
            lab[-1, :, :],
            lab[:, 0, :],
            lab[:, -1, :],
        ],
        axis=0,
    )
    bg_median = np.median(border, axis=0)
    dist_border = np.linalg.norm(border - bg_median, axis=1)
    mad = float(np.median(dist_border)) if dist_border.size else 0.0
    threshold = max(base_delta_e, min(42.0, base_delta_e + 2.2 * mad))

    delta_e = np.linalg.norm(lab - bg_median, axis=2)
    bg_candidates = (delta_e <= threshold).astype(np.uint8)

    num_labels, labels = cv2.connectedComponents(bg_candidates, connectivity=4)
    if num_labels <= 1:
        return np.full((h, w), 255, dtype=np.uint8)

    border_labels = np.unique(
        np.concatenate(
            [
                labels[0, :],
                labels[-1, :],
                labels[:, 0],
                labels[:, -1],
            ]
        )
    )
    is_bg = np.isin(labels, border_labels) & (labels > 0)
    fg = np.where(is_bg, np.uint8(0), np.uint8(255))

    kernel_close = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5))
    kernel_open = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (3, 3))
    fg = cv2.morphologyEx(fg, cv2.MORPH_CLOSE, kernel_close)
    fg = cv2.morphologyEx(fg, cv2.MORPH_OPEN, kernel_open)
    return fg


def _soft_border_alpha(h: int, w: int) -> np.ndarray:
    """Create a soft rectangular vignette mask when foreground isolation is ambiguous."""
    mask = np.full((h, w), 255, dtype=np.uint8)
    pad_y = max(1, h // 16)
    pad_x = max(1, w // 16)
    if h > pad_y * 2 and w > pad_x * 2:
        mask[:pad_y, :] = 0
        mask[-pad_y:, :] = 0
        mask[:, :pad_x] = 0
        mask[:, -pad_x:] = 0
        k = max(3, (min(h, w) // 10) | 1)
        mask = cv2.GaussianBlur(mask, (k, k), sigmaX=max(1.5, k / 3.0))
    return mask


def _crop_to_alpha_bbox(rgba: np.ndarray, *, min_alpha: int = 16) -> np.ndarray:
    """Tightly crop an RGBA image to its visible foreground bounding box."""
    ys, xs = np.where(rgba[:, :, 3] > min_alpha)
    if ys.size == 0 or xs.size == 0:
        raise TryOnInvalidImageError("Garment image contains no visible foreground pixels.")
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    return rgba[y0:y1, x0:x1, :].copy()


def _extract_garment_rgba(garment_img: Image.Image) -> tuple[np.ndarray, list[str]]:
    """
    Extract a refined RGBA garment cutout with foreground cropping and edge feathering.
    """
    warnings: list[str] = []

    if garment_img.mode == "RGBA":
        rgba = np.asarray(garment_img, dtype=np.uint8).copy()
        alpha = rgba[:, :, 3]
        if int(alpha.max()) <= 8:
            raise TryOnInvalidImageError(
                "Garment image is completely transparent with no visible foreground."
            )
        if int(alpha.min()) < 245:
            cropped = _crop_to_alpha_bbox(rgba, min_alpha=12)
            # Gentle 3x3 edge feathering without eroding solid interiors.
            blurred = cv2.GaussianBlur(cropped[:, :, 3], (3, 3), sigmaX=0.75)
            cropped[:, :, 3] = np.minimum(cropped[:, :, 3], blurred)
            return cropped, warnings

    rgb = np.asarray(garment_img.convert("RGB"), dtype=np.uint8)
    h, w, _ = rgb.shape
    fg_mask = _border_connected_fg_mask(rgb, base_delta_e=20.0)
    fg_ratio = float(np.count_nonzero(fg_mask > 20)) / float(max(1, h * w))

    if fg_ratio < 0.02 or fg_ratio > 0.94:
        warnings.append(
            "Garment background could not be cleanly isolated; applied soft edge blend."
        )
        alpha = _soft_border_alpha(h, w)
        return np.dstack([rgb, alpha]).astype(np.uint8), warnings

    feathered = cv2.GaussianBlur(fg_mask, (5, 5), sigmaX=1.1)
    # Keep inner core opaque while feathering boundary pixels.
    core_eroded = cv2.erode(fg_mask, np.ones((3, 3), dtype=np.uint8), iterations=1)
    alpha = np.maximum(core_eroded, feathered)
    rgba = np.dstack([rgb, alpha]).astype(np.uint8)
    return _crop_to_alpha_bbox(rgba, min_alpha=20), warnings


def _estimate_person_body_region(
    person_img: Image.Image,
) -> tuple[_PersonPlacementMetrics, list[str]]:
    """
    Estimate approximate body-part regions using foreground silhouette analysis.
    Falls back to portrait proportions with a warning if segmentation is ambiguous.
    """
    person_w, person_h = person_img.size
    warnings: list[str] = []

    scale = min(1.0, 256.0 / float(max(person_w, person_h)))
    small_w = max(16, int(round(person_w * scale)))
    small_h = max(16, int(round(person_h * scale)))

    small_img = person_img.resize((small_w, small_h), Image.Resampling.BILINEAR)
    try:
        small_rgb = np.asarray(small_img, dtype=np.uint8)
    finally:
        small_img.close()

    fg_mask = _border_connected_fg_mask(small_rgb, base_delta_e=18.0)
    fg_ratio = float(np.count_nonzero(fg_mask > 20)) / float(small_w * small_h)
    ys, xs = np.where(fg_mask > 20)

    if 0.05 <= fg_ratio <= 0.90 and ys.size > 0:
        py0, py1 = int(ys.min()), int(ys.max())
        fg_h = py1 - py0 + 1
        if fg_h >= int(0.25 * small_h):
            row_widths: list[tuple[int, int, int]] = []
            for y in range(py0, py1 + 1):
                row_xs = np.where(fg_mask[y, :] > 20)[0]
                if row_xs.size >= 3:
                    lx, rx = int(row_xs.min()), int(row_xs.max())
                    row_widths.append((y, rx - lx + 1, (lx + rx) // 2))

            if len(row_widths) >= 8:
                head_band = [rw for rw in row_widths if rw[0] <= py0 + int(0.20 * fg_h)]
                upper_band = [
                    rw
                    for rw in row_widths
                    if py0 + int(0.16 * fg_h) <= rw[0] <= py0 + int(0.50 * fg_h)
                ]
                lower_band = [
                    rw
                    for rw in row_widths
                    if py0 + int(0.48 * fg_h) <= rw[0] <= py0 + int(0.92 * fg_h)
                ]

                shoulder_y_s = py0 + int(0.18 * fg_h)
                if head_band:
                    head_w = float(np.median([r[1] for r in head_band]))
                    for y, rw, _cx in row_widths:
                        if py0 + int(0.10 * fg_h) <= y <= py0 + int(0.35 * fg_h):
                            if rw >= max(head_w * 1.32, head_w + 6.0):
                                shoulder_y_s = y
                                break

                waist_y_s = max(shoulder_y_s + 4, py0 + int(0.48 * fg_h))
                hem_y_s = min(py1, py0 + int(0.90 * fg_h))
                foot_y_s = py1

                torso_rows = upper_band or row_widths
                hip_rows = lower_band or torso_rows

                inv_scale_x = person_w / float(small_w)
                inv_scale_y = person_h / float(small_h)

                torso_cx = int(round(float(np.median([r[2] for r in torso_rows])) * inv_scale_x))
                torso_w = max(
                    int(round(person_w * 0.22)),
                    int(round(float(np.percentile([r[1] for r in torso_rows], 75)) * inv_scale_x)),
                )
                hip_cx = int(round(float(np.median([r[2] for r in hip_rows])) * inv_scale_x))
                hip_w = max(
                    int(round(person_w * 0.22)),
                    int(round(float(np.percentile([r[1] for r in hip_rows], 75)) * inv_scale_x)),
                )

                return (
                    _PersonPlacementMetrics(
                        person_w=person_w,
                        person_h=person_h,
                        silhouette_detected=True,
                        torso_cx=max(0, min(person_w - 1, torso_cx)),
                        shoulder_y=max(0, min(person_h - 1, int(round(shoulder_y_s * inv_scale_y)))),
                        waist_y=max(0, min(person_h - 1, int(round(waist_y_s * inv_scale_y)))),
                        torso_w=min(person_w, torso_w),
                        hip_cx=max(0, min(person_w - 1, hip_cx)),
                        hip_w=min(person_w, hip_w),
                        hem_y=max(0, min(person_h, int(round(hem_y_s * inv_scale_y)))),
                        foot_y=max(0, min(person_h, int(round(foot_y_s * inv_scale_y)))),
                    ),
                    warnings,
                )

    warnings.append(
        "Person silhouette could not be reliably isolated; placement uses centered portrait proportions."
    )
    return (
        _PersonPlacementMetrics(
            person_w=person_w,
            person_h=person_h,
            silhouette_detected=False,
            torso_cx=person_w // 2,
            shoulder_y=int(person_h * 0.20),
            waist_y=int(person_h * 0.52),
            torso_w=int(person_w * 0.50),
            hip_cx=person_w // 2,
            hip_w=int(person_w * 0.46),
            hem_y=int(person_h * 0.88),
            foot_y=int(person_h * 0.96),
        ),
        warnings,
    )


def _target_box_for_category(
    metrics: _PersonPlacementMetrics,
    canonical_category: str,
) -> tuple[int, int, int, int, float]:
    """Return `(cx, y_top, max_w, max_h, opacity)` for a canonical category."""
    upper_h = max(24, metrics.waist_y - metrics.shoulder_y)
    lower_h = max(24, metrics.hem_y - metrics.waist_y)

    if canonical_category == "jacket":
        return (
            metrics.torso_cx,
            max(0, metrics.shoulder_y - int(upper_h * 0.06)),
            min(metrics.person_w, max(16, int(round(metrics.torso_w * 1.06)))),
            min(metrics.person_h, max(24, int(round(upper_h * 1.12)))),
            0.92,
        )
    if canonical_category in {"shirt", "t-shirt"}:
        return (
            metrics.torso_cx,
            metrics.shoulder_y,
            min(metrics.person_w, max(16, int(round(metrics.torso_w * 0.96)))),
            min(metrics.person_h, max(24, int(round(upper_h * 1.05)))),
            0.92,
        )
    if canonical_category in {"jeans", "trousers"}:
        return (
            metrics.hip_cx,
            metrics.waist_y,
            min(metrics.person_w, max(16, int(round(metrics.hip_w * 1.00)))),
            min(metrics.person_h, max(24, lower_h)),
            0.92,
        )
    if canonical_category == "skirt":
        return (
            metrics.hip_cx,
            metrics.waist_y,
            min(metrics.person_w, max(16, int(round(metrics.hip_w * 1.06)))),
            min(metrics.person_h, max(24, int(round(lower_h * 0.65)))),
            0.92,
        )
    if canonical_category == "dress":
        full_h = max(32, metrics.hem_y - metrics.shoulder_y)
        return (
            (metrics.torso_cx + metrics.hip_cx) // 2,
            metrics.shoulder_y,
            min(metrics.person_w, max(16, int(round(max(metrics.torso_w, metrics.hip_w) * 1.02)))),
            min(metrics.person_h, full_h),
            0.92,
        )
    # "shoes": conservative foot-zone preview.
    foot_h = max(16, min(int(metrics.person_h * 0.18), max(20, metrics.foot_y - metrics.hem_y + int(metrics.person_h * 0.08))))
    y_top = max(0, min(metrics.person_h - foot_h, metrics.foot_y - foot_h))
    return (
        metrics.hip_cx,
        y_top,
        min(metrics.person_w, max(16, int(round(metrics.hip_w * 0.72)))),
        foot_h,
        0.88,
    )


def _composite_garment_onto_canvas(
    canvas_rgb: np.ndarray,
    garment_rgba: np.ndarray,
    *,
    metrics: _PersonPlacementMetrics,
    canonical_category: str,
) -> tuple[int, int, int, int]:
    """
    Resize `garment_rgba` preserving its foreground aspect ratio and alpha-blend
    onto `canvas_rgb` within the estimated body region. Returns `(x0, y0, x1, y1)`.
    """
    person_h, person_w, _ = canvas_rgb.shape
    gh, gw, _ = garment_rgba.shape
    if gh <= 0 or gw <= 0:
        return (0, 0, 0, 0)

    cx, y_top, max_w, max_h, opacity = _target_box_for_category(metrics, canonical_category)
    scale = min(max(1, max_w) / float(gw), max(1, max_h) / float(gh))
    target_w = max(1, min(person_w, int(round(gw * scale))))
    target_h = max(1, min(person_h, int(round(gh * scale))))

    interp = cv2.INTER_AREA if (target_w < gw or target_h < gh) else cv2.INTER_LINEAR
    resized = cv2.resize(garment_rgba, (target_w, target_h), interpolation=interp)

    x0 = max(0, min(person_w - target_w, cx - target_w // 2))
    y0 = max(0, min(person_h - target_h, y_top))
    x1 = x0 + target_w
    y1 = y0 + target_h

    alpha = (resized[:, :, 3:4].astype(np.float32) / 255.0) * opacity
    roi = canvas_rgb[y0:y1, x0:x1, :].astype(np.float32)
    fg = resized[:, :, :3].astype(np.float32)
    blended = fg * alpha + roi * (1.0 - alpha)
    canvas_rgb[y0:y1, x0:x1, :] = np.clip(blended, 0, 255).astype(np.uint8)
    return (x0, y0, x1, y1)


class PoseCompositeTryOnEngine:
    """
    Lightweight local CPU engine performing silhouette estimation, foreground
    garment segmentation, category-aware scaling, and alpha-blended 2D fitting.
    Never executes network requests or generative neural weights.
    """

    @property
    def engine_name(self) -> str:
        return "pose_composite"

    @property
    def is_generative(self) -> bool:
        return False

    def warmup(self) -> None:
        """Verify lightweight runtime libraries are importable."""
        _ = (np.__version__, cv2.__version__)

    def infer(self, request: TryOnRequest) -> TryOnResult:
        started = time.perf_counter()

        normalized_categories: list[str] = []
        warnings: list[str] = [NON_GENERATIVE_WARNING]
        for idx in range(len(request.garment_images_bytes)):
            raw_cat = (
                request.garment_categories[idx]
                if idx < len(request.garment_categories)
                else None
            )
            canonical_cat, defaulted = normalize_try_on_category(raw_cat)
            if defaulted:
                warnings.append(
                    "No garment category specified; defaulted placement to upper-body shirt region."
                )
            normalized_categories.append(canonical_cat)

        person_prep = preprocess_image_bytes(
            request.person_image_bytes,
            max_dimension=request.max_image_dimension,
            preserve_alpha=False,
        )
        garment_preps = [
            preprocess_image_bytes(
                raw_bytes,
                max_dimension=request.max_image_dimension,
                preserve_alpha=True,
            )
            for raw_bytes in request.garment_images_bytes
        ]

        to_close: list[Image.Image] = [person_prep.image, *(g.image for g in garment_preps)]
        canvas_arr: np.ndarray | None = None
        output_img: Image.Image | None = None
        try:
            with managed_images(to_close):
                metrics, person_warnings = _estimate_person_body_region(person_prep.image)
                warnings.extend(person_warnings)

                canvas_arr = np.asarray(person_prep.image, dtype=np.uint8).copy()
                for idx, garment in enumerate(garment_preps):
                    canonical_cat = normalized_categories[idx]
                    if canonical_cat == "accessories":
                        warnings.append(
                            "Category 'accessories' covers diverse item types (eyewear, bags, hats, belts) "
                            "that cannot be reliably positioned in 2D without item-level keypoint detection; "
                            "returned person image without misleading overlay."
                        )
                        continue
                    if canonical_cat == "shoes":
                        warnings.append(
                            "Category 'shoes' placement in 2D is approximate because foot keypoints and "
                            "perspective depth are not estimated."
                        )

                    garment_rgba, garment_warnings = _extract_garment_rgba(garment.image)
                    warnings.extend(garment_warnings)
                    _composite_garment_onto_canvas(
                        canvas_arr,
                        garment_rgba,
                        metrics=metrics,
                        canonical_category=canonical_cat,
                    )
                    del garment_rgba

                out_h, out_w, _ = canvas_arr.shape
                output_img = Image.fromarray(canvas_arr, mode="RGB")
                output_bytes, mime_type = encode_clean_image(
                    output_img,
                    output_format=request.output_format,
                )
        except (TryOnInvalidImageError, TryOnUnsupportedCategoryError):
            raise
        except Exception as exc:
            raise TryOnInferenceError(
                f"Local try-on preview generation failed: {type(exc).__name__}"
            ) from exc
        finally:
            if output_img is not None:
                output_img.close()
            canvas_arr = None
            gc.collect()

        elapsed_ms = (time.perf_counter() - started) * 1000.0
        if person_prep.was_resized or any(g.was_resized for g in garment_preps):
            warnings.append(
                f"Inputs scaled proportionally to fit max dimension {request.max_image_dimension}px."
            )

        deduped_warnings = tuple(dict.fromkeys(warnings))
        return TryOnResult(
            image_bytes=output_bytes,
            mime_type=mime_type,
            engine_name=self.engine_name,
            processing_duration_ms=elapsed_ms,
            warnings=deduped_warnings,
            is_generative=self.is_generative,
            width=out_w,
            height=out_h,
        )
