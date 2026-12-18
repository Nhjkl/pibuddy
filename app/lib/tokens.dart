import 'package:flutter/material.dart';

/// PiBuddy design tokens — single source of truth for everything the M3
/// ColorScheme (ThemeData in main.dart) doesn't model: brand colors,
/// status colors, lines, type & spacing scale, corner radii and motion.
/// Surfaces and text colors come from Theme.of(context).colorScheme;
/// theme-dependent colors (lines, fills, semantic accents, shadows)
/// come from `context.palette`; don't hardcode Color(0x…) in widgets.
///
/// 两套配色主题(静谧深空 / 苔原松绿),每套自带深/浅配对,
/// 与 ThemeMode(跟随系统 / 浅色 / 深色)正交组合。

// ---------------------------------------------------------------------------
// 配色主题枚举与全局偏好(与 appThemeMode 并列,MaterialApp 共同监听)
// ---------------------------------------------------------------------------

enum AppColorTheme {
  deepSpace('deep_space', '静谧深空', '冷灰蓝 · 冰川青', '经典蓝灰'),
  tundra('tundra', '苔原松绿', '鼠尾草灰 · 松绿', '森林夜 · 晨雾');

  final String key;
  final String label;
  final String subtitle;
  final String tag;

  const AppColorTheme(this.key, this.label, this.subtitle, this.tag);
}

final ValueNotifier<AppColorTheme> appColorTheme = ValueNotifier<AppColorTheme>(
  AppColorTheme.deepSpace,
);

AppColorTheme parseColorTheme(String? s) => switch (s) {
  'tundra' => AppColorTheme.tundra,
  'graphite' => AppColorTheme.tundra, // 旧键 graphite 已由苔原替换
  'deep_space' => AppColorTheme.deepSpace,
  _ => AppColorTheme.deepSpace,
};

String colorThemeKey(AppColorTheme t) => t.key;

// ---------------------------------------------------------------------------
// 主题相关的颜色:挂在 ThemeData.extensions 上,组件里用 `context.palette.xxx` 取
// ---------------------------------------------------------------------------

class Palette extends ThemeExtension<Palette> {
  final LinearGradient bgGradient; // 页面底
  final LinearGradient brandGradient; // app 标题
  final LinearGradient logoGradient; // 空状态 π 徽标
  final Color onLogo; // 徽标前景字色
  final LinearGradient bubbleGradient; // 用户气泡底(保证白字 ≥ 8:1)
  final LinearGradient actionGradient; // 发送键 / 径向菜单中心圆钮
  final Color onAction; // 发送键图标色
  final Color accent; // 主色:动作、选中、品牌
  final Color violet; // 辅色
  final Color accentPurpleLight; // 选中态思考等级 chip 文字
  final Color success; // 在线点、测试通过
  final Color warn; // 停止提示、上下文 >70%
  final Color danger; // 错误、失败
  final Color dangerText; // 彩底/淡底上的错误文字(浅色需更深)
  final Color microInk; // meta/时间戳文字(浅色不透明保证 4.5:1)
  final Color offline; // 空闲点
  final Color thinking; // 思考 meta
  final Color tool; // 工具 meta
  final Color thinkingBg; // 思考展开容器底
  final Color codeBg; // 代码块 / 工具结果内嵌面
  final Color hairline; // 分隔线、输入卡边缘
  final Color stroke; // 进度轨、头像底
  final Color fillSubtle; // 无边框 chip / 卡片的底色
  final Color fillHover; // 排队 chip 底
  final List<BoxShadow> shadowLift; // 输入卡、悬浮胶囊
  final List<BoxShadow> shadowBrand; // 用户气泡、发送键的品牌光晕;两套主题均为全平面,当前都为空列表(bubbles_user/radial_menu 直接展开,空即无光晕)

