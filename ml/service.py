"""Adapter service bridging ReWear AI backend records and Member 4 ML modules.

Normalizes backend ORM/Pydantic/dict records (UUIDs, Decimals, dates/datetimes,
field aliases, and outfit-level wear logs) into clean dictionaries with
``is_synthetic=False``, while keeping offline synthetic modules strictly gated
to ``is_synthetic=True`` on disk.
"""

from __future__ import annotations

import copy
import functools
import re
import sys
import uuid
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path
from typing import Any, Mapping, Sequence

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from ml.recommender.candidate_gen import (  # noqa: E402
    generate_candidate_outfits,
    normalize_gender_preference,
    normalize_mvp_category,
)
from ml.recommender.scorer import score_candidates  # noqa: E402
from ml.synthetic_data.generate_synthetic_data import (  # noqa: E402
    generate_synthetic_dataset,
)
from ml.usage_predictor.baseline_predictor import (  # noqa: E402
    HistoryGuardConfig,
    UtilizationThresholds,
    predict_item_usage as predict_baseline_usage,
)
from ml.usage_predictor.ml_predictor import (  # noqa: E402
    RegressorProtocol,
    SyntheticUserDataset,
    build_models,
    build_rolling_training_set,
    load_all_synthetic_users,
    predict_with_model,
)


def _to_plain_mapping(record: Any) -> dict[str, Any]:
    """Convert a dict, Pydantic model, or SQLAlchemy ORM object into a plain dict."""
    if isinstance(record, Mapping):
        return dict(record)
    if hasattr(record, "model_dump") and callable(record.model_dump):
        return dict(record.model_dump())

    extracted: dict[str, Any] = {}
    for attr in dir(record):
        if attr.startswith("_"):
            continue
        try:
            value = getattr(record, attr)
        except Exception:
            continue
        if not callable(value):
            extracted[attr] = value
    return extracted


def _to_str_id(value: Any) -> str | None:
    """Convert UUID or scalar ID to string, returning None when absent."""
    if value is None:
        return None
    if isinstance(value, uuid.UUID):
        return str(value)
    text = str(value).strip()
    return text if text else None


def _to_float_price(value: Any, default: float | None = None) -> float | None:
    """Convert Decimal/int/float/numeric string price to float, or None when absent."""
    if value is None:
        return default
    if isinstance(value, Decimal):
        return round(max(0.0, float(value)), 2)
    try:
        parsed = float(value)
    except (TypeError, ValueError):
        return default
    return round(max(0.0, parsed), 2)


def _to_iso_datetime(value: Any) -> str | None:
    """Convert datetime/date/ISO string into a timezone-aware UTC ISO-8601 string."""
    if value is None:
        return None
    if isinstance(value, datetime):
        dt = value if value.tzinfo is not None else value.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc).isoformat()
    if isinstance(value, date):
        return datetime(value.year, value.month, value.day, tzinfo=timezone.utc).isoformat()
    text = str(value).strip()
    if not text:
        return None
    parsed = datetime.fromisoformat(text)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc).isoformat()


def _to_iso_date(value: Any) -> str | None:
    """Convert date/datetime/ISO string into YYYY-MM-DD."""
    if value is None:
        return None
    if isinstance(value, datetime):
        return value.date().isoformat()
    if isinstance(value, date):
        return value.isoformat()
    text = str(value).strip()
    if not text:
        return None
    if "T" in text:
        return datetime.fromisoformat(text).date().isoformat()
    return date.fromisoformat(text).isoformat()


_COLOR_ALIASES: dict[str, str] = {
    "off_white": "ivory",
    "light_gray": "gray",
    "light_grey": "gray",
    "maroon": "burgundy",
    "light_blue": "light_blue",
}


def _normalize_single_color(raw_color: Any) -> str | None:
    """Normalize a single color label into snake_case and canonical scorer vocabulary."""
    if raw_color is None:
        return None
    cleaned = re.sub(r"[\s-]+", "_", str(raw_color).strip().lower()).strip("_")
    if not cleaned or cleaned == "unknown":
        return None
    return _COLOR_ALIASES.get(cleaned, cleaned)


