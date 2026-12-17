// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// User's saved style / gender preference for personalized outfit discovery.
enum StyleGenderPreference {
  male,
  female,
  preferNotToSay;

  String get storageValue {
    switch (this) {
      case StyleGenderPreference.male:
        return 'male';
      case StyleGenderPreference.female:
        return 'female';
      case StyleGenderPreference.preferNotToSay:
        return 'prefer_not_to_say';
    }
  }

  String get apiValue {
    switch (this) {
      case StyleGenderPreference.male:
        return 'male';
      case StyleGenderPreference.female:
        return 'female';
      case StyleGenderPreference.preferNotToSay:
        return 'unisex';
    }
  }

  String get label {
    switch (this) {
      case StyleGenderPreference.male:
        return 'Male';
      case StyleGenderPreference.female:
        return 'Female';
      case StyleGenderPreference.preferNotToSay:
        return 'Prefer not to say';
    }
  }

  String get editLabel {
    switch (this) {
      case StyleGenderPreference.male:
        return "Men's Edit";
      case StyleGenderPreference.female:
        return "Women's Edit";
      case StyleGenderPreference.preferNotToSay:
        return 'Unisex & Inclusive Edit';
    }
  }

  String get cardDescription {
    switch (this) {
      case StyleGenderPreference.male:
        return 'Casual, formal, traditional, streetwear & party menswear';
      case StyleGenderPreference.female:
        return 'Casual, formal, traditional, western, ethnic & party looks';
      case StyleGenderPreference.preferNotToSay:
        return 'Versatile, inclusive & unisex everyday styling';
    }
  }

  IconData get icon {
    switch (this) {
      case StyleGenderPreference.male:
        return Icons.male_rounded;
      case StyleGenderPreference.female:
        return Icons.female_rounded;
      case StyleGenderPreference.preferNotToSay:
        return Icons.auto_awesome_outlined;
    }
  }

  /// Style occasions prioritized by default for this preference.
  List<String> get preferredOccasions {
    switch (this) {
      case StyleGenderPreference.male:
        return const [
          'Casual',
          'Formal',
          'Traditional',
          'Streetwear',
          'Party',
          'Work',
          'College',
        ];
      case StyleGenderPreference.female:
        return const [
          'Casual',
          'Formal',
          'Traditional',
          'Western',
          'Ethnic',
          'Party',
          'Work',
          'College',
        ];
      case StyleGenderPreference.preferNotToSay:
        return const [
          'Casual',
          'Formal',
          'Streetwear',
          'Traditional',
          'Western',
          'Ethnic',
          'Party',
          'Work',
          'College',
        ];
    }
  }

  static StyleGenderPreference? fromStorage(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    switch (normalized) {
      case 'male':
      case 'm':
      case 'men':
        return StyleGenderPreference.male;
      case 'female':
      case 'f':
      case 'women':
        return StyleGenderPreference.female;
      case 'prefer_not_to_say':
      case 'prefer not to say':
      case 'unisex':
      case 'all':
      case 'neutral':
        return StyleGenderPreference.preferNotToSay;
      default:
        return null;
    }
  }
}
