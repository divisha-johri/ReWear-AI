"""Leakage-safe baseline 30-day wear predictor for ReWear AI synthetic data.

Enforces configurable minimum-history guards (``min_logs``, ``min_span_days``,
and ``min_user_logs``) so cold-start items or sparse-history users receive an
explicit ``"not_enough_data"`` status instead of an overconfident forecast.
"""

from __future__ import annotations

import json
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Mapping, Sequence

DEFAULT_DATASET_PATH = (
    Path(__file__).resolve().parents[1] / "synthetic_data" / "output" / "synthetic_dataset.json"
)

_USER_PROFILE_ALIASES: dict[str, str] = {
    "syn_user_active": "active",
    "active": "active",
    "syn_user_sparse": "sparse_history",
    "sparse": "sparse_history",
    "sparse_history": "sparse_history",
}


@dataclass(frozen=True)
class HistoryGuardConfig:
    """Thresholds required before issuing a usage forecast."""

    min_logs: int = 3
    min_span_days: float = 7.0
    min_user_logs: int = 10

    def __post_init__(self) -> None:
        if self.min_logs < 1:
            raise ValueError("min_logs must be at least 1.")
        if self.min_span_days < 0:
            raise ValueError("min_span_days must be non-negative.")
        if self.min_user_logs < 0:
            raise ValueError("min_user_logs must be non-negative.")


@dataclass(frozen=True)
class UtilizationThresholds:
    """30-day predicted-wear cutoffs for usage tier labeling."""

    underused_below: float = 2.0
    frequent_at_or_above: float = 4.5


@dataclass(frozen=True)
class SyntheticUserDataset:
    """Isolated synthetic wardrobe slice for a single test user."""

    user: dict[str, Any]
    clothing_items: list[dict[str, Any]]
    wear_logs: list[dict[str, Any]]


def _parse_iso_datetime(value: str | datetime | None) -> datetime | None:
    """Parse an ISO-8601 timestamp into a timezone-aware UTC datetime."""
    if value is None:
        return None
    if isinstance(value, datetime):
        return value if value.tzinfo is not None else value.replace(tzinfo=timezone.utc)
    dt = datetime.fromisoformat(value)
    return dt if dt.tzinfo is not None else dt.replace(tzinfo=timezone.utc)


def _resolve_synthetic_user(users: Sequence[dict[str, Any]], user_id: str) -> dict[str, Any]:
    """Find a synthetic user by exact UUID or profile alias."""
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
) -> SyntheticUserDataset:
    """Load synthetic items and wear logs for a user, strictly filtering is_synthetic=True."""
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

    wear_logs = [
        log
        for log in payload.get("wear_logs", [])
        if log.get("is_synthetic") is True and log.get("user_id") == resolved_user_id
    ]
    wear_logs.sort(key=lambda log: (str(log.get("worn_at", "")), str(log.get("id", ""))))

    return SyntheticUserDataset(
        user=user,
        clothing_items=clothing_items,
        wear_logs=wear_logs,
    )


def _filter_logs_before_cutoff(
    wear_logs: Sequence[Mapping[str, Any]],
    cutoff_dt: datetime | None,
) -> tuple[list[dict[str, Any]], datetime]:
    """Keep only synthetic logs strictly before ``cutoff_dt`` and determine effective cutoff."""
    valid_logs: list[tuple[datetime, dict[str, Any]]] = []
    for log in wear_logs:
        if log.get("is_synthetic") is not True:
            continue
        worn_dt = _parse_iso_datetime(log.get("worn_at"))
        if worn_dt is None:
            continue
        if cutoff_dt is not None and worn_dt >= cutoff_dt:
            continue
        valid_logs.append((worn_dt, dict(log)))

    valid_logs.sort(key=lambda pair: pair[0])

    if cutoff_dt is not None:
        effective_cutoff = cutoff_dt
    elif valid_logs:
        effective_cutoff = valid_logs[-1][0] + timedelta(seconds=1)
    else:
        effective_cutoff = datetime.now(timezone.utc)

    return [pair[1] for pair in valid_logs], effective_cutoff


def _classify_utilization(
    predicted_30d_wears: float,
    thresholds: UtilizationThresholds,
) -> tuple[str, bool]:
    """Map 30-day predicted wears to utilization tier and underuse flag."""
    if predicted_30d_wears < thresholds.underused_below:
        return "underused", True
    if predicted_30d_wears >= thresholds.frequent_at_or_above:
        return "frequent", False
    return "balanced", False


