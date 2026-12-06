import 'package:flutter/material.dart';

/// 슬라임 design system (docs/voice-app-design.md): colour, type, shape and motion tokens.
///
/// Rich in motion, colour and the slime; simple on each screen: few elements, generous space.

/// The font bundled in assets/fonts (Pretendard 1.3.9, SIL OFL 1.1).
const fontFamily = 'Pretendard';

/// Spacing on a 4-point grid.
abstract final class Space {
  static const xs = 4.0, s = 8.0, m = 12.0, l = 16.0, xl = 20.0, xxl = 24.0;
  static const xxxl = 32.0;
}

/// Corner radii.
abstract final class Corner {
  static const chip = 8.0, input = 12.0, card = 20.0, dock = 28.0;
}

/// Motion: durations and the one easing curve the app uses.
abstract final class Motion {
  static const tap = Duration(milliseconds: 120);
  static const state = Duration(milliseconds: 200);
  static const enter = Duration(milliseconds: 320);
  static const morph = Duration(milliseconds: 600);
  static const curve = Cubic(0.2, 0, 0, 1);

  /// The system "remove animations" setting: the slime keeps still and transitions are instant.
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}

/// The colours of 슬라임's states plus the call buttons. Every palette shares the hues and
/// adjusts their lightness for its background, so a state reads the same in every theme.
@immutable
class SlimeTone extends ThemeExtension<SlimeTone> {
  const SlimeTone({
    required this.listening,
    required this.thinking,
    required this.speaking,
    required this.question,
    required this.error,
    required this.ok,
    required this.warn,
    required this.stage,
  });

  final Color listening, thinking, speaking, question, error, ok, warn;

  /// The soft glow behind the slime.
  final Color stage;

  /// Call and hang-up keep one colour in every theme, with a white icon (3.5:1 and 3.9:1).
  static const call = Color(0xFF1F9D5C);
  static const hangUp = Color(0xFFE5484D);

  static const dark = SlimeTone(
    listening: Color(0xFF5CC7DB),
    thinking: Color(0xFFA78BFA),
    speaking: Color(0xFF5AA9FF),
    question: Color(0xFFFFD166),
    error: Color(0xFFFF6B6B),
    ok: Color(0xFF3DD68C),
    warn: Color(0xFFFFB547),
    stage: Color(0x475AA9FF),
  );

  static const light = SlimeTone(
    listening: Color(0xFF0E7C8F),
    thinking: Color(0xFF6D4BD8),
    speaking: Color(0xFF2160E0),
    question: Color(0xFF8A5A00),
    error: Color(0xFFC9302C),
    ok: Color(0xFF12805A),
    warn: Color(0xFFA15C00),
    stage: Color(0x332160E0),
  );

  static SlimeTone of(BuildContext context) =>
      Theme.of(context).extension<SlimeTone>() ??
      (Theme.of(context).brightness == Brightness.dark ? dark : light);

  @override
  SlimeTone copyWith() => this;

  @override
  SlimeTone lerp(SlimeTone? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return SlimeTone(
      listening: c(listening, other.listening),
      thinking: c(thinking, other.thinking),
      speaking: c(speaking, other.speaking),
      question: c(question, other.question),
      error: c(error, other.error),
      ok: c(ok, other.ok),
      warn: c(warn, other.warn),
      stage: c(stage, other.stage),
    );
  }
}

/// A colour theme. Every colour on screen comes from the theme's ColorScheme or [SlimeTone],
/// so light themes never show dark leftovers.
class Palette {
  const Palette(
    this.id,
    this.name,
    this.seed, {
    this.brightness = Brightness.dark,
    this.background,
    this.surface,
    this.primary,
  });
  final String id;
  final String name;
  final Color seed;
  final Brightness brightness;
  final Color? background;
  final Color? surface;
  final Color? primary;
}

const nightPalette = Palette(
  'night',
  '밤하늘',
  Color(0xFF5AA9FF),
  background: Color(0xFF0B1226),
  surface: Color(0xFF121B33),
  primary: Color(0xFF5AA9FF),
);
const lightPalette = Palette(
  'light',
  '밝게',
  Color(0xFF2160E0),
  brightness: Brightness.light,
  background: Color(0xFFF5F7FD),
  surface: Color(0xFFFFFFFF),
  primary: Color(0xFF2160E0),
);

/// 'system' follows the phone: 밤하늘 in dark mode, 밝게 in light mode.
const systemPaletteId = 'system';

const palettes = <Palette>[
  Palette(systemPaletteId, '시스템', Color(0xFF5AA9FF)),
  nightPalette,
  Palette('forest', '숲', Color(0xFF6FD9A4), background: Color(0xFF0C1712)),
  Palette('ember', '노을', Color(0xFFFFA45C), background: Color(0xFF1A1210)),
  Palette('contrast', '고대비', Color(0xFFFFE14D), background: Color(0xFF000000)),
  lightPalette,
];

