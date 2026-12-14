import 'package:flutter/material.dart';

/// PiBuddy design tokens — single source of truth for everything the M3
/// ColorScheme (ThemeData in main.dart) doesn't model: brand gradients,
/// status colors, lines, type & spacing scale, corner radii and motion.
/// Surfaces and text colors come from Theme.of(context).colorScheme;
/// theme-dependent colors (lines, fills, semantic accents, gradients,
/// shadows) come from `context.palette`; don't hardcode Color(0x…) in widgets.
///
/// 四套配色主题(静谧深空 / 石墨信号 / 松烟青瓷 / 工坊纸墨),每套自带深/浅配对,
/// 与 ThemeMode(跟随系统 / 浅色 / 深色)正交组合,同步驱动 Android 桌面小组件。

// ---------------------------------------------------------------------------
// 配色主题枚举与全局偏好(与 appThemeMode 并列,MaterialApp 共同监听)
// ---------------------------------------------------------------------------

enum AppColorTheme {
  deepSpace('deep_space', '静谧深空', '冷灰蓝 · 冰川青', '经典蓝灰'),
  graphite('graphite', '石墨信号', '中性灰 · 信号橙', '极简硬件'),
  celadon('celadon', '松烟青瓷', '墨松绿 · 矿石玉青', '深夜护眼'),
  atelier('atelier', '工坊纸墨', '暖棉纸 · 普鲁士蓝', '温暖手帐');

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
  'graphite' => AppColorTheme.graphite,
  'celadon' => AppColorTheme.celadon,
  'atelier' => AppColorTheme.atelier,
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
  final List<BoxShadow> shadowBrand; // 用户气泡、发送键的品牌光晕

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

