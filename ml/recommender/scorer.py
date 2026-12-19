"""Weighted multi-factor outfit scoring and ranking for ReWear AI.

Computes candidate outfit score:
    S = w1*C + w2*O + w3*W + w4*P + w5*U
with default weights w1=0.20, w2=0.25, w3=0.20, w4=0.20, w5=0.15.
"""

from __future__ import annotations

from collections import Counter
from datetime import datetime, timezone
from itertools import combinations
from typing import Any, Mapping, Sequence

try:
    from ml.recommender.candidate_gen import (
        DEFAULT_DATASET_PATH,
        generate_candidate_outfits,
        load_synthetic_user_data,
        normalize_mvp_category,
    )
except ImportError:  # Support direct execution: python3 ml/recommender/scorer.py
    from candidate_gen import (  # type: ignore[no-redef]
        DEFAULT_DATASET_PATH,
        generate_candidate_outfits,
        load_synthetic_user_data,
        normalize_mvp_category,
    )

DEFAULT_WEIGHTS: dict[str, float] = {
    "C": 0.20,  # Colour & style compatibility
    "O": 0.25,  # Occasion match
    "W": 0.20,  # Weather / season fit
    "P": 0.20,  # Personal preference (leakage-free)
    "U": 0.15,  # Usage balance (rewards underused / dormant items)
}

SCORE_KEYS = ("C", "O", "W", "P", "U")

NEUTRAL_COLORS = frozenset(
    {
        "white",
        "off-white",
        "off_white",
        "black",
        "charcoal",
        "grey",
        "gray",
        "light gray",
        "light_gray",
        "navy",
        "indigo",
        "cream",
        "sand",
        "khaki",
        "beige",
        "tan",
        "camel",
        "dark_brown",
        "espresso",
        "brown",
        "ivory",
    }
)

CLASHING_COLOR_PAIRS = frozenset(
    {
        frozenset({"red", "green"}),
        frozenset({"orange", "purple"}),
        frozenset({"burgundy", "orange"}),
        frozenset({"maroon", "orange"}),
        frozenset({"pink", "orange"}),
        frozenset({"yellow", "purple"}),
        frozenset({"red", "pink"}),
    }
)

FORMALITY_LEVEL: dict[str, int] = {
    "athletic": 0,
    "casual": 1,
    "smart_casual": 2,
    "formal": 3,
}

OCCASION_TARGET_FORMALITY: dict[str, tuple[int, ...]] = {
    "athletic": (0, 1),
    "lounging": (0, 1),
    "casual": (1, 2),
    "college": (1, 2),
    "social": (1, 2),
    "streetwear": (1, 0),
    "smart_casual": (2, 1),
    "western": (2, 1),
    "date": (2, 1),
    "work": (2, 3),
    "party": (2, 3),
    "formal": (3, 2),
    "ethnic": (3, 2),
    "traditional": (3, 2),
}

OCCASION_TAG_SYNONYMS: dict[str, frozenset[str]] = {
    "athletic": frozenset({"athletic", "gym", "workout"}),
    "lounging": frozenset({"casual", "lounging", "athletic"}),
    "casual": frozenset({"casual", "college", "social"}),
    "college": frozenset({"college", "casual", "smart_casual"}),
    "social": frozenset({"social", "casual", "party", "date", "work"}),
    "streetwear": frozenset({"streetwear", "casual", "college", "social", "athletic"}),
    "smart_casual": frozenset({"work", "social", "casual", "college", "date", "smart_casual"}),
    "western": frozenset({"western", "smart_casual", "casual", "social", "date", "party"}),
    "date": frozenset({"date", "social", "party", "smart_casual", "formal"}),
    "work": frozenset({"work", "formal", "smart_casual"}),
    "party": frozenset({"party", "social", "date", "formal", "smart_casual"}),
    "formal": frozenset({"formal", "work", "party", "ethnic", "traditional", "social"}),
    "ethnic": frozenset({"ethnic", "traditional", "formal", "party", "social"}),
    "traditional": frozenset({"traditional", "ethnic", "formal", "party", "social"}),
}

