from typing import Any

from pydantic import ValidationInfo


def reject_null(value: Any, info: ValidationInfo) -> Any:
    """Reject explicit null values for non-nullable database fields."""
    if value is None:
        raise ValueError(f"Field '{info.field_name}' cannot be null.")
    return value


def strip_required_text(value: Any, info: ValidationInfo) -> Any:
    """Strip surrounding whitespace and reject blank strings for required text fields."""
    if isinstance(value, str):
        stripped = value.strip()
        if not stripped:
            raise ValueError(f"Field '{info.field_name}' cannot be blank.")
        return stripped
    return value
