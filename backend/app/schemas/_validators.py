from typing import Any

from pydantic import ValidationInfo


def reject_null(value: Any, info: ValidationInfo) -> Any:
    """Reject explicit null values for non-nullable database fields."""
    if value is None:
        raise ValueError(f"Field '{info.field_name}' cannot be null.")
    return value
