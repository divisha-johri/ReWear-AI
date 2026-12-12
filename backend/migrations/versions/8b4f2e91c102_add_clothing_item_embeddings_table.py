"""add clothing_item_embeddings table

Revision ID: 8b4f2e91c102
Revises: 347240d5d430
Create Date: 2026-12-13 01:20:00.000000

"""
from typing import Sequence, Union

# pyrefly: ignore[missing-import]
from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "8b4f2e91c102"
down_revision: Union[str, Sequence[str], None] = "347240d5d430"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        "clothing_item_embeddings",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("user_id", sa.Uuid(), nullable=False),
        sa.Column("clothing_item_id", sa.Uuid(), nullable=False),
        sa.Column("model_name", sa.String(length=60), nullable=False),
        sa.Column("model_version", sa.String(length=80), nullable=False),
        sa.Column("embedding_dim", sa.Integer(), nullable=False),
        sa.Column("embedding", sa.JSON(), nullable=False),
        sa.Column("source_image_ref", sa.String(length=500), nullable=True),
        sa.Column("extracted_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            server_default=sa.text("now()"),
            nullable=False,
        ),
        sa.CheckConstraint(
            "embedding_dim = 2048",
            name=op.f("ck_clothing_item_embeddings_fixed_embedding_dim_2048"),
        ),
        sa.ForeignKeyConstraint(
            ["clothing_item_id", "user_id"],
            ["clothing_items.id", "clothing_items.user_id"],
            name="fk_clothing_item_embeddings_clothing_owner",
            ondelete="CASCADE",
        ),
        sa.ForeignKeyConstraint(
            ["user_id"],
            ["users.id"],
            name=op.f("fk_clothing_item_embeddings_user_id_users"),
            ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_clothing_item_embeddings")),
        sa.UniqueConstraint(
            "clothing_item_id",
            "model_version",
            name="uq_clothing_item_embeddings_item_version",
        ),
    )
    op.create_index(
        "ix_clothing_item_embeddings_user_version",
        "clothing_item_embeddings",
        ["user_id", "model_version"],
        unique=False,
    )


def downgrade() -> None:
    """Downgrade schema."""
    op.drop_index(
        "ix_clothing_item_embeddings_user_version",
        table_name="clothing_item_embeddings",
    )
    op.drop_table("clothing_item_embeddings")
