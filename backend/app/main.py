
import logging
from collections.abc import AsyncIterator, Awaitable, Callable
from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI, Request, Response, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from slowapi import _rate_limit_exceeded_handler
from slowapi.errors import RateLimitExceeded
from sqlalchemy import text
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

from app.api.routes import (
    analytics_router,
    auth_router,
    outfits_router,
    purchase_checks_router,
    recommendations_router,
    try_on_router,
    usage_predictions_router,
    wardrobe_router,
    wear_logs_router,
)
from app.core.config import Settings, get_settings
from app.core.rate_limit import limiter
from app.core.security import get_jwt_secret
from app.db.session import get_db
from app.services.vision_integration import VisionIntegrationError, warmup_vision_models

logger = logging.getLogger(__name__)


def validate_startup_config(settings: Settings | None = None) -> None:
    """Validate security-critical configuration before serving requests."""
    resolved = settings or get_settings()
    get_jwt_secret(resolved)
    resolved.get_cors_allowed_origins()


def create_app(settings: Settings | None = None) -> FastAPI:
    """Create and configure the FastAPI application instance."""
    resolved = settings or get_settings()
    cors_origins = resolved.get_cors_allowed_origins()
    allow_credentials = resolved.CORS_ALLOW_CREDENTIALS and "*" not in cors_origins
    disable_api_docs = (
        resolved.ENVIRONMENT.strip().lower() == "production" and not resolved.DEBUG
    )

    @asynccontextmanager
    async def lifespan(app_instance: FastAPI) -> AsyncIterator[None]:
        validate_startup_config(settings)
        app_instance.state.vision_warmed = False
        app_instance.state.vision_warmup_error = None
        try:
            warmup_result = await warmup_vision_models(settings=settings)
            app_instance.state.vision_warmed = warmup_result.get("status") == "warmed"
        except VisionIntegrationError as exc:
            app_instance.state.vision_warmup_error = str(exc)
            logger.error("Vision startup warmup failed safely: %s", exc)
        except Exception as exc:
            app_instance.state.vision_warmup_error = str(exc)
            logger.exception("Unexpected failure during vision startup warmup: %s", exc)
        yield

    application = FastAPI(
        title="ReWear AI API",
        description="Backend API for ReWear AI smart wardrobe management.",
        version="0.1.0",
        docs_url=None if disable_api_docs else "/docs",
        redoc_url=None if disable_api_docs else "/redoc",
        openapi_url=None if disable_api_docs else "/openapi.json",
        lifespan=lifespan,
    )

    application.state.limiter = limiter
    application.add_exception_handler(
        RateLimitExceeded,
        _rate_limit_exceeded_handler,
    )

    @application.middleware("http")
    async def add_security_headers(
        request: Request,
        call_next: Callable[[Request], Awaitable[Response]],
    ) -> Response:
        response = await call_next(request)
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        response.headers.setdefault("X-Frame-Options", "DENY")
        response.headers.setdefault("Referrer-Policy", "no-referrer")
        return response

    if cors_origins:
        application.add_middleware(
            CORSMiddleware,
            allow_origins=cors_origins,
            allow_credentials=allow_credentials,
            allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
            allow_headers=["Authorization", "Content-Type"],
        )

    application.include_router(auth_router)
    application.include_router(wardrobe_router)
    application.include_router(outfits_router)
    application.include_router(wear_logs_router)
    application.include_router(analytics_router)
    application.include_router(recommendations_router)
    application.include_router(usage_predictions_router)
    application.include_router(purchase_checks_router)
    application.include_router(try_on_router)

    @application.get(
        "/",
        responses={
            200: {"description": "Service is running."},
            429: {"description": "Rate limit exceeded."},
        },
    )
    @limiter.limit("100/minute")
    def read_root(request: Request) -> dict[str, str]:
        """Return basic service info."""
        return {"message": "ReWear AI backend is running"}

    @application.get(
        "/health",
        response_model=None,
        responses={
            200: {"description": "Service and database connection are healthy."},
            429: {"description": "Rate limit exceeded."},
            503: {"description": "Database connection is unavailable."},
        },
    )
    @limiter.limit("100/minute")
    def health_check(
        request: Request,
        db: Session = Depends(get_db),
    ) -> dict[str, str] | JSONResponse:
        """Verify database connectivity and return service health status."""
        try:
            db.execute(text("SELECT 1"))
        except SQLAlchemyError:
            return JSONResponse(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                content={"status": "unhealthy", "detail": "Database connection unavailable"},
            )
        return {"status": "ok"}

    return application


app = create_app()