  const Palette({
    required this.bgGradient,
    required this.brandGradient,
    required this.logoGradient,
    required this.onLogo,
    required this.bubbleGradient,
    required this.actionGradient,
    required this.onAction,
    required this.accent,
    required this.violet,
    required this.accentPurpleLight,
    required this.success,
    required this.warn,
    required this.danger,
    required this.dangerText,
    required this.microInk,
    required this.offline,
    required this.thinking,
    required this.tool,
    required this.thinkingBg,
    required this.codeBg,
    required this.hairline,
    required this.stroke,
    required this.fillSubtle,
    required this.fillHover,
    required this.shadowLift,
    required this.shadowBrand,
  });

  // ---- 1. 静谧深空 (Deep Space · 默认经典款,全平面无渐变) ----
  static const _deepSpaceDark = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF0D111C), Color(0xFF0D111C), Color(0xFF0D111C)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF52B8E8), Color(0xFF52B8E8)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF2764AB), Color(0xFF2764AB)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF213C6F), Color(0xFF213C6F)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF2564A7), Color(0xFF2564A7)],
    ),
    onAction: Colors.white,
    accent: Color(0xFF52B8E8),
    violet: Color(0xFF9082F0),
    accentPurpleLight: Color(0xFFC0B7FA),
    success: Color(0xFF34D399),
    warn: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    dangerText: Color(0xFFF87171),
    microInk: Color(0xBFE6EBF5),
    offline: Color(0xFF6B7994),
    thinking: Color(0xFFA599F5),
    tool: Color(0xFF4DC7B2),
    thinkingBg: Color(0x21A599F5),
    codeBg: Color(0xF50C101A),
    hairline: Color(0x14E6EEFF),
    stroke: Color(0x21E6EEFF),
    fillSubtle: Color(0x0FE6EEFF),
    fillHover: Color(0x1AE6EEFF),
    shadowLift: [
      BoxShadow(color: Color(0x42000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [],
  );

  static const _deepSpaceLight = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF4F6FB), Color(0xFFF4F6FB), Color(0xFFF4F6FB)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF146696), Color(0xFF146696)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF3051A3), Color(0xFF3051A3)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF1E3A69), Color(0xFF1E3A69)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF186292), Color(0xFF186292)],
    ),
    onAction: Colors.white,
    accent: Color(0xFF146696),
    violet: Color(0xFF5747BE),
    accentPurpleLight: Color(0xFF4C3CB0),
    success: Color(0xFF047051),
    warn: Color(0xFF9A4606),
    danger: Color(0xFFBF2424),
    dangerText: Color(0xFFA81C1C),
    microInk: Color(0xFF4B5568),
    offline: Color(0xFF5E6A7F),
    thinking: Color(0xFF5747BE),
    tool: Color(0xFF0E7064),
    thinkingBg: Color(0x1A5747BE),
    codeBg: Color(0xFFF5F7FB),
    hairline: Color(0x14111827),
    stroke: Color(0x1F111827),
    fillSubtle: Color(0x0D111827),
    fillHover: Color(0x17111827),
    shadowLift: [
      BoxShadow(color: Color(0x1A000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [],
  );

  // ---- 2. 苔原松绿 (Tundra · 鼠尾草灰 + 松绿,全平面无渐变) ----
  static const _tundraDark = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF0C130F), Color(0xFF0C130F), Color(0xFF0C130F)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF6FD5A0), Color(0xFF6FD5A0)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF6FD5A0), Color(0xFF6FD5A0)],
    ),
    onLogo: Color(0xFF06130C),
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF19523A), Color(0xFF19523A)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF3FC088), Color(0xFF3FC088)],
    ),
    onAction: Color(0xFF06130C),
    accent: Color(0xFF6FD5A0),
    violet: Color(0xFFB3A3F3),
    accentPurpleLight: Color(0xFFCCC0F8),
    success: Color(0xFF6FD5A0),
    warn: Color(0xFFEBC44A),
    danger: Color(0xFFF57878),
    dangerText: Color(0xFFF57878),
    microInk: Color(0xB8E5EEE7),
    offline: Color(0xFF6F8477),
    thinking: Color(0xFFB3A3F3),
    tool: Color(0xFF82BFF2),
    thinkingBg: Color(0x1FB3A3F3),
    codeBg: Color(0xF2070B09),
    hairline: Color(0x14E5EEE7),
    stroke: Color(0x21E5EEE7),
    fillSubtle: Color(0x0FE5EEE7),
    fillHover: Color(0x1AE5EEE7),
    shadowLift: [
      BoxShadow(color: Color(0x6B000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [],
  );

  static const _tundraLight = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF3F7F1), Color(0xFFF3F7F1), Color(0xFFF3F7F1)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF1A7A4B), Color(0xFF1A7A4B)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF1A7A4B), Color(0xFF1A7A4B)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF1A5F40), Color(0xFF1A5F40)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF1A7A4B), Color(0xFF1A7A4B)],
    ),
    onAction: Colors.white,
    accent: Color(0xFF1A7A4B),
    violet: Color(0xFF5B3FB8),
    accentPurpleLight: Color(0xFF4C33A0),
    success: Color(0xFF1A7A4B),
    warn: Color(0xFF8A5605),
    danger: Color(0xFFB82A30),
    dangerText: Color(0xFFA02026),
    microInk: Color(0xFF4F5F54),
    offline: Color(0xFF6F7F72),
    thinking: Color(0xFF5B3FB8),
    tool: Color(0xFF1F6FA8),
    thinkingBg: Color(0x1A5B3FB8),
    codeBg: Color(0xFFECEFE9),
    hairline: Color(0x1715201A),
    stroke: Color(0x2415201A),
    fillSubtle: Color(0x0D15201A),
    fillHover: Color(0x1715201A),
    shadowLift: [
      BoxShadow(color: Color(0x1A1E3223), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [],
  );

  /// 默认经典款快捷常量(供测试及缺省回退使用)
  static const dark = _deepSpaceDark;
  static const light = _deepSpaceLight;

  static Palette of(
    Brightness b, [
    AppColorTheme theme = AppColorTheme.deepSpace,
  ]) {
    final isDark = b == Brightness.dark;
    return switch (theme) {
      AppColorTheme.deepSpace => isDark ? _deepSpaceDark : _deepSpaceLight,
      AppColorTheme.tundra => isDark ? _tundraDark : _tundraLight,
    };
  }

  @override
  Palette copyWith({
    LinearGradient? bgGradient,
    LinearGradient? brandGradient,
    LinearGradient? logoGradient,
    Color? onLogo,
    LinearGradient? bubbleGradient,
    LinearGradient? actionGradient,
    Color? onAction,
    Color? accent,
    Color? violet,
    Color? accentPurpleLight,
    Color? success,
    Color? warn,
    Color? danger,
    Color? dangerText,
    Color? microInk,
    Color? offline,
    Color? thinking,
    Color? tool,
    Color? thinkingBg,
    Color? codeBg,
    Color? hairline,
    Color? stroke,
    Color? fillSubtle,
    Color? fillHover,
    List<BoxShadow>? shadowLift,
    List<BoxShadow>? shadowBrand,
  }) => Palette(
    bgGradient: bgGradient ?? this.bgGradient,
    brandGradient: brandGradient ?? this.brandGradient,
    logoGradient: logoGradient ?? this.logoGradient,
    onLogo: onLogo ?? this.onLogo,
    bubbleGradient: bubbleGradient ?? this.bubbleGradient,
    actionGradient: actionGradient ?? this.actionGradient,
    onAction: onAction ?? this.onAction,
    accent: accent ?? this.accent,
    violet: violet ?? this.violet,
    accentPurpleLight: accentPurpleLight ?? this.accentPurpleLight,
    success: success ?? this.success,
    warn: warn ?? this.warn,
    danger: danger ?? this.danger,
    dangerText: dangerText ?? this.dangerText,
    microInk: microInk ?? this.microInk,
    offline: offline ?? this.offline,
    thinking: thinking ?? this.thinking,
    tool: tool ?? this.tool,
    thinkingBg: thinkingBg ?? this.thinkingBg,
    codeBg: codeBg ?? this.codeBg,
    hairline: hairline ?? this.hairline,
    stroke: stroke ?? this.stroke,
    fillSubtle: fillSubtle ?? this.fillSubtle,
    fillHover: fillHover ?? this.fillHover,
    shadowLift: shadowLift ?? this.shadowLift,
    shadowBrand: shadowBrand ?? this.shadowBrand,
  );

  @override
  Palette lerp(ThemeExtension<Palette>? other, double t) {
    if (other is! Palette) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    LinearGradient g(LinearGradient a, LinearGradient b) =>
        LinearGradient.lerp(a, b, t)!;
    List<BoxShadow> sh(List<BoxShadow> a, List<BoxShadow> b) =>
        BoxShadow.lerpList(a, b, t) ?? a;
    return Palette(
      bgGradient: g(bgGradient, other.bgGradient),
      brandGradient: g(brandGradient, other.brandGradient),
      logoGradient: g(logoGradient, other.logoGradient),
      onLogo: l(onLogo, other.onLogo),
      bubbleGradient: g(bubbleGradient, other.bubbleGradient),
      actionGradient: g(actionGradient, other.actionGradient),
      onAction: l(onAction, other.onAction),
      accent: l(accent, other.accent),
      violet: l(violet, other.violet),
      accentPurpleLight: l(accentPurpleLight, other.accentPurpleLight),
      success: l(success, other.success),
      warn: l(warn, other.warn),
      danger: l(danger, other.danger),
      dangerText: l(dangerText, other.dangerText),
      microInk: l(microInk, other.microInk),
      offline: l(offline, other.offline),
      thinking: l(thinking, other.thinking),
      tool: l(tool, other.tool),
      thinkingBg: l(thinkingBg, other.thinkingBg),
      codeBg: l(codeBg, other.codeBg),
      hairline: l(hairline, other.hairline),
      stroke: l(stroke, other.stroke),
      fillSubtle: l(fillSubtle, other.fillSubtle),
      fillHover: l(fillHover, other.fillHover),
      shadowLift: sh(shadowLift, other.shadowLift),
      shadowBrand: sh(shadowBrand, other.shadowBrand),
    );
  }
}