def _insufficient_data_record(
    item: Mapping[str, Any],
    *,
    observed_logs: int,
    log_span_days: float,
    user_total_logs: int,
    user_span_days: float,
    reason: str,
) -> dict[str, Any]:
    """Build a consistent 'not_enough_data' prediction record with zero fake confidence."""
    return {
        "clothing_item_id": str(item["id"]),
        "name": item["name"],
        "category": item.get("category"),
        "subcategory": item.get("subcategory"),
        "status": "not_enough_data",
        "message": f"Not enough data yet ({reason})",
        "predicted_30d_wears": None,
        "cpw_inr": None,
        "currency": "INR",
        "utilization_tier": "not_enough_data",
        "is_underused": None,
        "confidence_score": 0.0,
        "observed_logs": observed_logs,
        "log_span_days": round(log_span_days, 2),
        "user_total_logs": user_total_logs,
        "user_span_days": round(user_span_days, 2),
        "is_synthetic": True,
    }


def predict_item_usage(
    clothing_items: Sequence[Mapping[str, Any]],
    wear_logs: Sequence[Mapping[str, Any]],
    *,
    cutoff_time: datetime | str | None = None,
    horizon_days: int = 30,
    guard: HistoryGuardConfig | None = None,
    thresholds: UtilizationThresholds | None = None,
) -> dict[str, Any]:
    """Predict leakage-safe expected wears over ``horizon_days`` (default 30) per item.

    Only synthetic records (``is_synthetic == True``) with ``worn_at < cutoff_time``
    are considered. Items or users failing the minimum-history guard receive
    ``status="not_enough_data"`` and ``predicted_30d_wears=None``.
    """
    if horizon_days <= 0:
        raise ValueError("horizon_days must be positive.")

    guard_cfg = guard or HistoryGuardConfig()
    tier_cfg = thresholds or UtilizationThresholds()

    parsed_cutoff = _parse_iso_datetime(cutoff_time)
    past_logs, effective_cutoff = _filter_logs_before_cutoff(wear_logs, parsed_cutoff)

    user_total_logs = len(past_logs)
    user_log_dts = [
        dt for dt in (_parse_iso_datetime(log.get("worn_at")) for log in past_logs) if dt is not None
    ]
    user_span_days = (
        (max(user_log_dts) - min(user_log_dts)).total_seconds() / 86400.0
        if len(user_log_dts) >= 2
        else 0.0
    )

    logs_by_item: dict[str, list[datetime]] = defaultdict(list)
    for log in past_logs:
        item_id = log.get("clothing_item_id")
        worn_dt = _parse_iso_datetime(log.get("worn_at"))
        if item_id is not None and worn_dt is not None:
            logs_by_item[str(item_id)].append(worn_dt)

    predictions: list[dict[str, Any]] = []
    recent_window_start = effective_cutoff - timedelta(days=horizon_days)

    for item in clothing_items:
        if item.get("is_synthetic") is not True:
            continue

        item_id = str(item["id"])
        item_dts = sorted(logs_by_item.get(item_id, []))
        observed_logs = len(item_dts)
        item_span_days = (
            (item_dts[-1] - item_dts[0]).total_seconds() / 86400.0 if observed_logs >= 2 else 0.0
        )

        # User-level minimum-history guard
        if user_total_logs < guard_cfg.min_user_logs:
            predictions.append(
                _insufficient_data_record(
                    item,
                    observed_logs=observed_logs,
                    log_span_days=item_span_days,
                    user_total_logs=user_total_logs,
                    user_span_days=user_span_days,
                    reason=(
                        f"user has {user_total_logs} logs, requires at least "
                        f"{guard_cfg.min_user_logs}"
                    ),
                )
            )
            continue

        if user_span_days < guard_cfg.min_span_days:
            predictions.append(
                _insufficient_data_record(
                    item,
                    observed_logs=observed_logs,
                    log_span_days=item_span_days,
                    user_total_logs=user_total_logs,
                    user_span_days=user_span_days,
                    reason=(
                        f"user history spans {user_span_days:.1f} days, requires at least "
                        f"{guard_cfg.min_span_days:.1f} days"
                    ),
                )
            )
            continue

        # Item-level minimum-history guard
        if observed_logs < guard_cfg.min_logs:
            predictions.append(
                _insufficient_data_record(
                    item,
                    observed_logs=observed_logs,
                    log_span_days=item_span_days,
                    user_total_logs=user_total_logs,
                    user_span_days=user_span_days,
                    reason=(
                        f"item has {observed_logs} logs, requires at least {guard_cfg.min_logs}"
                    ),
                )
            )
            continue

        if item_span_days < guard_cfg.min_span_days:
            predictions.append(
                _insufficient_data_record(
                    item,
                    observed_logs=observed_logs,
                    log_span_days=item_span_days,
                    user_total_logs=user_total_logs,
                    user_span_days=user_span_days,
                    reason=(
                        f"item history spans {item_span_days:.1f} days, requires at least "
                        f"{guard_cfg.min_span_days:.1f} days"
                    ),
                )
            )
            continue

        # Leakage-safe rate estimation up to effective_cutoff
        observed_window_days = max(
            (effective_cutoff - item_dts[0]).total_seconds() / 86400.0,
            item_span_days,
            1.0,
        )
        long_run_rate_30d = (observed_logs / observed_window_days) * float(horizon_days)
        recent_count = sum(1 for dt in item_dts if dt >= recent_window_start)

        if observed_window_days >= float(horizon_days):
            predicted_wears = 0.60 * long_run_rate_30d + 0.40 * float(recent_count)
        else:
            predicted_wears = long_run_rate_30d

        predicted_wears = round(max(0.0, predicted_wears), 2)
        utilization_tier, is_underused = _classify_utilization(predicted_wears, tier_cfg)

        purchase_price = item.get("purchase_price")
        cpw_inr: float | None = None
        if purchase_price is not None and (observed_logs + predicted_wears) > 0:
            cpw_inr = round(float(purchase_price) / (observed_logs + predicted_wears), 2)

        confidence = min(
            0.95,
            0.35
            + 0.35 * min(1.0, observed_logs / 10.0)
            + 0.25 * min(1.0, observed_window_days / 45.0),
        )

        predictions.append(
            {
                "clothing_item_id": item_id,
                "name": item["name"],
                "category": item.get("category"),
                "subcategory": item.get("subcategory"),
                "status": "ok",
                "message": "Forecast computed from verified historical wear logs.",
                "predicted_30d_wears": predicted_wears,
                "cpw_inr": cpw_inr,
                "currency": "INR",
                "utilization_tier": utilization_tier,
                "is_underused": is_underused,
                "confidence_score": round(confidence, 4),
                "observed_logs": observed_logs,
                "log_span_days": round(item_span_days, 2),
                "observed_window_days": round(observed_window_days, 2),
                "user_total_logs": user_total_logs,
                "user_span_days": round(user_span_days, 2),
                "is_synthetic": True,
            }
        )

    predictions.sort(
        key=lambda row: (
            0 if row["status"] == "ok" else 1,
            -(row["predicted_30d_wears"] if row["predicted_30d_wears"] is not None else -1.0),
            row["name"],
        )
    )

    ok_count = sum(1 for row in predictions if row["status"] == "ok")
    insufficient_count = len(predictions) - ok_count

    return {
        "cutoff_time": effective_cutoff.isoformat(),
        "horizon_days": horizon_days,
        "guard": {
            "min_logs": guard_cfg.min_logs,
            "min_span_days": guard_cfg.min_span_days,
            "min_user_logs": guard_cfg.min_user_logs,
        },
        "user_total_logs": user_total_logs,
        "user_span_days": round(user_span_days, 2),
        "summary": {
            "total_items": len(predictions),
            "forecasted_items": ok_count,
            "not_enough_data_items": insufficient_count,
        },
        "predictions": predictions,
    }