  // ---- 1. 静谧深空 (Deep Space Refined · 默认经典款) ----
  static const _deepSpaceDark = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF121726), Color(0xFF0D111C), Color(0xFF090C14)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF52B8E8), Color(0xFFA599F5)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF3858BD), Color(0xFF167099)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF26437A), Color(0xFF1C3463)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF355BB8), Color(0xFF156E96)],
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
    shadowBrand: [
      BoxShadow(color: Color(0x33355BB8), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  static const _deepSpaceLight = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF4F6FB), Color(0xFFEEF1F8), Color(0xFFE7ECF5)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF146696), Color(0xFF5747BE)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF146696), Color(0xFF4C3CB0)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF224075), Color(0xFF1A335E)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF1B5E8E), Color(0xFF146696)],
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
    shadowBrand: [
      BoxShadow(color: Color(0x2E146696), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  // ---- 2. 石墨信号 (Signal Graphite · 零色偏中性灰 + 国际信号橙) ----
  static const _graphiteDark = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF141416), Color(0xFF101012), Color(0xFF0C0C0E)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFFF56A38), Color(0xFFFFA478)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF56A38), Color(0xFFD94E1F)],
    ),
    onLogo: Color(0xFF140904),
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF2C2C32), Color(0xFF25252B)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF56A38), Color(0xFFDF5322)],
    ),
    onAction: Color(0xFF140904),
    accent: Color(0xFFF56A38),
    violet: Color(0xFF7DA4F8),
    accentPurpleLight: Color(0xFFA9C4FC),
    success: Color(0xFF34D399),
    warn: Color(0xFFFACC15),
    danger: Color(0xFFFB7185),
    dangerText: Color(0xFFFB7185),
    microInk: Color(0xBFECECEF),
    offline: Color(0xFF71717A),
    thinking: Color(0xFF7DA4F8),
    tool: Color(0xFF4FB89E),
    thinkingBg: Color(0x1F7DA4F8),
    codeBg: Color(0xF50E0E10),
    hairline: Color(0x14FFFFFF),
    stroke: Color(0x21FFFFFF),
    fillSubtle: Color(0x0FFFFFFF),
    fillHover: Color(0x1AFFFFFF),
    shadowLift: [
      BoxShadow(color: Color(0x45000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [
      BoxShadow(color: Color(0x38F56A38), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  static const _graphiteLight = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF5F5F3), Color(0xFFF0F0ED), Color(0xFFEAEAE6)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFFB83B10), Color(0xFF3F3F46)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFC44214), Color(0xFF9E2F0A)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF26262B), Color(0xFF18181B)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFC44214), Color(0xFFA8340C)],
    ),
    onAction: Colors.white,
    accent: Color(0xFFB83B10),
    violet: Color(0xFF2F58B8),
    accentPurpleLight: Color(0xFF24479E),
    success: Color(0xFF147537),
    warn: Color(0xFF945404),
    danger: Color(0xFFBE123C),
    dangerText: Color(0xFF9F1239),
    microInk: Color(0xFF52525B),
    offline: Color(0xFF63636D),
    thinking: Color(0xFF2F58B8),
    tool: Color(0xFF156F58),
    thinkingBg: Color(0x172F58B8),
    codeBg: Color(0xFFF4F4F2),
    hairline: Color(0x14000000),
    stroke: Color(0x1F000000),
    fillSubtle: Color(0x0D000000),
    fillHover: Color(0x17000000),
    shadowLift: [
      BoxShadow(color: Color(0x18000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [
      BoxShadow(color: Color(0x2BB83B10), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  // ---- 3. 松烟青瓷 (Pine Celadon · 深夜护眼终端) ----
  static const _celadonDark = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF111A18), Color(0xFF0D1412), Color(0xFF090F0E)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF38CFA0), Color(0xFF8BA8F0)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF38CFA0), Color(0xFF24A87E)],
    ),
    onLogo: Color(0xFF041A13),
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF164F42), Color(0xFF103D34)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF35C798), Color(0xFF23A37A)],
    ),
    onAction: Color(0xFF041A13),
    accent: Color(0xFF38CFA0),
    violet: Color(0xFF8BA8F0),
    accentPurpleLight: Color(0xFFB4C7F7),
    success: Color(0xFF4ADE80),
    warn: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    dangerText: Color(0xFFF87171),
    microInk: Color(0xBFE6EFEA),
    offline: Color(0xFF6B8479),
    thinking: Color(0xFF8BA8F0),
    tool: Color(0xFFD4A76A),
    thinkingBg: Color(0x1F8BA8F0),
    codeBg: Color(0xF50C1311),
    hairline: Color(0x17E6F5EE),
    stroke: Color(0x24E6F5EE),
    fillSubtle: Color(0x10E6F5EE),
    fillHover: Color(0x1BE6F5EE),
    shadowLift: [
      BoxShadow(color: Color(0x42000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [
      BoxShadow(color: Color(0x3324A87E), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  static const _celadonLight = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF1F5F2), Color(0xFFEBF1ED), Color(0xFFE3ECE6)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF0D7054), Color(0xFF3650A0)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF0F7A5C), Color(0xFF0B5C45)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF145B4B), Color(0xFF0F473B)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF117A5C), Color(0xFF0B5E46)],
    ),
    onAction: Colors.white,
    accent: Color(0xFF0D7054),
    violet: Color(0xFF3650A0),
    accentPurpleLight: Color(0xFF2C4491),
    success: Color(0xFF146E36),
    warn: Color(0xFF944406),
    danger: Color(0xFFBE2B2B),
    dangerText: Color(0xFFA32020),
    microInk: Color(0xFF435A52),
    offline: Color(0xFF576E65),
    thinking: Color(0xFF3650A0),
    tool: Color(0xFF7E501B),
    thinkingBg: Color(0x173650A0),
    codeBg: Color(0xFFF0F5F2),
    hairline: Color(0x1712211C),
    stroke: Color(0x2112211C),
    fillSubtle: Color(0x0D12211C),
    fillHover: Color(0x1712211C),
    shadowLift: [
      BoxShadow(color: Color(0x18000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [
      BoxShadow(color: Color(0x2B0D7054), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  // ---- 4. 工坊纸墨 (Atelier Ink · 随身工程手帐) ----
  static const _atelierDark = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF181613), Color(0xFF13110F), Color(0xFF0E0D0B)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF609BF8), Color(0xFFDF88AE)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF3364BA), Color(0xFF224991)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF234782), Color(0xFF1B3766)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF3364BA), Color(0xFF234C96)],
    ),
    onAction: Colors.white,
    accent: Color(0xFF609BF8),
    violet: Color(0xFFDF88AE),
    accentPurpleLight: Color(0xFFEEB1CC),
    success: Color(0xFF47CF96),
    warn: Color(0xFFF0B43A),
    danger: Color(0xFFF47575),
    dangerText: Color(0xFFF47575),
    microInk: Color(0xBFEFEAE1),
    offline: Color(0xFF81776B),
    thinking: Color(0xFFDF88AE),
    tool: Color(0xFF5CC29E),
    thinkingBg: Color(0x1FDF88AE),
    codeBg: Color(0xF512100E),
    hairline: Color(0x17F5EEE1),
    stroke: Color(0x24F5EEE1),
    fillSubtle: Color(0x10F5EEE1),
    fillHover: Color(0x1BF5EEE1),
    shadowLift: [
      BoxShadow(color: Color(0x45000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [
      BoxShadow(color: Color(0x333364BA), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  static const _atelierLight = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF8F4EC), Color(0xFFF3EEE3), Color(0xFFECE6D8)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF1F4FB2), Color(0xFF97305E)],
    ),
    logoGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF2355BD), Color(0xFF183D8F)],
    ),
    onLogo: Colors.white,
    bubbleGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF1E4699), Color(0xFF17377B)],
    ),
    actionGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF2355BD), Color(0xFF194299)],
    ),
    onAction: Colors.white,
    accent: Color(0xFF1F4FB2),
    violet: Color(0xFF97305E),
    accentPurpleLight: Color(0xFF872652),
    success: Color(0xFF156B40),
    warn: Color(0xFF944D06),
    danger: Color(0xFFBC2626),
    dangerText: Color(0xFF9E1C1C),
    microInk: Color(0xFF5C5347),
    offline: Color(0xFF6E6356),
    thinking: Color(0xFF97305E),
    tool: Color(0xFF156C51),
    thinkingBg: Color(0x1797305E),
    codeBg: Color(0xFFF3EFE6),
    hairline: Color(0x17211D18),
    stroke: Color(0x21211D18),
    fillSubtle: Color(0x0D211D18),
    fillHover: Color(0x17211D18),
    shadowLift: [
      BoxShadow(color: Color(0x18000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [
      BoxShadow(color: Color(0x2B1F4FB2), blurRadius: 14, offset: Offset(0, 4)),
    ],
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
      AppColorTheme.graphite => isDark ? _graphiteDark : _graphiteLight,
      AppColorTheme.celadon => isDark ? _celadonDark : _celadonLight,
      AppColorTheme.atelier => isDark ? _atelierDark : _atelierLight,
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
  final Color snackbarAction; // snackbar 动作按钮色:snackbar 两种模式都是深底,统一用 accent 亮档(≥ 5.8:1)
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

  // ---- 2. 石墨信号 ----
  static const _graphiteDark = SchemeTones(
    ink: Color(0xFFECECEF),
    inkMuted: Color(0xFFA1A1AA),
    inkFaint: Color(0xFF878791),
    onPrimary: Color(0xFF140904),
    primaryContainer: Color(0x29F56A38),
    onPrimaryContainer: Color(0xFFFF9770),
    secondaryContainer: Color(0x247DA4F8),
    onSecondaryContainer: Color(0xFFA9C4FC),
    tertiary: Color(0xFF4FB89E),
    surface: Color(0xFF18181B),
    surfaceContainerLowest: Color(0xFF0C0C0E),
    surfaceContainerLow: Color(0xFF131316),
    surfaceContainer: Color(0xFF18181B),
    surfaceContainerHigh: Color(0xFF1F1F23),
    surfaceContainerHighest: Color(0xFF28282E),
    outline: Color(0x33FFFFFF),
    onError: Color(0xFF2A0710),
    errorContainer: Color(0x26FB7185),
    onErrorContainer: Color(0xFFFB7185),
    shadow: Color(0x66000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0FFFFFFF),
    splash: Color(0x14FFFFFF),
    sheetBg: Color(0xFF222228),
    dragHandle: Color(0x47FFFFFF),
    snackbarBg: Color(0xE61F1F23),
    snackbarAction: Color(0xFFFF9770),
    onBrand: Color(0xFFECECEF),
  );

  static const _graphiteLight = SchemeTones(
    ink: Color(0xFF18181B),
    inkMuted: Color(0xFF52525B),
    inkFaint: Color(0xFF63636D),
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFFDECE5),
    onPrimaryContainer: Color(0xFF8E2B09),
    secondaryContainer: Color(0xFFE5EDFC),
    onSecondaryContainer: Color(0xFF1E3F8F),
    tertiary: Color(0xFF156F58),
    surface: Colors.white,
    surfaceContainerLowest: Colors.white,
    surfaceContainerLow: Color(0xFFF5F5F3),
    surfaceContainer: Color(0xFFEFEFED),
    surfaceContainerHigh: Color(0xFFE8E8E4),
    surfaceContainerHighest: Color(0xFFDDDCD7),
    outline: Color(0x33000000),
    onError: Colors.white,
    errorContainer: Color(0xFFFFE4E6),
    onErrorContainer: Color(0xFF881337),
    shadow: Color(0x33000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0F000000),
    splash: Color(0x14000000),
    sheetBg: Color(0xFF202024),
    dragHandle: Color(0x33000000),
    snackbarBg: Color(0xE6202024),
    snackbarAction: Color(0xFFFF9770),
    onBrand: Colors.white,
  );

  // ---- 3. 松烟青瓷 ----
  static const _celadonDark = SchemeTones(
    ink: Color(0xFFE6EFEA),
    inkMuted: Color(0xFF9CB2A8),
    inkFaint: Color(0xFF7C968B),
    onPrimary: Color(0xFF06241B),
    primaryContainer: Color(0x2638CFA0),
    onPrimaryContainer: Color(0xFF6BE3BC),
    secondaryContainer: Color(0x248BA8F0),
    onSecondaryContainer: Color(0xFFB4C7F7),
    tertiary: Color(0xFFD4A76A),
    surface: Color(0xFF141F1C),
    surfaceContainerLowest: Color(0xFF090F0E),
    surfaceContainerLow: Color(0xFF0F1816),
    surfaceContainer: Color(0xFF141F1C),
    surfaceContainerHigh: Color(0xFF1A2824),
    surfaceContainerHighest: Color(0xFF22332E),
    outline: Color(0x33E6F5EE),
    onError: Color(0xFF2A0A0A),
    errorContainer: Color(0x26F87171),
    onErrorContainer: Color(0xFFF87171),
    shadow: Color(0x66000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0FE6F5EE),
    splash: Color(0x14E6F5EE),
    sheetBg: Color(0xFF1C2B27),
    dragHandle: Color(0x47E6F5EE),
    snackbarBg: Color(0xE61A2824),
    snackbarAction: Color(0xFF6BE3BC),
    onBrand: Color(0xFFE6EFEA),
  );

  static const _celadonLight = SchemeTones(
    ink: Color(0xFF12211C),
    inkMuted: Color(0xFF435A52),
    inkFaint: Color(0xFF53695F),
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFD7F2E8),
    onPrimaryContainer: Color(0xFF084D39),
    secondaryContainer: Color(0xFFE3E9FA),
    onSecondaryContainer: Color(0xFF24387A),
    tertiary: Color(0xFF7E501B),
    surface: Color(0xFFFAFDFB),
    surfaceContainerLowest: Color(0xFFFAFDFB),
    surfaceContainerLow: Color(0xFFF1F6F3),
    surfaceContainer: Color(0xFFEBF1ED),
    surfaceContainerHigh: Color(0xFFE2ECE6),
    surfaceContainerHighest: Color(0xFFD6E4DC),
    outline: Color(0x3312211C),
    onError: Colors.white,
    errorContainer: Color(0xFFFEE2E2),
    onErrorContainer: Color(0xFF7F1D1D),
    shadow: Color(0x33000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0F12211C),
    splash: Color(0x1412211C),
    sheetBg: Color(0xFF162622),
    dragHandle: Color(0x3312211C),
    snackbarBg: Color(0xE6162622),
    snackbarAction: Color(0xFF6BE3BC),
    onBrand: Colors.white,
  );

  // ---- 4. 工坊纸墨 ----
  static const _atelierDark = SchemeTones(
    ink: Color(0xFFEFEAE1),
    inkMuted: Color(0xFFB3A99A),
    inkFaint: Color(0xFF948A7C),
    onPrimary: Color(0xFF081B38),
    primaryContainer: Color(0x29609BF8),
    onPrimaryContainer: Color(0xFF8CB8FB),
    secondaryContainer: Color(0x24DF88AE),
    onSecondaryContainer: Color(0xFFEEB1CC),
    tertiary: Color(0xFF5CC29E),
    surface: Color(0xFF1D1A16),
    surfaceContainerLowest: Color(0xFF0E0D0B),
    surfaceContainerLow: Color(0xFF171411),
    surfaceContainer: Color(0xFF1D1A16),
    surfaceContainerHigh: Color(0xFF25211C),
    surfaceContainerHighest: Color(0xFF302B24),
    outline: Color(0x33F5EEE1),
    onError: Color(0xFF2A0A0A),
    errorContainer: Color(0x26F47575),
    onErrorContainer: Color(0xFFF47575),
    shadow: Color(0x66000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0FF5EEE1),
    splash: Color(0x14F5EEE1),
    sheetBg: Color(0xFF29241E),
    dragHandle: Color(0x47F5EEE1),
    snackbarBg: Color(0xE625211C),
    snackbarAction: Color(0xFF8CB8FB),
    onBrand: Color(0xFFEFEAE1),
  );

  static const _atelierLight = SchemeTones(
    ink: Color(0xFF211D18),
    inkMuted: Color(0xFF5C5347),
    inkFaint: Color(0xFF695F52),
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFDCE7FA),
    onPrimaryContainer: Color(0xFF143782),
    secondaryContainer: Color(0xFFF7E2EC),
    onSecondaryContainer: Color(0xFF701F44),
    tertiary: Color(0xFF156C51),
    surface: Color(0xFFFFFDF8),
    surfaceContainerLowest: Color(0xFFFFFDF8),
    surfaceContainerLow: Color(0xFFF7F3EA),
    surfaceContainer: Color(0xFFF2ECE0),
    surfaceContainerHigh: Color(0xFFEAE2D3),
    surfaceContainerHighest: Color(0xFFDFD5C3),
    outline: Color(0x33211D18),
    onError: Colors.white,
    errorContainer: Color(0xFFFEE2E2),
    onErrorContainer: Color(0xFF7F1D1D),
    shadow: Color(0x33000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0F211D18),
    splash: Color(0x14211D18),
    sheetBg: Color(0xFF231F1B),
    dragHandle: Color(0x33211D18),
    snackbarBg: Color(0xE6231F1B),
    snackbarAction: Color(0xFF8CB8FB),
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
      AppColorTheme.graphite => isDark ? _graphiteDark : _graphiteLight,
      AppColorTheme.celadon => isDark ? _celadonDark : _celadonLight,
      AppColorTheme.atelier => isDark ? _atelierDark : _atelierLight,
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
// 外观模式:跟随系统 / 浅色 / 深色(全局单例,MaterialApp 监听它重建)
// ---------------------------------------------------------------------------

// 默认深色;跟随系统可在 设置 → 外观 里显式选择(会存偏好)
final ValueNotifier<ThemeMode> appThemeMode = ValueNotifier<ThemeMode>(
  ThemeMode.dark,
);

ThemeMode parseThemeMode(String? s) => switch (s) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  'system' => ThemeMode.system,
  _ => ThemeMode.dark, // 无记录/未知值 → 默认深色
};

String themeModeKey(ThemeMode m) => switch (m) {
  ThemeMode.light => 'light',
  ThemeMode.dark => 'dark',
  ThemeMode.system => 'system',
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
  static const durScatter = Duration(milliseconds: 1600); // 弹窗风吹沙散:确认后原地酥成留缝细沙(停一小段)再被风按列吹走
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