// ---------------------------------------------------------------------------
// ColorScheme 各角色的深浅取值:主题文字/表面色的唯一出处。
// 只给 main.dart 的 buildTheme 用;组件运行时仍从 colorScheme 读,不直接碰这里。
// ---------------------------------------------------------------------------

class SchemeTones {
  final Color ink; // 正文(onSurface)
  final Color inkMuted; // 次要文字(onSurfaceVariant)
  final Color inkFaint; // hint/未选中态(均保证 ≥ 4.5:1)
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color secondaryContainer;
  final Color onSecondaryContainer;
  final Color tertiary; // 插话/拍照/回复折叠条/附件图标:与 Palette.tool 同色,工具图标与工具文字不分家
  final Color surface;
  final Color surfaceContainerLowest;
  final Color surfaceContainerLow;
  final Color surfaceContainer;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;
  final Color outline;
  final Color onError;
  final Color errorContainer;
  final Color onErrorContainer;
  final Color shadow; // 全局阴影
  final Color scrim;
  final Color highlight; // 列表高亮/悬停
  final Color splash; // 按压水波
  final Color sheetBg; // 底部浮条/snackbar 底色
  final Color dragHandle; // 面板拖柄
  final Color snackbarBg;
  final Color
  snackbarAction; // snackbar 动作按钮色:snackbar 两种模式都是深底,统一用 accent 亮档(≥ 5.8:1)
  final Color onBrand; // 品牌渐变/深底上的文字

