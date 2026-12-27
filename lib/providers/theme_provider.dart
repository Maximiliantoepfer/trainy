import 'dart:math';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ThemeProvider extends ChangeNotifier {
  static const _kAccentKey = 'accent_argb';
  static const _kThemeModeKey = 'theme_mode'; // system|light|dark

  static const _defaultAccent = Color(0xFF5285FA);
  Color _accent = _defaultAccent;
  ThemeMode _themeMode = ThemeMode.system;

  Color get accent => _accent;
  ThemeMode get themeMode => _themeMode;

  ThemeProvider() {
    reload();
  }

  Future<void> setAccent(Color color) async {
    _accent = color;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kAccentKey, color.toARGB32());
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kThemeModeKey, switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      _ => 'system',
    });
  }

  /// Returns true if the current accent has poor contrast (< 3.0:1)
  /// against the background of the given brightness.
  bool hasContrastProblem(Brightness effectiveBrightness) {
    final accentLum = _accent.computeLuminance();
    // Background luminances from app_theme.dart
    // Light: #FCFBF9 ≈ 0.965, Dark: #121214 ≈ 0.006
    final bgLum = effectiveBrightness == Brightness.light ? 0.965 : 0.006;
    final l1 = max(accentLum, bgLum);
    final l2 = min(accentLum, bgLum);
    final ratio = (l1 + 0.05) / (l2 + 0.05);
    return ratio < 3.0;
  }

  Future<void> reload() async {
    final prefs = await SharedPreferences.getInstance();
    final argb = prefs.getInt(_kAccentKey);
    final modeStr = prefs.getString(_kThemeModeKey);

    _accent = argb == null ? _defaultAccent : Color(argb);
    _themeMode = switch (modeStr) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    notifyListeners();
  }
}
