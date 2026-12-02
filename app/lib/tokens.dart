import 'package:flutter/material.dart';

/// PiBuddy design tokens — single source of truth for everything the M3
/// ColorScheme (ThemeData in main.dart) doesn't model: brand gradients,
/// status colors and corner radii.
/// Surfaces, borders and text colors come from Theme.of(context).colorScheme;
/// don't hardcode Color(0x…) in widgets.
abstract final class T {
  // ---- brand ----
  static const bgGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF0E1730), Color(0xFF0A0F1E), Color(0xFF070B16)],
  );
  static const brandGradient = LinearGradient(colors: [Color(0xFF22D3EE), Color(0xFF8B5CF6)]); // app title
  static const logoGradient = LinearGradient(colors: [Color(0xFF6D5DF6), Color(0xFF22D3EE)]); // empty-state logo
  static const bubbleGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF564FE8), Color(0xFF0C7488)],
  ); // user bubble + send button

  // ---- status / semantics ----
  static const textOnGradient = Colors.white; // text & icons over brand gradients
  static const accentPurpleLight = Color(0xFFC4B5FD); // selected thinking-chip label
  static const success = Color(0xFF34D399); // online dot, probe ok
  static const ok = Colors.greenAccent; // tool success
  static const warn = Colors.orangeAccent; // stop notes
  static const offline = Color(0xFF64748B); // idle dot
  static const thinking = Colors.deepPurpleAccent; // thinking meta
  static const tool = Colors.tealAccent; // tool meta
  static final thinkingBg = Colors.deepPurple.withValues(alpha: 0.12); // thinking container fill
  static const codeBg = Colors.black26; // tool result block

  // ---- corner radii ----
  static const rCode = 8.0; // code block
  static const rInner = 10.0; // collapsible strip / meta chip
  static const rCard = 12.0; // tool card
  static const rBubble = 14.0; // chat bubbles
  static const rChip = 16.0; // model / thinking chips
  static const rPanel = 18.0; // model panel, prompt pills
  static const rSheet = 24.0; // input field, bottom sheet
}
