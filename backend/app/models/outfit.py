from __future__ import annotations

import uuid
from typing import TYPE_CHECKING

from sqlalchemy import Boolean, ForeignKey, Index, String, Text, UniqueConstraint, Uuid
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base, TimestampMixin

if TYPE_CHECKING:
    from app.models.outfit_item import OutfitItem
    from app.models.recommendation import Recommendation
    from app.models.user import User
    from app.models.wear_log import WearLog


class Outfit(TimestampMixin, Base):
    """A curated combination of clothing items owned by a user."""

    __tablename__ = "outfits"
    __table_args__ = (
        UniqueConstraint("id", "user_id", name="uq_outfits_id_user"),
        Index("ix_outfits_user_occasion", "user_id", "occasion"),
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
    description: Mapped[str | None] = mapped_column(Text, nullable=True)
    occasion: Mapped[str | None] = mapped_column(String(80), nullable=True, index=True)
    season: Mapped[str | None] = mapped_column(String(40), nullable=True)
    is_favorite: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)

    user: Mapped[User] = relationship(back_populates="outfits")
    outfit_items: Mapped[list[OutfitItem]] = relationship(
        back_populates="outfit",
        foreign_keys="[OutfitItem.outfit_id]",
        cascade="all, delete-orphan",
        overlaps="outfit_items,user",
    )
    wear_logs: Mapped[list[WearLog]] = relationship(
        back_populates="outfit",
        foreign_keys="[WearLog.outfit_id]",
        cascade="all, delete-orphan",
        passive_deletes=True,
        overlaps="user,wear_logs",
    )
    recommendations: Mapped[list[Recommendation]] = relationship(back_populates="outfit")
