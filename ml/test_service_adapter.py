"""Self-contained verification tests for ml/service.py adapter functions.

Simulates backend-like ORM/Pydantic/dict payloads (UUIDs, Decimal INR prices,
JSON attributes, outfit-level wear logs expanded via outfit_items, cold-start
items returning ``"not_enough_data"``, and empty/incomplete wardrobes returning
``[]`` cleanly).
"""

from __future__ import annotations

import sys
import uuid
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path
from typing import Callable

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from ml.recommender.scorer import (  # noqa: E402
    _color_pair_score,
    _infer_formality,
    score_compatibility,
    score_occasion,
)
from ml.usage_predictor.ml_predictor import (  # noqa: E402
    CATEGORY_INDEX,
    build_item_features_at_cutoff,
)
from ml.service import (  # noqa: E402
    _normalize_color,
    normalize_clothing_item,
    normalize_wear_logs,
    predict_usage_from_records,
    recommend_outfits_from_records,
    score_purchase_compatibility,
)
from ml.synthetic_data.generate_synthetic_data import (  # noqa: E402
    DEFAULT_OUTPUT_PATH as SYNTHETIC_DATASET_PATH,
    generate_synthetic_dataset,
    save_dataset,
)


def _ensure_synthetic_dataset(dataset_path: Path = SYNTHETIC_DATASET_PATH) -> Path:
    """Generate the isolated synthetic dataset if it does not exist on disk."""
    if not dataset_path.exists():
        save_dataset(generate_synthetic_dataset(seed=42), dataset_path)
    return dataset_path


@dataclass
class FakeORMClothingItem:
    """Simulates a SQLAlchemy ClothingItem ORM instance."""

    id: uuid.UUID
    user_id: uuid.UUID
    name: str
    category: str
    sub_category: str | None
    primary_color: str | None
    season_tags: list[str]
    material: str | None
    purchase_price: Decimal | None
    purchase_date: date | None
    wear_count: int
    last_worn_at: datetime | None
    is_archived: bool
    attributes: dict


