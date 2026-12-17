"""Deterministic candidate outfit generation for ReWear AI's synthetic test data.

Loads isolated synthetic wardrobe records (``is_synthetic == True``) and
constructs valid multi-piece and one-piece outfit candidates over MVP categories:
``shirt``, ``T-shirt``, ``jeans``, ``trousers``, ``dress``, ``skirt``,
``jacket``, ``shoes``, and ``accessories``.
"""

from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Sequence

DEFAULT_DATASET_PATH = (
    Path(__file__).resolve().parents[1] / "synthetic_data" / "output" / "synthetic_dataset.json"
)

MVP_CATEGORIES = (
    "shirt",
    "T-shirt",
    "jeans",
    "trousers",
    "dress",
    "skirt",
    "jacket",
    "shoes",
    "accessories",
)

TOP_CATEGORIES = frozenset({"shirt", "T-shirt"})
BOTTOM_CATEGORIES = frozenset({"jeans", "trousers", "skirt"})
ONE_PIECE_CATEGORIES = frozenset({"dress"})
OUTERWEAR_CATEGORIES = frozenset({"jacket"})
FOOTWEAR_CATEGORIES = frozenset({"shoes"})
ACCESSORY_CATEGORIES = frozenset({"accessories"})

# Map both exact MVP category names and backend/synthetic category+subcategory labels.
_SUBCATEGORY_TO_MVP: dict[str, str] = {
    "shirt": "shirt",
    "blouse": "shirt",
    "sweater": "shirt",
    "long_sleeve": "shirt",
    "polo": "shirt",
    "t-shirt": "T-shirt",
    "t_shirt": "T-shirt",
    "tee": "T-shirt",
    "activewear": "T-shirt",
    "jeans": "jeans",
    "denim": "jeans",
    "trousers": "trousers",
    "chinos": "trousers",
    "pants": "trousers",
    "slacks": "trousers",
    "joggers": "trousers",
    "shorts": "trousers",
    "skirt": "skirt",
    "dress": "dress",
    "jumpsuit": "dress",
    "one_piece": "dress",
    "jacket": "jacket",
    "coat": "jacket",
    "raincoat": "jacket",
    "blazer": "jacket",
    "cardigan": "jacket",
    "shoes": "shoes",
    "sneakers": "shoes",
    "boots": "shoes",
    "loafers": "shoes",
    "athletic_shoes": "shoes",
    "heels": "shoes",
    "sandals": "shoes",
    "accessories": "accessories",
    "accessory": "accessories",
    "belt": "accessories",
    "scarf": "accessories",
    "bag": "accessories",
    "hat": "accessories",
}

_CATEGORY_TO_MVP: dict[str, str] = {
    "shirt": "shirt",
    "shirts": "shirt",
    "t-shirt": "T-shirt",
    "t-shirts": "T-shirt",
    "t_shirt": "T-shirt",
    "tshirt": "T-shirt",
    "top": "shirt",
    "tops": "shirt",
    "jeans": "jeans",
    "trousers": "trousers",
    "trouser": "trousers",
    "pants": "trousers",
    "bottom": "trousers",
    "bottoms": "trousers",
    "skirt": "skirt",
    "skirts": "skirt",
    "dress": "dress",
    "dresses": "dress",
    "jacket": "jacket",
    "jackets": "jacket",
    "coat": "jacket",
    "outerwear": "jacket",
    "shoes": "shoes",
    "shoe": "shoes",
    "footwear": "shoes",
    "accessories": "accessories",
    "accessory": "accessories",
}

_GENDER_ALIASES: dict[str, str] = {
    "male": "male",
    "men": "male",
    "mens": "male",
    "man": "male",
    "female": "female",
    "women": "female",
    "womens": "female",
    "woman": "female",
    "unisex": "unisex",
    "prefer_not_to_say": "unisex",
    "all": "unisex",
}


def normalize_gender_preference(raw: Any) -> str | None:
    """Normalize a user gender/style preference into male, female, or unisex."""
    if raw is None:
        return None
    cleaned = str(raw).strip().lower().replace("-", "_").replace(" ", "_")
    if not cleaned:
        return None
    return _GENDER_ALIASES.get(cleaned)


def is_item_allowed_for_gender(
    item: dict[str, Any],
    gender_preference: str | None,
) -> bool:
    """Filter incompatible gendered garments unless explicitly opted in."""
    normalized_pref = normalize_gender_preference(gender_preference)
    if normalized_pref is None or normalized_pref == "unisex":
        return True

    raw_attrs = item.get("attributes")
    attrs = raw_attrs if isinstance(raw_attrs, dict) else {}

    if attrs.get("unisex") is True:
        return True

    opt_in = attrs.get("include_for_genders")
    if isinstance(opt_in, (list, tuple, set)):
        allowed = {normalize_gender_preference(g) for g in opt_in}
        if normalized_pref in allowed or "unisex" in allowed:
            return True

    item_gender = normalize_gender_preference(item.get("gender") or attrs.get("gender"))
    if item_gender is not None:
        if item_gender == "unisex" or item_gender == normalized_pref:
            return True
        return False

    mvp_cat = normalize_mvp_category(item)
    if normalized_pref == "male" and mvp_cat in {"dress", "skirt"}:
        return False

    return True