def _normalize_color(
    raw_color: Any,
    palette_names: Sequence[Any] | None = None,
) -> str | None:
    """Normalize a primary color label, falling back to color_palette_names if absent/unknown."""
    primary = _normalize_single_color(raw_color)
    if primary is not None:
        return primary

    if isinstance(palette_names, (list, tuple)):
        for entry in palette_names:
            candidate = _normalize_single_color(entry)
            if candidate is not None:
                return candidate
    return None


def _normalize_season(raw_season: Any) -> str | None:
    """Normalize backend season or season_tags list into a canonical season string."""
    if raw_season is None:
        return None
    if isinstance(raw_season, (list, tuple, set)):
        cleaned = [
            str(s).strip().lower().replace("-", "_").replace(" ", "_")
            for s in raw_season
            if str(s).strip()
        ]
        if not cleaned:
            return None
        if "all_season" in cleaned or len(cleaned) > 1:
            return "all_season"
        return cleaned[0]
    text = str(raw_season).strip().lower().replace("-", "_").replace(" ", "_")
    return text if text else None


def normalize_user_record(user: Any | None) -> dict[str, Any] | None:
    """Normalize a backend User record into a dict with ``is_synthetic=False``."""
    if user is None:
        return None
    raw = _to_plain_mapping(user)
    style_prefs = raw.get("style_preferences")
    return {
        "id": _to_str_id(raw.get("id") or raw.get("user_id")) or "live_user",
        "email": raw.get("email"),
        "full_name": raw.get("full_name"),
        "climate_zone": raw.get("climate_zone"),
        "style_preferences": dict(style_prefs) if isinstance(style_prefs, Mapping) else {},
        "is_active": bool(raw.get("is_active", True)),
        "is_synthetic": False,
    }


def normalize_clothing_item(
    item: Any,
    *,
    default_user_id: str | None = None,
    fallback_uncertain_to_predicted: bool = False,
) -> dict[str, Any] | None:
    """Normalize a backend-like clothing item into the ML schema (``is_synthetic=False``).

    Returns ``None`` if the record lacks a valid ID or category.
    Items with ``category="uncertain"`` are kept unroutable by default unless
    ``fallback_uncertain_to_predicted=True`` resolves them via ``predicted_category``.
    """
    raw = _to_plain_mapping(item)
    item_id = _to_str_id(raw.get("id") or raw.get("item_id"))
    category = str(raw.get("category") or "").strip()

    attrs = raw.get("attributes")
    attributes = dict(attrs) if isinstance(attrs, Mapping) else {}
    raw_vision = attributes.get("vision_analysis")
    vision_analysis = dict(raw_vision) if isinstance(raw_vision, Mapping) else {}

    if category.lower() == "uncertain":
        if fallback_uncertain_to_predicted:
            predicted_cat = str(
                raw.get("predicted_category")
                or attributes.get("predicted_category")
                or vision_analysis.get("predicted_category")
                or ""
            ).strip()
            if predicted_cat and predicted_cat.lower() != "uncertain":
                category = predicted_cat
            else:
                category = "uncertain"
        else:
            category = "uncertain"

    if not item_id or not category:
        return None

    user_id = _to_str_id(raw.get("user_id")) or default_user_id
    price_raw = raw.get("purchase_price")
    if price_raw is None:
        price_raw = raw.get("price_inr")
    purchase_price = _to_float_price(price_raw, default=None)
    price_inr = purchase_price if purchase_price is not None else 0.0

    raw_color = raw.get("color") if raw.get("color") is not None else raw.get("primary_color")
    if raw.get("color_palette_names") is not None:
        palette_names = raw.get("color_palette_names")
    elif attributes.get("color_palette_names") is not None:
        palette_names = attributes.get("color_palette_names")
    else:
        palette_names = vision_analysis.get("color_palette_names")

    return {
        "id": item_id,
        "user_id": user_id,
        "name": str(raw.get("name") or raw.get("item_name") or "Unnamed Item").strip() or "Unnamed Item",
        "category": category,
        "subcategory": raw.get("subcategory") if raw.get("subcategory") is not None else raw.get("sub_category"),
        "color": _normalize_color(raw_color, palette_names=palette_names),
        "brand": raw.get("brand"),
        "size": raw.get("size"),
        "season": _normalize_season(
            raw.get("season") if raw.get("season") is not None else raw.get("season_tags")
        ),
        "material": raw.get("material"),
        "image_url": raw.get("image_url"),
        "purchase_price": purchase_price,
        "price_inr": price_inr,
        "currency": str(raw.get("currency") or "INR"),
        "purchase_date": _to_iso_date(raw.get("purchase_date")),
        "wear_count": max(0, int(raw.get("wear_count") or 0)),
        "last_worn_at": _to_iso_datetime(raw.get("last_worn_at")),
        "is_archived": bool(raw.get("is_archived", False)),
        "attributes": attributes,
        "is_synthetic": False,
    }