ADJACENT_SEASONS = frozenset(
    {
        frozenset({"spring", "summer"}),
        frozenset({"spring", "fall"}),
        frozenset({"fall", "winter"}),
    }
)

LIGHTWEIGHT_MATERIALS = frozenset({"linen", "cotton", "silk", "mesh"})
WARM_MATERIALS = frozenset({"wool", "merino_wool", "wool_blend", "cashmere"})
RAIN_FRIENDLY_MATERIALS = frozenset({"nylon", "nylon_blend", "waxed_cotton", "leather", "polyester"})


def validate_and_normalize_weights(
    weights: Mapping[str, float] | None = None,
    tolerance: float = 1e-6,
) -> dict[str, float]:
    """Validate weight keys/non-negativity and normalize so weights sum to 1.0."""
    raw = dict(DEFAULT_WEIGHTS if weights is None else weights)
    missing = [key for key in SCORE_KEYS if key not in raw]
    if missing:
        raise ValueError(f"Missing weight keys: {missing}. Expected {SCORE_KEYS}.")

    extra = [key for key in raw if key not in SCORE_KEYS]
    if extra:
        raise ValueError(f"Unexpected weight keys: {extra}. Expected only {SCORE_KEYS}.")

    for key, val in raw.items():
        if val < 0:
            raise ValueError(f"Weight '{key}' must be non-negative, got {val}.")

    total = sum(raw.values())
    if total <= 0:
        raise ValueError("Sum of weights must be strictly positive.")

    if abs(total - 1.0) <= tolerance:
        return {key: float(raw[key]) for key in SCORE_KEYS}
    return {key: float(raw[key]) / total for key in SCORE_KEYS}


def _parse_iso_datetime(value: str | datetime | None) -> datetime | None:
    """Parse an ISO-8601 datetime string into a timezone-aware UTC datetime."""
    if value is None:
        return None
    if isinstance(value, datetime):
        return value if value.tzinfo is not None else value.replace(tzinfo=timezone.utc)
    dt = datetime.fromisoformat(value)
    return dt if dt.tzinfo is not None else dt.replace(tzinfo=timezone.utc)


def _safe_str_set(raw: Any) -> set[str]:
    """Safely convert a nullable list/tuple/set of tags into lowercase strings."""
    if not isinstance(raw, (list, tuple, set, frozenset)):
        return set()
    return {
        str(val).strip().lower()
        for val in raw
        if val is not None and str(val).strip()
    }


def _normalize_season_label(raw: Any) -> str:
    cleaned = str(raw or "all_season").strip().lower().replace("-", "_").replace(" ", "_")
    return cleaned or "all_season"


def _infer_formality(item: dict[str, Any]) -> str:
    """Extract or infer garment formality label."""
    attrs = item.get("attributes") or {}
    formality = str(attrs.get("formality") or "").strip().lower()
    if formality in FORMALITY_LEVEL:
        return formality

    subcat = str(item.get("subcategory") or "").strip().lower()
    mvp_cat = normalize_mvp_category(item)
    if subcat in {"activewear", "joggers", "athletic_shoes"}:
        return "athletic"
    if (
        subcat in {"blazer", "coat", "trousers"}
        or mvp_cat == "dress"
        or (not subcat and mvp_cat == "trousers")
    ):
        return "formal"
    if (
        subcat in {"shirt", "chinos", "loafers", "boots", "sweater"}
        or (not subcat and mvp_cat == "shirt")
    ):
        return "smart_casual"
    return "casual"


def _color_pair_score(color_a: str, color_b: str) -> float:
    """Score colour harmony between two garment colour labels in [0.0, 1.0]."""
    if not color_a or not color_b:
        return 0.75
    a_neutral = color_a in NEUTRAL_COLORS
    b_neutral = color_b in NEUTRAL_COLORS

    if a_neutral and b_neutral:
        return 0.88 if color_a == color_b else 0.94
    if a_neutral or b_neutral:
        return 0.88
    if color_a == color_b:
        return 0.62
    if frozenset({color_a, color_b}) in CLASHING_COLOR_PAIRS:
        return 0.25
    return 0.78


