import json
from functools import lru_cache
from urllib.parse import urlsplit

from pydantic import field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


SUPPORTED_VISION_BACKBONES = {
    "mobilenetv3_large": "mobilenet_v3_large",
    "mobilenet_v3_large": "mobilenet_v3_large",
    "resnet50": "resnet50",
    "resnet_50": "resnet50",
}


def _is_valid_cors_origin(origin: str) -> bool:
    if origin == "*":
        return True
    if any(ch.isspace() for ch in origin):
        return False
    parsed = urlsplit(origin)
    return (
        parsed.scheme in {"http", "https"}
        and bool(parsed.netloc)
        and parsed.path == ""
        and parsed.query == ""
        and parsed.fragment == ""
    )


class Settings(BaseSettings):
    """Application settings loaded from environment variables or a local .env file."""

    APP_NAME: str = "ReWear AI"
    ENVIRONMENT: str = "development"
    DEBUG: bool = False
    DATABASE_URL: str = "postgresql+psycopg://localhost:5432/rewear_ai"
    JWT_SECRET_KEY: str | None = None
    JWT_ALGORITHM: str = "HS256"
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 60
    CORS_ALLOWED_ORIGINS: str = (
        "http://localhost:3000,"
        "http://127.0.0.1:3000,"
        "http://localhost:8080,"
        "http://127.0.0.1:8080"
    )
    CORS_ALLOW_CREDENTIALS: bool = True
    ML_ENABLED: bool = False
    VISION_ENABLED: bool = False
    VISION_BACKBONE: str = "mobilenet_v3_large"
    VISION_CHECKPOINT_PATH: str | None = None
    VISION_PRETRAINED: bool = False
    VISION_EMBEDDING_MODEL_VERSION: str = "resnet50-imagenet-v1"
    STORAGE_BACKEND: str = "local"
    MEDIA_STORAGE_DIR: str = "storage/private/wardrobe"
    MAX_IMAGE_UPLOAD_BYTES: int = 5 * 1024 * 1024

    @field_validator("VISION_BACKBONE")
    @classmethod
    def _validate_vision_backbone(cls, value: str) -> str:
        normalized = value.strip().lower().replace("-", "_")
        canonical = SUPPORTED_VISION_BACKBONES.get(normalized)
        if canonical is None:
            raise ValueError(
                "VISION_BACKBONE must be one of: mobilenet_v3_large, resnet50."
            )
        return canonical

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    def get_cors_allowed_origins(self) -> list[str]:
        """Parse configured CORS origins and reject wildcard origins with credentials."""
        raw = self.CORS_ALLOWED_ORIGINS.strip()
        if not raw:
            return []

        if raw.startswith("[") or raw.startswith("{"):
            try:
                parsed = json.loads(raw)
            except json.JSONDecodeError as exc:
                raise RuntimeError("CORS_ALLOWED_ORIGINS JSON value is invalid.") from exc
            if not isinstance(parsed, list) or not all(isinstance(item, str) for item in parsed):
                raise RuntimeError("CORS_ALLOWED_ORIGINS JSON must be a list of origin strings.")
            origins = [item.strip() for item in parsed if item.strip()]
        else:
            origins = [item.strip() for item in raw.split(",") if item.strip()]

        for origin in origins:
            if not _is_valid_cors_origin(origin):
                raise RuntimeError(f"Invalid CORS origin configured: {origin!r}")

        if "*" in origins and self.CORS_ALLOW_CREDENTIALS:
            raise RuntimeError(
                "CORS_ALLOWED_ORIGINS cannot include wildcard '*' when CORS_ALLOW_CREDENTIALS is enabled."
            )
        return origins


@lru_cache
def get_settings() -> Settings:
    """Return cached application settings."""
    return Settings()