def _normalize_outfit_items_map(
    outfit_items: Mapping[Any, Sequence[Any]] | None,
) -> dict[str, list[str]]:
    """Normalize outfit_id -> [clothing_item_id, ...] lookup with string IDs."""
    if not outfit_items:
        return {}
    normalized: dict[str, list[str]] = {}
    for outfit_key, item_seq in outfit_items.items():
        outfit_id = _to_str_id(outfit_key)
        if not outfit_id:
            continue
        item_ids: list[str] = []
        seen: set[str] = set()
        for entry in item_seq:
            item_id = _to_str_id(entry)
            if item_id and item_id not in seen:
                seen.add(item_id)
                item_ids.append(item_id)
        normalized[outfit_id] = item_ids
    return normalized


def normalize_wear_logs(
    wear_logs: Sequence[Any],
    *,
    outfit_items: Mapping[Any, Sequence[Any]] | None = None,
    default_user_id: str | None = None,
) -> list[dict[str, Any]]:
    """Normalize backend WearLog records and expand outfit-level logs into item events."""
    outfit_map = _normalize_outfit_items_map(outfit_items)
    normalized_events: list[dict[str, Any]] = []

    for idx, log in enumerate(wear_logs):
        raw = _to_plain_mapping(log)
        worn_at_iso = _to_iso_datetime(raw.get("worn_at"))
        if worn_at_iso is None:
            continue

        log_id = _to_str_id(raw.get("id") or raw.get("log_id")) or f"log_{idx}"
        user_id = _to_str_id(raw.get("user_id")) or default_user_id
        direct_item_id = _to_str_id(raw.get("clothing_item_id"))
        outfit_id = _to_str_id(raw.get("outfit_id"))

        target_item_ids: list[str] = []
        if direct_item_id is not None:
            target_item_ids.append(direct_item_id)
        if outfit_id is not None and outfit_id in outfit_map:
            for expanded_id in outfit_map[outfit_id]:
                if expanded_id not in target_item_ids:
                    target_item_ids.append(expanded_id)

        if not target_item_ids:
            continue

        temp_raw = raw.get("temperature_c")
        temperature_c = float(temp_raw) if temp_raw is not None else None

        for target_id in target_item_ids:
            expanded_from_outfit = direct_item_id is None and outfit_id is not None
            event_id = log_id if len(target_item_ids) == 1 else f"{log_id}:{target_id}"
            normalized_events.append(
                {
                    "id": event_id,
                    "source_log_id": log_id,
                    "user_id": user_id,
                    "clothing_item_id": target_id,
                    "outfit_id": outfit_id,
                    "worn_at": worn_at_iso,
                    "occasion": raw.get("occasion"),
                    "weather_condition": raw.get("weather_condition"),
                    "temperature_c": temperature_c,
                    "notes": raw.get("notes"),
                    "expanded_from_outfit": expanded_from_outfit,
                    "is_synthetic": False,
                }
            )

    normalized_events.sort(key=lambda entry: (entry["worn_at"], entry["id"]))
    return normalized_events


