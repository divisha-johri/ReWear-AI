import 'package:flutter/foundation.dart';

/// Environment and platform-aware FastAPI backend configuration.
class ApiConfig {
  ApiConfig._();

  static const String _envBaseUrl = String.fromEnvironment('API_BASE_URL');

  /// Enables mock/fallback API responses globally via `--dart-define=USE_MOCK_API=true`.
  static const bool defaultUseMock = bool.fromEnvironment(
    'USE_MOCK_API',
    defaultValue: false,
  );

  /// Default HTTP timeout for JSON API calls.
  static const Duration requestTimeout = Duration(seconds: 15);

  /// Extended HTTP timeout for multipart image uploads.
  static const Duration uploadTimeout = Duration(seconds: 30);

  /// Resolves the default backend base URL for the current platform unless
  /// overridden with `--dart-define=API_BASE_URL=...`.
  static String get baseUrl {
    if (_envBaseUrl.isNotEmpty) {
      return _envBaseUrl.endsWith('/')
          ? _envBaseUrl.substring(0, _envBaseUrl.length - 1)
          : _envBaseUrl;
    }

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return 'http://10.0.2.2:8000';
    }

    return 'http://127.0.0.1:8000';
  }
}