def _build_simulated_backend_fixture() -> tuple[uuid.UUID, list, list, dict[uuid.UUID, list[uuid.UUID]]]:
    """Construct realistic backend-like wardrobe items, wear logs, and outfit_items."""
    user_id = uuid.uuid4()
    shirt_id = uuid.uuid4()
    tee_id = uuid.uuid4()
    jeans_id = uuid.uuid4()
    trousers_id = uuid.uuid4()
    jacket_id = uuid.uuid4()
    shoes_id = uuid.uuid4()
    new_shirt_id = uuid.uuid4()  # Cold-start item with < 3 wears
    archived_id = uuid.uuid4()

    outfit_work_id = uuid.uuid4()
    outfit_casual_id = uuid.uuid4()
    outfit_items = {
        outfit_work_id: [shirt_id, trousers_id, shoes_id],
        outfit_casual_id: [tee_id, jeans_id, shoes_id],
    }

    now = datetime(2026, 12, 6, 12, 0, 0, tzinfo=timezone.utc)
    items = [
        FakeORMClothingItem(
            id=shirt_id,
            user_id=user_id,
            name="Crisp Cotton Kurta Shirt",
            category="tops",
            sub_category="shirt",
            primary_color="white",
            season_tags=["all_season"],
            material="cotton",
            purchase_price=Decimal("1999.00"),
            purchase_date=date(2026, 6, 15),
            wear_count=6,
            last_worn_at=now - timedelta(days=2),
            is_archived=False,
            attributes={"formality": "smart_casual", "occasions": ["work", "social"]},
        ),
        {
            "item_id": tee_id,
            "user_id": user_id,
            "name": "Charcoal Supima Tee",
            "category": "tops",
            "sub_category": "t-shirt",
            "primary_color": "charcoal",
            "season_tags": ["summer", "spring"],
            "material": "cotton",
            "purchase_price": Decimal("899.00"),
            "purchase_date": date(2026, 7, 1),
            "wear_count": 4,
            "last_worn_at": now - timedelta(days=4),
            "is_archived": False,
            "attributes": {"formality": "casual", "occasions": ["casual", "lounging"]},
        },
        {
            "id": jeans_id,
            "user_id": user_id,
            "name": "Indigo Straight Jeans",
            "category": "bottoms",
            "subcategory": "jeans",
            "color": "indigo",
            "season": "all_season",
            "material": "denim",
            "purchase_price": Decimal("3299.00"),
            "purchase_date": date(2026, 4, 10),
            "wear_count": 4,
            "last_worn_at": now - timedelta(days=4),
            "is_archived": False,
            "attributes": {"formality": "casual", "occasions": ["casual", "social"]},
        },
        {
            "id": trousers_id,
            "user_id": user_id,
            "name": "Charcoal Formal Trousers",
            "category": "bottoms",
            "subcategory": "trousers",
            "color": "charcoal",
            "season": "all_season",
            "material": "wool",
            "purchase_price": Decimal("3499.00"),
            "purchase_date": date(2026, 5, 20),
            "wear_count": 5,
            "last_worn_at": now - timedelta(days=2),
            "is_archived": False,
            "attributes": {"formality": "formal", "occasions": ["work", "formal"]},
        },
        {
            "id": jacket_id,
            "user_id": user_id,
            "name": "Navy Structured Blazer",
            "category": "outerwear",
            "subcategory": "blazer",
            "color": "navy",
            "season": "winter",
            "material": "wool_blend",
            "purchase_price": None,  # Verify None price defaults to 0.0
            "purchase_date": date(2026, 9, 1),
            "wear_count": 0,
            "last_worn_at": None,
            "is_archived": False,
            "attributes": {"formality": "formal", "occasions": ["work", "formal"]},
        },
        {
            "id": shoes_id,
            "user_id": user_id,
            "name": "Espresso Leather Loafers",
            "category": "shoes",
            "subcategory": "loafers",
            "color": "espresso",
            "season": "all_season",
            "material": "leather",
            "purchase_price": Decimal("3999.00"),
            "purchase_date": date(2026, 3, 5),
            "wear_count": 9,
            "last_worn_at": now - timedelta(days=2),
            "is_archived": False,
            "attributes": {"formality": "smart_casual", "occasions": ["work", "formal", "casual"]},
        },
        {
            "id": new_shirt_id,
            "user_id": user_id,
            "name": "New Olive Linen Shirt",
            "category": "tops",
            "subcategory": "shirt",
            "color": "olive",
            "season": "summer",
            "material": "linen",
            "purchase_price": Decimal("2199.00"),
            "purchase_date": date(2026, 11, 28),
            "wear_count": 1,
            "last_worn_at": now - timedelta(days=3),
            "is_archived": False,
            "attributes": {"formality": "casual", "occasions": ["casual", "social"]},
        },
        {
            "id": archived_id,
            "user_id": user_id,
            "name": "Archived Old Tee",
            "category": "tops",
            "subcategory": "t-shirt",
            "color": "grey",
            "season": "all_season",
            "is_archived": True,
            "attributes": {"formality": "casual", "occasions": ["casual"]},
        },
    ]

    # Mix outfit-level wear logs (clothing_item_id=None) and direct item logs
    wear_logs = [
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_work_id, "worn_at": now - timedelta(days=25), "occasion": "work"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_work_id, "worn_at": now - timedelta(days=18), "occasion": "work"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_work_id, "worn_at": now - timedelta(days=11), "occasion": "work"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_work_id, "worn_at": now - timedelta(days=6), "occasion": "work"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_work_id, "worn_at": now - timedelta(days=2), "occasion": "work"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_casual_id, "worn_at": now - timedelta(days=22), "occasion": "casual"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_casual_id, "worn_at": now - timedelta(days=14), "occasion": "casual"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_casual_id, "worn_at": now - timedelta(days=8), "occasion": "casual"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": None, "outfit_id": outfit_casual_id, "worn_at": now - timedelta(days=4), "occasion": "casual"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": shirt_id, "outfit_id": None, "worn_at": now - timedelta(days=15), "occasion": "social"},
        {"id": uuid.uuid4(), "user_id": user_id, "clothing_item_id": new_shirt_id, "outfit_id": None, "worn_at": now - timedelta(days=3), "occasion": "casual"},
    ]

    return user_id, items, wear_logs, outfit_items


