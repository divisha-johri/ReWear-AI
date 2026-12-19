"""API route modules."""

from app.api.routes.analytics import router as analytics_router
from app.api.routes.auth import router as auth_router
from app.api.routes.outfits import router as outfits_router
from app.api.routes.purchase_checks import router as purchase_checks_router
from app.api.routes.recommendations import router as recommendations_router
from app.api.routes.try_on import router as try_on_router
from app.api.routes.usage_predictions import router as usage_predictions_router
from app.api.routes.wardrobe import router as wardrobe_router
from app.api.routes.wear_logs import router as wear_logs_router

__all__ = [
    "analytics_router",
    "auth_router",
    "outfits_router",
    "purchase_checks_router",
    "recommendations_router",
    "try_on_router",
    "usage_predictions_router",
    "wardrobe_router",
    "wear_logs_router",
]
