from __future__ import annotations

import uuid
from decimal import Decimal
from typing import TYPE_CHECKING

from sqlalchemy import JSON, CheckConstraint, Float, ForeignKey, Index, Numeric, String, Text, Uuid
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base, TimestampMixin

if TYPE_CHECKING:
    from app.models.user import User


class PurchaseCheck(TimestampMixin, Base):
    """AI evaluation of a prospective clothing purchase against a user's wardrobe."""

    __tablename__ = "purchase_checks"
    __table_args__ = (
        CheckConstraint("price IS NULL OR price >= 0", name="non_negative_price"),
        CheckConstraint(
            "compatibility_score IS NULL OR (compatibility_score >= 0.0 AND compatibility_score <= 1.0)",
            name="valid_compatibility_score",
        ),
        CheckConstraint(
            "redundancy_score IS NULL OR (redundancy_score >= 0.0 AND redundancy_score <= 1.0)",
            name="valid_redundancy_score",
        ),
        Index("ix_purchase_checks_user_verdict", "user_id", "verdict"),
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
    item_name: Mapped[str] = mapped_column(String(150), nullable=False)
    category: Mapped[str] = mapped_column(String(60), nullable=False)
    color: Mapped[str | None] = mapped_column(String(50), nullable=True)
    brand: Mapped[str | None] = mapped_column(String(100), nullable=True)
    price: Mapped[Decimal | None] = mapped_column(Numeric(10, 2), nullable=True)
    image_url: Mapped[str | None] = mapped_column(String(500), nullable=True)
    verdict: Mapped[str] = mapped_column(String(40), default="pending", nullable=False, index=True)
    compatibility_score: Mapped[float | None] = mapped_column(Float, nullable=True)
    redundancy_score: Mapped[float | None] = mapped_column(Float, nullable=True)
    analysis_summary: Mapped[str | None] = mapped_column(Text, nullable=True)
    matching_item_ids: Mapped[list[str] | None] = mapped_column(JSON, nullable=True)

    user: Mapped[User] = relationship(back_populates="purchase_checks")
