import 'package:material_ui/material_ui.dart';

/// High-contrast outdoor themes: Dark (OLED battery-saving) & Light (bright sunlight).
class AppTheme {
  static ThemeData dark() {
    const bg = Color(0xFF0B111A);
    const card = Color(0xFF131C2B);
    const border = Color(0xFF263348);

    return ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: bg,
      colorScheme: const ColorScheme.dark(
        surface: card,
        primary: Color(0xFF3B82F6),
        secondary: Color(0xFF10B981),
        error: Color(0xFFDC2626),
      ),
      cardTheme: CardThemeData(
        color: card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: border),
        ),
      ),
      useMaterial3: true,
    );
  }

  static ThemeData light() {
    const bg = Color(0xFFFFFFFF);
    const card = Color(0xFFF8FAFC);
    const border = Color(0xFFCBD5E1);

    return ThemeData(
      brightness: Brightness.light,
      scaffoldBackgroundColor: bg,
      colorScheme: const ColorScheme.light(
        surface: card,
        primary: Color(0xFF2563EB),
        secondary: Color(0xFF059669),
        error: Color(0xFFDC2626),
      ),
      cardTheme: CardThemeData(
        color: card,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: border),
        ),
      ),
      useMaterial3: true,
    );
  }
}