def _print_user_report(label: str, user_id: str, cutoff_time: str) -> None:
    """Run baseline usage prediction for one synthetic user and print a summary."""
    dataset = load_synthetic_user_data(user_id, dataset_path=DEFAULT_DATASET_PATH)
    result = predict_item_usage(
        dataset.clothing_items,
        dataset.wear_logs,
        cutoff_time=cutoff_time,
    )
    summary = result["summary"]
    print(
        f"=== {label}: {dataset.user['full_name']} ({dataset.user['profile_type']}) | "
        f"past_logs={result['user_total_logs']} over {result['user_span_days']:.1f}d | "
        f"forecasted={summary['forecasted_items']}/{summary['total_items']} | "
        f"not_enough_data={summary['not_enough_data_items']} ==="
    )
    for row in result["predictions"]:
        if row["status"] == "ok":
            cpw_str = f"₹{row['cpw_inr']:.2f}" if row["cpw_inr"] is not None else "n/a"
            print(
                f"  [OK]   {row['name']:28s} | logs={row['observed_logs']:2d} "
                f"| span={row['log_span_days']:5.1f}d | pred_30d={row['predicted_30d_wears']:5.2f} "
                f"| tier={row['utilization_tier']:9s} | cpw={cpw_str:>8s} | conf={row['confidence_score']:.2f}"
            )
        else:
            print(
                f"  [SKIP] {row['name']:28s} | logs={row['observed_logs']:2d} "
                f"| status={row['status']} -> {row['message']}"
            )
    print()


if __name__ == "__main__":
    DEMO_CUTOFF = "2026-12-07T00:00:00+00:00"
    _print_user_report("Active User", "syn_user_active", DEMO_CUTOFF)
    _print_user_report("Sparse User", "syn_user_sparse", DEMO_CUTOFF)
