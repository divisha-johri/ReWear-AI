
from fastapi import FastAPI, Request
from slowapi import Limiter, _rate_limit_exceeded_handler
from slowapi.errors import RateLimitExceeded
from slowapi.util import get_remote_address

from app.api.routes import (
    analytics_router,
    auth_router,
    outfits_router,
    wardrobe_router,
    wear_logs_router,
)

limiter = Limiter(key_func=get_remote_address)

app = FastAPI(
    title="ReWear AI API",
    description="Backend API for ReWear AI smart wardrobe management.",
    version="0.1.0",
)

app.state.limiter = limiter
app.add_exception_handler(
    RateLimitExceeded,
    _rate_limit_exceeded_handler,
)

app.include_router(auth_router)
app.include_router(wardrobe_router)
app.include_router(outfits_router)
app.include_router(wear_logs_router)
app.include_router(analytics_router)


@app.get("/")
@limiter.limit("100/minute")
def read_root(request: Request) -> dict[str, str]:
    """Return basic service info."""
    return {"message": "ReWear AI backend is running"}


@app.get("/health")
@limiter.limit("100/minute")
def health_check(request: Request) -> dict[str, str]:
    """Return service health status."""
    return {"status": "ok"}
