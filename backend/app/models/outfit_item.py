from __future__ import annotations

import uuid
from datetime import datetime
from typing import TYPE_CHECKING

from sqlalchemy import (
    CheckConstraint,
    DateTime,
    ForeignKey,
    ForeignKeyConstraint,
    Integer,
    String,
    UniqueConstraint,
    Uuid,
    func,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base, utc_now

if TYPE_CHECKING:
    from app.models.clothing_item import ClothingItem
    from app.models.outfit import Outfit
    from app.models.user import User


class OutfitItem(Base):
    """Association entity linking an outfit to one of the same user's clothing items."""

    __tablename__ = "outfit_items"
    __table_args__ = (
        UniqueConstraint("outfit_id", "clothing_item_id", name="uq_outfit_items_outfit_clothing"),
        ForeignKeyConstraint(
            ["outfit_id", "user_id"],
            ["outfits.id", "outfits.user_id"],
            ondelete="CASCADE",
            name="fk_outfit_items_outfit_owner",
        ),
        ForeignKeyConstraint(
            ["clothing_item_id", "user_id"],
            ["clothing_items.id", "clothing_items.user_id"],
            ondelete="CASCADE",
            name="fk_outfit_items_clothing_owner",
        ),
        CheckConstraint("sort_order >= 0", name="non_negative_sort_order"),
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
    outfit_id: Mapped[uuid.UUID] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("outfits.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    clothing_item_id: Mapped[uuid.UUID] = mapped_column(
        Uuid(as_uuid=True),
        ForeignKey("clothing_items.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    role: Mapped[str | None] = mapped_column(String(60), nullable=True)
    sort_order: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=utc_now,
        server_default=func.now(),
        nullable=False,
    )

    user: Mapped[User] = relationship(
        back_populates="outfit_items",
        foreign_keys=[user_id],
        overlaps="clothing_item,outfit,outfit_items",
    )
    outfit: Mapped[Outfit] = relationship(
        back_populates="outfit_items",
        foreign_keys=[outfit_id],
        overlaps="outfit_items,user",
    )
    clothing_item: Mapped[ClothingItem] = relationship(
        back_populates="outfit_items",
        foreign_keys=[clothing_item_id],
        overlaps="outfit_items,user",
    )