def test_normalization_types_and_outfit_expansion() -> str:
    """Case 1: Verify UUID/Decimal/date normalization, None->0.0 price, and outfit expansion."""
    user_id, items, wear_logs, outfit_items = _build_simulated_backend_fixture()

    norm_items = [
        normalize_clothing_item(it, default_user_id=str(user_id)) for it in items
    ]
    assert all(it is not None for it in norm_items)
    assert all(it["is_synthetic"] is False for it in norm_items if it is not None)

    blazer = next(it for it in norm_items if it and it["name"] == "Navy Structured Blazer")
    assert isinstance(blazer["id"], str)
    assert blazer["price_inr"] == 0.0 and blazer["purchase_price"] is None

    kurta_shirt = next(it for it in norm_items if it and it["name"] == "Crisp Cotton Kurta Shirt")
    assert kurta_shirt["subcategory"] == "shirt"
    assert kurta_shirt["color"] == "white"
    assert isinstance(kurta_shirt["price_inr"], float) and kurta_shirt["price_inr"] == 1999.0

    expanded_logs = normalize_wear_logs(
        wear_logs,
        outfit_items=outfit_items,
        default_user_id=str(user_id),
    )
    # 5*3 + 4*3 + 2 direct = 29 item-level wear events
    assert len(expanded_logs) == 29, f"Expected 29 expanded events, got {len(expanded_logs)}"
    assert all(ev["is_synthetic"] is False for ev in expanded_logs)
    return f"normalized_items={len(norm_items)}, expanded_wear_events={len(expanded_logs)}"


def test_recommend_outfits_from_records() -> str:
    """Case 2: Verify Top-3 outfit recommendations with is_synthetic=False and archived excluded."""
    user_id, items, wear_logs, outfit_items = _build_simulated_backend_fixture()
    top = recommend_outfits_from_records(
        items,
        wear_logs,
        outfit_items=outfit_items,
        user={"id": user_id, "style_preferences": {"preferred_colors": ["navy", "white"]}},
        occasion="work",
        season="winter",
        weather_condition="cool",
        temperature_c=14.0,
        top_k=3,
        reference_time="2026-12-06T12:00:00+00:00",
    )
    assert len(top) == 3
    for outfit in top:
        assert outfit["is_synthetic"] is False
        assert 0.0 <= outfit["score"] <= 1.0
        assert all(item["is_synthetic"] is False for item in outfit["items"])
        assert all(item["name"] != "Archived Old Tee" for item in outfit["items"])

    return f"top1_score={top[0]['score']:.4f}, pieces={[i['name'] for i in top[0]['items']]}"


def test_predict_usage_ml_and_baseline_modes() -> str:
    """Case 3: Verify ML & baseline usage modes, INR CPW, and cold-start guard on sparse item."""
    _ensure_synthetic_dataset()
    user_id, items, wear_logs, outfit_items = _build_simulated_backend_fixture()

    ml_res = predict_usage_from_records(
        user_id,
        items,
        wear_logs,
        outfit_items=outfit_items,
        mode="ml",
        cutoff_time="2026-12-06T12:00:00+00:00",
    )
    base_res = predict_usage_from_records(
        user_id,
        items,
        wear_logs,
        outfit_items=outfit_items,
        mode="baseline",
        cutoff_time="2026-12-06T12:00:00+00:00",
    )
    assert ml_res["is_synthetic"] is False and base_res["is_synthetic"] is False
    assert ml_res["summary"]["total_items"] == 7  # 8 items minus 1 archived
    assert ml_res["summary"]["forecasted_items"] == 5
    assert ml_res["summary"]["not_enough_data_items"] == 2

    new_item_pred = next(
        p for p in ml_res["predictions"] if p["name"] == "New Olive Linen Shirt"
    )
    assert new_item_pred["status"] == "not_enough_data"
    assert new_item_pred["confidence_score"] == 0.0
    assert new_item_pred["is_synthetic"] is False

    kurta_pred = next(
        p for p in ml_res["predictions"] if p["name"] == "Crisp Cotton Kurta Shirt"
    )
    assert kurta_pred["status"] == "ok"
    assert "cpw_inr" not in kurta_pred
    return (
        f"ml_forecasted={ml_res['summary']['forecasted_items']}/7, "
        f"guarded={ml_res['summary']['not_enough_data_items']}"
    )


