"""Comprehensive pytest suite for Member 3's vision, color, and similarity pipeline."""

from __future__ import annotations

import io
import math
import re
import sys
from pathlib import Path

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
