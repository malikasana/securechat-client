import 'package:flutter/material.dart';

class AppTheme {
  // Brand colors
  static const green = Color(0xFF4ade80);
  static const greenDim = Color(0xFF4ade8022);
  static const greenBorder = Color(0xFF4ade8033);

  // Dark palette
  static const darkBg = Color(0xFF0D0D14);
  static const darkSurface = Color(0xFF16213E);
  static const darkSurface2 = Color(0xFF0F1D35);
  static const darkBorder = Color(0xFF1A1A2E);

  // Light palette
  static const lightBg = Color(0xFFF5F5F0);
  static const lightSurface = Color(0xFFFFFFFF);
  static const lightSurface2 = Color(0xFFF1F5F9);
  static const lightBorder = Color(0xFFE2E8F0);

  static ThemeData dark() {
    return ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: darkBg,
      primaryColor: green,
      colorScheme: const ColorScheme.dark(
        primary: green,
        background: darkBg,
        surface: darkSurface,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: darkBg,
        elevation: 0,
        centerTitle: false,
        iconTheme: IconThemeData(color: Colors.white54),
        titleTextStyle: TextStyle(
          color: Colors.white,
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
      ),
      dividerColor: Colors.white10,
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: Colors.white, fontSize: 15),
        bodyMedium: TextStyle(color: Colors.white70, fontSize: 13),
        bodySmall: TextStyle(color: Colors.white38, fontSize: 11),
      ),
    );
  }

  static ThemeData light() {
    return ThemeData(
      brightness: Brightness.light,
      scaffoldBackgroundColor: lightBg,
      primaryColor: const Color(0xFF16a34a),
      colorScheme: const ColorScheme.light(
        primary: Color(0xFF16a34a),
        background: lightBg,
        surface: lightSurface,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: lightSurface,
        elevation: 0,
        centerTitle: false,
        iconTheme: IconThemeData(color: Colors.black45),
        titleTextStyle: TextStyle(
          color: Colors.black87,
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
      ),
      dividerColor: Colors.black12,
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: Colors.black87, fontSize: 15),
        bodyMedium: TextStyle(color: Colors.black54, fontSize: 13),
        bodySmall: TextStyle(color: Colors.black38, fontSize: 11),
      ),
    );
  }
}