import 'package:flutter/material.dart';

/// Paleta e estilos visuais inspirados no Manual DJI Fly (HUD escuro translúcido).
class DjiTheme {
  static const Color backgroundDark = Color(0xFF0B0E14);
  static const Color surfaceDark = Color(0xFF151A24);
  static const Color hudGlass = Color(0xB30D1119);
  static const Color hudGlassStrong = Color(0xD9101520);
  static const Color primaryBlue = Color(0xFF1D8BFF);
  static const Color djiGreen = Color(0xFF2FD673);
  static const Color djiYellow = Color(0xFFFFC107);
  static const Color djiOrange = Color(0xFFFF7A00);
  static const Color djiRed = Color(0xFFFF3B30);
  static const Color textPrimary = Color(0xFFF5F7FA);
  static const Color textSecondary = Color(0xFFA0AABB);
  static const Color borderSubtle = Color(0x33FFFFFF);

  static ThemeData get darkTheme {
    return ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: backgroundDark,
      primaryColor: primaryBlue,
      colorScheme: const ColorScheme.dark(
        primary: primaryBlue,
        secondary: djiGreen,
        error: djiRed,
        surface: surfaceDark,
      ),
      fontFamily: 'Roboto',
      useMaterial3: true,
    );
  }
}
