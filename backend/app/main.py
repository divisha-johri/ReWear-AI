from fastapi import FastAPI

from app.api.routes import (
    analytics_router,
    auth_router,
    outfits_router,
    wardrobe_router,
    wear_logs_router,
)

app = FastAPI(
    title="ReWear AI API",
    description="Backend API for ReWear AI smart wardrobe management.",
    version="0.1.0",
)

app.include_router(auth_router)
app.include_router(wardrobe_router)
app.include_router(outfits_router)
app.include_router(wear_logs_router)
app.include_router(analytics_router)


@app.get("/")
def read_root() -> dict[str, str]:
    """Return basic service info."""
    return {"message": "ReWear AI backend is running"}


@app.get("/health")
def health_check() -> dict[str, str]:
    """Return service health status."""
    return {"status": "ok"}
