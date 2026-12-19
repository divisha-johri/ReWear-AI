from __future__ import annotations

import uuid
from typing import TYPE_CHECKING, Any

from sqlalchemy import JSON, Boolean, Integer, String, Uuid, text
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base, TimestampMixin

if TYPE_CHECKING:
    from app.models.clothing_item import ClothingItem
    from app.models.clothing_item_embedding import ClothingItemEmbedding
    from app.models.outfit import Outfit
    from app.models.outfit_item import OutfitItem
    from app.models.purchase_check import PurchaseCheck
    from app.models.recommendation import Recommendation
    from app.models.usage_prediction import UsagePrediction
    from app.models.wear_log import WearLog


class User(TimestampMixin, Base):
    """Registered ReWear AI user owning wardrobe, outfit, and analytics records."""

    __tablename__ = "users"

    id: Mapped[uuid.UUID] = mapped_column(
        Uuid(as_uuid=True),
        primary_key=True,
        default=uuid.uuid4,
    )
    email: Mapped[str] = mapped_column(
        String(255),
        unique=True,
        index=True,
        nullable=False,
    )
    password_hash: Mapped[str] = mapped_column(String(255), nullable=False)
    full_name: Mapped[str | None] = mapped_column(String(120), nullable=True)
    style_preferences: Mapped[dict[str, Any] | None] = mapped_column(JSON, nullable=True)
    climate_zone: Mapped[str | None] = mapped_column(String(100), nullable=True)
    is_active: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    token_version: Mapped[int] = mapped_column(
        Integer,
        default=0,
        server_default=text("0"),
        nullable=False,
    )

    clothing_items: Mapped[list[ClothingItem]] = relationship(
        back_populates="user",
        cascade="all, delete-orphan",
    )
    outfits: Mapped[list[Outfit]] = relationship(
        back_populates="user",
        cascade="all, delete-orphan",
    )
    outfit_items: Mapped[list[OutfitItem]] = relationship(
        back_populates="user",
        foreign_keys="[OutfitItem.user_id]",
        cascade="all, delete-orphan",
        overlaps="outfit_items",
    )
    wear_logs: Mapped[list[WearLog]] = relationship(
        back_populates="user",
        foreign_keys="[WearLog.user_id]",
        cascade="all, delete-orphan",
        overlaps="wear_logs",
    )
    recommendations: Mapped[list[Recommendation]] = relationship(
        back_populates="user",
        cascade="all, delete-orphan",
    )
    purchase_checks: Mapped[list[PurchaseCheck]] = relationship(
        back_populates="user",
        cascade="all, delete-orphan",
    )
    usage_predictions: Mapped[list[UsagePrediction]] = relationship(
        back_populates="user",
        foreign_keys="[UsagePrediction.user_id]",
        cascade="all, delete-orphan",
        overlaps="usage_predictions",
    )
    clothing_item_embeddings: Mapped[list[ClothingItemEmbedding]] = relationship(
        back_populates="user",
        foreign_keys="[ClothingItemEmbedding.user_id]",
        cascade="all, delete-orphan",
        overlaps="embeddings",
    )
