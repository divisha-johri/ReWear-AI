"""Comprehensive pytest suite for Member 3's vision, color, and similarity pipeline."""

from __future__ import annotations

import io
import json
import math
import re
import sys
from pathlib import Path
from typing import Any
from unittest.mock import patch

import numpy as np
import pytest
import torch
import torch.nn as nn
from PIL import Image

PROJECT_ROOT = Path(__file__).resolve().parents[1]
BACKEND_DIR = PROJECT_ROOT / "backend"
if str(PROJECT_ROOT) not in sys.path:
    sys.path.insert(0, str(PROJECT_ROOT))
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from app.schemas.clothing_item import ClothingItemCreateRequest  # noqa: E402
from app.schemas.purchase_check import PurchaseCheckBase  # noqa: E402
from ml.classifier import GarmentClassifier  # noqa: E402
from ml.color_extractor import extract_dominant_colors  # noqa: E402
from ml.config import (  # noqa: E402
    BASIC_COLORS_RGB,
    CONFIDENCE_THRESHOLD,
    MVP_CATEGORIES,
    SIMILARITY_THRESHOLD,
    UNCERTAINTY_THRESHOLD,
)
from ml.similarity import WardrobeSimilarityEngine, cosine_similarity  # noqa: E402
from ml.vision_service import (  # noqa: E402
    analyze_wardrobe_item,
    evaluate_purchase_candidate,
)

WEIGHTS_DIR = PROJECT_ROOT / "ml" / "weights"


