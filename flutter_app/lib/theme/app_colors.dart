import 'package:flutter/material.dart';

/// Shared earthy & sustainable brand color palette used across ReWear AI.
class AppColors {
  AppColors._();

  // Primary brand palette
  static const Color forest = Color(0xFF244C3A); // Forest Green
  static const Color forestDeep = Color(0xFF183B2D); // Deep Green
  static const Color sage = Color(0xFFA8BFA5); // Sage Green
  static const Color cream = Color(0xFFFFF7EA); // Cream
  static const Color warmBeige = Color(0xFFEDE4D5); // Warm Beige
  static const Color beige = warmBeige;
  static const Color white = Color(0xFFFFFFFF); // White
  static const Color charcoal = Color(0xFF292D2A); // Charcoal

  // Supporting warm & sage surfaces (derived from the core palette)
  static const Color surfaceWarm = Color(0xFFFAF2E4);
  static const Color sand = Color(0xFFF4ECDE);
  static const Color border = Color(0xFFE2D8C7);
  static const Color sageSoft = Color(0xFFEDF2EC);
  static const Color sageBorder = Color(0xFFCAD8C8);
  static const Color lightGreen = sageSoft;

  // Typography hierarchy
  static const Color ink = charcoal;
  static const Color mutedText = Color(0xFF606762);

  // Restrained semantic feedback colors (no neon / oversaturated tones)
  static const Color success = Color(0xFF244C3A);
  static const Color successBg = Color(0xFFEDF2EC);
  static const Color warning = Color(0xFF9E621C);
  static const Color warningBg = Color(0xFFFCF3E3);
  static const Color danger = Color(0xFFA63D3D);
  static const Color dangerBg = Color(0xFFFAEEEE);
}
