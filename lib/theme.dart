/// IGDL design system — same language as NOIR/VXTUBE: layered
/// matte-black surfaces, one signal-red tint, Liquid Glass only on
/// the control layer (dock, bars, toast, over-media buttons).
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoPageRoute, CupertinoThemeData;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

abstract final class N {
  static const red = Color(0xFFFF1E3C);
  static const redDark = Color(0xFFD90429);

  static bool dark = true;
  static bool glassEnabled = true;

  static Color get bg => dark ? const Color(0xFF0B0B0D) : Colors.white;
  static Color get groupBg =>
      dark ? const Color(0xFF0B0B0D) : const Color(0xFFF2F2F7);
  static Color get surface => dark ? const Color(0xFF1A1A1E) : Colors.white;
  static Color get surface2 =>
      dark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA);
  static Color get fill =>
      dark ? const Color(0xFF1D1D1F) : const Color(0xFFEEEEF0);
  static Color get line =>
      dark ? const Color(0xFF2E2E33) : const Color(0xFFD8D8DE);
  static Color get text => dark ? Colors.white : Colors.black;
  static Color get sub =>
      dark ? const Color(0xFF98989F) : const Color(0xFF6C6C70);
  static Color get glass =>
      dark ? const Color(0x59141418) : const Color(0x99F7F7F9);

  static const dockBar = 58.0;

  static TextStyle get largeTitle => TextStyle(
    fontSize: 32,
    height: 1.05,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.6,
    color: text,
  );
  static TextStyle get title => TextStyle(
    fontSize: 22,
    height: 1.08,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.4,
    color: text,
  );
  static TextStyle get head => TextStyle(
    fontSize: 19,
    height: 1.2,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.3,
    color: text,
  );
  static TextStyle get card => TextStyle(
    fontSize: 13.5,
    height: 1.22,
    fontWeight: FontWeight.w600,
    color: text,
  );
  static TextStyle get body =>
      TextStyle(fontSize: 15, height: 1.35, color: sub);
  static TextStyle get label =>
      TextStyle(fontSize: 15, height: 1.25, color: text);
  static TextStyle get caption =>
      TextStyle(fontSize: 12, height: 1.3, color: sub);
  static TextStyle get overline => const TextStyle(
    fontSize: 11,
    height: 1.2,
    fontWeight: FontWeight.w600,
    letterSpacing: 1.2,
    color: red,
  );
}

abstract final class Radii {
  static const double pill = 999;
  static const double dock = 28;
  static const double button = 16;
  static const double card = 18;
}

abstract final class Motion {
  static const Duration quick = Duration(milliseconds: 120);
  static const Duration normal = Duration(milliseconds: 220);
  static const Curve curve = Curves.easeOutCubic;
}

extension Ctx on BuildContext {
  double get margin => MediaQuery.sizeOf(this).shortestSide < 600 ? 16 : 24;
  EdgeInsets get safe => MediaQuery.viewPaddingOf(this);
  double get dockBottomGap => safe.bottom > 14 ? safe.bottom - 4 : 10.0;
  double get dockInset => N.dockBar + dockBottomGap + 24;
}

ThemeData igdlTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final bg = dark ? const Color(0xFF0B0B0D) : Colors.white;
  final surface = dark ? const Color(0xFF1C1C1E) : Colors.white;
  final text = dark ? Colors.white : Colors.black;
  final base = ThemeData(
    useMaterial3: true,
    brightness: b,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
  );
  return base.copyWith(
    scaffoldBackgroundColor: bg,
    colorScheme: base.colorScheme.copyWith(primary: N.red, surface: surface),
    cupertinoOverrideTheme: CupertinoThemeData(
      brightness: b,
      primaryColor: N.red,
      scaffoldBackgroundColor: bg,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: N.red),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? N.red : null,
      ),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: N.red,
      selectionColor: Color(0x33FF1E3C),
      selectionHandleColor: N.red,
    ),
    dividerColor: dark ? const Color(0xFF2E2E33) : const Color(0xFFD8D8DE),
    iconTheme: IconThemeData(color: text),
  );
}

