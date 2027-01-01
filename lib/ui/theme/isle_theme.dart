import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../theme_color.dart';
import '../app_scope.dart';
import 'operation_skin.dart';
import 'tokens.dart';

abstract final class IsleTheme {
  static const pageInset = 19.0;
  static const televisionInset = 58.0;
  static const posterGap = 11.0;
  static const posterAspect = 480 / 696;
  static double contentInset(BuildContext context) =>
      switch (AppScope.formFactorOf(context)) {
        FormFactor.phone => pageInset,
        FormFactor.television => televisionInset,
        FormFactor.pad => MediaQuery.sizeOf(context).width >= 840 ? 24 : 22,
        FormFactor.window => MediaQuery.sizeOf(context).width >= 840 ? 30 : 22,
      };
  static const bannerRadius = Radii.lg;
  static const groupRadius = Radii.md;
  static const thumbnailRadius = 10.0;
  static const touchTarget = Size(Sizes.button, Sizes.button);
  static const televisionTarget = Size(52, 48);
  static const switchOn = Color(0xFF34C759);
  static const switchOff = Color(0x52888896);

  static bool get _windows => defaultTargetPlatform == TargetPlatform.windows;

  static bool usesNeutralControls(ThemeData theme) =>
      _windows && OperationSkin.isIsle(theme);

  static const _overlayInk = Color(0xFF808080);
  static final _iconOverlay = IconButton.styleFrom(overlayColor: _overlayInk);

  static Color? _disabledFill(ColorScheme colors) =>
      _windows ? colors.surfaceContainerHigh.withValues(alpha: .5) : null;

  static Color? overlayInk(ThemeData theme) =>
      usesNeutralControls(theme) ? _overlayInk : null;

  static Color? tileHover(ThemeData theme) => usesNeutralControls(theme)
      ? null
      : theme.colorScheme.primary.withValues(alpha: .06);

  static ButtonStyle? iconOverlay(BuildContext context) =>
      usesNeutralControls(Theme.of(context)) ? _iconOverlay : null;

  static (Color, Color) selectedControl(ColorScheme colors) => _windows
      ? (colors.primaryContainer, colors.onPrimaryContainer)
      : (colors.primaryFixed, colors.onPrimaryFixed);

  static Color switchTrack(bool value, {bool enabled = true}) {
    final fill = value ? switchOn : switchOff;
    return enabled ? fill : fill.withValues(alpha: value ? .45 : .19);
  }

  static final _accents = {
    ThemeColor.orange.seed: (
      light: 0xFFBF3515,
      dark: 0xFFFF8566,
      fill: 0xFFD54220,
    ),
    ThemeColor.rose.seed: (
      light: 0xFFBD2063,
      dark: 0xFFFF85B4,
      fill: 0xFFD63378,
    ),
    ThemeColor.amber.seed: (
      light: 0xFF8F5800,
      dark: 0xFFFFB340,
      fill: 0xFFA36A00,
    ),
    ThemeColor.teal.seed: (
      light: 0xFF006F5B,
      dark: 0xFF48D4BB,
      fill: 0xFF008570,
    ),
    ThemeColor.blue.seed: (
      light: 0xFF0063D1,
      dark: 0xFF62ADFF,
      fill: 0xFF0072EC,
    ),
    ThemeColor.violet.seed: (
      light: 0xFF5D4CCB,
      dark: 0xFFB0A5FF,
      fill: 0xFF6E5FF4,
    ),
  };

  static Color swatch(ThemeColor color, Brightness brightness) {
    final accent = _accents[color.seed];
    if (accent == null) return Color(color.seed);
    return Color(brightness == Brightness.dark ? accent.dark : accent.fill);
  }

  static Color foregroundFor(Color background) =>
      1.05 / (background.computeLuminance() + .05) >= 4.5
      ? Colors.white
      : Colors.black;

