# ReWear AI Flutter Frontend

Mobile & desktop client for **ReWear AI**, connected to the FastAPI backend.

## Prerequisites

- Flutter SDK (tested with Flutter 3.50.1 / Dart 3.14.0)
- Running ReWear AI FastAPI backend (`backend/`)
- On Windows desktop builds using Flutter plugins (`flutter_secure_storage`, `image_picker`), enable Windows Developer Mode (`start ms-settings:developers`) for plugin symlinks.

## Backend Configuration

Configure the backend base URL and optional mock mode via `--dart-define`:

- Android Emulator: `http://10.0.2.2:8000` (default on Android)
- Desktop / Chrome: `http://127.0.0.1:8000` (default on non-Android targets)
- Custom server or mock mode:

```bash
flutter run --dart-define=API_BASE_URL=http://127.0.0.1:8000
flutter run --dart-define=USE_MOCK_API=true
```

## Authentication & Token Security

- JWT access tokens (`auth_access_token`) are persisted using `flutter_secure_storage` (platform Keychain / Android Keystore / Windows Credential Store) via `AuthSessionService` (`lib/services/auth_session_service.dart`), never in plaintext `SharedPreferences`.
- Legacy plaintext `SharedPreferences` sessions (`auth_access_token`) are automatically migrated into `FlutterSecureStorage` on first load/restore and the plaintext entry is removed without logging or exposing the token.
- Sign-out (`AuthSessionService.logout`), permanent account deletion (`DELETE /auth/me`), and expired/rejected sessions (`401`/`403`) purge the stored JWT token, in-memory private image cache (`PrivateImageCache`), and locally cached user/wardrobe data.

## Verification

Run static analysis and the complete test suite from `flutter_app/`:

```bash
flutter pub get
flutter analyze
flutter test
```