  const SchemeTones({
    required this.ink,
    required this.inkMuted,
    required this.inkFaint,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.secondaryContainer,
    required this.onSecondaryContainer,
    required this.tertiary,
    required this.surface,
    required this.surfaceContainerLowest,
    required this.surfaceContainerLow,
    required this.surfaceContainer,
    required this.surfaceContainerHigh,
    required this.surfaceContainerHighest,
    required this.outline,
    required this.onError,
    required this.errorContainer,
    required this.onErrorContainer,
    required this.shadow,
    required this.scrim,
    required this.highlight,
    required this.splash,
    required this.sheetBg,
    required this.dragHandle,
    required this.snackbarBg,
    required this.snackbarAction,
    required this.onBrand,
  });

  // ---- 1. 静谧深空 ----
  static const _deepSpaceDark = SchemeTones(
    ink: Color(0xFFE6EBF5),
    inkMuted: Color(0xFF9BA8C4),
    inkFaint: Color(0xFF7F8FB0),
    onPrimary: Color(0xFF061E2C),
    primaryContainer: Color(0x2952B8E8),
    onPrimaryContainer: Color(0xFF6BC6F0),
    secondaryContainer: Color(0x269082F0),
    onSecondaryContainer: Color(0xFFC0B7FA),
    tertiary: Color(0xFF4DC7B2),
    surface: Color(0xFF141A29),
    surfaceContainerLowest: Color(0xFF090C14),
    surfaceContainerLow: Color(0xFF101522),
    surfaceContainer: Color(0xFF141A29),
    surfaceContainerHigh: Color(0xFF1B2336),
    surfaceContainerHighest: Color(0xFF232D45),
    outline: Color(0x33E6EEFF),
    onError: Color(0xFF2A0A0A),
    errorContainer: Color(0x26F87171),
    onErrorContainer: Color(0xFFF87171),
    shadow: Color(0x66000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0FE6EEFF),
    splash: Color(0x14E6EEFF),
    sheetBg: Color(0xFF202A40),
    dragHandle: Color(0x47E6EEFF),
    snackbarBg: Color(0xE61B2336),
    snackbarAction: Color(0xFF6BC6F0),
    onBrand: Color(0xFFE6EBF5),
  );

