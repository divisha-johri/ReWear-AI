"""Generate an isolated synthetic wardrobe and wear-log dataset for ML testing.

All generated entities carry ``"is_synthetic": True`` and must remain strictly
separated from real pilot-study exports and production databases.
"""

from __future__ import annotations

import argparse
import json
import random
import uuid
from dataclasses import dataclass
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any

NAMESPACE_SYNTHETIC = uuid.UUID("7f3b9c1a-4b7e-4b2f-9f63-3e1d6b8a4201")
DEFAULT_OUTPUT_PATH = Path(__file__).resolve().parent / "output" / "synthetic_dataset.json"
DEFAULT_REFERENCE_DATE = datetime(2026, 12, 6, 12, 0, 0, tzinfo=timezone.utc)

WEATHER_PROFILES: dict[str, tuple[tuple[str, float, float], ...]] = {
    "temperate": (
        ("sunny", 16.0, 24.0),
        ("cloudy", 11.0, 18.0),
        ("rainy", 9.0, 15.0),
        ("cool", 5.0, 12.0),
    ),
    "continental": (
        ("sunny", 14.0, 26.0),
        ("cloudy", 6.0, 16.0),
        ("cool", -1.0, 9.0),
        ("rainy", 7.0, 14.0),
    ),
}

ITEM_TEMPLATES: tuple[dict[str, Any], ...] = (
    # Tops (INR prices)
    {"name": "Oxford Button-Down Shirt", "category": "tops", "subcategory": "shirt", "color": "white", "season": "all_season", "material": "cotton", "price": 2199.00, "formality": "smart_casual", "occasions": ("work", "social")},
    {"name": "Heavyweight Crewneck Tee", "category": "tops", "subcategory": "t-shirt", "color": "charcoal", "season": "all_season", "material": "cotton", "price": 799.00, "formality": "casual", "occasions": ("casual", "work")},
    {"name": "Merino Knit Sweater", "category": "tops", "subcategory": "sweater", "color": "navy", "season": "winter", "material": "merino_wool", "price": 3499.00, "formality": "smart_casual", "occasions": ("work", "casual", "social")},
    {"name": "Linen Relaxed Shirt", "category": "tops", "subcategory": "shirt", "color": "olive", "season": "summer", "material": "linen", "price": 2499.00, "formality": "casual", "occasions": ("casual", "social")},
    {"name": "Striped Breton Long-Sleeve", "category": "tops", "subcategory": "long_sleeve", "color": "navy", "season": "spring", "material": "cotton", "price": 1299.00, "formality": "casual", "occasions": ("casual", "social")},
    {"name": "Ribbed Turtleneck", "category": "tops", "subcategory": "sweater", "color": "black", "season": "winter", "material": "wool_blend", "price": 2299.00, "formality": "smart_casual", "occasions": ("work", "formal")},
    {"name": "Technical Running Tee", "category": "tops", "subcategory": "activewear", "color": "slate_blue", "season": "all_season", "material": "polyester", "price": 899.00, "formality": "athletic", "occasions": ("athletic",)},
    {"name": "Silk Camp Collar Blouse", "category": "tops", "subcategory": "blouse", "color": "cream", "season": "summer", "material": "silk", "price": 3299.00, "formality": "formal", "occasions": ("formal", "social")},
    # Bottoms (INR prices)
    {"name": "Selvedge Straight Jeans", "category": "bottoms", "subcategory": "jeans", "color": "indigo", "season": "all_season", "material": "denim", "price": 3499.00, "formality": "casual", "occasions": ("casual", "social")},
    {"name": "Tailored Chino Trousers", "category": "bottoms", "subcategory": "chinos", "color": "khaki", "season": "all_season", "material": "cotton_twill", "price": 2599.00, "formality": "smart_casual", "occasions": ("work", "social")},
    {"name": "Pleated Wool Trousers", "category": "bottoms", "subcategory": "trousers", "color": "charcoal", "season": "fall", "material": "wool", "price": 3999.00, "formality": "formal", "occasions": ("work", "formal")},
    {"name": "Relaxed Black Denim", "category": "bottoms", "subcategory": "jeans", "color": "black", "season": "all_season", "material": "denim", "price": 2799.00, "formality": "casual", "occasions": ("casual", "social")},
    {"name": "Linen Drawstring Shorts", "category": "bottoms", "subcategory": "shorts", "color": "sand", "season": "summer", "material": "linen", "price": 1299.00, "formality": "casual", "occasions": ("casual",)},
    {"name": "Track Training Joggers", "category": "bottoms", "subcategory": "joggers", "color": "black", "season": "all_season", "material": "nylon_blend", "price": 1699.00, "formality": "athletic", "occasions": ("athletic", "casual")},
    # Outerwear (INR prices)
    {"name": "Wool Overcoat", "category": "outerwear", "subcategory": "coat", "color": "camel", "season": "winter", "material": "wool", "price": 6499.00, "formality": "formal", "occasions": ("work", "formal", "social")},
    {"name": "Waxed Field Jacket", "category": "outerwear", "subcategory": "jacket", "color": "olive", "season": "fall", "material": "waxed_cotton", "price": 4999.00, "formality": "casual", "occasions": ("casual", "social")},
    {"name": "Packable Rain Shell", "category": "outerwear", "subcategory": "raincoat", "color": "navy", "season": "all_season", "material": "nylon", "price": 3499.00, "formality": "casual", "occasions": ("casual", "work", "athletic")},
    {"name": "Structured Blazer", "category": "outerwear", "subcategory": "blazer", "color": "navy", "season": "all_season", "material": "wool_blend", "price": 5499.00, "formality": "formal", "occasions": ("work", "formal")},
    # Shoes (INR prices)
    {"name": "Minimalist Leather Sneakers", "category": "shoes", "subcategory": "sneakers", "color": "white", "season": "all_season", "material": "leather", "price": 3699.00, "formality": "casual", "occasions": ("casual", "work", "social")},
    {"name": "Chelsea Leather Boots", "category": "shoes", "subcategory": "boots", "color": "dark_brown", "season": "fall", "material": "leather", "price": 5499.00, "formality": "smart_casual", "occasions": ("work", "social", "formal")},
    {"name": "Cushioned Running Shoes", "category": "shoes", "subcategory": "athletic_shoes", "color": "grey", "season": "all_season", "material": "mesh", "price": 3999.00, "formality": "athletic", "occasions": ("athletic",)},
    {"name": "Suede Loafers", "category": "shoes", "subcategory": "loafers", "color": "espresso", "season": "spring", "material": "suede", "price": 4299.00, "formality": "smart_casual", "occasions": ("work", "formal", "social")},
    # Accessories (INR prices)
    {"name": "Full-Grain Dress Belt", "category": "accessories", "subcategory": "belt", "color": "dark_brown", "season": "all_season", "material": "leather", "price": 999.00, "formality": "smart_casual", "occasions": ("work", "formal", "social")},
    {"name": "Cashmere Scarf", "category": "accessories", "subcategory": "scarf", "color": "burgundy", "season": "winter", "material": "cashmere", "price": 1999.00, "formality": "smart_casual", "occasions": ("work", "casual", "social")},
)

