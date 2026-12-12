from __future__ import annotations

import uuid
from datetime import datetime
from typing import TYPE_CHECKING

from sqlalchemy import (
    JSON,
    CheckConstraint,
    DateTime,
    ForeignKey,
    ForeignKeyConstraint,
    Index,
    Integer,
    String,
    UniqueConstraint,
    Uuid,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base, TimestampMixin, utc_now

if TYPE_CHECKING:
    from app.models.clothing_item import ClothingItem
    from app.models.user import User


class ClothingItemEmbedding(TimestampMixin, Base):
    """Persisted 2048-d visual feature embedding and model metadata for a clothing item."""

    __tablename__ = "clothing_item_embeddings"
    __table_args__ = (
        ForeignKeyConstraint(
            ["clothing_item_id", "user_id"],
            ["clothing_items.id", "clothing_items.user_id"],
            ondelete="CASCADE",
            name="fk_clothing_item_embeddings_clothing_owner",
        ),
        UniqueConstraint(
            "clothing_item_id",
            "model_version",
            name="uq_clothing_item_embeddings_item_version",
        ),
        CheckConstraint(
            "embedding_dim = 2048",
            name="fixed_embedding_dim_2048",
        ),
        Index(
            "ix_clothing_item_embeddings_user_version",
            "user_id",
            "model_version",
        ),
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
    clothing_item_id: Mapped[uuid.UUID] = mapped_column(
        Uuid(as_uuid=True),
        nullable=False,
    )
    model_name: Mapped[str] = mapped_column(String(60), default="resnet50", nullable=False)
    model_version: Mapped[str] = mapped_column(String(80), nullable=False)
    embedding_dim: Mapped[int] = mapped_column(Integer, default=2048, nullable=False)
    embedding: Mapped[list[float]] = mapped_column(JSON, nullable=False)
    source_image_ref: Mapped[str | None] = mapped_column(String(500), nullable=True)
    extracted_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=utc_now,
        nullable=False,
    )

    user: Mapped[User] = relationship(
        back_populates="clothing_item_embeddings",
        foreign_keys=[user_id],
        overlaps="clothing_item,embeddings",
    )
    clothing_item: Mapped[ClothingItem] = relationship(
        back_populates="embeddings",
        foreign_keys=[clothing_item_id],
        overlaps="clothing_item_embeddings,user",
    )