def _make_rgb_image(
    rgb: tuple[int, int, int],
    *,
    size: tuple[int, int] = (200, 200),
    border_rgb: tuple[int, int, int] | None = None,
) -> Image.Image:
    """Create a synthetic RGB PIL image, optionally with a distinct outer border."""
    img = Image.new("RGB", size, border_rgb if border_rgb is not None else rgb)
    if border_rgb is not None:
        w, h = size
        center = Image.new("RGB", (w // 2, h // 2), rgb)
        img.paste(center, (w // 4, h // 4))
    return img


def _image_to_jpeg_bytes(img: Image.Image) -> bytes:
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=95)
    return buf.getvalue()


class _FixedLogitModel(nn.Module):
    """Deterministic stub model returning preset logits for threshold boundary tests."""

    def __init__(self, logits: list[float]) -> None:
        super().__init__()
        self._logits = torch.tensor([logits], dtype=torch.float32)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self._logits.repeat(x.shape[0], 1).to(x.device)


# ---------------------------------------------------------------------------
# 1. ml/config.py tests
# ---------------------------------------------------------------------------


def test_config_locked_categories_and_thresholds() -> None:
    assert MVP_CATEGORIES == [
        "shirt",
        "T-shirt",
        "jeans",
        "trousers",
        "dress",
        "skirt",
        "jacket",
        "shoes",
        "accessories",
    ]
    assert len(MVP_CATEGORIES) == 9
    assert UNCERTAINTY_THRESHOLD == pytest.approx(0.40)
    assert CONFIDENCE_THRESHOLD == pytest.approx(UNCERTAINTY_THRESHOLD)
    assert SIMILARITY_THRESHOLD == pytest.approx(0.82)
    assert len(BASIC_COLORS_RGB) >= 10

    for name, rgb in BASIC_COLORS_RGB.items():
        assert isinstance(name, str) and 1 <= len(name) <= 50
        assert len(rgb) == 3
        assert all(isinstance(c, int) and 0 <= c <= 255 for c in rgb)


# ---------------------------------------------------------------------------
# 2. ml/color_extractor.py tests
# ---------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("rgb", "expected_name", "expected_hex"),
    [
        ((196, 38, 46), "red", "#C4262E"),
        ((26, 42, 82), "navy", "#1A2A52"),
        ((46, 125, 68), "green", "#2E7D44"),
        ((245, 245, 245), "white", "#F5F5F5"),
    ],
)
def test_color_extractor_dominant_colors_and_hex(
    tmp_path: Path,
    rgb: tuple[int, int, int],
    expected_name: str,
    expected_hex: str,
) -> None:
    # Bright contrasting border verifies the center 50% crop ignores background clutter.
    img = _make_rgb_image(rgb, size=(200, 200), border_rgb=(232, 198, 48))
    img_path = tmp_path / f"{expected_name}.png"
    img.save(img_path)

    result = extract_dominant_colors(str(img_path), k=3)
    assert result["primary_color"] == expected_name
    assert result["color_palette_names"] == [expected_name]
    assert result["dominant_hex_codes"] == [expected_hex]


def test_color_extractor_multicolor_palette(tmp_path: Path) -> None:
    # Center crop (50:150, 50:150) has 60% navy, 25% white, 15% red.
    img = Image.new("RGB", (200, 200), (232, 198, 48))
    img.paste(Image.new("RGB", (100, 60), (26, 42, 82)), (50, 50))
    img.paste(Image.new("RGB", (100, 25), (245, 245, 245)), (50, 110))
    img.paste(Image.new("RGB", (100, 15), (196, 38, 46)), (50, 135))
    img_path = tmp_path / "striped.png"
    img.save(img_path)

    result = extract_dominant_colors(str(img_path), k=3)
    assert result["primary_color"] == "navy"
    assert result["color_palette_names"] == ["navy", "white", "red"]
    assert len(result["dominant_hex_codes"]) == 3
    for hex_code in result["dominant_hex_codes"]:
        assert re.fullmatch(r"#[0-9A-F]{6}", hex_code)


def test_color_extractor_missing_file_raises() -> None:
    with pytest.raises(ValueError, match="Could not read image"):
        extract_dominant_colors("non_existent_garment_image_12345.jpg")


# ---------------------------------------------------------------------------
# 3. ml/classifier.py tests
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("backbone", ["mobilenet_v3_large", "resnet50"])
def test_classifier_trained_weights_output_and_uncertain_fallback(backbone: str) -> None:
    checkpoint_path = WEIGHTS_DIR / f"{backbone}.pth"
    if not checkpoint_path.is_file():
        pytest.skip(f"Trained checkpoint not found locally: {checkpoint_path}")

    classifier = GarmentClassifier(
        backbone=backbone,
        checkpoint_path=checkpoint_path,
        pretrained=False,
    )
    assert classifier.has_trained_head is True

    # Uniform synthetic input should yield low confidence (< 0.40) -> "uncertain".
    sample_img = _make_rgb_image((120, 120, 120), size=(224, 224))
    result = classifier.predict(sample_img, top_k=3)

    assert result["backbone"] == backbone
    assert result["has_trained_head"] is True
    assert result["threshold"] == pytest.approx(UNCERTAINTY_THRESHOLD)
    assert result["predicted_category"] in MVP_CATEGORIES
    assert result["category"] in set(MVP_CATEGORIES) | {"uncertain"}
    assert 0.0 <= result["confidence"] <= 1.0
    assert len(result["top_predictions"]) == 3

    top_confs = [entry["confidence"] for entry in result["top_predictions"]]
    assert top_confs == sorted(top_confs, reverse=True)
    for entry in result["top_predictions"]:
        assert entry["category"] in MVP_CATEGORIES

    if result["confidence"] < UNCERTAINTY_THRESHOLD:
        assert result["is_uncertain"] is True
        assert result["category"] == "uncertain"
    else:
        assert result["is_uncertain"] is False
        assert result["category"] == result["predicted_category"]


def test_classifier_uncertainty_threshold_boundary() -> None:
    classifier = GarmentClassifier(backbone="mobilenet_v3_large", pretrained=False)
    sample_img = _make_rgb_image((30, 60, 120), size=(224, 224))

    # Flat logits -> softmax = 1/9 (~0.1111 < 0.40) -> must fall back to "uncertain".
    classifier.model = _FixedLogitModel([0.0] * len(MVP_CATEGORIES))
    low_conf = classifier.predict(sample_img)
    assert low_conf["confidence"] < UNCERTAINTY_THRESHOLD
    assert low_conf["is_uncertain"] is True
    assert low_conf["category"] == "uncertain"

    # Tight boundary just below threshold (~0.38 < 0.40) -> still "uncertain".
    below_logits = [0.0] * len(MVP_CATEGORIES)
    below_logits[2] = math.log(8 * 0.38 / 0.62)
    classifier.model = _FixedLogitModel(below_logits)
    below_conf = classifier.predict(sample_img)
    assert below_conf["confidence"] == pytest.approx(0.38, abs=1e-3)
    assert below_conf["is_uncertain"] is True
    assert below_conf["category"] == "uncertain"

    # Tight boundary just above threshold (~0.42 >= 0.40) on "jeans" -> must return "jeans".
    above_logits = [0.0] * len(MVP_CATEGORIES)
    above_logits[2] = math.log(8 * 0.42 / 0.58)
    classifier.model = _FixedLogitModel(above_logits)
    high_conf = classifier.predict(sample_img)
    assert high_conf["confidence"] >= UNCERTAINTY_THRESHOLD
    assert high_conf["is_uncertain"] is False
    assert high_conf["category"] == "jeans"
    assert high_conf["predicted_category"] == "jeans"


def test_classifier_invalid_backbone_raises() -> None:
    with pytest.raises(ValueError, match="Unsupported backbone"):
        GarmentClassifier(backbone="vgg16", pretrained=False)


def test_classifier_rejects_mismatched_and_corrupt_checkpoints_and_similarity_flags(
    tmp_path: Path,
) -> None:
    from ml.similarity import has_cached_resnet50_weights

    # 1. Empty / corrupt checkpoint rejected without leaving has_trained_head=True
    empty_ckpt = tmp_path / "empty.pth"
    empty_ckpt.write_bytes(b"")
    with pytest.raises(ValueError, match="empty"):
        GarmentClassifier(backbone="resnet50", checkpoint_path=empty_ckpt, pretrained=False)

    corrupt_ckpt = tmp_path / "corrupt.pth"
    corrupt_ckpt.write_bytes(b"not-a-valid-pytorch-checkpoint")
    with pytest.raises(Exception):
        GarmentClassifier(backbone="resnet50", checkpoint_path=corrupt_ckpt, pretrained=False)

    # 2. Category mismatch inside dict checkpoint rejected
    bad_cats_ckpt = tmp_path / "bad_cats.pth"
    torch.save(
        {
            "backbone": "resnet50",
            "categories": ["shirt", "jeans"],
            "state_dict": {"fc.weight": torch.zeros(2, 2048)},
        },
        bad_cats_ckpt,
    )
    with pytest.raises(ValueError, match="categories mismatch"):
        GarmentClassifier(backbone="resnet50", checkpoint_path=bad_cats_ckpt, pretrained=False)

    # 3. Backbone mismatch inside dict checkpoint rejected (even when renamed on disk)
    mnv3_ckpt = WEIGHTS_DIR / "mobilenet_v3_large.pth"
    if mnv3_ckpt.is_file():
        with pytest.raises(ValueError, match="backbone mismatch"):
            GarmentClassifier(backbone="resnet50", checkpoint_path=mnv3_ckpt, pretrained=False)

    # 4. Similarity engine distinguishes pretrained vs untrained weights accurately
    untrained_sim = WardrobeSimilarityEngine(pretrained=False)
    assert untrained_sim.has_pretrained_weights is False
    if has_cached_resnet50_weights():
        pretrained_sim = WardrobeSimilarityEngine(pretrained=True)
        assert pretrained_sim.has_pretrained_weights is True


# ---------------------------------------------------------------------------
# 4. ml/similarity.py tests
# ---------------------------------------------------------------------------


def test_cosine_similarity_math_and_validation() -> None:
    assert cosine_similarity([1.0, 0.0, 0.0], [1.0, 0.0, 0.0]) == pytest.approx(1.0)
    assert cosine_similarity([1.0, 0.0, 0.0], [0.0, 1.0, 0.0]) == pytest.approx(0.0)
    assert cosine_similarity([1.0, 0.0], [-1.0, 0.0]) == pytest.approx(0.0)
    assert cosine_similarity([0.0, 0.0], [1.0, 0.0]) == pytest.approx(0.0)

    with pytest.raises(ValueError, match="Incompatible embedding shapes"):
        cosine_similarity([1.0, 0.0], [1.0, 0.0, 0.0])


def test_similarity_engine_redundancy_flagging() -> None:
    engine = WardrobeSimilarityEngine(pretrained=True)
    img = _make_rgb_image((46, 98, 184), size=(224, 224))
    emb = np.asarray(engine.extract_embedding(img), dtype=np.float32)

    assert emb.shape == (2048,)
    assert float(np.linalg.norm(emb)) == pytest.approx(1.0, abs=1e-4)

    # Construct orthogonal unit vector to blend exact target cosine similarities:
    # cos(theta) = 0.85 (>= 0.82 redundant) and cos(theta) = 0.75 (< 0.82 unique).
    ortho = np.zeros_like(emb)
    ortho[0 if abs(emb[0]) < 0.5 else 1] = 1.0
    ortho = ortho - float(np.dot(ortho, emb)) * emb
    ortho = ortho / float(np.linalg.norm(ortho))

    near_dup = 0.85 * emb + math.sqrt(1.0 - 0.85**2) * ortho
    distinct = 0.75 * emb + math.sqrt(1.0 - 0.75**2) * ortho

    redundant_check = engine.check_purchase_redundancy(
        image=None,
        wardrobe_embeddings={
            "wardrobe-dup": near_dup.tolist(),
            "wardrobe-other": distinct.tolist(),
        },
        item_name="Blue Jacket",
        category="jacket",
        color="blue",
        query_embedding=emb.tolist(),
    )
    assert redundant_check["verdict"] == "redundant"
    assert redundant_check["redundancy_score"] >= SIMILARITY_THRESHOLD
    assert redundant_check["matching_item_ids"] == ["wardrobe-dup"]

    unique_check = engine.check_purchase_redundancy(
        image=None,
        wardrobe_embeddings={"wardrobe-other": distinct.tolist()},
        item_name="Blue Jacket",
        category="jacket",
        color="blue",
        query_embedding=emb.tolist(),
    )
    assert unique_check["verdict"] == "unique"
    assert unique_check["redundancy_score"] < SIMILARITY_THRESHOLD
    assert unique_check["matching_item_ids"] == []


# ---------------------------------------------------------------------------
# 5. ml/vision_service.py FastAPI schema compatibility tests
# ---------------------------------------------------------------------------


def test_vision_service_end_to_end_fastapi_schema_compatibility() -> None:
    ckpt_path = str(WEIGHTS_DIR / "mobilenet_v3_large.pth")
    use_ckpt = ckpt_path if Path(ckpt_path).is_file() else None

    raw_bytes = _image_to_jpeg_bytes(_make_rgb_image((26, 42, 82), size=(224, 224)))

    wardrobe_analysis = analyze_wardrobe_item(
        raw_bytes,
        backbone="mobilenet_v3_large",
        checkpoint_path=use_ckpt,
        pretrained=use_ckpt is None,
    )
    assert wardrobe_analysis["color"] == "navy"
    assert wardrobe_analysis["category"] in set(MVP_CATEGORIES) | {"uncertain"}
    assert len(wardrobe_analysis["embedding"]) == 2048

    clothing_payload = ClothingItemCreateRequest(
        name="Navy Garment",
        category=wardrobe_analysis["category"],
        color=wardrobe_analysis["color"],
        attributes={
            "confidence": wardrobe_analysis["confidence"],
            "is_uncertain": wardrobe_analysis["is_uncertain"],
            "color_palette_names": wardrobe_analysis["color_palette_names"],
            "dominant_hex_codes": wardrobe_analysis["dominant_hex_codes"],
        },
    )
    assert clothing_payload.color == "navy"
    assert clothing_payload.category == wardrobe_analysis["category"]

    # Redundant purchase check using the item's own embedding in wardrobe.
    redundant_eval = evaluate_purchase_candidate(
        raw_bytes,
        wardrobe_embeddings={"existing-item-1": wardrobe_analysis["embedding"]},
        item_name="Prospective Navy Jacket",
        brand="ReWear",
        price=79.99,
        backbone="mobilenet_v3_large",
        checkpoint_path=use_ckpt,
        pretrained=use_ckpt is None,
    )
    validated_redundant = PurchaseCheckBase(**redundant_eval["purchase_check"])
    assert validated_redundant.verdict == "redundant"
    assert validated_redundant.redundancy_score == pytest.approx(1.0, abs=1e-4)
    assert validated_redundant.matching_item_ids == ["existing-item-1"]
    assert validated_redundant.color == "navy"

    # Unique purchase check against empty wardrobe.
    unique_eval = evaluate_purchase_candidate(
        raw_bytes,
        wardrobe_embeddings={},
        item_name="Prospective Navy Jacket",
        backbone="mobilenet_v3_large",
        checkpoint_path=use_ckpt,
        pretrained=use_ckpt is None,
    )
    validated_unique = PurchaseCheckBase(**unique_eval["purchase_check"])
    assert validated_unique.verdict == "unique"
    assert validated_unique.redundancy_score == pytest.approx(0.0)
    assert validated_unique.matching_item_ids == []


# ---------------------------------------------------------------------------
# 6. Recommender gender, occasion, None guards & compatibility calibration
# ---------------------------------------------------------------------------


def test_gender_filtering_occasion_scoring_and_none_guards() -> None:
    from ml.recommender.candidate_gen import generate_candidate_outfits
    from ml.recommender.scorer import score_candidates
    from ml.service import recommend_outfits_from_records, score_purchase_compatibility

    wardrobe = [
        {"id": "shirt-1", "name": "Oxford Shirt", "category": "shirt", "color": "white", "season": "all_season", "attributes": {"occasions": None}},
        {"id": "jeans-1", "name": "Slim Jeans", "category": "jeans", "color": "blue", "season": "all_season", "attributes": None},
        {"id": "dress-1", "name": "Floral Dress", "category": "dress", "color": "red", "season": "summer", "attributes": {"occasions": ["party", "date"]}},
        {"id": "skirt-1", "name": "Pleated Skirt", "category": "skirt", "color": "beige", "season": "summer"},
    ]

    male_recs = recommend_outfits_from_records(
        wardrobe,
        [],
        user={"id": "u1", "style_preferences": {"preferred_colors": None}},
        occasion="college",
        weather_condition="cold",
        gender_preference="male",
        top_k=5,
    )
    assert len(male_recs) >= 1
    for rec in male_recs:
        rec_ids = set(rec["item_ids"])
        assert "dress-1" not in rec_ids
        assert "skirt-1" not in rec_ids

    # None guards inside score_candidates should never raise TypeError
    cands = generate_candidate_outfits(wardrobe[:2])
    scored = score_candidates(
        cands,
        occasion="ethnic",
        weather_condition="hot",
        user={"style_preferences": {"preferred_colors": None}},
        wear_logs=None,
    )
    assert len(scored) == len(cands)
    assert all(0.0 <= s["score"] <= 1.0 for s in scored)

    # Zero-wear purchase check score does not inflate to 1.0 artificially
    compat = score_purchase_compatibility(
        {"id": "cand", "name": "White Tee", "category": "T-shirt", "color": "white", "season": "summer"},
        wardrobe[:2],
        wear_logs=[],
        occasion="college",
        weather_condition="hot",
    )
    assert 0.0 < compat["compatibility_score"] < 1.0
    assert compat["top_matching_outfits"][0]["weights"]["U"] == pytest.approx(0.0)


# ---------------------------------------------------------------------------
# 7. Dataset recovery, manifest path safety, validation & eval protection
# ---------------------------------------------------------------------------


def _build_synthetic_9class_dataset(
    root: Path,
    *,
    per_category_counts: tuple[int, int, int] = (2, 1, 1),
) -> tuple[Path, dict[str, Any]]:
    """Create a minimal 9-category JPEG dataset with split manifest JSON."""
    img_bytes = _image_to_jpeg_bytes(_make_rgb_image((40, 80, 120), size=(8, 8)))
    splits: dict[str, list[dict[str, Any]]] = {"train": [], "val": [], "test": []}
    split_names = ("train", "val", "test")

    for label, cat in enumerate(MVP_CATEGORIES):
        cat_dir = root / cat
        cat_dir.mkdir(parents=True, exist_ok=True)
        for split_name, count in zip(split_names, per_category_counts):
            for idx in range(count):
                fname = f"sample_{split_name}_{idx}.jpg"
                (cat_dir / fname).write_bytes(img_bytes)
                splits[split_name].append(
                    {
                        "path": f"tmp_garment_data\\{cat}\\{fname}",
                        "label": label,
                        "category": cat,
                    }
                )

    manifest = {
        "categories": list(MVP_CATEGORIES),
        "seed": 42,
        "splits": splits,
    }
    return root, manifest


def test_manifest_handles_windows_and_posix_paths_and_external_data_dir(tmp_path: Path) -> None:
    from ml.train import load_dataset_splits

    ext_root, manifest = _build_synthetic_9class_dataset(tmp_path / "external_garment_copy")
    # Mix Windows (\) and POSIX (/) paths in the manifest while keeping it read-only.
    manifest["splits"]["val"][0]["path"] = manifest["splits"]["val"][0]["path"].replace("\\", "/")
    manifest_file = tmp_path / "mixed_manifest.json"
    original_text = json.dumps(manifest, indent=2)
    manifest_file.write_text(original_text, encoding="utf-8")

    splits = load_dataset_splits(
        ext_root,
        split_manifest_path=manifest_file,
        validate=True,
        check_images=True,
    )
    assert len(splits["train"]) == 18
    assert len(splits["val"]) == 9
    assert len(splits["test"]) == 9
    for entries in splits.values():
        for path_str, _label in entries:
            resolved = Path(path_str)
            assert resolved.is_file()
            resolved.resolve().relative_to(ext_root.resolve())

    # Existing manifest file is never rewritten or normalized on disk.
    assert manifest_file.read_text(encoding="utf-8") == original_text

    # Newly generated manifests must always write POSIX '/' separators.
    fresh_manifest = tmp_path / "generated_manifest.json"
    auto_root, _ = _build_synthetic_9class_dataset(
        tmp_path / "fresh_root",
        per_category_counts=(3, 2, 2),
    )
    load_dataset_splits(auto_root, split_manifest_path=fresh_manifest)
    written = json.loads(fresh_manifest.read_text(encoding="utf-8"))
    for entries in written["splits"].values():
        for entry in entries:
            assert "\\" not in entry["path"]
            assert "/" in entry["path"]


@pytest.mark.parametrize(
    "unsafe_path",
    [
        "/etc/passwd.jpg",
        "\\Windows\\System32\\bad.jpg",
        "C:\\garments\\shirt\\a.jpg",
        "C:shirt\\a.jpg",
        "\\\\server\\share\\shirt\\a.jpg",
        "//server/share/shirt/a.jpg",
        "tmp_garment_data\\..\\outside.jpg",
        "shirt/../../outside.jpg",
        "shirt\\a.jpg\x00.png",
        "",
    ],
)
def test_manifest_rejects_unsafe_paths_and_symlink_escape(
    tmp_path: Path,
    unsafe_path: str,
) -> None:
    from ml.train import resolve_manifest_sample_path

    data_root = tmp_path / "dataset"
    data_root.mkdir()
    with pytest.raises(ValueError):
        resolve_manifest_sample_path(unsafe_path, data_root)

    outside_file = tmp_path / "secret.jpg"
    outside_file.write_bytes(_image_to_jpeg_bytes(_make_rgb_image((10, 20, 30), size=(8, 8))))
    shirt_dir = data_root / "shirt"
    shirt_dir.mkdir()
    escape_link = shirt_dir / "escape.jpg"
    escape_link.symlink_to(outside_file)
    with pytest.raises(ValueError, match="escapes dataset root"):
        resolve_manifest_sample_path("tmp_garment_data\\shirt\\escape.jpg", data_root)


def test_dataset_validation_catches_corrupt_missing_duplicates_labels_and_classes(
    tmp_path: Path,
) -> None:
    from ml.train import load_dataset_splits

    # 1. Missing file
    root1, m1 = _build_synthetic_9class_dataset(tmp_path / "ds_missing")
    missing_rel = m1["splits"]["test"][0]["path"].replace("\\", "/").split("/", 1)[1]
    (root1 / missing_rel).unlink()
    mf1 = tmp_path / "m_missing.json"
    mf1.write_text(json.dumps(m1), encoding="utf-8")
    with pytest.raises(ValueError, match="Missing image file"):
        load_dataset_splits(root1, split_manifest_path=mf1)

    # 2. Zero-byte image
    root2, m2 = _build_synthetic_9class_dataset(tmp_path / "ds_zerobyte")
    zero_rel = m2["splits"]["val"][0]["path"].replace("\\", "/").split("/", 1)[1]
    (root2 / zero_rel).write_bytes(b"")
    mf2 = tmp_path / "m_zerobyte.json"
    mf2.write_text(json.dumps(m2), encoding="utf-8")
    with pytest.raises(ValueError, match="Zero-byte"):
        load_dataset_splits(root2, split_manifest_path=mf2)

    # 3. Corrupt non-image payload
    root3, m3 = _build_synthetic_9class_dataset(tmp_path / "ds_corrupt")
    corrupt_rel = m3["splits"]["train"][0]["path"].replace("\\", "/").split("/", 1)[1]
    (root3 / corrupt_rel).write_bytes(b"not-a-valid-jpeg-stream")
    mf3 = tmp_path / "m_corrupt.json"
    mf3.write_text(json.dumps(m3), encoding="utf-8")
    with pytest.raises(ValueError, match="corrupt image"):
        load_dataset_splits(root3, split_manifest_path=mf3)

    # 4. Out-of-range label and category mismatch
    root4, m4 = _build_synthetic_9class_dataset(tmp_path / "ds_badlabel")
    m4["splits"]["train"][0]["label"] = 99
    mf4 = tmp_path / "m_badlabel.json"
    mf4.write_text(json.dumps(m4), encoding="utf-8")
    with pytest.raises(ValueError, match="Out-of-range label"):
        load_dataset_splits(root4, split_manifest_path=mf4)

    root4b, m4b = _build_synthetic_9class_dataset(tmp_path / "ds_mismatch")
    m4b["splits"]["train"][0]["category"] = "accessories"
    mf4b = tmp_path / "m_mismatch.json"
    mf4b.write_text(json.dumps(m4b), encoding="utf-8")
    with pytest.raises(ValueError, match="Category/label mismatch"):
        load_dataset_splits(root4b, split_manifest_path=mf4b)

    # 5. Duplicate path within a split and across splits
    root5, m5 = _build_synthetic_9class_dataset(tmp_path / "ds_dup")
    m5["splits"]["train"][1] = dict(m5["splits"]["train"][0])
    mf5 = tmp_path / "m_dup_within.json"
    mf5.write_text(json.dumps(m5), encoding="utf-8")
    with pytest.raises(ValueError, match="Duplicate image path inside split"):
        load_dataset_splits(root5, split_manifest_path=mf5)

    root6, m6 = _build_synthetic_9class_dataset(tmp_path / "ds_dup_cross")
    m6["splits"]["val"][0] = dict(m6["splits"]["train"][0])
    mf6 = tmp_path / "m_dup_cross.json"
    mf6.write_text(json.dumps(m6), encoding="utf-8")
    with pytest.raises(ValueError, match="shared across splits"):
        load_dataset_splits(root6, split_manifest_path=mf6)

    # 6. Missing class in a split
    root7, m7 = _build_synthetic_9class_dataset(tmp_path / "ds_missing_class")
    m7["splits"]["test"] = [
        entry for entry in m7["splits"]["test"] if entry["category"] != "skirt"
    ]
    mf7 = tmp_path / "m_missing_class.json"
    mf7.write_text(json.dumps(m7), encoding="utf-8")
    with pytest.raises(ValueError, match="0 samples for required categories"):
        load_dataset_splits(root7, split_manifest_path=mf7)


def test_strict_manifest_canonical_parity_validate_only_and_eval_protection(
    tmp_path: Path,
) -> None:
    import copy

    from ml.evaluate import (
        DEFAULT_RESULTS_PATH,
        HISTORICAL_EXPERIMENT1_RESULTS_PATH,
        evaluate_all,
    )
    from ml.train import (
        ORIGINAL_MANIFEST_SPLIT_TOTALS,
        ORIGINAL_MANIFEST_TOTAL,
        load_dataset_splits,
        main as train_main,
        resolve_manifest_sample_path,
    )

    canonical_mf_path = PROJECT_ROOT / "ml" / "split_manifest.json"
    before_bytes = canonical_mf_path.read_bytes()
    canonical_manifest = json.loads(before_bytes.decode("utf-8"))
    assert canonical_manifest["categories"] == MVP_CATEGORIES
    assert {k: len(v) for k, v in canonical_manifest["splits"].items()} == ORIGINAL_MANIFEST_SPLIT_TOTALS
    assert sum(len(v) for v in canonical_manifest["splits"].values()) == ORIGINAL_MANIFEST_TOTAL

    # External --data-dir missing subfolder resolves cleanly without spurious tmp_garment_data segment
    empty_ext_root = tmp_path / "ext_missing_root"
    empty_ext_root.mkdir()
    assert (
        resolve_manifest_sample_path("tmp_garment_data\\skirt\\missing.jpg", empty_ext_root)
        == empty_ext_root / "skirt" / "missing.jpg"
    )

    # Small replacement dataset passes non-strict validation but fails --strict-manifest
    small_root, small_manifest = _build_synthetic_9class_dataset(tmp_path / "small_ds")
    small_mf = tmp_path / "small_manifest.json"
    small_mf.write_text(json.dumps(small_manifest), encoding="utf-8")
    non_strict = load_dataset_splits(small_root, split_manifest_path=small_mf, strict_manifest=False)
    assert len(non_strict["train"]) == 18
    with pytest.raises(ValueError, match="Strict manifest check failed"):
        load_dataset_splits(small_root, split_manifest_path=small_mf, strict_manifest=True)

    # Stage synthetic JPEGs under an external folder matching all 1,350 canonical paths
    img_bytes = _image_to_jpeg_bytes(_make_rgb_image((30, 60, 90), size=(8, 8)))
    recovered_root = tmp_path / "external_recovered_garments"
    for cat in MVP_CATEGORIES:
        (recovered_root / cat).mkdir(parents=True, exist_ok=True)
    for entries in canonical_manifest["splits"].values():
        for entry in entries:
            target = resolve_manifest_sample_path(entry["path"], recovered_root)
            target.write_bytes(img_bytes)

    # 1. Real canonical ml/split_manifest.json passes strict validation untouched
    loaded_canonical = load_dataset_splits(
        recovered_root,
        split_manifest_path=canonical_mf_path,
        strict_manifest=True,
        check_images=True,
    )
    assert {k: len(v) for k, v in loaded_canonical.items()} == ORIGINAL_MANIFEST_SPLIT_TOTALS
    assert canonical_mf_path.read_bytes() == before_bytes

    # 2. POSIX '/' normalization of the exact same canonical paths also passes strict validation
    posix_manifest = copy.deepcopy(canonical_manifest)
    for entries in posix_manifest["splits"].values():
        for entry in entries:
            entry["path"] = entry["path"].replace("\\", "/")
    posix_mf = tmp_path / "canonical_posix.json"
    posix_mf.write_text(json.dumps(posix_manifest), encoding="utf-8")
    loaded_posix = load_dataset_splits(
        recovered_root,
        split_manifest_path=posix_mf,
        strict_manifest=True,
        check_images=False,
    )
    assert {k: len(v) for k, v in loaded_posix.items()} == ORIGINAL_MANIFEST_SPLIT_TOTALS

    # 3. Replacement manifest with 1,350 different files (matching 944/203/203 & per-class counts)
    #    passes non-strict mode but FAILS strict mode
    repl_root = tmp_path / "replacement_1350_dir"
    repl_splits: dict[str, list[dict[str, Any]]] = {"train": [], "val": [], "test": []}
    per_split_per_cat = {
        "train": [104 if cat == "jacket" else 105 for cat in MVP_CATEGORIES],
        "val": [23 if cat in {"shirt", "T-shirt", "skirt", "jacket", "accessories"} else 22 for cat in MVP_CATEGORIES],
        "test": [22 if cat in {"shirt", "T-shirt", "skirt", "accessories"} else 23 for cat in MVP_CATEGORIES],
    }
    for cat_idx, cat in enumerate(MVP_CATEGORIES):
        cat_dir = repl_root / cat
        cat_dir.mkdir(parents=True, exist_ok=True)
        for split_name in ("train", "val", "test"):
            for i in range(per_split_per_cat[split_name][cat_idx]):
                fname = f"replacement_{split_name}_{cat_idx}_{i}.jpg"
                (cat_dir / fname).write_bytes(img_bytes)
                repl_splits[split_name].append(
                    {"path": f"tmp_garment_data\\{cat}\\{fname}", "label": cat_idx, "category": cat}
                )
    repl_mf = tmp_path / "replacement_1350.json"
    repl_mf.write_text(
        json.dumps({"categories": list(MVP_CATEGORIES), "seed": 42, "splits": repl_splits}),
        encoding="utf-8",
    )
    assert len(load_dataset_splits(repl_root, split_manifest_path=repl_mf, strict_manifest=False, check_images=False)["train"]) == 944
    with pytest.raises(ValueError, match="sample paths do not match canonical"):
        load_dataset_splits(repl_root, split_manifest_path=repl_mf, strict_manifest=True, check_images=False)

    # 4. One sample moved between splits fails (train <-> val swap preserves totals & counts)
    moved_manifest = copy.deepcopy(canonical_manifest)
    t_shirt_train_idx = next(i for i, e in enumerate(moved_manifest["splits"]["train"]) if e["category"] == "shirt")
    t_shirt_val_idx = next(i for i, e in enumerate(moved_manifest["splits"]["val"]) if e["category"] == "shirt")
    moved_manifest["splits"]["train"][t_shirt_train_idx], moved_manifest["splits"]["val"][t_shirt_val_idx] = (
        moved_manifest["splits"]["val"][t_shirt_val_idx],
        moved_manifest["splits"]["train"][t_shirt_train_idx],
    )
    moved_mf = tmp_path / "moved_between_splits.json"
    moved_mf.write_text(json.dumps(moved_manifest), encoding="utf-8")
    with pytest.raises(ValueError, match="expected \\(split="):
        load_dataset_splits(recovered_root, split_manifest_path=moved_mf, strict_manifest=True, check_images=False)

    # 5. Per-category count mismatch (changing 1 shirt to jacket -> train jacket 104 -> 105) fails
    count_mismatch_manifest = copy.deepcopy(canonical_manifest)
    shirt_idx = next(i for i, e in enumerate(count_mismatch_manifest["splits"]["train"]) if e["category"] == "shirt")
    jacket_label = MVP_CATEGORIES.index("jacket")
    count_mismatch_manifest["splits"]["train"][shirt_idx]["label"] = jacket_label
    count_mismatch_manifest["splits"]["train"][shirt_idx]["category"] = "jacket"
    count_mismatch_mf = tmp_path / "count_mismatch.json"
    count_mismatch_mf.write_text(json.dumps(count_mismatch_manifest), encoding="utf-8")
    with pytest.raises(ValueError, match="per-category counts in split 'train'"):
        load_dataset_splits(recovered_root, split_manifest_path=count_mismatch_mf, strict_manifest=True, check_images=False)

    # 6. One label changed (keeping category string inconsistent OR swapping two items' labels) fails
    label_changed_manifest = copy.deepcopy(canonical_manifest)
    shirt_lbl = MVP_CATEGORIES.index("shirt")
    dress_lbl = MVP_CATEGORIES.index("dress")
    idx_s = next(i for i, e in enumerate(label_changed_manifest["splits"]["train"]) if e["label"] == shirt_lbl)
    idx_d = next(i for i, e in enumerate(label_changed_manifest["splits"]["train"]) if e["label"] == dress_lbl)
    # Swap both label+category between one shirt and one dress so per-category counts still match 105 each!
    label_changed_manifest["splits"]["train"][idx_s]["label"] = dress_lbl
    label_changed_manifest["splits"]["train"][idx_s]["category"] = "dress"
    label_changed_manifest["splits"]["train"][idx_d]["label"] = shirt_lbl
    label_changed_manifest["splits"]["train"][idx_d]["category"] = "shirt"
    label_changed_mf = tmp_path / "label_swapped.json"
    label_changed_mf.write_text(json.dumps(label_changed_manifest), encoding="utf-8")
    with pytest.raises(ValueError, match="Strict manifest check failed for sample"):
        load_dataset_splits(recovered_root, split_manifest_path=label_changed_mf, strict_manifest=True, check_images=False)

    # 7. One category changed without changing label fails
    cat_changed_manifest = copy.deepcopy(canonical_manifest)
    cat_changed_manifest["splits"]["test"][0]["category"] = (
        "dress" if cat_changed_manifest["splits"]["test"][0]["category"] != "dress" else "shirt"
    )
    cat_changed_mf = tmp_path / "cat_changed.json"
    cat_changed_mf.write_text(json.dumps(cat_changed_manifest), encoding="utf-8")
    with pytest.raises(ValueError, match="Category/label mismatch"):
        load_dataset_splits(recovered_root, split_manifest_path=cat_changed_mf, strict_manifest=True, check_images=False)

    # 8. One missing sample or one additional sample fails
    missing_one_manifest = copy.deepcopy(canonical_manifest)
    missing_one_manifest["splits"]["test"].pop()
    missing_one_mf = tmp_path / "missing_one.json"
    missing_one_mf.write_text(json.dumps(missing_one_manifest), encoding="utf-8")
    with pytest.raises(ValueError, match="Strict manifest check failed: expected total=1350"):
        load_dataset_splits(recovered_root, split_manifest_path=missing_one_mf, strict_manifest=True, check_images=False)

    extra_one_manifest = copy.deepcopy(canonical_manifest)
    extra_one_manifest["splits"]["test"].append(dict(extra_one_manifest["splits"]["test"][0]))
    extra_one_mf = tmp_path / "extra_one.json"
    extra_one_mf.write_text(json.dumps(extra_one_manifest), encoding="utf-8")
    with pytest.raises(ValueError, match="duplicate sample path"):
        load_dataset_splits(recovered_root, split_manifest_path=extra_one_mf, strict_manifest=True, check_images=False)

    # 9. --validate-only + --strict-manifest defaults cleanly to canonical manifest and never trains
    out_weights = tmp_path / "weights_out"
    with patch("ml.train.train_backbone") as mock_train, patch.object(
        sys,
        "argv",
        [
            "ml.train",
            "--data-dir",
            str(recovered_root),
            "--output-dir",
            str(out_weights),
            "--validate-only",
            "--strict-manifest",
        ],
    ):
        train_main()
    mock_train.assert_not_called()
    assert not out_weights.exists()
    assert canonical_mf_path.read_bytes() == before_bytes

    # 10. ml/evaluate.py protects historical experiment1_results.json and existing files
    assert DEFAULT_RESULTS_PATH.as_posix().startswith("ml/evaluation/output/")
    assert DEFAULT_RESULTS_PATH.resolve() != HISTORICAL_EXPERIMENT1_RESULTS_PATH.resolve()

    with pytest.raises(FileExistsError, match="historical Experiment 1"):
        evaluate_all(
            small_root,
            split_manifest_path=small_mf,
            output_path=HISTORICAL_EXPERIMENT1_RESULTS_PATH,
        )

    existing_out = tmp_path / "existing_eval.json"
    existing_out.write_text("{}", encoding="utf-8")
    with pytest.raises(FileExistsError, match="already exists"):
        evaluate_all(
            small_root,
            split_manifest_path=small_mf,
            output_path=existing_out,
        )


# ---------------------------------------------------------------------------
# 8. Dataset recovery atomic publication, crash safety & preflight tests
# ---------------------------------------------------------------------------


def test_recover_dataset_atomic_publication_interrupts_zero_writes_and_concurrency(
    tmp_path: Path,
) -> None:
    import os

    from ml.recover_dataset import (
        TEMP_FILE_PREFIX,
        open_dir_nofollow,
        publish_verified_file,
        sha256_bytes,
    )

    cat_dir = tmp_path / "shirt"
    cat_dir.mkdir()
    src_bytes = _image_to_jpeg_bytes(_make_rgb_image((20, 40, 80), size=(8, 8)))
    src_hash = sha256_bytes(src_bytes)

    cat_fd = open_dir_nofollow(cat_dir)
    try:
        # 1. Interruption during writing leaves NO destination file and NO staging file
        def interrupting_write(fd: int, data: memoryview) -> int:
            chunk = bytes(data[:4])
            os.write(fd, chunk)
            raise KeyboardInterrupt("Simulated SIGTERM/interrupt mid-write")

        with pytest.raises(KeyboardInterrupt):
            publish_verified_file(
                cat_fd,
                "ds1_interrupted.jpg",
                src_bytes,
                src_hash,
                write_fn=interrupting_write,
            )
        assert not (cat_dir / "ds1_interrupted.jpg").exists()
        assert [p.name for p in cat_dir.iterdir() if p.name.startswith(TEMP_FILE_PREFIX)] == []

        # 2. Zero-byte write raises OSError and leaves directory clean
        with pytest.raises(OSError, match="Zero-byte write"):
            publish_verified_file(
                cat_fd,
                "ds1_zerowrite.jpg",
                src_bytes,
                src_hash,
                write_fn=lambda _fd, _data: 0,
            )
        assert not (cat_dir / "ds1_zerowrite.jpg").exists()
        assert [p.name for p in cat_dir.iterdir() if p.name.startswith(TEMP_FILE_PREFIX)] == []

        # 3. Leftover interrupted temp file (simulated SIGKILL) does NOT block publication
        sigkill_temp = cat_dir / f"{TEMP_FILE_PREFIX}999999.deadbeef.ds1_crash.jpg"
        sigkill_temp.write_bytes(b"partial-bytes-before-sigkill")
        outcome, actual_hash = publish_verified_file(
            cat_fd,
            "ds1_crash.jpg",
            src_bytes,
            src_hash,
        )
        assert outcome == "created"
        assert actual_hash == src_hash
        assert (cat_dir / "ds1_crash.jpg").read_bytes() == src_bytes

        # 4. Pre-existing mismatched destination is never overwritten or deleted
        bad_dest = cat_dir / "ds1_existing_bad.jpg"
        bad_dest.write_bytes(b"unknown-existing-content")
        outcome_bad, bad_hash = publish_verified_file(
            cat_fd,
            "ds1_existing_bad.jpg",
            src_bytes,
            src_hash,
        )
        assert outcome_bad == "existing_mismatch"
        assert bad_hash == sha256_bytes(b"unknown-existing-content")
        assert bad_dest.read_bytes() == b"unknown-existing-content"

        # 5. Concurrent destination creation (matching & mismatched) never overwrites
        concurrent_match = cat_dir / "ds1_concurrent_match.jpg"

        def create_matching_concurrent() -> None:
            concurrent_match.write_bytes(src_bytes)

        out_cm, hash_cm = publish_verified_file(
            cat_fd,
            "ds1_concurrent_match.jpg",
            src_bytes,
            src_hash,
            before_publish_hook=create_matching_concurrent,
        )
        assert out_cm == "existing_match"
        assert hash_cm == src_hash
        assert concurrent_match.read_bytes() == src_bytes

        concurrent_mismatch = cat_dir / "ds1_concurrent_mismatch.jpg"
        rival_bytes = b"created-by-another-process"

        def create_mismatched_concurrent() -> None:
            concurrent_mismatch.write_bytes(rival_bytes)

        out_cmm, hash_cmm = publish_verified_file(
            cat_fd,
            "ds1_concurrent_mismatch.jpg",
            src_bytes,
            src_hash,
            before_publish_hook=create_mismatched_concurrent,
        )
        assert out_cmm == "existing_mismatch"
        assert hash_cmm == sha256_bytes(rival_bytes)
        assert concurrent_mismatch.read_bytes() == rival_bytes

        # 6. Concurrent symlink creation at destination is blocked and never overwritten
        outside_target = tmp_path / "outside.txt"
        outside_target.write_bytes(b"do-not-touch")
        concurrent_sym = cat_dir / "ds1_concurrent_symlink.jpg"

        def create_symlink_concurrent() -> None:
            concurrent_sym.symlink_to(outside_target)

        out_sym, _ = publish_verified_file(
            cat_fd,
            "ds1_concurrent_symlink.jpg",
            src_bytes,
            src_hash,
            before_publish_hook=create_symlink_concurrent,
        )
        assert out_sym in {"symlink_blocked", "existing_mismatch"}
        assert concurrent_sym.is_symlink()
        assert outside_target.read_bytes() == b"do-not-touch"
    finally:
        os.close(cat_fd)


def test_recover_dataset_preflight_resume_temp_cleanup_mismatch_and_symlink_safety(
    tmp_path: Path,
) -> None:
    import copy
    import zipfile

    from ml.recover_dataset import (
        TEMP_FILE_PREFIX,
        run_recovery,
        sha256_bytes,
        validate_manifest_preflight,
    )

    canonical_mf_path = PROJECT_ROOT / "ml" / "split_manifest.json"
    before_bytes = canonical_mf_path.read_bytes()
    canonical_manifest = json.loads(before_bytes.decode("utf-8"))

    # 1. Preflight validates canonical manifest & rejects alterations without touching disk
    assert len(validate_manifest_preflight(canonical_manifest)) == 1350

    bad_count_manifest = copy.deepcopy(canonical_manifest)
    bad_count_manifest["splits"]["train"].pop()
    with pytest.raises(ValueError, match="split total mismatch"):
        validate_manifest_preflight(bad_count_manifest)

    # 2. Build mock local archives in tmp_path matching all 1,350 manifest source refs
    cache_dir = tmp_path / "cache"
    ds1_images = cache_dir / "clothing-dataset" / "images"
    ds1_images.mkdir(parents=True)
    ds2_zip_path = cache_dir / "clothes-dataset.zip"

    ds1_payload = _image_to_jpeg_bytes(_make_rgb_image((12, 34, 56), size=(8, 8)))
    ds2_payload = _image_to_jpeg_bytes(_make_rgb_image((78, 90, 12), size=(8, 8)))

    with zipfile.ZipFile(ds2_zip_path, "w") as zf:
        for split_entries in canonical_manifest["splits"].values():
            for entry in split_entries:
                fname = entry["path"].replace("\\", "/").split("/")[-1]
                if fname.startswith("ds1_"):
                    (ds1_images / fname[4:]).write_bytes(ds1_payload)
                elif fname.startswith("ds2_Jeans_"):
                    zf.writestr(f"Clothes_Dataset/Jeans/{fname[len('ds2_Jeans_'):]}", ds2_payload)
                elif fname.startswith("ds2_Celana_Panjang_"):
                    zf.writestr(
                        f"Clothes_Dataset/Celana_Panjang/{fname[len('ds2_Celana_Panjang_'):]}",
                        ds2_payload,
                    )

    repo_root = tmp_path / "repo"
    repo_root.mkdir()

    # Preflight failure happens before tmp_garment_data is created
    bad_mf_file = tmp_path / "bad_manifest.json"
    bad_mf_file.write_text(json.dumps(bad_count_manifest), encoding="utf-8")
    with pytest.raises(ValueError, match="split total mismatch"):
        run_recovery(repo_root=repo_root, cache_dir=cache_dir, manifest_path=bad_mf_file)
    assert not (repo_root / "tmp_garment_data").exists()

    # 3. Symlink directory trap cannot redirect writes outside repo
    outside_dir = tmp_path / "outside_escape"
    outside_dir.mkdir()
    (repo_root / "tmp_garment_data").symlink_to(outside_dir)
    with pytest.raises(RuntimeError, match="Refusing symlink"):
        run_recovery(repo_root=repo_root, cache_dir=cache_dir, manifest_path=canonical_mf_path)
    assert list(outside_dir.iterdir()) == []
    (repo_root / "tmp_garment_data").unlink()

    # 4. Pre-existing mismatched destination aborts without overwriting or deleting unknown files
    first_train_entry = canonical_manifest["splits"]["train"][0]
    first_parts = first_train_entry["path"].split("\\")[1:]
    preexisting_cat_dir = repo_root / "tmp_garment_data" / first_parts[0]
    preexisting_cat_dir.mkdir(parents=True)
    mismatched_target = preexisting_cat_dir / first_parts[1]
    mismatched_target.write_bytes(b"corrupt-incomplete-or-different-file")
    unknown_extra = preexisting_cat_dir / "unknown_user_note.txt"
    unknown_extra.write_bytes(b"must-not-be-deleted")

    # Leftover interrupted temp file from prior SIGKILL in another category dir
    temp_cat_dir = repo_root / "tmp_garment_data" / "shirt"
    temp_cat_dir.mkdir(parents=True)
    stale_temp = temp_cat_dir / f"{TEMP_FILE_PREFIX}111.abc.ds1_partial.jpg"
    stale_temp.write_bytes(b"partial-temp-data")

    code_mismatch, report_mismatch = run_recovery(
        repo_root=repo_root,
        cache_dir=cache_dir,
        manifest_path=canonical_mf_path,
    )
    assert code_mismatch == 1
    assert report_mismatch["status"] == "FAILED"
    assert report_mismatch["hash_mismatch_count"] == 1
    assert report_mismatch["cleaned_stale_temp_count"] == 1
    assert not stale_temp.exists()
    assert mismatched_target.read_bytes() == b"corrupt-incomplete-or-different-file"
    assert unknown_extra.read_bytes() == b"must-not-be-deleted"

    # 5. Clean recovery succeeds with 1,350 independently SHA-256 verified files
    mismatched_target.unlink()
    stale_temp_again = temp_cat_dir / f"{TEMP_FILE_PREFIX}222.def.ds1_crash.jpg"
    stale_temp_again.write_bytes(b"aborted-before-link")

    code_ok, report_ok = run_recovery(
        repo_root=repo_root,
        cache_dir=cache_dir,
        manifest_path=canonical_mf_path,
    )
    assert code_ok == 0
    assert report_ok["status"] == "SUCCESS"
    assert report_ok["created_count"] == 1350
    assert report_ok["existing_verified_count"] == 0
    assert report_ok["cleaned_stale_temp_count"] == 1
    assert report_ok["independently_verified_count"] == 1350
    assert report_ok["total_verified_files"] == 1350
    assert report_ok["manifest_preserved_byte_for_byte"] is True
    assert not stale_temp_again.exists()
    assert unknown_extra.read_bytes() == b"must-not-be-deleted"

    # 6. Re-running recovery resumes cleanly: 0 created, 1,350 existing verified
    code_resume, report_resume = run_recovery(
        repo_root=repo_root,
        cache_dir=cache_dir,
        manifest_path=canonical_mf_path,
    )
    assert code_resume == 0
    assert report_resume["status"] == "SUCCESS"
    assert report_resume["created_count"] == 0
    assert report_resume["existing_verified_count"] == 1350
    assert report_resume["independently_verified_count"] == 1350
    assert report_resume["total_verified_files"] == 1350
    assert canonical_mf_path.read_bytes() == before_bytes
    assert sha256_bytes(canonical_mf_path.read_bytes()) == report_resume["manifest_sha256"]


def test_recover_dataset_concurrent_lock_protects_active_temp_files(tmp_path: Path) -> None:
    import subprocess
    import zipfile

    from ml.recover_dataset import (
        LOCK_FILENAME,
        RecoveryLockError,
        TEMP_FILE_PREFIX,
        run_recovery,
    )

    canonical_mf_path = PROJECT_ROOT / "ml" / "split_manifest.json"
    canonical_manifest = json.loads(canonical_mf_path.read_text(encoding="utf-8"))

    # Stage synthetic ds1 + ds2 archives under external cache_dir
    cache_dir = tmp_path / "external_cache"
    ds1_images = cache_dir / "clothing-dataset" / "images"
    ds1_images.mkdir(parents=True)
    ds2_zip_path = cache_dir / "clothes-dataset.zip"

    ds1_payload = _image_to_jpeg_bytes(_make_rgb_image((15, 45, 75), size=(8, 8)))
    ds2_payload = _image_to_jpeg_bytes(_make_rgb_image((75, 45, 15), size=(8, 8)))
    with zipfile.ZipFile(ds2_zip_path, "w") as zf:
        for split_entries in canonical_manifest["splits"].values():
            for entry in split_entries:
                fname = entry["path"].replace("\\", "/").split("/")[-1]
                if fname.startswith("ds1_"):
                    (ds1_images / fname[4:]).write_bytes(ds1_payload)
                elif fname.startswith("ds2_Jeans_"):
                    zf.writestr(f"Clothes_Dataset/Jeans/{fname[len('ds2_Jeans_'):]}", ds2_payload)
                elif fname.startswith("ds2_Celana_Panjang_"):
                    zf.writestr(
                        f"Clothes_Dataset/Celana_Panjang/{fname[len('ds2_Celana_Panjang_'):]}",
                        ds2_payload,
                    )

    repo_root = tmp_path / "repo"
    shirt_dir = repo_root / "tmp_garment_data" / "shirt"
    shirt_dir.mkdir(parents=True)

    # Lock directory inside repository must be rejected
    with pytest.raises(ValueError, match="outside the repository"):
        run_recovery(
            repo_root=repo_root,
            cache_dir=repo_root / "inside_cache",
            manifest_path=canonical_mf_path,
        )

    lock_path = cache_dir / LOCK_FILENAME
    active_temp = shirt_dir / f"{TEMP_FILE_PREFIX}active_worker.ds1_in_progress.jpg"

    # 1. Start process 1 holding the exclusive flock while an active temp file exists
    holder_script = (
        "import sys, time\n"
        "from pathlib import Path\n"
        "from ml.recover_dataset import acquire_recovery_lock\n"
        "lock_p = Path(sys.argv[1])\n"
        "tmp_p = Path(sys.argv[2])\n"
        "with acquire_recovery_lock(lock_p):\n"
        "    tmp_p.write_bytes(b'active-first-process-temp')\n"
        "    print('LOCKED', flush=True)\n"
        "    time.sleep(30)\n"
    )
    proc1 = subprocess.Popen(
        [sys.executable, "-c", holder_script, str(lock_path), str(active_temp)],
        cwd=str(PROJECT_ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        assert proc1.stdout is not None
        ready = proc1.stdout.readline().strip()
        assert ready == "LOCKED", f"Holder failed: {proc1.stderr.read() if proc1.stderr else ''}"
        assert active_temp.read_bytes() == b"active-first-process-temp"

        # 2. Second concurrent recovery process MUST fail immediately and MUST NOT delete active_temp
        proc2 = subprocess.run(
            [
                sys.executable,
                "-m",
                "ml.recover_dataset",
                "--repo-root",
                str(repo_root),
                "--cache-dir",
                str(cache_dir),
                "--manifest",
                str(canonical_mf_path),
            ],
            cwd=str(PROJECT_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc2.returncode == 1
        assert "already running" in proc2.stderr
        assert active_temp.is_file()
        assert active_temp.read_bytes() == b"active-first-process-temp"
        assert [p for p in shirt_dir.iterdir() if not p.name.startswith(TEMP_FILE_PREFIX)] == []

        with pytest.raises(RecoveryLockError, match="already running"):
            run_recovery(
                repo_root=repo_root,
                cache_dir=cache_dir,
                manifest_path=canonical_mf_path,
            )
        assert active_temp.is_file()

        # 3. Terminate proc1 abruptly (SIGKILL); kernel releases flock automatically
        proc1.kill()
        proc1.wait(timeout=5)
    finally:
        if proc1.poll() is None:
            proc1.kill()
            proc1.wait(timeout=5)

    # 4. Subsequent recovery acquires the released lock, cleans stale temp, and finishes 1,350 files
    proc3 = subprocess.run(
        [
            sys.executable,
            "-m",
            "ml.recover_dataset",
            "--repo-root",
            str(repo_root),
            "--cache-dir",
            str(cache_dir),
            "--manifest",
            str(canonical_mf_path),
        ],
        cwd=str(PROJECT_ROOT),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc3.returncode == 0, f"STDERR:\n{proc3.stderr}\nSTDOUT:\n{proc3.stdout}"
    summary = json.loads(proc3.stdout)
    assert summary["status"] == "SUCCESS"
    assert summary["cleaned_stale_temp_count"] == 1
    assert summary["total_verified_files"] == 1350
    assert summary["independently_verified_count"] == 1350
    assert not active_temp.exists()
