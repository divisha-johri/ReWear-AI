from __future__ import annotations

import uuid
from datetime import datetime
from decimal import Decimal
from typing import TYPE_CHECKING, Any

from sqlalchemy import (
    JSON,
    CheckConstraint,
    DateTime,
    Float,
    ForeignKey,
    ForeignKeyConstraint,
    Index,
    Integer,
    Numeric,
    String,
    Uuid,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base, TimestampMixin, utc_now

if TYPE_CHECKING:
    from app.models.clothing_item import ClothingItem
    from app.models.user import User


class UsagePrediction(TimestampMixin, Base):
    """Forecasted wear frequency and cost-per-wear metrics for a user's clothing item."""

    __tablename__ = "usage_predictions"
    __table_args__ = (
        ForeignKeyConstraint(
            ["clothing_item_id", "user_id"],
            ["clothing_items.id", "clothing_items.user_id"],
            ondelete="CASCADE",
            name="fk_usage_predictions_clothing_owner",
        ),
        CheckConstraint("prediction_horizon_days > 0", name="positive_horizon_days"),
        CheckConstraint("predicted_wears >= 0.0", name="non_negative_predicted_wears"),
        CheckConstraint(
            "predicted_cost_per_wear IS NULL OR predicted_cost_per_wear >= 0",
            name="non_negative_predicted_cpw",
        ),
        CheckConstraint(
            "confidence_score IS NULL OR (confidence_score >= 0.0 AND confidence_score <= 1.0)",
            name="valid_confidence_score",
        ),
        Index("ix_usage_predictions_user_item", "user_id", "clothing_item_id"),
    )

    id: Mapped[uuid.UUID] = mapped_column(
        Uuid(as_uuid=True),
        primary_key=True,
        default=uuid.uuid4,
    )
    user_id: Mapped[uuid.UUID] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    clothing_item_id: Mapped[uuid.UUID] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("clothing_items.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    prediction_horizon_days: Mapped[int] = mapped_column(Integer, default=30, nullable=False)
    predicted_wears: Mapped[float] = mapped_column(Float, nullable=False)
    predicted_cost_per_wear: Mapped[Decimal | None] = mapped_column(Numeric(10, 2), nullable=True)
    utilization_tier: Mapped[str | None] = mapped_column(String(40), nullable=True)
    confidence_score: Mapped[float | None] = mapped_column(Float, nullable=True)
    factors: Mapped[dict[str, Any] | None] = mapped_column(JSON, nullable=True)
    predicted_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=utc_now,
        nullable=False,
    )

    user: Mapped[User] = relationship(
        back_populates="usage_predictions",
        foreign_keys=[user_id],
        overlaps="clothing_item,usage_predictions",
    )
    clothing_item: Mapped[ClothingItem] = relationship(
        back_populates="usage_predictions",
        foreign_keys=[clothing_item_id],
        overlaps="usage_predictions,user",
    )