BRANDS = ("Everlane", "Uniqlo", "COS", "Patagonia", "J.Crew", "Muji", "Arket")


@dataclass(frozen=True)
class SyntheticUserSpec:
    """Configuration for generating a synthetic test user profile."""

    key: str
    profile_type: str
    full_name: str
    email: str
    climate_zone: str
    size: str
    style_preferences: dict[str, Any]
    item_count: int
    dormant_item_count: int
    wear_log_count: int
    history_window_days: int


USER_SPECS: tuple[SyntheticUserSpec, ...] = (
    SyntheticUserSpec(
        key="user_active_01",
        profile_type="active",
        full_name="Synthetic Active Tester",
        email="synthetic.active@rewear.example",
        climate_zone="temperate",
        size="M",
        style_preferences={
            "aesthetics": ["minimalist", "smart_casual"],
            "preferred_colors": ["navy", "white", "charcoal", "olive"],
            "primary_occasions": ["work", "casual", "social"],
        },
        item_count=24,
        dormant_item_count=4,
        wear_log_count=72,
        history_window_days=60,
    ),
    SyntheticUserSpec(
        key="user_sparse_01",
        profile_type="sparse_history",
        full_name="Synthetic Sparse Tester",
        email="synthetic.sparse@rewear.example",
        climate_zone="continental",
        size="L",
        style_preferences={
            "aesthetics": ["casual", "functional"],
            "preferred_colors": ["black", "indigo", "khaki"],
            "primary_occasions": ["casual", "work"],
        },
        item_count=12,
        dormant_item_count=8,
        wear_log_count=5,
        history_window_days=14,
    ),
)