  static const _deepSpaceLight = SchemeTones(
    ink: Color(0xFF111827),
    inkMuted: Color(0xFF4B5568),
    inkFaint: Color(0xFF5A6679),
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFDCF0FA),
    onPrimaryContainer: Color(0xFF0E4D73),
    secondaryContainer: Color(0xFFEBE8FC),
    onSecondaryContainer: Color(0xFF3F3199),
    tertiary: Color(0xFF0E7064),
    surface: Colors.white,
    surfaceContainerLowest: Colors.white,
    surfaceContainerLow: Color(0xFFF5F7FB),
    surfaceContainer: Color(0xFFEEF1F8),
    surfaceContainerHigh: Color(0xFFE5EBF5),
    surfaceContainerHighest: Color(0xFFD9E2F0),
    outline: Color(0x33111827),
    onError: Colors.white,
    errorContainer: Color(0xFFFEE2E2),
    onErrorContainer: Color(0xFF7F1D1D),
    shadow: Color(0x33000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0F111827),
    splash: Color(0x14111827),
    sheetBg: Color(0xFF1B2336),
    dragHandle: Color(0x33111827),
    snackbarBg: Color(0xE61B2336),
    snackbarAction: Color(0xFF6BC6F0),
    onBrand: Colors.white,
  );

  // ---- 2. 苔原松绿 ----
  static const _tundraDark = SchemeTones(
    ink: Color(0xFFE5EEE7),
    inkMuted: Color(0xFFA0B5A7),
    inkFaint: Color(0xFF7F9686),
    onPrimary: Color(0xFF06130C),
    primaryContainer: Color(0x296FD5A0),
    onPrimaryContainer: Color(0xFFA8F0CC),
    secondaryContainer: Color(0x29B3A3F3),
    onSecondaryContainer: Color(0xFFCCC0F8),
    tertiary: Color(0xFF82BFF2),
    surface: Color(0xFF121C16),
    surfaceContainerLowest: Color(0xFF070B09),
    surfaceContainerLow: Color(0xFF0D150F),
    surfaceContainer: Color(0xFF121C16),
    surfaceContainerHigh: Color(0xFF19261E),
    surfaceContainerHighest: Color(0xFF22332A),
    outline: Color(0x33E5EEE7),
    onError: Color(0xFF2A0708),
    errorContainer: Color(0x26F57878),
    onErrorContainer: Color(0xFFF57878),
    shadow: Color(0x66000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0FE5EEE7),
    splash: Color(0x14E5EEE7),
    sheetBg: Color(0xFF1A2820),
    dragHandle: Color(0x47E5EEE7),
    snackbarBg: Color(0xEB19261E),
    snackbarAction: Color(0xFFA8F0CC),
    onBrand: Color(0xFFE5EEE7),
  );

  static const _tundraLight = SchemeTones(
    ink: Color(0xFF15201A),
    inkMuted: Color(0xFF4F5F54),
    inkFaint: Color(0xFF61716A),
    onPrimary: Colors.white,
    primaryContainer: Color(0x1F1A7A4B),
    onPrimaryContainer: Color(0xFF0F5A36),
    secondaryContainer: Color(0x1F5B3FB8),
    onSecondaryContainer: Color(0xFF4A2E96),
    tertiary: Color(0xFF1F6FA8),
    surface: Color(0xFFFCFDFB),
    surfaceContainerLowest: Color(0xFFFCFDFB),
    surfaceContainerLow: Color(0xFFF2F6F1),
    surfaceContainer: Color(0xFFECEFE9),
    surfaceContainerHigh: Color(0xFFE8EEE5),
    surfaceContainerHighest: Color(0xFFDCE4D8),
    outline: Color(0x3315201A),
    onError: Colors.white,
    errorContainer: Color(0xFFFBE6E7),
    onErrorContainer: Color(0xFF8F1E24),
    shadow: Color(0x33000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0F15201A),
    splash: Color(0x1415201A),
    sheetBg: Color(0xFF1A2820),
    dragHandle: Color(0x3315201A),
    snackbarBg: Color(0xEB1A2820),
    snackbarAction: Color(0xFFA8F0CC),
    onBrand: Colors.white,
  );

  static const dark = _deepSpaceDark;
  static const light = _deepSpaceLight;

  static SchemeTones of(
    Brightness b, [
    AppColorTheme theme = AppColorTheme.deepSpace,
  ]) {
    final isDark = b == Brightness.dark;
    return switch (theme) {
      AppColorTheme.deepSpace => isDark ? _deepSpaceDark : _deepSpaceLight,
      AppColorTheme.tundra => isDark ? _tundraDark : _tundraLight,
    };
  }
}