def _as_engine_copies(records: Sequence[Mapping[str, Any]]) -> list[dict[str, Any]]:
    """Create ephemeral engine-ready copies without mutating live normalized records.

    The offline ML modules strictly require ``is_synthetic=True`` as a safety
    guard against accidentally running offline benchmarks on unflagged data.
    The adapter bridges that boundary in memory and stamps ``is_synthetic=False``
    back onto all live outputs.
    """
    copies: list[dict[str, Any]] = []
    for rec in records:
        copied = copy.deepcopy(dict(rec))
        copied["is_synthetic"] = True
        copies.append(copied)
    return copies


def _restore_live_provenance_in_outfit(outfit: dict[str, Any]) -> dict[str, Any]:
    """Ensure all items, roles, and outfit envelopes carry ``is_synthetic=False``."""
    restored = copy.deepcopy(outfit)
    restored["is_synthetic"] = False
    for item in restored.get("items", []):
        item["is_synthetic"] = False
    for item in restored.get("roles", {}).values():
        item["is_synthetic"] = False
    return restored


def _load_or_generate_synthetic_datasets() -> list[SyntheticUserDataset]:
    """Load synthetic dataset from disk when available, else generate in memory."""
    try:
        return load_all_synthetic_users()
    except FileNotFoundError:
        payload = generate_synthetic_dataset(seed=42)
        users = [
            user for user in payload.get("users", []) if user.get("is_synthetic") is True
        ]
        all_items = [
            item
            for item in payload.get("clothing_items", [])
            if item.get("is_synthetic") is True and not item.get("is_archived", False)
        ]
        all_logs = [
            log for log in payload.get("wear_logs", []) if log.get("is_synthetic") is True
        ]
        datasets: list[SyntheticUserDataset] = []
        for user in users:
            uid = str(user["id"])
            datasets.append(
                SyntheticUserDataset(
                    user=user,
                    clothing_items=[it for it in all_items if str(it.get("user_id")) == uid],
                    wear_logs=[lg for lg in all_logs if str(lg.get("user_id")) == uid],
                )
            )
        return datasets


@functools.lru_cache(maxsize=1)
def _get_bootstrap_ml_model() -> RegressorProtocol:
    """Train and cache a RandomForestRegressor on synthetic rolling history as cold-start prior."""
    datasets = _load_or_generate_synthetic_datasets()
    X_train, y_train = build_rolling_training_set(
        datasets,
        snapshot_cutoffs=(
            "2026-10-18T00:00:00+00:00",
            "2026-10-21T00:00:00+00:00",
            "2026-10-24T00:00:00+00:00",
            "2026-10-27T00:00:00+00:00",
        ),
        train_end_cutoff="2026-11-07T00:00:00+00:00",
        horizon_days=30,
    )
    models, _ = build_models(random_state=42)
    model = models["RandomForestRegressor"]
    model.fit(X_train, y_train)
    return model


def _build_live_or_bootstrap_model(
    user_record: dict[str, Any],
    engine_items: Sequence[dict[str, Any]],
    engine_logs: Sequence[dict[str, Any]],
    cutoff_dt: datetime,
) -> tuple[RegressorProtocol, str]:
    """Train on live user rolling history when >=28 days exist, else use cached bootstrap prior."""
    log_dts = sorted(
        datetime.fromisoformat(log["worn_at"])
        for log in engine_logs
        if datetime.fromisoformat(log["worn_at"]) < cutoff_dt
    )
    if len(log_dts) >= 15 and (cutoff_dt - log_dts[0]).total_seconds() >= 28 * 86400:
        span_days = (cutoff_dt - log_dts[0]).days
        snapshots = [
            log_dts[0] + timedelta(days=max(7, int(span_days * frac)))
            for frac in (0.35, 0.50, 0.65)
            if log_dts[0] + timedelta(days=max(7, int(span_days * frac))) < cutoff_dt
        ]
        if snapshots:
            live_dataset = type(
                "LiveDataset",
                (),
                {
                    "user": user_record,
                    "clothing_items": list(engine_items),
                    "wear_logs": list(engine_logs),
                },
            )()
            X_live, y_live = build_rolling_training_set(
                [live_dataset],
                snapshot_cutoffs=snapshots,
                train_end_cutoff=cutoff_dt,
                horizon_days=30,
            )
            if len(X_live) >= 6:
                models, _ = build_models(random_state=42)
                model = models["RandomForestRegressor"]
                model.fit(X_live, y_live)
                return model, "live_rolling_history"

    return _get_bootstrap_ml_model(), "synthetic_prior_bootstrap"