def _deterministic_uuid(label: str) -> str:
    """Return a reproducible UUID string derived from a stable label."""
    return str(uuid.uuid5(NAMESPACE_SYNTHETIC, label))


def _build_user_record(spec: SyntheticUserSpec, reference_now: datetime) -> dict[str, Any]:
    """Create a synthetic user record aligned with the backend User model."""
    created_at = (reference_now - timedelta(days=max(spec.history_window_days + 5, 30))).isoformat()
    return {
        "id": _deterministic_uuid(spec.key),
        "email": spec.email,
        "full_name": spec.full_name,
        "climate_zone": spec.climate_zone,
        "style_preferences": spec.style_preferences,
        "is_active": True,
        "profile_type": spec.profile_type,
        "created_at": created_at,
        "is_synthetic": True,
    }


def _build_clothing_items(
    spec: SyntheticUserSpec,
    user_id: str,
    rng: random.Random,
    reference_now: datetime,
) -> tuple[list[dict[str, Any]], dict[str, tuple[str, ...]]]:
    """Generate synthetic ClothingItem records and return item-occasion metadata."""
    selected_templates = list(ITEM_TEMPLATES[: spec.item_count])
    items: list[dict[str, Any]] = []
    occasions_by_item: dict[str, tuple[str, ...]] = {}

    for idx, tpl in enumerate(selected_templates):
        item_id = _deterministic_uuid(f"{spec.key}:item:{idx}:{tpl['name']}")
        days_owned = rng.randint(max(spec.history_window_days + 10, 45), 420)
        purchase_dt = (reference_now.date() - timedelta(days=days_owned)).isoformat()

        items.append(
            {
                "id": item_id,
                "user_id": user_id,
                "name": tpl["name"],
                "category": tpl["category"],
                "subcategory": tpl["subcategory"],
                "color": tpl["color"],
                "brand": rng.choice(BRANDS),
                "size": spec.size,
                "season": tpl["season"],
                "material": tpl["material"],
                "image_url": None,
                "purchase_price": round(float(tpl["price"]), 2),
                "currency": "INR",
                "purchase_date": purchase_dt,
                "wear_count": 0,
                "last_worn_at": None,
                "is_archived": False,
                "attributes": {
                    "formality": tpl["formality"],
                    "occasions": list(tpl["occasions"]),
                },
                "is_synthetic": True,
            }
        )
        occasions_by_item[item_id] = tuple(tpl["occasions"])

    return items, occasions_by_item


def _build_wear_logs(
    spec: SyntheticUserSpec,
    user_id: str,
    items: list[dict[str, Any]],
    occasions_by_item: dict[str, tuple[str, ...]],
    rng: random.Random,
    reference_now: datetime,
) -> list[dict[str, Any]]:
    """Generate synthetic WearLog records and synchronize item wear_count/last_worn_at."""
    active_pool_size = max(1, len(items) - spec.dormant_item_count)
    eligible_items = items[:active_pool_size]

    # Weight earlier items slightly higher so realistic staple vs. occasional skew emerges.
    weights = [1.0 / (0.35 * idx + 1.0) for idx in range(len(eligible_items))]
    weather_options = WEATHER_PROFILES[spec.climate_zone]
    logs: list[dict[str, Any]] = []

    for log_idx in range(spec.wear_log_count):
        chosen_item = rng.choices(eligible_items, weights=weights, k=1)[0]
        item_id = chosen_item["id"]
        days_ago = rng.randint(0, max(spec.history_window_days - 1, 1))
        hour = rng.randint(7, 20)
        minute = rng.choice((0, 15, 30, 45))
        worn_dt = (reference_now - timedelta(days=days_ago)).replace(
            hour=hour,
            minute=minute,
            second=0,
            microsecond=0,
        )

        weather_condition, temp_low, temp_high = rng.choice(weather_options)
        temperature_c = round(rng.uniform(temp_low, temp_high), 1)
        occasion = rng.choice(occasions_by_item[item_id])

        logs.append(
            {
                "id": _deterministic_uuid(f"{spec.key}:wear_log:{log_idx}"),
                "user_id": user_id,
                "clothing_item_id": item_id,
                "outfit_id": None,
                "worn_at": worn_dt.isoformat(),
                "occasion": occasion,
                "weather_condition": weather_condition,
                "temperature_c": temperature_c,
                "notes": f"Synthetic {spec.profile_type} wear event for {occasion}.",
                "is_synthetic": True,
            }
        )

        chosen_item["wear_count"] += 1
        previous_last_worn = chosen_item["last_worn_at"]
        if previous_last_worn is None or worn_dt.isoformat() > previous_last_worn:
            chosen_item["last_worn_at"] = worn_dt.isoformat()

    logs.sort(key=lambda entry: entry["worn_at"])
    return logs


