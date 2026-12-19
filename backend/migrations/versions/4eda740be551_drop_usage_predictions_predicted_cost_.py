"""drop_usage_predictions_predicted_cost_per_wear

Revision ID: 4eda740be551
Revises: 8b4f2e91c102
Create Date: 2026-12-17 10:17:55.245512

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = '4eda740be551'
down_revision: Union[str, Sequence[str], None] = '8b4f2e91c102'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    """Drop obsolete predicted_cost_per_wear column and its check constraint if present."""
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    existing_columns = {
        col["name"] for col in inspector.get_columns("usage_predictions")
    }
    check_constraints = inspector.get_check_constraints("usage_predictions")
    constraints_to_drop = [
        chk["name"]
        for chk in check_constraints
        if chk.get("name")
        and (
            chk["name"] == "ck_usage_predictions_non_negative_predicted_cpw"
            or "predicted_cost_per_wear" in (chk.get("sqltext") or "")
        )
    ]

    drop_col = "predicted_cost_per_wear" in existing_columns
    if constraints_to_drop or drop_col:
        with op.batch_alter_table("usage_predictions") as batch_op:
            for constraint_name in constraints_to_drop:
                batch_op.drop_constraint(op.f(constraint_name), type_="check")
            if drop_col:
                batch_op.drop_column("predicted_cost_per_wear")


def downgrade() -> None:
    """Restore predicted_cost_per_wear column and non-negative check constraint."""
    bind = op.get_bind()
    inspector = sa.inspect(bind)
    existing_columns = {
        col["name"] for col in inspector.get_columns("usage_predictions")
    }
    existing_checks = {
        chk["name"]
        for chk in inspector.get_check_constraints("usage_predictions")
        if chk.get("name")
    }

    add_col = "predicted_cost_per_wear" not in existing_columns
    add_check = (
        "ck_usage_predictions_non_negative_predicted_cpw" not in existing_checks
    )

    if add_col or add_check:
        with op.batch_alter_table("usage_predictions") as batch_op:
            if add_col:
                batch_op.add_column(
                    sa.Column(
                        "predicted_cost_per_wear",
                        sa.Numeric(precision=10, scale=2),
                        nullable=True,
                    )
                )
            if add_check:
                batch_op.create_check_constraint(
                    op.f("ck_usage_predictions_non_negative_predicted_cpw"),
                    "predicted_cost_per_wear IS NULL OR predicted_cost_per_wear >= 0",
                )