extension PaletteContext on BuildContext {
  /// 当前主题的调色板(ThemeData 未注册时退回当前色系对应亮度,测试里也安全)
  Palette get palette =>
      Theme.of(this).extension<Palette>() ??
      Palette.of(Theme.of(this).brightness, appColorTheme.value);
}

// ---------------------------------------------------------------------------
// 外观模式:浅色 / 深色(全局单例,MaterialApp 监听它重建);老偏好里的 'system' 按深色处理
// ---------------------------------------------------------------------------

// 默认深色;设置 → 外观 里一键切换(会存偏好)
final ValueNotifier<ThemeMode> appThemeMode = ValueNotifier<ThemeMode>(
  ThemeMode.dark,
);

ThemeMode parseThemeMode(String? s) => switch (s) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.dark, // 无记录/未知值(含老的 'system')→ 默认深色
};

String themeModeKey(ThemeMode m) => switch (m) {
  ThemeMode.light => 'light',
  ThemeMode.dark => 'dark',
  ThemeMode.system => 'dark', // 不再有「跟随系统」;兜底按深色落盘
};

// ---------------------------------------------------------------------------
// 与亮度无关的 token:文字反色、遮罩、字阶、间距、圆角、动效
// ---------------------------------------------------------------------------

abstract final class T {
  // ---- brand foreground ----
  static const textOnGradient =
      Colors.white; // text & icons over user bubble gradients

