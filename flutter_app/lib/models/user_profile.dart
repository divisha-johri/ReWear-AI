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
  final String? _explicitGenderPreference;

  const UserProfile({
    required this.id,
    required this.email,
    this.fullName,
    this.stylePreferences,
    this.climateZone,
    this.isActive = true,
    this.createdAt,
    this.updatedAt,
    String? genderPreference,
  }) : _explicitGenderPreference = genderPreference;

  String get displayName {
    final name = fullName?.trim() ?? '';
    return name.isNotEmpty ? name : email.split('@').first;
  }

  String? get genderPreference {
    final direct = _explicitGenderPreference?.trim().toLowerCase();
    if (direct != null && direct.isNotEmpty) return direct;
    final fromPrefs =
        (stylePreferences?['gender_preference'] ?? stylePreferences?['gender'])
            ?.toString()
            .trim()
            .toLowerCase();
    if (fromPrefs != null && fromPrefs.isNotEmpty) return fromPrefs;
    return null;
  }

  UserProfile copyWith({
    String? id,
    String? email,
    String? fullName,
    Map<String, dynamic>? stylePreferences,
    String? climateZone,
    bool? isActive,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? genderPreference,
  }) {
    return UserProfile(
      id: id ?? this.id,
      email: email ?? this.email,
      fullName: fullName ?? this.fullName,
      stylePreferences: stylePreferences ?? this.stylePreferences,
      climateZone: climateZone ?? this.climateZone,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      genderPreference: genderPreference ?? this.genderPreference,
    );
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    final prefs = json['style_preferences'];
    final prefsMap = prefs is Map ? Map<String, dynamic>.from(prefs) : null;
    final rawGender =
        json['gender_preference'] ??
        prefsMap?['gender_preference'] ??
        prefsMap?['gender'];
    return UserProfile(
      id: (json['id'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      fullName: json['full_name']?.toString(),
      stylePreferences: prefsMap,
      climateZone: json['climate_zone']?.toString(),
      isActive: json['is_active'] != false,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
      genderPreference: rawGender?.toString(),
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
      if (genderPreference != null) 'gender_preference': genderPreference,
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

/// Request payload for `PATCH /auth/me` (`UserProfileUpdate`).
class UserProfileUpdateRequest {
  final String? email;
  final String? fullName;
  final bool includeFullName;
  final String? climateZone;
  final bool includeClimateZone;
  final Map<String, dynamic>? stylePreferences;
  final bool includeStylePreferences;

  const UserProfileUpdateRequest({
    this.email,
    this.fullName,
    this.includeFullName = false,
    this.climateZone,
    this.includeClimateZone = false,
    this.stylePreferences,
    this.includeStylePreferences = false,
  });

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{};
    if (email != null && email!.trim().isNotEmpty) {
      map['email'] = email!.trim().toLowerCase();
    }
    if (includeFullName || fullName != null) {
      final trimmed = fullName?.trim();
      map['full_name'] = (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    }
    if (includeClimateZone || climateZone != null) {
      final trimmed = climateZone?.trim();
      map['climate_zone'] =
          (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    }
    if (includeStylePreferences || stylePreferences != null) {
      map['style_preferences'] = stylePreferences;
    }
    return map;
  }
}

/// Request payload for `POST /auth/change-password`.
class ChangePasswordRequest {
  final String currentPassword;
  final String newPassword;

  const ChangePasswordRequest({
    required this.currentPassword,
    required this.newPassword,
  });

  Map<String, dynamic> toJson() {
    return {
      'current_password': currentPassword,
      'new_password': newPassword,
    };
  }
}

/// Response returned by `POST /auth/change-password`.
class PasswordChangeResponse {
  final String message;

  const PasswordChangeResponse({required this.message});

  factory PasswordChangeResponse.fromJson(Map<String, dynamic> json) {
    return PasswordChangeResponse(
      message: (json['message'] ?? 'Password updated successfully').toString(),
    );
  }
}

/// Request payload for `DELETE /auth/me`.
class AccountDeleteRequest {
  final String password;
  final bool confirm;

  const AccountDeleteRequest({
    required this.password,
    this.confirm = true,
  });

  Map<String, dynamic> toJson() {
    return {
      'password': password,
      'confirm': confirm,
    };
  }
}