_USER_PROFILE_ALIASES: dict[str, str] = {
    "syn_user_active": "active",
    "active": "active",
    "syn_user_sparse": "sparse_history",
    "sparse": "sparse_history",
    "sparse_history": "sparse_history",
}


@dataclass(frozen=True)
class SyntheticUserWardrobe:
    """Isolated synthetic wardrobe slice for a single test user."""

    user: dict[str, Any]
    clothing_items: list[dict[str, Any]]
    wear_logs: list[dict[str, Any]]


def normalize_mvp_category(item: dict[str, Any]) -> str | None:
    """Normalize an item's category/subcategory into one of the 9 MVP categories."""
    subcategory = str(item.get("subcategory") or "").strip().lower()
    if subcategory in _SUBCATEGORY_TO_MVP:
        return _SUBCATEGORY_TO_MVP[subcategory]

    category = str(item.get("category") or "").strip().lower()
    if category in _CATEGORY_TO_MVP:
        return _CATEGORY_TO_MVP[category]

    return None


def _resolve_synthetic_user(users: Sequence[dict[str, Any]], user_id: str) -> dict[str, Any]:
    """Find a synthetic user by exact ID or friendly synthetic profile alias."""
    synthetic_users = [user for user in users if user.get("is_synthetic") is True]

    for user in synthetic_users:
        if user.get("id") == user_id:
            return user

    alias_profile = _USER_PROFILE_ALIASES.get(user_id.strip().lower())
    if alias_profile is not None:
        for user in synthetic_users:
            if user.get("profile_type") == alias_profile:
                return user

    available = [
        f"{user.get('id')} ({user.get('profile_type', 'unknown')})" for user in synthetic_users
    ]
    raise ValueError(
        f"No synthetic user found matching '{user_id}'. Available synthetic users: {available}"
    )


def load_synthetic_user_data(
    user_id: str,
    dataset_path: str | Path = DEFAULT_DATASET_PATH,
    include_wear_logs: bool = True,
) -> SyntheticUserWardrobe:
    """Load synthetic items and optional wear logs for a given synthetic user.

    Strictly filters every record to ``is_synthetic is True`` and excludes
    archived clothing items so real pilot or production data can never leak in.
    """
    path = Path(dataset_path)
    if not path.exists():
        raise FileNotFoundError(f"Synthetic dataset not found at: {path}")

    with path.open("r", encoding="utf-8") as fh:
        payload = json.load(fh)

    if payload.get("metadata", {}).get("is_synthetic") is not True:
        raise ValueError("Dataset metadata must have 'is_synthetic': true.")

    user = _resolve_synthetic_user(payload.get("users", []), user_id)
    resolved_user_id = user["id"]

    clothing_items = [
        item
        for item in payload.get("clothing_items", [])
        if item.get("is_synthetic") is True
        and item.get("user_id") == resolved_user_id
        and not item.get("is_archived", False)
    ]
    clothing_items.sort(key=lambda item: (str(item.get("id", "")), str(item.get("name", ""))))

    wear_logs: list[dict[str, Any]] = []
    if include_wear_logs:
        wear_logs = [
            log
            for log in payload.get("wear_logs", [])
            if log.get("is_synthetic") is True and log.get("user_id") == resolved_user_id
        ]
        wear_logs.sort(key=lambda log: (str(log.get("worn_at", "")), str(log.get("id", ""))))

    return SyntheticUserWardrobe(
        user=user,
        clothing_items=clothing_items,
        wear_logs=wear_logs,
    )


def _build_candidate_record(
    outfit_type: str,
    roles: dict[str, dict[str, Any]],
) -> dict[str, Any]:
    """Construct a standardized candidate outfit dictionary with a stable ID."""
    ordered_roles = ("dress", "top", "bottom", "outerwear", "shoes", "accessory")
    items = [roles[role] for role in ordered_roles if role in roles]
    item_ids = [str(item["id"]) for item in items]
    signature = "|".join(sorted(item_ids))
    candidate_id = f"cand_{hashlib.sha1(signature.encode('utf-8')).hexdigest()[:12]}"

    return {
        "candidate_id": candidate_id,
        "outfit_type": outfit_type,
        "item_ids": item_ids,
        "items": items,
        "roles": roles,
        "mvp_categories": [normalize_mvp_category(item) for item in items],
        "is_synthetic": all(item.get("is_synthetic") is True for item in items),
    }


