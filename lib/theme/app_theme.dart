import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Couleurs de la marque, reprises de l'écran d'appel natif Android (CallActivity).
class CelyaPalette {
  CelyaPalette._();

  /// Haut du dégradé (bleu) et bas (bleu nuit) de l'écran natif.
  static const Color navy = Color(0xFF1E3A8A);
  static const Color midnight = Color(0xFF0B1736);

  /// Bleu de l'avatar natif : couleur d'accent de l'app.
  static const Color accent = Color(0xFF3B5BDB);

  /// Boutons Répondre / Refuser de l'écran natif.
  static const Color accept = Color(0xFF2FB344);
  static const Color decline = Color(0xFFE5383B);

  // Fonds et surfaces
  static const Color lightBackground = Color(0xFFF3F5FB);
  static const Color lightSurface = Colors.white;
  static const Color darkBackground = midnight;
  static const Color darkSurface = Color(0xFF142454);
  static const Color darkSurfaceHigh = Color(0xFF1B2E66);
}

/// Couleurs propres à CelyaVox, accessibles via `CelyaColors.of(context)`.
/// Elles changent avec le thème clair / sombre.
@immutable
class CelyaColors extends ThemeExtension<CelyaColors> {
  const CelyaColors({
    required this.headerGradient,
    required this.callGradient,
    required this.accept,
    required this.decline,
    required this.dialKey,
    required this.dialKeyText,
    required this.avatar,
    required this.success,
    required this.missed,
  });

  /// Dégradé des bandeaux (app bar, en-tête de provisioning).
  final Gradient headerGradient;

  /// Dégradé plein écran des pages d'appel (identique à l'écran natif en sombre).
  final Gradient callGradient;

  final Color accept;
  final Color decline;

  /// Touches du clavier numérique.
  final Color dialKey;
  final Color dialKeyText;

  /// Fond des avatars (initiales) dans les listes.
  final Color avatar;

  final Color success;
  final Color missed;

  static CelyaColors of(BuildContext context) =>
      Theme.of(context).extension<CelyaColors>() ?? light;

  static const LinearGradient _nativeGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [CelyaPalette.navy, CelyaPalette.midnight],
  );

  static const CelyaColors light = CelyaColors(
    headerGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [CelyaPalette.accent, CelyaPalette.navy],
    ),
    // En clair, un dégradé un peu plus lumineux, mais toujours avec texte blanc.
    callGradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [CelyaPalette.accent, CelyaPalette.navy],
    ),
    accept: CelyaPalette.accept,
    decline: CelyaPalette.decline,
    dialKey: Color(0xFFE6EBF8),
    dialKeyText: CelyaPalette.navy,
    avatar: CelyaPalette.accent,
    success: CelyaPalette.accept,
    missed: CelyaPalette.decline,
  );

  static const CelyaColors dark = CelyaColors(
    headerGradient: _nativeGradient,
    callGradient: _nativeGradient,
    accept: CelyaPalette.accept,
    decline: CelyaPalette.decline,
    dialKey: CelyaPalette.darkSurfaceHigh,
    dialKeyText: Colors.white,
    avatar: CelyaPalette.accent,
    success: Color(0xFF4ADE80),
    missed: Color(0xFFFF6B6E),
  );

  @override
  CelyaColors copyWith({
    Gradient? headerGradient,
    Gradient? callGradient,
    Color? accept,
    Color? decline,
    Color? dialKey,
    Color? dialKeyText,
    Color? avatar,
    Color? success,
    Color? missed,
  }) {
    return CelyaColors(
      headerGradient: headerGradient ?? this.headerGradient,
      callGradient: callGradient ?? this.callGradient,
      accept: accept ?? this.accept,
      decline: decline ?? this.decline,
      dialKey: dialKey ?? this.dialKey,
      dialKeyText: dialKeyText ?? this.dialKeyText,
      avatar: avatar ?? this.avatar,
      success: success ?? this.success,
      missed: missed ?? this.missed,
    );
  }

  @override
  CelyaColors lerp(ThemeExtension<CelyaColors>? other, double t) {
    if (other is! CelyaColors) return this;
    return CelyaColors(
      headerGradient: Gradient.lerp(headerGradient, other.headerGradient, t)!,
      callGradient: Gradient.lerp(callGradient, other.callGradient, t)!,
      accept: Color.lerp(accept, other.accept, t)!,
      decline: Color.lerp(decline, other.decline, t)!,
      dialKey: Color.lerp(dialKey, other.dialKey, t)!,
      dialKeyText: Color.lerp(dialKeyText, other.dialKeyText, t)!,
      avatar: Color.lerp(avatar, other.avatar, t)!,
      success: Color.lerp(success, other.success, t)!,
      missed: Color.lerp(missed, other.missed, t)!,
    );
  }
}

/// Icônes claires dans les barres système (fond sombre : AppBar, écrans d'appel).
/// Aucune couleur de barre n'est fixée : sous Android 15 (minimum de l'app), l'affichage
/// est bord à bord et les barres sont transparentes. Fixer statusBarColor ou
/// systemNavigationBarColor ferait appeler Window.setStatusBarColor /
/// setNavigationBarColor, obsolètes depuis Android 15 (signalés par Google Play).
const SystemUiOverlayStyle celyaLightSystemBars = SystemUiOverlayStyle(
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarIconBrightness: Brightness.light,
);

/// Thèmes clair et sombre de l'application.
class AppTheme {
  AppTheme._();

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final base = ColorScheme.fromSeed(
      seedColor: CelyaPalette.accent,
      brightness: brightness,
    );
    final scheme = base.copyWith(
      primary: isDark ? const Color(0xFF8FA8FF) : CelyaPalette.accent,
      onPrimary: isDark ? CelyaPalette.midnight : Colors.white,
      secondary: CelyaPalette.navy,
      error: CelyaPalette.decline,
      surface: isDark ? CelyaPalette.darkSurface : CelyaPalette.lightSurface,
      surfaceContainerHighest:
          isDark ? CelyaPalette.darkSurfaceHigh : const Color(0xFFE6EBF8),
      outlineVariant: isDark ? const Color(0xFF2A3D75) : const Color(0xFFD9DFEE),
    );

    final background = isDark ? CelyaPalette.darkBackground : CelyaPalette.lightBackground;
    final shape16 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      extensions: [isDark ? CelyaColors.dark : CelyaColors.light],
      // Bandeau supérieur aux couleurs de la marque dans les deux thèmes
      // (le dégradé est posé par CelyaAppBar).
      appBarTheme: const AppBarTheme(
        backgroundColor: CelyaPalette.navy,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        systemOverlayStyle: celyaLightSystemBars,
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
      cardTheme: CardThemeData(
        color: scheme.surface,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 4),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      listTileTheme: ListTileThemeData(
        shape: shape16,
        iconColor: scheme.primary,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? CelyaPalette.darkSurface : Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(0, 52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          side: BorderSide(color: scheme.outlineVariant),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: isDark ? CelyaPalette.darkSurface : Colors.white,
        indicatorColor: scheme.primary.withValues(alpha: isDark ? 0.25 : 0.14),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 28,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          );
        }),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1),
    );
  }
}
