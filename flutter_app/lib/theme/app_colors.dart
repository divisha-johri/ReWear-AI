// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Luxury editorial color palette for ReWear AI.
///
/// Primary:
/// - Deep Forest: #183B2D
/// - Forest Green: #244C3A
/// - Olive: #64765A
///
/// Secondary:
/// - Sage: #A5B39A
/// - Warm Ivory: #F6F1E8
/// - Soft Beige: #E7DED0
/// - Muted Taupe: #B5A894
/// - Charcoal: #282824
/// - White: #FFFFFF
class AppColors {
  AppColors._();

  // Exact Primary Palette
  static const Color deepForest = Color(0xFF183B2D);
  static const Color forestDeep = deepForest;
  static const Color forest = Color(0xFF244C3A);
  static const Color olive = Color(0xFF64765A);

  // Exact Secondary Palette
  static const Color sage = Color(0xFFA5B39A);
  static const Color warmIvory = Color(0xFFF6F1E8);
  static const Color cream = warmIvory;
  static const Color softBeige = Color(0xFFE7DED0);
  static const Color warmBeige = softBeige;
  static const Color beige = softBeige;
  static const Color mutedTaupe = Color(0xFFB5A894);
  static const Color charcoal = Color(0xFF282824);
  static const Color white = Color(0xFFFFFFFF);

  // Refined Tonal Surfaces & Hairlines
  static const Color ivorySurface = Color(0xFFFAF7F1);
  static const Color surfaceWarm = ivorySurface;
  static const Color sand = Color(0xFFEFE8DC);
  static const Color border = Color(0xFFE3DACB);
  static const Color sageSoft = Color(0xFFEEF2EB);
  static const Color sageBorder = Color(0xFFCFD8C8);
  static const Color lightGreen = sageSoft;
  static const Color shadowSoft = Color(0x0D183B2D);

  // Typography Hierarchy
  static const Color ink = charcoal;
  static const Color mutedText = Color(0xFF67645C);

  // Restrained Semantic Feedback Colors
  static const Color success = deepForest;
  static const Color successBg = sageSoft;
  static const Color warning = Color(0xFF9A611E);
  static const Color warningBg = Color(0xFFFCF4E6);
  static const Color danger = Color(0xFF9F3E3E);
  static const Color dangerBg = Color(0xFFFAF0F0);
}