def generate_synthetic_dataset(
    seed: int = 42,
    reference_now: datetime = DEFAULT_REFERENCE_DATE,
) -> dict[str, Any]:
    """Build the complete synthetic dataset with active and sparse-history users."""
    rng = random.Random(seed)
    users: list[dict[str, Any]] = []
    clothing_items: list[dict[str, Any]] = []
    wear_logs: list[dict[str, Any]] = []
    profile_summary: dict[str, dict[str, int]] = {}

    for spec in USER_SPECS:
        user = _build_user_record(spec, reference_now)
        user_items, occasions_by_item = _build_clothing_items(spec, user["id"], rng, reference_now)
        user_logs = _build_wear_logs(
            spec,
            user["id"],
            user_items,
            occasions_by_item,
            rng,
            reference_now,
        )

        users.append(user)
        clothing_items.extend(user_items)
        wear_logs.extend(user_logs)

        worn_items_count = sum(1 for item in user_items if item["wear_count"] > 0)
        profile_summary[spec.profile_type] = {
            "clothing_items": len(user_items),
            "worn_items": worn_items_count,
            "unworn_items": len(user_items) - worn_items_count,
            "wear_logs": len(user_logs),
        }

    wear_logs.sort(key=lambda entry: entry["worn_at"])

    return {
        "metadata": {
            "is_synthetic": True,
            "warning": "ISOLATED SYNTHETIC TEST DATA — DO NOT USE IN PILOT OR PUBLICATION METRICS",
            "generator": "ml/synthetic_data/generate_synthetic_data.py",
            "currency": "INR",
            "seed": seed,
            "reference_date": date.isoformat(reference_now.date()),
            "counts": {
                "users": len(users),
                "clothing_items": len(clothing_items),
                "wear_logs": len(wear_logs),
            },
            "profiles": profile_summary,
        },
        "users": users,
        "clothing_items": clothing_items,
        "wear_logs": wear_logs,
    }


def save_dataset(dataset: dict[str, Any], output_path: Path) -> Path:
    """Write the synthetic dataset JSON to disk, creating parent directories if needed."""
    output_path.parent.mkdir(parents=True, exist_ok=True)
    with output_path.open("w", encoding="utf-8") as fh:
        json.dump(dataset, fh, indent=2)
        fh.write("\n")
    return output_path


def parse_args() -> argparse.Namespace:
    """Parse CLI arguments for synthetic dataset generation."""
    parser = argparse.ArgumentParser(
        description="Generate isolated synthetic clothing items and wear logs for ReWear AI.",
    )
    parser.add_argument(
        "--seed",
        type=int,
        default=42,
        help="Random seed for reproducible synthetic generation (default: 42).",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=DEFAULT_OUTPUT_PATH,
        help=f"Output JSON file path (default: {DEFAULT_OUTPUT_PATH}).",
    )
    return parser.parse_args()


def main() -> None:
    """CLI entrypoint to generate and save the synthetic dataset."""
    args = parse_args()
    dataset = generate_synthetic_dataset(seed=args.seed)
    saved_path = save_dataset(dataset, args.output)
    counts = dataset["metadata"]["counts"]
    print(
        f"Generated synthetic dataset at {saved_path} "
        f"(users={counts['users']}, items={counts['clothing_items']}, wear_logs={counts['wear_logs']})."
    )


if __name__ == "__main__":
    main()