def score_compatibility(candidate: dict[str, Any]) -> float:
    """Score C: colour harmony and style/formality consistency across items."""
    items = candidate.get("items", [])
    if len(items) < 2:
        return 0.80

    pair_color_scores: list[float] = []
    pair_formality_scores: list[float] = []

    for item_a, item_b in combinations(items, 2):
        color_a = str(item_a.get("color") or "").strip().lower()
        color_b = str(item_b.get("color") or "").strip().lower()
        pair_color_scores.append(_color_pair_score(color_a, color_b))

        level_a = FORMALITY_LEVEL[_infer_formality(item_a)]
        level_b = FORMALITY_LEVEL[_infer_formality(item_b)]
        gap = abs(level_a - level_b)
        if gap == 0:
            pair_formality_scores.append(1.0)
        elif gap == 1:
            pair_formality_scores.append(0.82)
        elif gap == 2:
            pair_formality_scores.append(0.40)
        else:
            pair_formality_scores.append(0.10)

    avg_color = sum(pair_color_scores) / len(pair_color_scores)
    avg_formality = sum(pair_formality_scores) / len(pair_formality_scores)
    return round(max(0.0, min(1.0, 0.55 * avg_color + 0.45 * avg_formality)), 4)


def score_occasion(candidate: dict[str, Any], occasion: str | None = None) -> float:
    """Score O: match between outfit items and the requested occasion."""
    items = candidate.get("items", [])
    if not items:
        return 0.0
    if not occasion:
        return 0.75

    req_occasion = occasion.strip().lower()
    accepted_tags = OCCASION_TAG_SYNONYMS.get(req_occasion, frozenset({req_occasion}))
    target_levels = OCCASION_TARGET_FORMALITY.get(req_occasion, (1, 2))
    primary_level = target_levels[0]

    item_scores: list[float] = []
    for item in items:
        attrs = item.get("attributes") if isinstance(item.get("attributes"), Mapping) else {}
        item_occasions = _safe_str_set(attrs.get("occasions"))
        formality_level = FORMALITY_LEVEL[_infer_formality(item)]

        if req_occasion in item_occasions:
            tag_score = 1.0
        elif item_occasions & accepted_tags:
            tag_score = 0.75
        elif not item_occasions:
            tag_score = 0.55
        else:
            tag_score = 0.20

        if formality_level == primary_level:
            formality_score = 1.0
        elif formality_level in target_levels:
            formality_score = 0.80
        elif abs(formality_level - primary_level) == 1:
            formality_score = 0.55
        else:
            formality_score = 0.15

        # Penalize stiff formal garments when lounging is requested.
        if req_occasion == "lounging" and formality_level >= 2:
            formality_score = min(formality_score, 0.25)

        item_scores.append(0.60 * tag_score + 0.40 * formality_score)

    return round(max(0.0, min(1.0, sum(item_scores) / len(item_scores))), 4)


def score_weather_season(
    candidate: dict[str, Any],
    season: str | None = None,
    weather_condition: str | None = None,
    temperature_c: float | None = None,
) -> float:
    """Score W: suitability of item seasons, fabrics, and layering for weather."""
    items = candidate.get("items", [])
    if not items:
        return 0.0

    req_season = _normalize_season_label(season) if season else None
    req_weather = weather_condition.strip().lower() if weather_condition else None

    season_scores: list[float] = []
    for item in items:
        item_season = _normalize_season_label(item.get("season"))
        if not req_season or item_season == "all_season" or req_season == "all_season":
            season_scores.append(1.0 if item_season == req_season else 0.90)
        elif item_season == req_season:
            season_scores.append(1.0)
        elif frozenset({item_season, req_season}) in ADJACENT_SEASONS:
            season_scores.append(0.65)
        elif req_season == "rainy" and item_season in {"spring", "fall", "winter"}:
            season_scores.append(0.70)
        else:
            season_scores.append(0.15)

    base_season = sum(season_scores) / len(season_scores)

    # Layering and material adjustment for weather / temperature context.
    roles = candidate.get("roles", {})
    has_outerwear = "outerwear" in roles
    materials = {str(item.get("material") or "").strip().lower() for item in items}
    subcategories = {str(item.get("subcategory") or "").strip().lower() for item in items}

    layer_adj = 0.0
    is_cold = (
        (temperature_c is not None and temperature_c <= 14.0)
        or req_weather in {"cool", "cold"}
        or req_season == "winter"
    )
    is_warm = (
        (temperature_c is not None and temperature_c >= 23.0)
        or req_weather in {"hot", "warm"}
        or req_season == "summer"
    )

    if is_cold:
        layer_adj += 0.12 if has_outerwear else -0.15
        if materials & WARM_MATERIALS:
            layer_adj += 0.08
        if "shorts" in subcategories:
            layer_adj -= 0.25
    elif is_warm:
        if has_outerwear:
            layer_adj -= 0.18
        if materials & LIGHTWEIGHT_MATERIALS:
            layer_adj += 0.08
        if materials & WARM_MATERIALS:
            layer_adj -= 0.18

    if req_weather == "rainy" or req_season == "rainy":
        if has_outerwear and (materials & RAIN_FRIENDLY_MATERIALS or "raincoat" in subcategories):
            layer_adj += 0.12
        elif not has_outerwear:
            layer_adj -= 0.12
        if "suede" in materials:
            layer_adj -= 0.20

    return round(max(0.0, min(1.0, base_season + layer_adj)), 4)