Palette resolvePalette(String id, Brightness platform) {
  if (id == systemPaletteId) {
    return platform == Brightness.light ? lightPalette : nightPalette;
  }
  return palettes.firstWhere((p) => p.id == id, orElse: () => nightPalette);
}

/// Korean type scale: Hangul reads best at 1.45–1.5 line height and a slightly tight tracking.
TextTheme _type(TextTheme base, Color text, Color muted) {
  TextStyle s(double size, FontWeight weight, double height, [Color? color]) =>
      TextStyle(
        fontFamily: fontFamily,
        fontSize: size,
        fontWeight: weight,
        height: height,
        letterSpacing: -0.01 * size,
        color: color ?? text,
      );
  return base.copyWith(
    displaySmall: s(32, FontWeight.w700, 1.25),
    headlineSmall: s(22, FontWeight.w700, 1.36), // the slime's state line
    titleLarge: s(22, FontWeight.w700, 1.36),
    titleMedium: s(18, FontWeight.w600, 1.44),
    titleSmall: s(13, FontWeight.w700, 1.4, muted), // section headers
    bodyLarge: s(17, FontWeight.w400, 1.5), // conversation
    bodyMedium: s(15, FontWeight.w400, 1.47),
    bodySmall: s(13, FontWeight.w400, 1.4, muted),
    labelLarge: s(15, FontWeight.w600, 1.3),
    labelMedium: s(13, FontWeight.w600, 1.3),
    labelSmall: s(12, FontWeight.w600, 1.3),
  );
}

ThemeData buildTheme(Palette palette) {
  final dark = palette.brightness == Brightness.dark;
  var scheme = ColorScheme.fromSeed(
    seedColor: palette.seed,
    brightness: palette.brightness,
  );
  if (palette.primary != null) {
    scheme = scheme.copyWith(
      primary: palette.primary,
      onPrimary: dark ? const Color(0xFF04122B) : Colors.white,
    );
  }
  if (palette.surface != null) {
    final s = palette.surface!;
    scheme = scheme.copyWith(
      surface: dark ? palette.background : const Color(0xFFF5F7FD),
      surfaceContainerLowest: dark ? palette.background : Colors.white,
      surfaceContainerLow: s,
      surfaceContainer: s,
      surfaceContainerHigh: dark
          ? const Color(0xFF1A2542)
          : const Color(0xFFEEF2FB),
      surfaceContainerHighest: dark
          ? const Color(0xFF24304F)
          : const Color(0xFFE2E8F6),
      onSurface: dark ? const Color(0xFFEEF2FF) : const Color(0xFF0E1630),
      onSurfaceVariant: dark
          ? const Color(0xFFAEB8D3)
          : const Color(0xFF4A5575),
      outlineVariant: dark ? const Color(0xFF33405F) : const Color(0xFFD3DAEA),
      outline: dark ? const Color(0xFF8C97B4) : const Color(0xFF6B7591),
    );
  }
  final background = palette.background ?? scheme.surface;
  final base = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: fontFamily,
  );
  final text = _type(base.textTheme, scheme.onSurface, scheme.onSurfaceVariant);
  final roundCard = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(Corner.card),
    side: BorderSide(color: scheme.outlineVariant),
  );
  return base.copyWith(
    scaffoldBackgroundColor: background,
    textTheme: text,
    extensions: [dark ? SlimeTone.dark : SlimeTone.light],
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: text.titleLarge,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: roundCard,
    ),
    listTileTheme: ListTileThemeData(
      minVerticalPadding: 10,
      titleTextStyle: text.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
      subtitleTextStyle: text.bodySmall,
      iconColor: scheme.primary,
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Corner.card),
      ),
      side: BorderSide(color: scheme.outlineVariant),
      labelStyle: text.labelMedium,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 52),
        textStyle: text.labelLarge?.copyWith(fontSize: 17),
        shape: const StadiumBorder(),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 52),
        textStyle: text.labelLarge?.copyWith(fontSize: 17),
        shape: const StadiumBorder(),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        textStyle: text.labelLarge,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHigh,
      hintStyle: text.bodyLarge?.copyWith(color: scheme.onSurfaceVariant),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(Corner.dock),
        borderSide: BorderSide.none,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      indicatorColor: scheme.primary.withValues(alpha: 0.22),
      labelTextStyle: WidgetStatePropertyAll(text.labelSmall),
      elevation: 0,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Corner.input),
      ),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Corner.dock),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Corner.dock)),
      ),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1),
  );
}

/// A rounded group of rows, as in the settings page.
class Group extends StatelessWidget {
  const Group({super.key, required this.children, this.padding});

  final List<Widget> children;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Corner.card),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: padding ?? EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// A small section title above a [Group].
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Space.xs, Space.xl, Space.xs, Space.s),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleSmall),
    ),
  );
}