  static ColorScheme colors(
    ColorScheme base, {
    required Color seed,
    required bool pureBlack,
  }) {
    final dark = base.brightness == Brightness.dark;
    final black = dark && pureBlack;
    final page = black
        ? Colors.black
        : dark
        ? const Color(0xFF101012)
        : const Color(0xFFF2F2F7);
    final group = black
        ? const Color(0xFF121212)
        : dark
        ? const Color(0xFF1C1C1E)
        : Colors.white;
    final control = black
        ? const Color(0xFF242424)
        : dark
        ? const Color(0xFF2C2C2E)
        : const Color(0xFFE7E7EC);
    final strong = dark ? const Color(0xFF3A3A3C) : const Color(0xFFDEDEE3);
    final text = dark ? const Color(0xFFF5F5F7) : const Color(0xFF151517);
    final muted = _windows
        ? (dark ? const Color(0xFFC6C6CC) : const Color(0xFF4C4C52))
        : (dark ? const Color(0xFFAEAEB4) : const Color(0xFF606066));
    final monochrome = seed == Colors.white || seed == Colors.black;
    final accent = _accents[seed.toARGB32()];
    final action = accent == null
        ? base.primary
        : Color(dark ? accent.dark : accent.light);
    final fill = accent != null
        ? Color(accent.fill)
        : dark && !monochrome
        ? base.inversePrimary
        : action;
    final onFill = foregroundFor(fill);
    final selection = switch (base.brightness) {
      _ when !_windows => Color.alphaBlend(
        action.withValues(alpha: dark ? .16 : .12),
        group,
      ),
      Brightness.light => const Color(0xFFD4D4D9),
      Brightness.dark when black => const Color(0xFF383838),
      Brightness.dark => const Color(0xFF404042),
    };
    final onControl = _windows
        ? Color.lerp(
            action,
            dark ? Colors.white : Colors.black,
            dark ? .35 : .25,
          )!
        : action;
    return base.copyWith(
      surface: page,
      surfaceDim: page,
      surfaceBright: dark ? strong : group,
      surfaceContainerLowest: page,
      surfaceContainerLow: group,
      surfaceContainer: group,
      surfaceContainerHigh: control,
      surfaceContainerHighest: strong,
      surfaceTint: Colors.transparent,
      inverseSurface: _windows ? text : null,
      onInverseSurface: _windows ? page : null,
      onSurface: text,
      onSurfaceVariant: muted,
      outline: muted,
      outlineVariant: dark ? const Color(0xFF38383A) : const Color(0xFFDADADF),
      primary: action,
      onPrimary: foregroundFor(action),
      primaryFixed: fill,
      primaryFixedDim: fill,
      onPrimaryFixed: onFill,
      onPrimaryFixedVariant: onFill,
      primaryContainer: selection,
      onPrimaryContainer: onControl,
      secondaryContainer: control,
      onSecondaryContainer: onControl,
    );
  }

  static ButtonStyle tonalButton(ColorScheme colors) => FilledButton.styleFrom(
    backgroundColor: colors.secondaryContainer,
    foregroundColor: colors.onSecondaryContainer,
    overlayColor: _windows ? _overlayInk : null,
    disabledBackgroundColor:
        _disabledFill(colors) ?? colors.onSurface.withValues(alpha: .08),
  );