def test_cold_start_user_guard() -> str:
    """Case 4: Verify sparse/cold-start user triggers 'not_enough_data' on all items."""
    _ensure_synthetic_dataset()
    user_id, items, wear_logs, outfit_items = _build_simulated_backend_fixture()
    sparse_logs = wear_logs[:1]  # Only 1 outfit log -> 3 item events (< 10 user logs)

    res = predict_usage_from_records(
        user_id,
        items,
        sparse_logs,
        outfit_items=outfit_items,
        mode="ml",
        cutoff_time="2026-12-06T12:00:00+00:00",
    )
    assert res["summary"]["forecasted_items"] == 0
    assert res["summary"]["not_enough_data_items"] == 7
    assert all(p["status"] == "not_enough_data" for p in res["predictions"])
    return "all 7 active items guarded as not_enough_data for sparse user"


def test_empty_and_invalid_wardrobes() -> str:
    """Case 5: Verify empty/invalid wardrobes return [] cleanly for recommendations."""
    assert recommend_outfits_from_records([], []) == []
    assert (
        recommend_outfits_from_records(
            [{"id": None, "category": "tops"}, {"id": "1", "category": ""}],
            [],
        )
        == []
    )
    # Incomplete (tops only, no bottoms/dresses)
    assert (
        recommend_outfits_from_records(
            [{"id": uuid.uuid4(), "name": "Only Shirt", "category": "shirt"}],
            [],
        )
        == []
    )
    empty_usage = predict_usage_from_records(uuid.uuid4(), [], [])
    assert empty_usage["predictions"] == [] and empty_usage["is_synthetic"] is False
    return "empty/invalid/incomplete wardrobes returned [] cleanly"


def test_member3_color_normalization_and_scorer_alignment() -> str:
    """Case 6: Verify Member 3 BASIC_COLORS_RGB normalization and scorer color consistency."""
    assert _normalize_color("off-white") == "ivory"
    assert _normalize_color("Off White") == "ivory"
    assert _normalize_color("light gray") == "gray"
    assert _normalize_color("light grey") == "gray"
    assert _normalize_color("maroon") == "burgundy"
    assert _normalize_color("light blue") == "light_blue"
    assert _normalize_color("unknown") is None
    assert _normalize_color("") is None

    # Fallback to color_palette_names when primary color is missing or unknown
    vision_item = normalize_clothing_item(
        {
            "id": uuid.uuid4(),
            "name": "Vision Shirt",
            "category": "shirt",
            "primary_color": "unknown",
            "color_palette_names": ["unknown", "off-white", "navy"],
        }
    )
    assert vision_item is not None and vision_item["color"] == "ivory"

    attr_palette_item = normalize_clothing_item(
        {
            "id": uuid.uuid4(),
            "name": "Palette Trousers",
            "category": "trousers",
            "color": None,
            "attributes": {"color_palette_names": ["light gray", "charcoal"]},
        }
    )
    assert attr_palette_item is not None and attr_palette_item["color"] == "gray"

    # Direct scorer alignment for raw Member 3 strings and clashing maroon+orange
    assert _color_pair_score("off-white", "navy") == 0.94
    assert _color_pair_score("light gray", "red") == 0.88
    assert _color_pair_score("maroon", "orange") == 0.25

    compat = score_compatibility(
        {
            "items": [
                {"id": "1", "category": "shirt", "color": "off-white"},
                {"id": "2", "category": "trousers", "color": "light gray"},
            ]
        }
    )
    assert compat > 0.85, f"Expected high neutral/formality compatibility, got {compat}"
    return "off-white->ivory, light gray->gray, maroon->burgundy, palette fallback & scorer verified"


