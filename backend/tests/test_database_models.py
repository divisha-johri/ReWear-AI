import unittest
from datetime import date, datetime, timezone
from decimal import Decimal

from pydantic import ValidationError
from sqlalchemy import delete, select
from sqlalchemy.engine import make_url
from sqlalchemy.exc import IntegrityError

import app.models  # noqa: F401
from app.core.config import Settings
from app.db.base import Base
from app.db.session import create_db_engine, create_session_factory
from app.models import (
    ClothingItem,
    Outfit,
    OutfitItem,
    PurchaseCheck,
    Recommendation,
    UsagePrediction,
    User,
    WearLog,
)
from app.schemas import (
    ClothingItemCreate,
    ClothingItemCreateRequest,
    ClothingItemRead,
    ClothingItemUpdate,
    OutfitCreate,
    OutfitItemCreate,
    OutfitItemRead,
    OutfitItemUpdate,
    OutfitRead,
    OutfitUpdate,
    PurchaseCheckCreate,
    PurchaseCheckRead,
    PurchaseCheckUpdate,
    RecommendationCreate,
    RecommendationRead,
    RecommendationUpdate,
    UsagePredictionCreate,
    UsagePredictionRead,
    UsagePredictionUpdate,
    UserCreate,
    UserRead,
    UserUpdate,
    WearLogCreate,
    WearLogRead,
    WearLogUpdate,
)