def _partition_items_by_role(
    clothing_items: Sequence[dict[str, Any]],
    *,
    gender_preference: str | None = None,
) -> dict[str, list[dict[str, Any]]]:
    """Partition clothing items into deterministic MVP role buckets."""
    buckets: dict[str, list[dict[str, Any]]] = {
        "tops": [],
        "bottoms": [],
        "dresses": [],
        "outerwear": [],
        "shoes": [],
        "accessories": [],
    }
    sorted_items = sorted(
        clothing_items,
        key=lambda item: (str(item.get("id", "")), str(item.get("name", ""))),
    )

    for item in sorted_items:
        if item.get("is_synthetic") is not True or item.get("is_archived", False):
            continue
        if not is_item_allowed_for_gender(item, gender_preference):
            continue
        mvp_cat = normalize_mvp_category(item)
        if mvp_cat in TOP_CATEGORIES:
            buckets["tops"].append(item)
        elif mvp_cat in BOTTOM_CATEGORIES:
            buckets["bottoms"].append(item)
        elif mvp_cat in ONE_PIECE_CATEGORIES:
            buckets["dresses"].append(item)
        elif mvp_cat in OUTERWEAR_CATEGORIES:
            buckets["outerwear"].append(item)
        elif mvp_cat in FOOTWEAR_CATEGORIES:
            buckets["shoes"].append(item)
        elif mvp_cat in ACCESSORY_CATEGORIES:
            buckets["accessories"].append(item)

    return buckets


def generate_candidate_outfits(
    clothing_items: Sequence[dict[str, Any]],
    max_candidates: int = 200,
    include_optional_layers: bool = True,
    gender_preference: str | None = None,
) -> list[dict[str, Any]]:
    """Generate deterministic valid candidate outfits capped at ``max_candidates``.

    Valid templates:
    - Multi-piece: top (``shirt``/``T-shirt``) + bottom (``jeans``/``trousers``/``skirt``)
      plus optional ``jacket``, ``shoes``, and/or ``accessories``.
    - One-piece: ``dress`` plus optional ``jacket``, ``shoes``, and/or ``accessories``.

    Candidates are emitted in stratified layering tiers across base outfits so
    every valid base combination has coverage before deeper accessory/layer
    permutations fill the candidate budget.
    """
    if max_candidates < 1:
        raise ValueError("max_candidates must be at least 1.")

    buckets = _partition_items_by_role(
        clothing_items,
        gender_preference=gender_preference,
    )

    base_outfits: list[tuple[str, dict[str, dict[str, Any]]]] = []
    for top in buckets["tops"]:
        for bottom in buckets["bottoms"]:
            base_outfits.append(("multi_piece", {"top": top, "bottom": bottom}))
    for dress in buckets["dresses"]:
        base_outfits.append(("one_piece", {"dress": dress}))

    if not base_outfits:
        return []

    outerwear_opts: list[dict[str, Any] | None] = [None]
    shoes_opts: list[dict[str, Any] | None] = [None]
    accessory_opts: list[dict[str, Any] | None] = [None]
    if include_optional_layers:
        outerwear_opts.extend(buckets["outerwear"])
        shoes_opts.extend(buckets["shoes"])
        accessory_opts.extend(buckets["accessories"])

    # Prioritize practical combinations (with shoes, then outerwear, then accessories)
    # and iterate tier-first across all bases to avoid starving later tops/bottoms.
    optional_combos: list[tuple[dict[str, Any] | None, dict[str, Any] | None, dict[str, Any] | None]] = []
    for jacket in outerwear_opts:
        for shoe in shoes_opts:
            for accessory in accessory_opts:
                optional_combos.append((jacket, shoe, accessory))

    optional_combos.sort(
        key=lambda combo: (
            0 if combo[1] is not None else 1,  # Prefer outfits with footwear first
            (1 if combo[0] is not None else 0) + (1 if combo[2] is not None else 0),
            str(combo[0]["id"]) if combo[0] is not None else "",
            str(combo[1]["id"]) if combo[1] is not None else "",
            str(combo[2]["id"]) if combo[2] is not None else "",
        )
    )

    candidates: list[dict[str, Any]] = []
    seen_signatures: set[tuple[str, ...]] = set()

    for jacket, shoe, accessory in optional_combos:
        for outfit_type, base_roles in base_outfits:
            roles = dict(base_roles)
            if jacket is not None:
                roles["outerwear"] = jacket
            if shoe is not None:
                roles["shoes"] = shoe
            if accessory is not None:
                roles["accessory"] = accessory

            signature = tuple(sorted(str(item["id"]) for item in roles.values()))
            if signature in seen_signatures:
                continue
            seen_signatures.add(signature)
            candidates.append(_build_candidate_record(outfit_type, roles))

            if len(candidates) >= max_candidates:
                return candidates

    return candidates