/// Liquid Glass surface: blur + saturation lift, translucent tint,
/// diagonal light gradient, 1px specular rim. Falls back to a solid
/// fill under Reduce Transparency / high contrast. Never nest.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = Radii.dock,
    this.sigma = 22,
    this.padding,
    this.tint,
    this.shadow = true,
  });

  final Widget child;
  final double borderRadius;
  final double sigma;
  final EdgeInsetsGeometry? padding;
  final Color? tint;
  final bool shadow;

  static ui.ImageFilter _filter(double sigma, {required bool dark}) {
    const s = 1.6;
    const lumR = 0.2126, lumG = 0.7152, lumB = 0.0722;
    final lift = dark ? 6.0 : 2.0;
    final matrix = <double>[
      lumR * (1 - s) + s,
      lumG * (1 - s),
      lumB * (1 - s),
      0,
      lift,
      lumR * (1 - s),
      lumG * (1 - s) + s,
      lumB * (1 - s),
      0,
      lift,
      lumR * (1 - s),
      lumG * (1 - s),
      lumB * (1 - s) + s,
      0,
      lift,
      0,
      0,
      0,
      1,
      0,
    ];
    return ui.ImageFilter.compose(
      outer: ui.ColorFilter.matrix(matrix),
      inner: ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: TileMode.clamp,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = N.dark;
    final opaque = !N.glassEnabled || MediaQuery.highContrastOf(context);
    final radius = BorderRadius.circular(borderRadius);
    final fill = opaque ? N.surface : (tint ?? N.glass);

    Widget content = DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: radius,
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: opaque ? 0.08 : 0.16)
              : Colors.black.withValues(alpha: 0.08),
          width: 0.7,
        ),
        gradient: opaque
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: dark ? 0.18 : 0.5),
                  Colors.white.withValues(alpha: 0.0),
                ],
                stops: const [0.0, 0.7],
              ),
      ),
      child: padding == null ? child : Padding(padding: padding!, child: child),
    );

    Widget clipped = ClipRRect(
      borderRadius: radius,
      child: opaque
          ? content
          : BackdropFilter(
              filter: _filter(sigma, dark: dark),
              child: content,
            ),
    );

    if (shadow && !opaque) {
      clipped = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? 0.45 : 0.14),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: clipped,
      );
    }
    return RepaintBoundary(child: clipped);
  }
}

OverlayEntry? _toastEntry;
Timer? _toastTimer;

/// iOS-style HUD capsule (replaces the Material snackbar).
void toast(BuildContext context, String message, {bool aboveDock = false}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  _toastTimer?.cancel();
  _toastEntry?.remove();
  final bottom = aboveDock
      ? context.dockBottomGap + N.dockBar + 14
      : context.safe.bottom + 18;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => Positioned(
      left: 24,
      right: 24,
      bottom: bottom,
      child: IgnorePointer(
        child: Center(
          child: GlassSurface(
            borderRadius: 22,
            sigma: 20,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: N.text,
                decoration: TextDecoration.none,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  _toastEntry = entry;
  overlay.insert(entry);
  _toastTimer = Timer(const Duration(milliseconds: 2400), () {
    if (identical(_toastEntry, entry)) {
      entry.remove();
      _toastEntry = null;
    }
  });
}

/// Always the iOS push transition: edge-swipe back on every device.
Route<T> pageRoute<T>(WidgetBuilder builder) =>
    CupertinoPageRoute<T>(builder: builder);

const scrollPhysics = BouncingScrollPhysics(
  parent: AlwaysScrollableScrollPhysics(),
);

abstract final class Haptics {
  static void light() => HapticFeedback.lightImpact();
  static void selection() => HapticFeedback.selectionClick();
  static void success() => HapticFeedback.mediumImpact();
}