def test_uncertain_category_and_missing_subcategory_formality() -> str:
    """Case 7: Verify 'uncertain' default vs fallback flag and missing-subcategory formality."""
    uid = uuid.uuid4()
    uncertain_item = {
        "id": uuid.uuid4(),
        "user_id": uid,
        "name": "Ambiguous Top",
        "category": "uncertain",
        "predicted_category": "shirt",
        "color": "off-white",
    }
    bottom_item = {
        "id": uuid.uuid4(),
        "user_id": uid,
        "name": "Vision Trousers",
        "category": "trousers",
        "subcategory": None,
        "color": "light gray",
    }

    norm_default = normalize_clothing_item(uncertain_item)
    assert norm_default is not None and norm_default["category"] == "uncertain"

    # Default keeps 'uncertain' unroutable -> no outfits can be formed with only uncertain + trousers
    assert recommend_outfits_from_records([uncertain_item, bottom_item], []) == []

    # Opt-in fallback resolves via predicted_category (or attributes["predicted_category"])
    norm_fallback = normalize_clothing_item(uncertain_item, fallback_uncertain_to_predicted=True)
    assert norm_fallback is not None and norm_fallback["category"] == "shirt"

    attr_uncertain = normalize_clothing_item(
        {
            "id": uuid.uuid4(),
            "name": "Attr Predicted",
            "category": "uncertain",
            "attributes": {"predicted_category": "T-shirt"},
        },
        fallback_uncertain_to_predicted=True,
    )
    assert attr_uncertain is not None and attr_uncertain["category"] == "T-shirt"

    recs = recommend_outfits_from_records(
        [uncertain_item, bottom_item],
        [],
        fallback_uncertain_to_predicted=True,
    )
    assert len(recs) == 1 and recs[0]["is_synthetic"] is False

    # Missing subcategory formality inference for Member 3 MVP categories
    assert _infer_formality({"category": "shirt", "subcategory": None}) == "smart_casual"
    assert _infer_formality({"category": "trousers", "subcategory": None}) == "formal"
    assert _infer_formality({"category": "bottoms", "subcategory": "chinos"}) == "smart_casual"
    return "uncertain unroutable by default, fallback_uncertain_to_predicted & shirt/trousers formality verified"


def test_score_purchase_compatibility() -> str:
    """Case 8: Verify score_purchase_compatibility() on matching, clashing, and incomplete cases."""
    user_id, items, wear_logs, outfit_items = _build_simulated_backend_fixture()

    good_candidate = {
        "item_name": "Off-White Oxford Shirt",
        "category": "shirt",
        "color": "off-white",
        "price": Decimal("1899.00"),
    }
    good_res = score_purchase_compatibility(
        good_candidate,
        items,
        wear_logs=wear_logs,
        outfit_items=outfit_items,
        user={"id": user_id},
        occasion="work",
        season="winter",
        temperature_c=14.0,
        top_k=3,
    )
    assert 0.0 < good_res["compatibility_score"] <= 1.0
    assert 1 <= len(good_res["top_matching_outfits"]) <= 3
    assert good_res["is_synthetic"] is False
    cand_id = good_res["candidate_item"]["id"]
    for outfit in good_res["top_matching_outfits"]:
        assert outfit["is_synthetic"] is False
        assert cand_id in outfit["item_ids"]

    # Optional layer (jacket) candidate should also match outfits
    jacket_res = score_purchase_compatibility(
        {"item_name": "Light Gray Jacket", "category": "jacket", "color": "light gray"},
        items,
        occasion="work",
        season="winter",
        temperature_c=10.0,
    )
    assert jacket_res["compatibility_score"] > 0.0
    assert jacket_res["matching_outfit_count"] > 0

    # Empty wardrobe or unroutable 'uncertain' candidate returns 0.0 cleanly
    empty_res = score_purchase_compatibility(good_candidate, [])
    assert empty_res["compatibility_score"] == 0.0 and empty_res["top_matching_outfits"] == []

    uncertain_res = score_purchase_compatibility(
        {"item_name": "Unclear Item", "category": "uncertain", "predicted_category": "shirt"},
        items,
    )
    assert uncertain_res["compatibility_score"] == 0.0 and uncertain_res["top_matching_outfits"] == []

    return (
        f"shirt_compat={good_res['compatibility_score']:.4f} "
        f"(matches={good_res['matching_outfit_count']}), "
        f"jacket_compat={jacket_res['compatibility_score']:.4f}"
    )