def _filter_past_wear_logs(
    wear_logs: Sequence[dict[str, Any]] | None,
    reference_time: datetime | None,
) -> list[dict[str, Any]]:
    """Filter synthetic wear logs strictly prior to ``reference_time`` to avoid leakage."""
    if not wear_logs:
        return []
    cutoff = _parse_iso_datetime(reference_time)
    filtered: list[dict[str, Any]] = []
    for log in wear_logs:
        if log.get("is_synthetic") is False:
            continue
        worn_dt = _parse_iso_datetime(log.get("worn_at"))
        if cutoff is not None and worn_dt is not None and worn_dt >= cutoff:
            continue
        filtered.append(log)
    return filtered


def _compute_past_wear_stats(
    clothing_items: Sequence[dict[str, Any]],
    past_wear_logs: Sequence[dict[str, Any]],
    has_log_history: bool,
) -> tuple[Counter[str], dict[str, datetime], Counter[tuple[str, str]]]:
    """Compute per-item wear counts, last-worn timestamps, and item-occasion counts."""
    item_wears: Counter[str] = Counter()
    last_worn_by_item: dict[str, datetime] = {}
    item_occasion_wears: Counter[tuple[str, str]] = Counter()

    if has_log_history:
        for log in past_wear_logs:
            item_id = log.get("clothing_item_id")
            if not item_id:
                continue
            item_id_str = str(item_id)
            item_wears[item_id_str] += 1
            worn_dt = _parse_iso_datetime(log.get("worn_at"))
            if worn_dt is not None:
                prev = last_worn_by_item.get(item_id_str)
                if prev is None or worn_dt > prev:
                    last_worn_by_item[item_id_str] = worn_dt
            log_occ = str(log.get("occasion") or "").strip().lower()
            if log_occ:
                item_occasion_wears[(item_id_str, log_occ)] += 1
    else:
        # Only used when no wear_logs sequence was supplied at all.
        for item in clothing_items:
            item_id_str = str(item["id"])
            item_wears[item_id_str] = int(item.get("wear_count", 0))
            last_dt = _parse_iso_datetime(item.get("last_worn_at"))
            if last_dt is not None:
                last_worn_by_item[item_id_str] = last_dt

    return item_wears, last_worn_by_item, item_occasion_wears