class DatabaseArchitectureTests(unittest.TestCase):
    """Verify SQLAlchemy 2.x models, relationships, constraints, and Pydantic schemas."""

    def setUp(self) -> None:
        self.engine = create_db_engine("sqlite:///:memory:")
        Base.metadata.create_all(bind=self.engine)
        self.SessionLocal = create_session_factory(self.engine)

    def tearDown(self) -> None:
        Base.metadata.drop_all(bind=self.engine)
        self.engine.dispose()

    def test_all_eight_tables_registered(self) -> None:
        expected_tables = {
            "users",
            "clothing_items",
            "outfits",
            "outfit_items",
            "wear_logs",
            "recommendations",
            "purchase_checks",
            "usage_predictions",
        }
        self.assertTrue(expected_tables.issubset(set(Base.metadata.tables.keys())))

    def test_postgresql_database_url_configuration(self) -> None:
        settings = Settings(DATABASE_URL="postgresql+psycopg://localhost:5432/rewear_ai")
        parsed_url = make_url(settings.DATABASE_URL)
        self.assertEqual(parsed_url.get_backend_name(), "postgresql")
        self.assertEqual(parsed_url.get_driver_name(), "psycopg")
        self.assertEqual(parsed_url.database, "rewear_ai")

    def test_create_all_entities_and_relationships(self) -> None:
        with self.SessionLocal() as db:
            user_in = UserCreate(
                email="divisha@example.com",
                full_name="Divisha Johri",
                style_preferences={"styles": ["minimal", "smart-casual"]},
                climate_zone="temperate",
            )
            user = User(**user_in.model_dump(), password_hash="dummy-test-hash")
            db.add(user)
            db.flush()

            item_in = ClothingItemCreate(
                user_id=user.id,
                name="Navy Linen Blazer",
                category="outerwear",
                subcategory="blazer",
                color="navy",
                brand="Everlane",
                size="M",
                season="spring",
                material="linen",
                purchase_price=Decimal("148.50"),
                purchase_date=date(2026, 4, 15),
                attributes={"formality": "smart-casual"},
            )
            item = ClothingItem(**item_in.model_dump())
            db.add(item)
            db.flush()

            outfit_in = OutfitCreate(
                user_id=user.id,
                name="Spring Office Look",
                description="Breathable navy blazer outfit",
                occasion="work",
                season="spring",
                is_favorite=True,
            )
            outfit = Outfit(**outfit_in.model_dump())
            db.add(outfit)
            db.flush()

            outfit_item_in = OutfitItemCreate(
                user_id=user.id,
                outfit_id=outfit.id,
                clothing_item_id=item.id,
                role="outerwear",
                sort_order=1,
            )
            outfit_item = OutfitItem(**outfit_item_in.model_dump())
            db.add(outfit_item)

            wear_log_in = WearLogCreate(
                user_id=user.id,
                clothing_item_id=item.id,
                outfit_id=outfit.id,
                worn_at=datetime(2026, 5, 1, 9, 0, tzinfo=timezone.utc),
                occasion="work",
                weather_condition="sunny",
                temperature_c=22.5,
                notes="Comfortable all day",
            )
            wear_log = WearLog(**wear_log_in.model_dump())
            db.add(wear_log)

            rec_in = RecommendationCreate(
                user_id=user.id,
                outfit_id=outfit.id,
                recommendation_type="weather_match",
                title="Wear your Spring Office Look today",
                rationale="Mild 22C weather matches linen outerwear.",
                context={"temperature_c": 22.0, "occasion": "work"},
                suggested_item_ids=[str(item.id)],
                confidence_score=0.91,
                status="pending",
            )
            rec = Recommendation(**rec_in.model_dump())
            db.add(rec)

            check_in = PurchaseCheckCreate(
                user_id=user.id,
                item_name="Olive Chino Trousers",
                category="bottoms",
                color="olive",
                brand="COS",
                price=Decimal("115.00"),
                verdict="buy",
                compatibility_score=0.88,
                redundancy_score=0.15,
                analysis_summary="Pairs well with existing navy outerwear.",
                matching_item_ids=[str(item.id)],
            )
            purchase_check = PurchaseCheck(**check_in.model_dump())
            db.add(purchase_check)

            pred_in = UsagePredictionCreate(
                user_id=user.id,
                clothing_item_id=item.id,
                prediction_horizon_days=30,
                predicted_wears=6.5,
                predicted_cost_per_wear=Decimal("22.85"),
                utilization_tier="high",
                confidence_score=0.84,
                factors={"season_match": 0.9},
            )
            prediction = UsagePrediction(**pred_in.model_dump())
            db.add(prediction)

            db.commit()
            db.refresh(user)
            db.refresh(item)
            db.refresh(outfit)

            # Verify relationships
            self.assertEqual(len(user.clothing_items), 1)
            self.assertEqual(len(user.outfits), 1)
            self.assertEqual(len(user.wear_logs), 1)
            self.assertEqual(len(user.recommendations), 1)
            self.assertEqual(len(user.purchase_checks), 1)
            self.assertEqual(len(user.usage_predictions), 1)
            self.assertEqual(outfit.outfit_items[0].clothing_item.id, item.id)
            self.assertEqual(item.wear_logs[0].outfit.id, outfit.id)
            self.assertIsNotNone(user.created_at)
            self.assertIsNotNone(user.updated_at)

            # Verify Pydantic Read schemas serialize ORM records cleanly
            self.assertEqual(UserRead.model_validate(user).email, "divisha@example.com")
            self.assertEqual(ClothingItemRead.model_validate(item).name, "Navy Linen Blazer")
            self.assertEqual(OutfitRead.model_validate(outfit).name, "Spring Office Look")
            self.assertEqual(OutfitItemRead.model_validate(outfit_item).sort_order, 1)
            self.assertEqual(WearLogRead.model_validate(wear_log).occasion, "work")
            self.assertEqual(RecommendationRead.model_validate(rec).confidence_score, 0.91)
            self.assertEqual(PurchaseCheckRead.model_validate(purchase_check).verdict, "buy")
            self.assertEqual(UsagePredictionRead.model_validate(prediction).utilization_tier, "high")

    def test_cross_user_ownership_enforced_by_foreign_keys(self) -> None:
        with self.SessionLocal() as db:
            user_a = User(email="alice@example.com", password_hash="dummy-test-hash")
            user_b = User(email="bob@example.com", password_hash="dummy-test-hash")
            db.add_all([user_a, user_b])
            db.flush()

            bob_item = ClothingItem(user_id=user_b.id, name="Black Jacket", category="outerwear")
            alice_outfit = Outfit(user_id=user_a.id, name="Alice Outfit")
            db.add_all([bob_item, alice_outfit])
            db.commit()

            # Linking Alice's outfit to Bob's clothing item must fail
            invalid_link = OutfitItem(
                user_id=user_a.id,
                outfit_id=alice_outfit.id,
                clothing_item_id=bob_item.id,
            )
            db.add(invalid_link)
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

            # Creating a UsagePrediction for Alice referencing Bob's item must fail
            invalid_prediction = UsagePrediction(
                user_id=user_a.id,
                clothing_item_id=bob_item.id,
                predicted_wears=3.0,
            )
            db.add(invalid_prediction)
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

    def test_wear_log_ownership_enforced_by_composite_foreign_keys(self) -> None:
        with self.SessionLocal() as db:
            user_a = User(email="wear-alice@example.com", password_hash="dummy-test-hash")
            user_b = User(email="wear-bob@example.com", password_hash="dummy-test-hash")
            db.add_all([user_a, user_b])
            db.flush()

            alice_item = ClothingItem(user_id=user_a.id, name="Alice Shirt", category="tops")
            alice_outfit = Outfit(user_id=user_a.id, name="Alice Look")
            bob_item = ClothingItem(user_id=user_b.id, name="Bob Coat", category="outerwear")
            bob_outfit = Outfit(user_id=user_b.id, name="Bob Look")
            db.add_all([alice_item, alice_outfit, bob_item, bob_outfit])
            db.commit()

            # Valid same-user wear logs (item-only, outfit-only, and combined) succeed
            valid_item_log = WearLog(user_id=user_a.id, clothing_item_id=alice_item.id)
            valid_outfit_log = WearLog(user_id=user_a.id, outfit_id=alice_outfit.id)
            valid_combined_log = WearLog(
                user_id=user_a.id,
                clothing_item_id=alice_item.id,
                outfit_id=alice_outfit.id,
            )
            db.add_all([valid_item_log, valid_outfit_log, valid_combined_log])
            db.commit()

            # Alice cannot log Bob's clothing item
            db.add(WearLog(user_id=user_a.id, clothing_item_id=bob_item.id))
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

            # Alice cannot log Bob's outfit
            db.add(WearLog(user_id=user_a.id, outfit_id=bob_outfit.id))
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

            # Alice cannot combine her item with Bob's outfit
            db.add(
                WearLog(
                    user_id=user_a.id,
                    clothing_item_id=alice_item.id,
                    outfit_id=bob_outfit.id,
                )
            )
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

    def test_constraints_and_cascade_delete(self) -> None:
        with self.SessionLocal() as db:
            user = User(email="cascade@example.com", password_hash="dummy-test-hash")
            db.add(user)
            db.flush()

            item = ClothingItem(user_id=user.id, name="White Tee", category="tops")
            db.add(item)
            db.commit()

            # WearLog requires at least one target at DB level
            bad_log = WearLog(user_id=user.id)
            db.add(bad_log)
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

            # Re-fetch user and verify cascade delete removes child items
            persisted_user = db.scalar(select(User).where(User.email == "cascade@example.com"))
            self.assertIsNotNone(persisted_user)
            db.delete(persisted_user)
            db.commit()

            remaining_items = db.scalars(select(ClothingItem)).all()
            self.assertEqual(remaining_items, [])

    def test_deleting_outfit_cascades_wear_logs_and_enforces_target_constraint(self) -> None:
        with self.SessionLocal() as db:
            user = User(email="outfit-cascade@example.com", password_hash="dummy-test-hash")
            db.add(user)
            db.flush()

            item = ClothingItem(user_id=user.id, name="Denim Jacket", category="outerwear")
            outfit = Outfit(user_id=user.id, name="Weekend Layers")
            db.add_all([item, outfit])
            db.flush()

            outfit_only_log = WearLog(user_id=user.id, outfit_id=outfit.id)
            combined_log = WearLog(user_id=user.id, outfit_id=outfit.id, clothing_item_id=item.id)
            item_only_log = WearLog(user_id=user.id, clothing_item_id=item.id)
            db.add_all([outfit_only_log, combined_log, item_only_log])
            db.commit()

            outfit_id = outfit.id
            item_only_log_id = item_only_log.id

        # Delete the outfit in a fresh session (relying on DB ON DELETE CASCADE)
        with self.SessionLocal() as db:
            persisted_outfit = db.get(Outfit, outfit_id)
            self.assertIsNotNone(persisted_outfit)
            db.delete(persisted_outfit)
            db.commit()

            remaining_logs = db.scalars(select(WearLog)).all()
            self.assertEqual([log.id for log in remaining_logs], [item_only_log_id])

            # CheckConstraint target_present must still reject logs with neither target
            db.add(WearLog(user_id=remaining_logs[0].user_id))
            with self.assertRaises(IntegrityError):
                db.commit()
            db.rollback()

            # Verify SQL-level ON DELETE CASCADE when deleting an outfit directly
            outfit2 = Outfit(user_id=remaining_logs[0].user_id, name="Direct SQL Cascade")
            db.add(outfit2)
            db.flush()
            db.add(WearLog(user_id=remaining_logs[0].user_id, outfit_id=outfit2.id))
            db.commit()

            db.execute(delete(Outfit).where(Outfit.id == outfit2.id))
            db.commit()
            remaining_after_sql_delete = db.scalars(select(WearLog)).all()
            self.assertEqual([log.id for log in remaining_after_sql_delete], [item_only_log_id])

    def test_usage_prediction_composite_fk_cascade_and_relationships(self) -> None:
        with self.SessionLocal() as db:
            user = User(email="pred-cascade@example.com", password_hash="dummy-test-hash")
            db.add(user)
            db.flush()

            item1 = ClothingItem(user_id=user.id, name="Wool Sweater", category="tops")
            item2 = ClothingItem(user_id=user.id, name="Chino Pants", category="bottoms")
            db.add_all([item1, item2])
            db.flush()

            pred1 = UsagePrediction(
                user=user,
                clothing_item=item1,
                predicted_wears=5.0,
                confidence_score=0.85,
            )
            pred2 = UsagePrediction(
                user_id=user.id,
                clothing_item_id=item2.id,
                predicted_wears=2.0,
            )
            db.add_all([pred1, pred2])
            db.commit()

            self.assertEqual(len(user.usage_predictions), 2)
            self.assertEqual(pred1.clothing_item.id, item1.id)
            self.assertEqual(item2.usage_predictions[0].id, pred2.id)

            # Deleting item1 via ORM cascades pred1 while keeping pred2
            db.delete(item1)
            db.commit()
            remaining_preds = db.scalars(select(UsagePrediction)).all()
            self.assertEqual([p.id for p in remaining_preds], [pred2.id])

            # Deleting item2 via SQL triggers composite FK ON DELETE CASCADE
            db.execute(delete(ClothingItem).where(ClothingItem.id == item2.id))
            db.commit()
            self.assertEqual(db.scalars(select(UsagePrediction)).all(), [])

    def test_pydantic_update_and_validation_schemas(self) -> None:
        with self.assertRaises(ValidationError):
            UserCreate(email="not-an-email")

        with self.assertRaises(ValidationError):
            WearLogCreate(user_id="00000000-0000-0000-0000-000000000001")

        with self.assertRaises(ValidationError):
            RecommendationCreate(
                user_id="00000000-0000-0000-0000-000000000001",
                recommendation_type="daily_outfit",
                title="Bad score",
                confidence_score=1.5,
            )

        user_update = UserUpdate(full_name="Updated Name")
        item_update = ClothingItemUpdate(brand="Uniqlo")
        outfit_update = OutfitUpdate(is_favorite=True)
        outfit_item_update = OutfitItemUpdate(sort_order=2)
        wear_log_update = WearLogUpdate(notes="Updated note")
        rec_update = RecommendationUpdate(status="accepted")
        check_update = PurchaseCheckUpdate(verdict="skip")
        pred_update = UsagePredictionUpdate(predicted_wears=4.0)

        self.assertEqual(user_update.model_dump(exclude_unset=True), {"full_name": "Updated Name"})
        self.assertEqual(item_update.model_dump(exclude_unset=True), {"brand": "Uniqlo"})
        self.assertEqual(outfit_update.model_dump(exclude_unset=True), {"is_favorite": True})
        self.assertEqual(outfit_item_update.model_dump(exclude_unset=True), {"sort_order": 2})
        self.assertEqual(wear_log_update.model_dump(exclude_unset=True), {"notes": "Updated note"})
        self.assertEqual(rec_update.model_dump(exclude_unset=True), {"status": "accepted"})
        self.assertEqual(check_update.model_dump(exclude_unset=True), {"verdict": "skip"})
        self.assertEqual(pred_update.model_dump(exclude_unset=True), {"predicted_wears": 4.0})

        # Server-managed wear stats must be excluded from API write schemas but kept in Read/DB Create
        self.assertNotIn("wear_count", ClothingItemCreateRequest.model_fields)
        self.assertNotIn("last_worn_at", ClothingItemCreateRequest.model_fields)
        self.assertNotIn("wear_count", ClothingItemUpdate.model_fields)
        self.assertNotIn("last_worn_at", ClothingItemUpdate.model_fields)
        self.assertIn("wear_count", ClothingItemCreate.model_fields)
        self.assertIn("last_worn_at", ClothingItemCreate.model_fields)
        self.assertIn("wear_count", ClothingItemRead.model_fields)
        self.assertIn("last_worn_at", ClothingItemRead.model_fields)

        # Explicit null values on non-nullable DB fields must be rejected
        for kwargs in ({"name": None}, {"category": None}, {"is_archived": None}):
            with self.assertRaises(ValidationError):
                ClothingItemUpdate(**kwargs)

        for kwargs in ({"name": None}, {"is_favorite": None}, {"is_favourite": None}):
            with self.assertRaises(ValidationError):
                OutfitUpdate(**kwargs)

        for kwargs in ({"worn_at": None}, {"clothing_item_id": None, "outfit_id": None}):
            with self.assertRaises(ValidationError):
                WearLogUpdate(**kwargs)

        # Nullable fields remain clearable
        self.assertEqual(ClothingItemUpdate(color=None).model_dump(exclude_unset=True), {"color": None})
        self.assertEqual(OutfitUpdate(description=None).model_dump(exclude_unset=True), {"description": None})
        self.assertEqual(WearLogUpdate(notes=None).model_dump(exclude_unset=True), {"notes": None})
