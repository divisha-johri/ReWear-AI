// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'app_colors.dart';

/// Centralized luxury editorial typography system for ReWear AI.
///
/// - Headings: Playfair Display
/// - Editorial Accent: Cormorant Garamond
/// - UI, Cards, Body, Buttons & Labels: DM Sans
class AppTypography {
  AppTypography._();

  static TextStyle mainHeading({
    Color color = AppColors.charcoal,
    double fontSize = 32,
  }) {
    return GoogleFonts.playfairDisplay(
      color: color,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      height: 1.12,
      letterSpacing: -0.5,
    );
  }

  static TextStyle sectionHeading({
    Color color = AppColors.deepForest,
    double fontSize = 24,
  }) {
    return GoogleFonts.playfairDisplay(
      color: color,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      height: 1.18,
      letterSpacing: -0.35,
    );
  }

  static TextStyle editorialAccent({
    Color color = AppColors.olive,
    double fontSize = 16,
    FontStyle fontStyle = FontStyle.italic,
  }) {
    return GoogleFonts.cormorantGaramond(
      color: color,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      fontStyle: fontStyle,
      height: 1.25,
      letterSpacing: 0.2,
    );
  }

  static TextStyle cardTitle({
    Color color = AppColors.charcoal,
    double fontSize = 17,
  }) {
    return GoogleFonts.dmSans(
      color: color,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      height: 1.28,
      letterSpacing: -0.2,
    );
  }

  static TextStyle body({
    Color color = AppColors.charcoal,
    double fontSize = 14.5,
    FontWeight fontWeight = FontWeight.w400,
  }) {
    return GoogleFonts.dmSans(
      color: color,
      fontSize: fontSize,
      fontWeight: fontWeight,
      height: 1.48,
    );
  }

  static TextStyle button({
    Color color = AppColors.white,
    double fontSize = 15,
  }) {
    return GoogleFonts.dmSans(
      color: color,
      fontSize: fontSize,
      fontWeight: FontWeight.w500,
      letterSpacing: 0.2,
      height: 1.2,
    );
  }

  static TextStyle label({
    Color color = AppColors.mutedText,
    double fontSize = 11.5,
    double letterSpacing = 0.8,
  }) {
    return GoogleFonts.dmSans(
      color: color,
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      letterSpacing: letterSpacing,
      height: 1.25,
    );
  }

  static TextTheme buildTextTheme() {
    return TextTheme(
      displayLarge: mainHeading(fontSize: 34),
      displayMedium: mainHeading(fontSize: 32),
      displaySmall: mainHeading(fontSize: 30),
      headlineLarge: mainHeading(fontSize: 30),
      headlineMedium: sectionHeading(fontSize: 24),
      headlineSmall: sectionHeading(fontSize: 22),
      titleLarge: sectionHeading(fontSize: 22),
      titleMedium: cardTitle(fontSize: 17),
      titleSmall: cardTitle(fontSize: 15.5),
      bodyLarge: body(fontSize: 15),
      bodyMedium: body(fontSize: 14),
      bodySmall: label(fontSize: 12, letterSpacing: 0.15),
      labelLarge: button(color: AppColors.charcoal, fontSize: 14.5),
      labelMedium: label(fontSize: 11.5),
      labelSmall: label(fontSize: 11),
    );
  }
}
