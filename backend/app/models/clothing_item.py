from __future__ import annotations

import uuid
from datetime import date, datetime
from decimal import Decimal
from typing import TYPE_CHECKING, Any

from sqlalchemy import (
    JSON,
    Boolean,
    CheckConstraint,
    Date,
    DateTime,
    ForeignKey,
    Index,
    Integer,
    Numeric,
    String,
    UniqueConstraint,
    Uuid,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base, TimestampMixin

if TYPE_CHECKING:
    from app.models.clothing_item_embedding import ClothingItemEmbedding
    from app.models.outfit_item import OutfitItem
    from app.models.usage_prediction import UsagePrediction
    from app.models.user import User
    from app.models.wear_log import WearLog


class ClothingItem(TimestampMixin, Base):
    """A single wardrobe item belonging to a user."""

    __tablename__ = "clothing_items"
    __table_args__ = (
        UniqueConstraint("id", "user_id", name="uq_clothing_items_id_user"),
        CheckConstraint("purchase_price IS NULL OR purchase_price >= 0", name="non_negative_purchase_price"),
        CheckConstraint("wear_count >= 0", name="non_negative_wear_count"),
        Index("ix_clothing_items_user_category", "user_id", "category"),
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
    )
    name: Mapped[str] = mapped_column(String(150), nullable=False)
    category: Mapped[str] = mapped_column(String(60), nullable=False, index=True)
    subcategory: Mapped[str | None] = mapped_column(String(60), nullable=True)
    color: Mapped[str | None] = mapped_column(String(50), nullable=True)
    brand: Mapped[str | None] = mapped_column(String(100), nullable=True)
    size: Mapped[str | None] = mapped_column(String(30), nullable=True)
    season: Mapped[str | None] = mapped_column(String(40), nullable=True)
    material: Mapped[str | None] = mapped_column(String(100), nullable=True)
    image_url: Mapped[str | None] = mapped_column(String(500), nullable=True)
    purchase_price: Mapped[Decimal | None] = mapped_column(Numeric(10, 2), nullable=True)
    purchase_date: Mapped[date | None] = mapped_column(Date, nullable=True)
    wear_count: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    last_worn_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    is_archived: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    attributes: Mapped[dict[str, Any] | None] = mapped_column(JSON, nullable=True)

    user: Mapped[User] = relationship(back_populates="clothing_items")
    outfit_items: Mapped[list[OutfitItem]] = relationship(
        back_populates="clothing_item",
        foreign_keys="[OutfitItem.clothing_item_id]",
        cascade="all, delete-orphan",
        overlaps="outfit_items,user",
    )
    wear_logs: Mapped[list[WearLog]] = relationship(
        back_populates="clothing_item",
        foreign_keys="[WearLog.clothing_item_id]",
        cascade="all, delete-orphan",
        overlaps="user,wear_logs",
    )
    usage_predictions: Mapped[list[UsagePrediction]] = relationship(
        back_populates="clothing_item",
        foreign_keys="[UsagePrediction.clothing_item_id]",
        cascade="all, delete-orphan",
        overlaps="usage_predictions,user",
    )
    embeddings: Mapped[list[ClothingItemEmbedding]] = relationship(
        back_populates="clothing_item",
        foreign_keys="[ClothingItemEmbedding.clothing_item_id]",
        cascade="all, delete-orphan",
        overlaps="clothing_item_embeddings,user",
    )
