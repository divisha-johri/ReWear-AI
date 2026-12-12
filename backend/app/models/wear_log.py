from __future__ import annotations

import uuid
from datetime import datetime
from typing import TYPE_CHECKING

from sqlalchemy import (
    CheckConstraint,
    DateTime,
    Float,
    ForeignKey,
    ForeignKeyConstraint,
    Index,
    String,
    Text,
    Uuid,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base, TimestampMixin, utc_now

if TYPE_CHECKING:
    from app.models.clothing_item import ClothingItem
    from app.models.outfit import Outfit
    from app.models.user import User


class WearLog(TimestampMixin, Base):
    """Historical log recording when a user wore a clothing item and/or outfit."""

    __tablename__ = "wear_logs"
    __table_args__ = (
        ForeignKeyConstraint(
            ["clothing_item_id", "user_id"],
            ["clothing_items.id", "clothing_items.user_id"],
            ondelete="CASCADE",
            name="fk_wear_logs_clothing_owner",
        ),
        ForeignKeyConstraint(
            ["outfit_id", "user_id"],
            ["outfits.id", "outfits.user_id"],
            ondelete="CASCADE",
            name="fk_wear_logs_outfit_owner",
        ),
        CheckConstraint(
            "clothing_item_id IS NOT NULL OR outfit_id IS NOT NULL",
            name="target_present",
        ),
        Index("ix_wear_logs_user_worn_at", "user_id", "worn_at"),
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
    clothing_item_id: Mapped[uuid.UUID | None] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("clothing_items.id", ondelete="CASCADE"),
        nullable=True,
        index=True,
    )
    outfit_id: Mapped[uuid.UUID | None] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("outfits.id", ondelete="CASCADE"),
        nullable=True,
        index=True,
    )
    worn_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=utc_now,
        nullable=False,
        index=True,
    )
    occasion: Mapped[str | None] = mapped_column(String(80), nullable=True)
    weather_condition: Mapped[str | None] = mapped_column(String(80), nullable=True)
    temperature_c: Mapped[float | None] = mapped_column(Float, nullable=True)
    notes: Mapped[str | None] = mapped_column(Text, nullable=True)

    user: Mapped[User] = relationship(
        back_populates="wear_logs",
        foreign_keys=[user_id],
        overlaps="clothing_item,outfit,wear_logs",
    )
    clothing_item: Mapped[ClothingItem | None] = relationship(
        back_populates="wear_logs",
        foreign_keys=[clothing_item_id],
        overlaps="wear_logs,user",
    )
    outfit: Mapped[Outfit | None] = relationship(
        back_populates="wear_logs",
        foreign_keys=[outfit_id],
        overlaps="wear_logs,user",
    )