def test_live_mvp_category_encoding_in_ml_predictor() -> str:
    """Case 9: Verify all 9 live MVP categories, synthetic roles, and unknown categories encode accurately."""
    expected_live = {
        "shirt": 0.0,
        "T-shirt": 0.0,
        "jeans": 1.0,
        "trousers": 1.0,
        "skirt": 1.0,
        "jacket": 2.0,
        "shoes": 3.0,
        "accessories": 4.0,
        "dress": 5.0,
    }
    expected_synthetic = {
        "tops": 0.0,
        "bottoms": 1.0,
        "outerwear": 2.0,
        "shoes": 3.0,
        "accessories": 4.0,
        "dresses": 5.0,
    }
    unknowns = ["uncertain", "cape", ""]

    items = []
    for idx, cat in enumerate([*expected_live.keys(), *expected_synthetic.keys(), *unknowns]):
        items.append(
            {
                "id": f"cat-item-{idx}-{cat or 'empty'}",
                "name": f"Item {cat}",
                "category": cat,
                "season": "all_season",
                "purchase_price": 1000.0,
                "is_synthetic": True,
            }
        )

    rows, _, _, _ = build_item_features_at_cutoff(
        items,
        [],
        cutoff_time="2026-12-07T00:00:00+00:00",
    )
    cat_id_by_name = {row["item"]["name"]: row["features"][7] for row in rows}

    for cat, expected_val in expected_live.items():
        assert cat_id_by_name[f"Item {cat}"] == expected_val, (
            f"Live MVP category {cat!r} encoded as {cat_id_by_name[f'Item {cat}']}, expected {expected_val}"
        )
    for cat, expected_val in expected_synthetic.items():
        assert cat_id_by_name[f"Item {cat}"] == expected_val
    for cat in unknowns:
        assert cat_id_by_name[f"Item {cat}"] == -1.0

    # End-to-end ML prediction on live MVP categories should succeed cleanly without -1 fallback
    uid = uuid.uuid4()
    live_items = [
        {"id": str(uuid.uuid4()), "user_id": str(uid), "name": "Live Shirt", "category": "shirt"},
        {"id": str(uuid.uuid4()), "user_id": str(uid), "name": "Live Jeans", "category": "jeans"},
    ]
    base_dt = datetime(2026, 10, 15, 12, 0, tzinfo=timezone.utc)
    live_logs = [
        {
            "id": f"log-{i}",
            "user_id": str(uid),
            "clothing_item_id": live_items[i % 2]["id"],
            "worn_at": (base_dt + timedelta(days=i * 2)).isoformat(),
        }
        for i in range(12)
    ]
    pred_out = predict_usage_from_records(
        uid,
        live_items,
        live_logs,
        mode="ml",
        cutoff_time="2026-12-07T00:00:00+00:00",
    )
    assert pred_out["summary"]["forecasted_items"] == 2
    assert CATEGORY_INDEX["tops"] == 0 and CATEGORY_INDEX["dresses"] == 5
    return f"all 9 MVP categories mapped ({len(expected_live)}), 6 synthetic preserved, 3 unknown=-1.0"


