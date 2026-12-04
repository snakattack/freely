import 'package:flutter/material.dart';

@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const new({
    required this.background,
    required this.surface,
    required this.raised,
    required this.sidebar,
    required this.sidebarText,
    required this.sidebarSelected,
    required this.sidebarAccent,
    required this.border,
    required this.mutedText,
    required this.green,
    required this.greenSurface,
    required this.greenBorder,
    required this.blue,
    required this.blueSurface,
    required this.blueBorder,
  });

  final Color background;
  final Color surface;
  final Color raised;
  final Color sidebar;
  final Color sidebarText;
  final Color sidebarSelected;
  final Color sidebarAccent;
  final Color border;
  final Color mutedText;
  final Color green;
  final Color greenSurface;
  final Color greenBorder;
  final Color blue;
  final Color blueSurface;
  final Color blueBorder;

  @override
  AppPalette copyWith({
    Color? background,
    Color? surface,
    Color? raised,
    Color? sidebar,
    Color? sidebarText,
    Color? sidebarSelected,
    Color? sidebarAccent,
    Color? border,
    Color? mutedText,
    Color? green,
    Color? greenSurface,
    Color? greenBorder,
    Color? blue,
    Color? blueSurface,
    Color? blueBorder,
  }) => AppPalette(
    background: background ?? this.background,
    surface: surface ?? this.surface,
    raised: raised ?? this.raised,
    sidebar: sidebar ?? this.sidebar,
    sidebarText: sidebarText ?? this.sidebarText,
    sidebarSelected: sidebarSelected ?? this.sidebarSelected,
    sidebarAccent: sidebarAccent ?? this.sidebarAccent,
    border: border ?? this.border,
    mutedText: mutedText ?? this.mutedText,
    green: green ?? this.green,
    greenSurface: greenSurface ?? this.greenSurface,
    greenBorder: greenBorder ?? this.greenBorder,
    blue: blue ?? this.blue,
    blueSurface: blueSurface ?? this.blueSurface,
    blueBorder: blueBorder ?? this.blueBorder,
  );

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      raised: Color.lerp(raised, other.raised, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      sidebarText: Color.lerp(sidebarText, other.sidebarText, t)!,
      sidebarSelected: Color.lerp(sidebarSelected, other.sidebarSelected, t)!,
      sidebarAccent: Color.lerp(sidebarAccent, other.sidebarAccent, t)!,
      border: Color.lerp(border, other.border, t)!,
      mutedText: Color.lerp(mutedText, other.mutedText, t)!,
      green: Color.lerp(green, other.green, t)!,
      greenSurface: Color.lerp(greenSurface, other.greenSurface, t)!,
      greenBorder: Color.lerp(greenBorder, other.greenBorder, t)!,
      blue: Color.lerp(blue, other.blue, t)!,
      blueSurface: Color.lerp(blueSurface, other.blueSurface, t)!,
      blueBorder: Color.lerp(blueBorder, other.blueBorder, t)!,
    );
  }
}

abstract final class AppTheme {
  static const _light = AppPalette(
    background: Color(0xFFF9FBF9),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFF4F7F6),
    sidebar: Color(0xFF172730),
    sidebarText: Color(0xFFF5F9FA),
    sidebarSelected: Color(0xFF17443A),
    sidebarAccent: Color(0xFF9AF3B5),
    border: Color(0xFFE0E8E5),
    mutedText: Color(0xFF536274),
    green: Color(0xFF0B9040),
    greenSurface: Color(0xFFF0FAF3),
    greenBorder: Color(0xFFC8E9D2),
    blue: Color(0xFF117BC6),
    blueSurface: Color(0xFFEDF7FF),
    blueBorder: Color(0xFFC7E4FA),
  );

  static const _dark = AppPalette(
    background: Color(0xFF0D1B24),
    surface: Color(0xFF12232C),
    raised: Color(0xFF1B3039),
    sidebar: Color(0xFF0C1A23),
    sidebarText: Color(0xFFF3F7F8),
    sidebarSelected: Color(0xFF0D4032),
    sidebarAccent: Color(0xFF71E8A0),
    border: Color(0xFF28404A),
    mutedText: Color(0xFFB7C6CC),
    green: Color(0xFF21C666),
    greenSurface: Color(0xFF15352F),
    greenBorder: Color(0xFF27654B),
    blue: Color(0xFF38AAED),
    blueSurface: Color(0xFF142F40),
    blueBorder: Color(0xFF256080),
  );

  static ThemeData get light => _build(_light, Brightness.light);
  static ThemeData get dark => _build(_dark, Brightness.dark);

  static ThemeData _build(AppPalette palette, Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: palette.green,
      brightness: brightness,
      surface: palette.surface,
    );
    return ThemeData(
      useMaterial3: true,
      fontFamily: 'Inter',
      colorScheme: scheme,
      scaffoldBackgroundColor: palette.background,
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: palette.surface,
        indicatorColor: palette.greenSurface,
      ),
      extensions: [palette],
    );
  }
}