def score_personal_preference(
    candidate: dict[str, Any],
    user: Mapping[str, Any] | None,
    occasion: str | None,
    past_wear_logs: Sequence[dict[str, Any]],
    item_wears: Counter[str],
    item_occasion_wears: Counter[tuple[str, str]],
) -> float:
    """Score P: static style preference alignment + leakage-free past wear affinity."""
    items = candidate.get("items", [])
    if not items:
        return 0.0

    raw_prefs = (user or {}).get("style_preferences")
    prefs = raw_prefs if isinstance(raw_prefs, Mapping) else {}
    preferred_colors = _safe_str_set(prefs.get("preferred_colors"))
    preferred_occasions = _safe_str_set(prefs.get("primary_occasions"))
    aesthetics = _safe_str_set(prefs.get("aesthetics"))
    req_occasion = occasion.strip().lower() if occasion else None

    total_past_logs = len(past_wear_logs)
    max_item_wear = max(item_wears.values(), default=0)

    # Past color affinity from historical wear logs (smoothed prior for sparse histories).
    past_color_counts: Counter[str] = Counter()
    item_lookup = {str(it["id"]): it for it in items}
    for item_id, count in item_wears.items():
        if item_id in item_lookup:
            color = str(item_lookup[item_id].get("color") or "").strip().lower()
            if color:
                past_color_counts[color] += count

    item_pref_scores: list[float] = []
    for item in items:
        item_id = str(item["id"])
        color = str(item.get("color") or "").strip().lower()
        formality = _infer_formality(item)
        raw_attrs = item.get("attributes")
        attrs = raw_attrs if isinstance(raw_attrs, Mapping) else {}
        item_occasions = _safe_str_set(attrs.get("occasions"))

        # 1. Explicit onboarding profile preferences
        color_pref = 0.90 if color in preferred_colors else 0.50
        aesthetic_pref = 0.85 if formality in aesthetics else 0.60
        occ_pref = 0.85 if (item_occasions & preferred_occasions) else 0.55
        static_pref = 0.45 * color_pref + 0.30 * aesthetic_pref + 0.25 * occ_pref

        # 2. Historical past wear affinity (falls back smoothly to 0.50 when history is sparse)
        if total_past_logs > 0 and max_item_wear > 0:
            wear_signal = (item_wears[item_id] + 1.0) / (max_item_wear + 2.0)
            if req_occasion:
                occ_ratio = (item_occasion_wears[(item_id, req_occasion)] + 0.5) / (
                    item_wears[item_id] + 1.5
                )
                hist_pref = 0.55 * wear_signal + 0.45 * occ_ratio
            else:
                hist_pref = wear_signal
            # Blend historical signal by confidence (saturates around 20 past logs)
            history_weight = min(0.65, total_past_logs / 30.0)
        else:
            hist_pref = 0.50
            history_weight = 0.0

        combined = (1.0 - history_weight) * static_pref + history_weight * hist_pref
        item_pref_scores.append(combined)

    return round(max(0.0, min(1.0, sum(item_pref_scores) / len(item_pref_scores))), 4)


def score_usage_balance(
    candidate: dict[str, Any],
    item_wears: Counter[str],
    last_worn_by_item: Mapping[str, datetime],
    reference_time: datetime | None = None,
) -> float:
    """Score U: reward outfits surfacing dormant or underused wardrobe items."""
    items = candidate.get("items", [])
    if not items:
        return 0.0

    max_wears = max(item_wears.values(), default=0)
    ref_dt = _parse_iso_datetime(reference_time)

    item_usage_scores: list[float] = []
    for item in items:
        item_id = str(item["id"])
        wears = item_wears.get(item_id, 0)

        if max_wears == 0:
            underuse_score = 1.0
        else:
            underuse_score = 1.0 - (wears / (max_wears + 1.0))

        # Additional variety bonus when an item has never been worn or rested >= 14 days.
        last_dt = last_worn_by_item.get(item_id)
        if wears == 0 or last_dt is None:
            recency_bonus = 1.0
        elif ref_dt is not None:
            days_since = max(0.0, (ref_dt - last_dt).total_seconds() / 86400.0)
            recency_bonus = min(1.0, days_since / 21.0)
        else:
            recency_bonus = 0.5

        item_usage_scores.append(0.70 * underuse_score + 0.30 * recency_bonus)

    return round(max(0.0, min(1.0, sum(item_usage_scores) / len(item_usage_scores))), 4)


