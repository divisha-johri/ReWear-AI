"""add_user_token_version

Revision ID: 65ae8e467fce
Revises: 4eda740be551
Create Date: 2026-12-19 22:04:07.753240

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = '65ae8e467fce'
down_revision: Union[str, Sequence[str], None] = '4eda740be551'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    """Add non-nullable token_version column to users with default 0."""
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    existing_columns = {col["name"] for col in inspector.get_columns("users")}
    if "token_version" not in existing_columns:
        op.add_column(
            "users",
            sa.Column(
                "token_version",
                sa.Integer(),
                server_default=sa.text("0"),
                nullable=False,
            ),
        )


def downgrade() -> None:
    """Drop token_version column from users if present."""
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    existing_columns = {col["name"] for col in inspector.get_columns("users")}
    if "token_version" in existing_columns:
        with op.batch_alter_table("users") as batch_op:
            batch_op.drop_column("token_version")