  // ---- overlay(深浅通用:只与层级有关,与主题无关) ----
  static const scrim = Color(0x3D000000); // 径向菜单展开时的底层压暗
  static const barrier = Color(0x99000000); // 模态遮罩
  static const shadow = Color(0x40000000); // 悬浮件投影
  static const shadowTight = Color(0x66000000); // 小物件(圆点/按键)投影
  static const sheen = [
    Color(0x00FFFFFF),
    Color(0x59FFFFFF),
    Color(0x00FFFFFF),
  ]; // 骨架流光高光

  // ---- type scale:五种角色,层级差要够大 ----
  // 信息性文字下限 12(4.5:1 才可读);纯装饰(行号、徽章)用 fsMicroDecor
  static const fsMicro = 12.0; // 时间戳、计数、provider 名
  static const fsMicroDecor = 10.0; // 代码行号、语言徽章(非信息性)
  static const fsLabel = 13.0; // chips、折叠条、时间线行
  static const fsBody = 14.0; // 设置页标题、弹层正文
  static const fsRead = 15.0; // 对话正文、输入框
  static const fsTitle = 24.0; // 空状态标题
  static const lhRead = 1.5; // 长阅读行高

  // ---- spacing scale ----
  static const sp1 = 4.0;
  static const sp2 = 8.0;
  static const sp3 = 12.0;
  static const sp4 = 16.0;
  static const sp5 = 20.0;
  static const sp6 = 24.0;

  // ---- corner radii:一套语法 ----
  static const rCode = 10.0; // code block(嵌在 16 圆角的气泡里)
  static const rInner = 10.0; // collapsible strip / meta chip / inset box
  static const rCard = 12.0; // tool card, dialog, input card
  static const rBubble = 16.0; // chat bubbles, list rows
  static const rChip = 20.0; // chips(高度 ≤40 时呈胶囊)
  static const rPanel = 18.0; // panels, bottom-sheet top
  static const rSheet = 24.0; // bottom sheet

  // ---- motion:按动作选参数 ----
  static const durFast = Duration(milliseconds: 150); // 按下、选中
  static const durBase = Duration(milliseconds: 220); // 展开、折叠、chip 切换、面板弹层
  static const durScatter = Duration(
    milliseconds: 1600,
  ); // 弹窗风吹沙散:确认后原地酥成留缝细沙(停一小段)再被风按列吹走
  static const curve = Curves.easeOutCubic;
  static const curveSpring = Curves.easeOutBack; // 只用于小物件的过冲
}

/// 气泡圆角语法:靠「尾巴」的一角收小——用户气泡收右下,AI 气泡收左下
const userRadius = BorderRadius.only(
  topLeft: Radius.circular(T.rBubble),
  topRight: Radius.circular(T.rBubble),
  bottomLeft: Radius.circular(T.rBubble),
  bottomRight: Radius.circular(6),
);

const botRadius = BorderRadius.only(
  topLeft: Radius.circular(T.rBubble),
  topRight: Radius.circular(T.rBubble),
  bottomLeft: Radius.circular(6),
  bottomRight: Radius.circular(T.rBubble),
);

/// 浅色白卡浮底的淡投影;深色表面色阶自带分层,传 null
const cardLift = [
  BoxShadow(color: Color(0x14000000), blurRadius: 16, offset: Offset(0, 4)),
];

/// 浅底胶囊装饰(引用/附件/上传进度 chip 共用)
BoxDecoration chipDeco(BuildContext context) => BoxDecoration(
  color: context.palette.fillSubtle,
  borderRadius: BorderRadius.circular(T.rCard),
);
