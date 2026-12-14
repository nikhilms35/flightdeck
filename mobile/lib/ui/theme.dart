/// Colors from the desktop app's flightdeck/theme.py (red and black).
library;

import 'package:flutter/material.dart';

class C {
  static const bg = Color(0xFF0A0A0B);
  static const surface = Color(0xFF121214);
  static const surface2 = Color(0xFF18181B);
  static const raised = Color(0xFF1F1F23);
  static const border = Color(0xFF2A2A2F);
  static const borderHi = Color(0xFF3A3A40);
  static const text = Color(0xFFF2F2F3);
  static const muted = Color(0xFF9A9AA2);
  static const faint = Color(0xFF63636B);
  static const accent = Color(0xFFE5202E);
  static const accentHi = Color(0xFFFF4757);
  static const accentSoft = Color(0xFF2B0D10);
  static const ok = Color(0xFF2FBF71);
  static const okSoft = Color(0xFF10291D);
  static const warn = Color(0xFFE8A93A);
  static const warnSoft = Color(0xFF2E2512);
  static const danger = Color(0xFFF05A52);
  static const dangerSoft = Color(0xFF33161A);
}

const mono = TextStyle(fontFamily: 'monospace', fontFeatures: [FontFeature.tabularFigures()]);

ThemeData buildTheme() {
  final scheme = const ColorScheme.dark(
    primary: C.accent,
    onPrimary: Colors.white,
    secondary: C.accentHi,
    surface: C.surface,
    onSurface: C.text,
    error: C.danger,
    outline: C.border,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: C.bg,
    dividerColor: C.border,
    appBarTheme: const AppBarTheme(backgroundColor: C.surface, foregroundColor: C.text, elevation: 0),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: C.surface,
      indicatorColor: C.accentSoft,
      iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(color: s.contains(WidgetState.selected) ? C.accentHi : C.muted)),
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontSize: 12, color: s.contains(WidgetState.selected) ? C.text : C.muted)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: C.surface, showDragHandle: true),
    dialogTheme: const DialogThemeData(backgroundColor: C.surface2),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: C.surface2,
      border: OutlineInputBorder(borderSide: BorderSide(color: C.border)),
      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: C.border)),
      focusedBorder: OutlineInputBorder(borderSide: BorderSide(color: C.accent)),
    ),
  );
}

/// Small rounded status label, like the desktop "Pill".
class Pill extends StatelessWidget {
  final String text;
  final Color fg;
  final Color bg;
  final IconData? icon;
  final VoidCallback? onTap;
  const Pill(this.text, {super.key, this.fg = C.text, this.bg = C.raised, this.icon, this.onTap});

  factory Pill.ok(String t, {IconData? icon, VoidCallback? onTap}) =>
      Pill(t, fg: C.ok, bg: C.okSoft, icon: icon, onTap: onTap);
  factory Pill.warn(String t, {IconData? icon, VoidCallback? onTap}) =>
      Pill(t, fg: C.warn, bg: C.warnSoft, icon: icon, onTap: onTap);
  factory Pill.danger(String t, {IconData? icon, VoidCallback? onTap}) =>
      Pill(t, fg: C.danger, bg: C.dangerSoft, icon: icon, onTap: onTap);

  @override
  Widget build(BuildContext context) {
    final child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
          color: bg, borderRadius: BorderRadius.circular(20), border: Border.all(color: fg.withAlpha(70))),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 14, color: fg), const SizedBox(width: 5)],
        Flexible(
            child: Text(text,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600))),
      ]),
    );
    return onTap == null ? child : GestureDetector(onTap: onTap, child: child);
  }
}