def score_candidates(
    candidates: Sequence[dict[str, Any]],
    *,
    user: Mapping[str, Any] | None = None,
    wardrobe_items: Sequence[dict[str, Any]] | None = None,
    wear_logs: Sequence[dict[str, Any]] | None = None,
    occasion: str | None = "casual",
    season: str | None = None,
    weather_condition: str | None = None,
    temperature_c: float | None = None,
    reference_time: datetime | str | None = None,
    weights: Mapping[str, float] | None = None,
) -> list[dict[str, Any]]:
    """Score and rank candidate outfits descending by weighted score S."""
    norm_weights = validate_and_normalize_weights(weights)
    ref_dt = _parse_iso_datetime(reference_time)
    has_log_history = wear_logs is not None
    past_logs = _filter_past_wear_logs(wear_logs, ref_dt)

    # Use full wardrobe if supplied so underuse normalization reflects the entire closet.
    all_items: list[dict[str, Any]] = list(wardrobe_items) if wardrobe_items is not None else []
    if not all_items:
        seen_ids: set[str] = set()
        for cand in candidates:
            for item in cand.get("items", []):
                item_id = str(item["id"])
                if item_id not in seen_ids:
                    seen_ids.add(item_id)
                    all_items.append(item)

    item_wears, last_worn_by_item, item_occasion_wears = _compute_past_wear_stats(
        all_items,
        past_logs,
        has_log_history=has_log_history,
    )

    scored: list[dict[str, Any]] = []
    for cand in candidates:
        c_score = score_compatibility(cand)
        o_score = score_occasion(cand, occasion=occasion)
        w_score = score_weather_season(
            cand,
            season=season,
            weather_condition=weather_condition,
            temperature_c=temperature_c,
        )
        p_score = score_personal_preference(
            cand,
            user=user,
            occasion=occasion,
            past_wear_logs=past_logs,
            item_wears=item_wears,
            item_occasion_wears=item_occasion_wears,
        )
        u_score = score_usage_balance(
            cand,
            item_wears=item_wears,
            last_worn_by_item=last_worn_by_item,
            reference_time=ref_dt,
        )

        breakdown = {
            "C": c_score,
            "O": o_score,
            "W": w_score,
            "P": p_score,
            "U": u_score,
        }
        total_score = sum(norm_weights[k] * breakdown[k] for k in SCORE_KEYS)

        scored.append(
            {
                "candidate_id": cand["candidate_id"],
                "outfit_type": cand["outfit_type"],
                "item_ids": cand["item_ids"],
                "items": cand["items"],
                "roles": cand.get("roles", {}),
                "score": round(total_score, 4),
                "breakdown": breakdown,
                "weights": norm_weights,
                "is_synthetic": cand.get("is_synthetic", False),
            }
        )

    scored.sort(key=lambda entry: (-entry["score"], entry["candidate_id"]))
    for rank_idx, entry in enumerate(scored, start=1):
        entry["rank"] = rank_idx

    return scored


if __name__ == "__main__":
    wardrobe = load_synthetic_user_data("syn_user_active", dataset_path=DEFAULT_DATASET_PATH)
    candidates = generate_candidate_outfits(wardrobe.clothing_items, max_candidates=200)

    demo_context = {
        "occasion": "work",
        "season": "fall",
        "weather_condition": "cool",
        "temperature_c": 12.5,
        "reference_time": "2026-12-06T12:00:00+00:00",
    }

    ranked = score_candidates(
        candidates,
        user=wardrobe.user,
        wardrobe_items=wardrobe.clothing_items,
        wear_logs=wardrobe.wear_logs,
        **demo_context,
    )

    print(
        f"Loaded {len(wardrobe.clothing_items)} synthetic items and "
        f"{len(wardrobe.wear_logs)} wear logs for {wardrobe.user['full_name']} ({wardrobe.user['id']})."
    )
    print(f"Generated {len(candidates)} candidate outfits. Top 3 for context {demo_context}:\n")

    for outfit in ranked[:3]:
        piece_summary = ", ".join(
            f"{item['name']} ({normalize_mvp_category(item)}, {item.get('color')}, wears={item.get('wear_count')})"
            for item in outfit["items"]
        )
        print(f"#{outfit['rank']} [{outfit['candidate_id']}] Score S = {outfit['score']:.4f}")
        print(f"   Breakdown: {outfit['breakdown']}")
        print(f"   Pieces:    {piece_summary}\n")