def recommend_outfits_from_records(
    items: Sequence[Any],
    wear_logs: Sequence[Any],
    *,
    outfit_items: Mapping[Any, Sequence[Any]] | None = None,
    user: Any | None = None,
    occasion: str | None = "casual",
    season: str | None = None,
    weather_condition: str | None = None,
    temperature_c: float | None = None,
    gender_preference: str | None = None,
    top_k: int = 3,
    reference_time: datetime | str | None = None,
    weights: Mapping[str, float] | None = None,
    fallback_uncertain_to_predicted: bool = False,
) -> list[dict[str, Any]]:
    """Recommend Top-K outfits from backend-like wardrobe items and wear logs."""
    if top_k < 1:
        raise ValueError("top_k must be at least 1.")

    norm_user = normalize_user_record(user)
    default_user_id = norm_user["id"] if norm_user else None
    user_prefs = (norm_user or {}).get("style_preferences") or {}
    effective_gender = normalize_gender_preference(
        gender_preference
        if gender_preference is not None
        else user_prefs.get("gender_preference") or user_prefs.get("gender")
    )

    norm_items = [
        normalized
        for raw in items
        if (
            normalized := normalize_clothing_item(
                raw,
                default_user_id=default_user_id,
                fallback_uncertain_to_predicted=fallback_uncertain_to_predicted,
            )
        )
        is not None
        and not normalized["is_archived"]
    ]
    if not norm_items:
        return []

    norm_logs = normalize_wear_logs(
        wear_logs,
        outfit_items=outfit_items,
        default_user_id=default_user_id,
    )

    engine_items = _as_engine_copies(norm_items)
    engine_logs = _as_engine_copies(norm_logs)

    candidates = generate_candidate_outfits(
        engine_items,
        max_candidates=200,
        gender_preference=effective_gender,
    )
    if not candidates:
        return []

    ranked = score_candidates(
        candidates,
        user=norm_user,
        wardrobe_items=engine_items,
        wear_logs=engine_logs,
        occasion=occasion,
        season=season,
        weather_condition=weather_condition,
        temperature_c=temperature_c,
        reference_time=reference_time,
        weights=weights,
    )

    return [_restore_live_provenance_in_outfit(entry) for entry in ranked[:top_k]]