def test_nested_vision_metadata_normalization_and_precedence() -> str:
    """Case 10: Verify attributes['vision_analysis'] support and strict top-level precedence."""
    # 1. Nested vision_analysis fallback when category is uncertain and color is absent
    nested_item = normalize_clothing_item(
        {
            "id": uuid.uuid4(),
            "name": "Nested Vision Shirt",
            "category": "uncertain",
            "color": None,
            "attributes": {
                "vision_analysis": {
                    "predicted_category": "shirt",
                    "color_palette_names": ["off-white", "navy"],
                }
            },
        },
        fallback_uncertain_to_predicted=True,
    )
    assert nested_item is not None
    assert nested_item["category"] == "shirt"
    assert nested_item["color"] == "ivory"

    # 2. Missing vision_analysis fields fail gracefully without errors
    missing_fields_item = normalize_clothing_item(
        {
            "id": uuid.uuid4(),
            "name": "Missing Vision Fields",
            "category": "uncertain",
            "attributes": {"vision_analysis": {}},
        },
        fallback_uncertain_to_predicted=True,
    )
    assert missing_fields_item is not None
    assert missing_fields_item["category"] == "uncertain"
    assert missing_fields_item["color"] is None

    # 3. Conflicting metadata: explicit manual category & color are never overwritten
    manual_conflict_item = normalize_clothing_item(
        {
            "id": uuid.uuid4(),
            "name": "Manual Override Garment",
            "category": "jeans",
            "color": "charcoal",
            "attributes": {
                "predicted_category": "skirt",
                "vision_analysis": {
                    "predicted_category": "dress",
                    "color_palette_names": ["pink"],
                },
            },
        },
        fallback_uncertain_to_predicted=True,
    )
    assert manual_conflict_item is not None
    assert manual_conflict_item["category"] == "jeans"
    assert manual_conflict_item["color"] == "charcoal"

    # 4. Precedence when category IS uncertain: top-level > attributes > attributes.vision_analysis
    top_precedence_item = normalize_clothing_item(
        {
            "id": uuid.uuid4(),
            "name": "Top-Level Wins",
            "category": "uncertain",
            "predicted_category": "T-shirt",
            "color_palette_names": ["maroon"],
            "attributes": {
                "predicted_category": "jacket",
                "color_palette_names": ["green"],
                "vision_analysis": {
                    "predicted_category": "dress",
                    "color_palette_names": ["pink"],
                },
            },
        },
        fallback_uncertain_to_predicted=True,
    )
    assert top_precedence_item is not None
    assert top_precedence_item["category"] == "T-shirt"
    assert top_precedence_item["color"] == "burgundy"

    attr_precedence_item = normalize_clothing_item(
        {
            "id": uuid.uuid4(),
            "name": "Attr Level Wins Over Nested",
            "category": "uncertain",
            "attributes": {
                "predicted_category": "jacket",
                "color_palette_names": ["light gray"],
                "vision_analysis": {
                    "predicted_category": "dress",
                    "color_palette_names": ["pink"],
                },
            },
        },
        fallback_uncertain_to_predicted=True,
    )
    assert attr_precedence_item is not None
    assert attr_precedence_item["category"] == "jacket"
    assert attr_precedence_item["color"] == "gray"
    return "nested vision_analysis fallback, missing fields, conflict & precedence verified"


