"""API route modules."""

from app.api.routes.analytics import router as analytics_router
from app.api.routes.auth import router as auth_router
from app.api.routes.outfits import router as outfits_router
from app.api.routes.wardrobe import router as wardrobe_router
from app.api.routes.wear_logs import router as wear_logs_router

__all__ = [
    "analytics_router",
    "auth_router",
    "outfits_router",
    "wardrobe_router",
    "wear_logs_router",
]