def predict_usage_from_records(
    user_id: Any,
    items: Sequence[Any],
    wear_logs: Sequence[Any],
    *,
    outfit_items: Mapping[Any, Sequence[Any]] | None = None,
    mode: str = "ml",
    cutoff_time: datetime | str | None = None,
    guard: HistoryGuardConfig | None = None,
    thresholds: UtilizationThresholds | None = None,
) -> dict[str, Any]:
    """Predict 30-day item usage from backend-like records."""
    normalized_mode = mode.strip().lower()
    if normalized_mode not in {"ml", "baseline"}:
        raise ValueError(f"Unsupported mode '{mode}'. Expected 'ml' or 'baseline'.")

    uid_str = _to_str_id(user_id) or "live_user"

    norm_items = [
        normalized
        for raw in items
        if (normalized := normalize_clothing_item(raw, default_user_id=uid_str)) is not None
        and not normalized["is_archived"]
        and (normalized["user_id"] is None or normalized["user_id"] == uid_str)
    ]

    norm_logs = [
        event
        for event in normalize_wear_logs(
            wear_logs,
            outfit_items=outfit_items,
            default_user_id=uid_str,
        )
        if event["user_id"] is None or event["user_id"] == uid_str
    ]

    effective_cutoff = _to_iso_datetime(cutoff_time) or datetime.now(timezone.utc).isoformat()
    cutoff_dt = datetime.fromisoformat(effective_cutoff)

    if not norm_items:
        guard_cfg = guard or HistoryGuardConfig()
        return {
            "user_id": uid_str,
            "mode": normalized_mode,
            "model_source": "none",
            "cutoff_time": effective_cutoff,
            "user_total_logs": len([
                log for log in norm_logs if datetime.fromisoformat(log["worn_at"]) < cutoff_dt
            ]),
            "user_span_days": 0.0,
            "guard": {
                "min_logs": guard_cfg.min_logs,
                "min_span_days": guard_cfg.min_span_days,
                "min_user_logs": guard_cfg.min_user_logs,
            },
            "summary": {
                "total_items": 0,
                "forecasted_items": 0,
                "not_enough_data_items": 0,
            },
            "predictions": [],
            "is_synthetic": False,
        }

    engine_items = _as_engine_copies(norm_items)
    engine_logs = _as_engine_copies(norm_logs)

    if normalized_mode == "baseline":
        result = predict_baseline_usage(
            engine_items,
            engine_logs,
            cutoff_time=effective_cutoff,
            guard=guard,
            thresholds=thresholds,
        )
        model_source = "baseline_rate"
    else:
        user_stub = {"id": uid_str, "is_synthetic": True}
        model, model_source = _build_live_or_bootstrap_model(
            user_stub,
            engine_items,
            engine_logs,
            cutoff_dt,
        )
        result = predict_with_model(
            model,
            engine_items,
            engine_logs,
            cutoff_time=effective_cutoff,
            guard=guard,
            thresholds=thresholds,
        )

    for pred in result["predictions"]:
        pred["is_synthetic"] = False

    result["user_id"] = uid_str
    result["mode"] = normalized_mode
    result["model_source"] = model_source
    result["is_synthetic"] = False
    return result


def _role_bucket_for_mvp(mvp_category: str | None) -> str | None:
    """Map an MVP category to its candidate-generation role bucket."""
    if mvp_category in {"shirt", "T-shirt"}:
        return "top"
    if mvp_category in {"jeans", "trousers", "skirt"}:
        return "bottom"
    if mvp_category == "dress":
        return "dress"
    if mvp_category == "jacket":
        return "outerwear"
    if mvp_category == "shoes":
        return "shoes"
    if mvp_category == "accessories":
        return "accessories"
    return None