def test_traditional_streetwear_western_occasion_scoring() -> str:
    """Case 11: Verify Traditional, Streetwear, and Western occasion targets and tag synonyms."""
    traditional_cand = {
        "items": [
            {"id": "t1", "category": "shirt", "attributes": {"formality": "formal", "occasions": ["ethnic"]}},
            {"id": "t2", "category": "trousers", "attributes": {"formality": "formal", "occasions": ["traditional"]}},
        ]
    }
    streetwear_cand = {
        "items": [
            {"id": "s1", "category": "T-shirt", "attributes": {"formality": "casual", "occasions": ["streetwear"]}},
            {"id": "s2", "category": "shoes", "attributes": {"formality": "athletic", "occasions": ["casual"]}},
        ]
    }
    western_cand = {
        "items": [
            {"id": "w1", "category": "shirt", "attributes": {"formality": "smart_casual", "occasions": ["western"]}},
            {"id": "w2", "category": "jeans", "attributes": {"formality": "smart_casual", "occasions": ["date"]}},
        ]
    }

    trad_match = score_occasion(traditional_cand, occasion="Traditional")
    trad_mismatch = score_occasion(streetwear_cand, occasion="Traditional")
    assert trad_match > trad_mismatch and trad_match >= 0.90

    street_match = score_occasion(streetwear_cand, occasion="Streetwear")
    street_mismatch = score_occasion(traditional_cand, occasion="Streetwear")
    assert street_match > street_mismatch and street_match >= 0.85

    west_match = score_occasion(western_cand, occasion="Western")
    west_mismatch = score_occasion(
        {"items": [{"id": "a1", "category": "T-shirt", "attributes": {"formality": "athletic", "occasions": ["gym"]}}]},
        occasion="Western",
    )
    assert west_match > west_mismatch and west_match >= 0.85

    # Ensure deterministic ranking prefers matching outfit in end-to-end recommendation call
    uid = uuid.uuid4()
    wardrobe = [
        {
            "id": str(uuid.uuid4()),
            "user_id": str(uid),
            "name": "Embroidered Formal Kurta",
            "category": "shirt",
            "color": "ivory",
            "attributes": {"formality": "formal", "occasions": ["traditional", "ethnic"]},
        },
        {
            "id": str(uuid.uuid4()),
            "user_id": str(uid),
            "name": "Oversized Street Tee",
            "category": "T-shirt",
            "color": "black",
            "attributes": {"formality": "casual", "occasions": ["streetwear"]},
        },
        {
            "id": str(uuid.uuid4()),
            "user_id": str(uid),
            "name": "Tailored Silk Trousers",
            "category": "trousers",
            "color": "navy",
            "attributes": {"formality": "formal", "occasions": ["traditional"]},
        },
        {
            "id": str(uuid.uuid4()),
            "user_id": str(uid),
            "name": "Relaxed Cargo Jeans",
            "category": "jeans",
            "color": "indigo",
            "attributes": {"formality": "casual", "occasions": ["streetwear"]},
        },
    ]
    trad_top = recommend_outfits_from_records(wardrobe, [], occasion="Traditional", top_k=1)[0]
    street_top = recommend_outfits_from_records(wardrobe, [], occasion="Streetwear", top_k=1)[0]
    assert "Embroidered Formal Kurta" in [it["name"] for it in trad_top["items"]]
    assert "Oversized Street Tee" in [it["name"] for it in street_top["items"]]
    return f"traditional={trad_match:.4f}, streetwear={street_match:.4f}, western={west_match:.4f}"


def run_all_tests() -> int:
    """Run all adapter tests and print PASS/FAIL summary."""
    _ensure_synthetic_dataset()
    tests: list[tuple[str, Callable[[], str]]] = [
        ("1. Normalization & outfit wear-log expansion", test_normalization_types_and_outfit_expansion),
        ("2. recommend_outfits_from_records (Top-3)", test_recommend_outfits_from_records),
        ("3. predict_usage_from_records (ML & baseline)", test_predict_usage_ml_and_baseline_modes),
        ("4. Cold-start user minimum-history guard", test_cold_start_user_guard),
        ("5. Empty / invalid / incomplete wardrobes", test_empty_and_invalid_wardrobes),
        ("6. Member 3 color normalization & scorer alignment", test_member3_color_normalization_and_scorer_alignment),
        ("7. Uncertain category & missing-subcategory formality", test_uncertain_category_and_missing_subcategory_formality),
        ("8. score_purchase_compatibility", test_score_purchase_compatibility),
        ("9. Live MVP category encoding in ml_predictor", test_live_mvp_category_encoding_in_ml_predictor),
        ("10. Nested vision_analysis metadata normalization & precedence", test_nested_vision_metadata_normalization_and_precedence),
        ("11. Traditional, Streetwear & Western occasion scoring", test_traditional_streetwear_western_occasion_scoring),
    ]

    passed = 0
    for label, fn in tests:
        try:
            detail = fn()
            print(f"PASS | {label} -> {detail}")
            passed += 1
        except Exception as exc:
            print(f"FAIL | {label} -> {type(exc).__name__}: {exc}")

    failed = len(tests) - passed
    print(f"\nSummary: {passed}/{len(tests)} checks passed, {failed} failed.")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(run_all_tests())