  static ThemeData apply(ThemeData theme, {required bool television}) {
    final colors = theme.colorScheme;
    final text = theme.textTheme.apply(
      bodyColor: colors.onSurface,
      displayColor: colors.onSurface,
    );
    final typography = text.copyWith(
      headlineLarge: text.headlineLarge?.copyWith(
        fontSize: 32,
        fontWeight: FontWeight.w800,
      ),
      headlineMedium: text.headlineMedium?.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.w700,
      ),
      titleLarge: text.titleLarge?.copyWith(
        fontSize: 21,
        fontWeight: FontWeight.w700,
      ),
      bodyLarge: text.bodyLarge?.copyWith(fontSize: 16),
      bodyMedium: text.bodyMedium?.copyWith(fontSize: 14),
      bodySmall: text.bodySmall?.copyWith(
        fontSize: 13,
        color: colors.onSurfaceVariant,
      ),
    );
    final target = television ? televisionTarget : touchTarget;
    final ink = overlayInk(theme);
    final disabledFill = _disabledFill(colors);
    final hover =
        ink?.withValues(alpha: .08) ?? colors.onSurface.withValues(alpha: .05);
    final focus =
        ink?.withValues(alpha: .12) ?? colors.primary.withValues(alpha: .16);
    final pressed = (ink ?? colors.onSurface).withValues(alpha: .10);
    final overlay = ink == null
        ? null
        : WidgetStateProperty<Color?>.fromMap({
            WidgetState.disabled: Colors.transparent,
            WidgetState.pressed: pressed,
            WidgetState.focused: focus,
            WidgetState.hovered: hover,
          });
    final button = ButtonStyle(
      overlayColor: overlay,
      minimumSize: WidgetStatePropertyAll(target),
      visualDensity: VisualDensity.standard,
      elevation: const WidgetStatePropertyAll(0),
      shape: const WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(Radii.sm)),
        ),
      ),
      side: WidgetStateProperty.resolveWith((states) {
        if (!states.contains(WidgetState.focused)) return BorderSide.none;
        return BorderSide(
          color: television ? colors.onSurface : colors.primary,
          width: television ? 3 : 2,
          strokeAlign: BorderSide.strokeAlignOutside,
        );
      }),
    );
    final secondary = tonalButton(colors).merge(button);
    final segmented = ink == null
        ? button
        : button.copyWith(
            backgroundColor: WidgetStateProperty<Color?>.fromMap({
              WidgetState.disabled: null,
              WidgetState.selected: colors.primaryContainer,
            }),
          );
    return theme.copyWith(
      textTheme: typography,
      splashFactory: NoSplash.splashFactory,
      highlightColor: pressed,
      hoverColor: hover,
      focusColor: focus,
      materialTapTargetSize: television
          ? MaterialTapTargetSize.shrinkWrap
          : theme.materialTapTargetSize,
      dividerColor: colors.outlineVariant,
      dividerTheme: theme.dividerTheme.copyWith(thickness: 0),
      textSelectionTheme: theme.textSelectionTheme.copyWith(
        selectionColor: ink?.withValues(alpha: .32),
      ),
      tabBarTheme: theme.tabBarTheme.copyWith(overlayColor: overlay),
      listTileTheme: theme.listTileTheme.copyWith(
        selectedColor: _windows ? colors.onPrimaryContainer : null,
      ),
      sliderTheme: theme.sliderTheme.copyWith(
        overlayColor: ink?.withValues(alpha: .12),
      ),
      inputDecorationTheme: theme.inputDecorationTheme.copyWith(
        fillColor: colors.surfaceContainerHigh,
      ),
      appBarTheme: theme.appBarTheme.copyWith(
        titleTextStyle: typography.titleLarge,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surfaceContainer,
        indicatorColor: colors.primaryContainer,
        overlayColor: overlay,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return typography.labelMedium?.copyWith(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? colors.primary : colors.onSurfaceVariant,
          );
        }),
      ),
      cardTheme: CardThemeData(
        color: colors.surfaceContainer,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(groupRadius)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surfaceContainer,
        elevation: 0,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surfaceContainer,
        modalBackgroundColor: colors.surfaceContainer,
        elevation: 0,
        modalElevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.xl)),
        ),
      ),
      switchTheme: SwitchThemeData(
        overlayColor: overlay,
        trackColor: WidgetStateProperty.resolveWith(
          (states) => switchTrack(
            states.contains(WidgetState.selected),
            enabled: !states.contains(WidgetState.disabled),
          ),
        ),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? Colors.white70
              : Colors.white,
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        overlayColor: overlay,
        shape: const CircleBorder(),
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return null;
          return states.contains(WidgetState.selected)
              ? colors.primaryFixed
              : Colors.transparent;
        }),
        checkColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? null
              : colors.onPrimaryFixed,
        ),
      ),
      chipTheme: theme.chipTheme.copyWith(
        backgroundColor: colors.surfaceContainerHigh,
        disabledColor: disabledFill,
        selectedColor: colors.primaryContainer,
        secondarySelectedColor: colors.primaryContainer,
        elevation: 0,
        pressElevation: 0,
        checkmarkColor: colors.onPrimaryContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(thumbnailRadius),
        ),
        side: BorderSide.none,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surfaceContainer,
        elevation: 2,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(groupRadius),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(style: button),
      filledButtonTheme: FilledButtonThemeData(
        style: button.copyWith(
          backgroundColor: ButtonStyleButton.defaultColor(null, disabledFill),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(style: secondary),
      outlinedButtonTheme: OutlinedButtonThemeData(style: secondary),
      segmentedButtonTheme: SegmentedButtonThemeData(style: segmented),
      textButtonTheme: TextButtonThemeData(
        style: ink == null
            ? button
            : button.copyWith(foregroundColor: secondary.foregroundColor),
      ),
    );
  }
}