def score_purchase_compatibility(
    candidate_item: Any,
    wardrobe_items: Sequence[Any],
    *,
    wear_logs: Sequence[Any] | None = None,
    outfit_items: Mapping[Any, Sequence[Any]] | None = None,
    user: Any | None = None,
    occasion: str | None = "casual",
    season: str | None = None,
    weather_condition: str | None = None,
    temperature_c: float | None = None,
    top_k: int = 3,
    reference_time: datetime | str | None = None,
    weights: Mapping[str, float] | None = None,
    fallback_uncertain_to_predicted: bool = False,
) -> dict[str, Any]:
    """Score how well a prospective purchase integrates with an existing wardrobe.

    Returns ``compatibility_score`` (0.0-1.0 float) and ``top_matching_outfits``
    so backend can populate ``PurchaseCheck.compatibility_score`` alongside
    Member 3's visual redundancy check.
    """
    if top_k < 1:
        raise ValueError("top_k must be at least 1.")

    norm_user = normalize_user_record(user)
    default_user_id = norm_user["id"] if norm_user else None

    norm_wardrobe = [
        normalized
        for raw in wardrobe_items
        if (
            normalized := normalize_clothing_item(
                raw,
                default_user_id=default_user_id,
                fallback_uncertain_to_predicted=fallback_uncertain_to_predicted,
            )
        )
        is not None
        and not normalized["is_archived"]
    ]
    existing_ids = {item["id"] for item in norm_wardrobe}

    raw_candidate = _to_plain_mapping(candidate_item)
    if not _to_str_id(raw_candidate.get("id") or raw_candidate.get("item_id")):
        cand_id = "purchase_candidate"
        while cand_id in existing_ids:
            cand_id = f"purchase_candidate_{uuid.uuid4().hex[:6]}"
        raw_candidate["id"] = cand_id
    if "price" in raw_candidate and "purchase_price" not in raw_candidate and "price_inr" not in raw_candidate:
        raw_candidate["purchase_price"] = raw_candidate["price"]

    norm_candidate = normalize_clothing_item(
        raw_candidate,
        default_user_id=default_user_id,
        fallback_uncertain_to_predicted=fallback_uncertain_to_predicted,
    )

    if norm_candidate is None or not norm_wardrobe:
        return {
            "compatibility_score": 0.0,
            "top_matching_outfits": [],
            "matching_outfit_count": 0,
            "candidate_item": norm_candidate,
            "is_synthetic": False,
        }

    cand_role = _role_bucket_for_mvp(normalize_mvp_category(norm_candidate))
    if cand_role is None:
        return {
            "compatibility_score": 0.0,
            "top_matching_outfits": [],
            "matching_outfit_count": 0,
            "candidate_item": norm_candidate,
            "is_synthetic": False,
        }

    # Keep only wardrobe items that can co-occur with the candidate (excluding other items in its role)
    # so candidate_item is never crowded out of max_candidates by existing closet combinations.
    cand_id = norm_candidate["id"]
    if cand_role in {"top", "bottom"}:
        filtered_wardrobe = [
            it
            for it in norm_wardrobe
            if it["id"] != cand_id
            and _role_bucket_for_mvp(normalize_mvp_category(it)) not in {cand_role, "dress"}
        ]
    elif cand_role == "dress":
        filtered_wardrobe = [
            it
            for it in norm_wardrobe
            if it["id"] != cand_id
            and _role_bucket_for_mvp(normalize_mvp_category(it)) not in {"top", "bottom", "dress"}
        ]
    else:
        filtered_wardrobe = [
            it
            for it in norm_wardrobe
            if it["id"] != cand_id
            and _role_bucket_for_mvp(normalize_mvp_category(it)) != cand_role
        ]

    engine_items = _as_engine_copies([norm_candidate, *filtered_wardrobe])
    all_candidates = generate_candidate_outfits(engine_items, max_candidates=1000)
    matching_candidates = [c for c in all_candidates if cand_id in c["item_ids"]]

    if not matching_candidates:
        return {
            "compatibility_score": 0.0,
            "top_matching_outfits": [],
            "matching_outfit_count": 0,
            "candidate_item": norm_candidate,
            "is_synthetic": False,
        }

    norm_logs = (
        normalize_wear_logs(
            wear_logs,
            outfit_items=outfit_items,
            default_user_id=default_user_id,
        )
        if wear_logs is not None
        else None
    )
    engine_wardrobe = _as_engine_copies([norm_candidate, *norm_wardrobe])
    engine_logs = _as_engine_copies(norm_logs) if norm_logs is not None else None

    compat_weights = (
        {
            "C": 0.40,
            "O": 0.25,
            "W": 0.20,
            "P": 0.15,
            "U": 0.0,
        }
        if weights is None
        else {**dict(weights), "U": 0.0}
    )
    if sum(v for k, v in compat_weights.items() if k in {"C", "O", "W", "P"}) <= 0:
        compat_weights = {"C": 0.40, "O": 0.25, "W": 0.20, "P": 0.15, "U": 0.0}

    ranked = score_candidates(
        matching_candidates,
        user=norm_user,
        wardrobe_items=engine_wardrobe,
        wear_logs=engine_logs,
        occasion=occasion,
        season=season,
        weather_condition=weather_condition,
        temperature_c=temperature_c,
        reference_time=reference_time,
        weights=compat_weights,
    )

    top_matches = [_restore_live_provenance_in_outfit(entry) for entry in ranked[:top_k]]
    compat_score = round(sum(o["score"] for o in top_matches) / len(top_matches), 4)

    return {
        "compatibility_score": max(0.0, min(1.0, compat_score)),
        "top_matching_outfits": top_matches,
        "matching_outfit_count": len(ranked),
        "candidate_item": norm_candidate,
        "is_synthetic": False,
    }
