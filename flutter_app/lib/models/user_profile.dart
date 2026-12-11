/// Public user profile returned by `GET /auth/me` and `POST /auth/register`.
class UserProfile {
  final String id;
  final String email;
  final String? fullName;
  final Map<String, dynamic>? stylePreferences;
  final String? climateZone;
  final bool isActive;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const UserProfile({
    required this.id,
    required this.email,
    this.fullName,
    this.stylePreferences,
    this.climateZone,
    this.isActive = true,
    this.createdAt,
    this.updatedAt,
  });

  String get displayName {
    final name = fullName?.trim() ?? '';
    return name.isNotEmpty ? name : email.split('@').first;
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    final prefs = json['style_preferences'];
    return UserProfile(
      id: (json['id'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      fullName: json['full_name']?.toString(),
      stylePreferences: prefs is Map
          ? Map<String, dynamic>.from(prefs)
          : null,
      climateZone: json['climate_zone']?.toString(),
      isActive: json['is_active'] != false,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'email': email,
      'full_name': fullName,
      'style_preferences': stylePreferences,
      'climate_zone': climateZone,
      'is_active': isActive,
      if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
      if (updatedAt != null) 'updated_at': updatedAt!.toIso8601String(),
    };
  }
}

/// JWT access token payload returned by `POST /auth/login`.
class AuthToken {
  final String accessToken;
  final String tokenType;
  final int expiresIn;

  const AuthToken({
    required this.accessToken,
    this.tokenType = 'bearer',
    this.expiresIn = 3600,
  });

  factory AuthToken.fromJson(Map<String, dynamic> json) {
    final rawExpires = json['expires_in'];
    return AuthToken(
      accessToken: (json['access_token'] ?? '').toString(),
      tokenType: (json['token_type'] ?? 'bearer').toString(),
      expiresIn: rawExpires is num
          ? rawExpires.toInt()
          : int.tryParse(rawExpires?.toString() ?? '') ?? 3600,
    );
  }
}
