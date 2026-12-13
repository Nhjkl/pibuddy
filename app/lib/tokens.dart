import 'package:flutter/material.dart';

/// PiBuddy design tokens — single source of truth for everything the M3
/// ColorScheme (ThemeData in main.dart) doesn't model: brand gradients,
/// status colors, lines, type & spacing scale, corner radii and motion.
/// Surfaces and text colors come from Theme.of(context).colorScheme;
/// theme-dependent colors (lines, fills, semantic accents, gradients,
/// shadows) come from `context.palette`; don't hardcode Color(0x…) in widgets.
///
/// 用色原则(单色双色体系):全 app 只有青(动作/品牌)和紫(思考)两个彩色,
/// 其余层次由底色 + 前景色透明度派生;分组先用留白,最后才用线。
/// 深/浅两套各一份 Palette,随 ThemeData 一起切换。

// ---------------------------------------------------------------------------
// 主题相关的颜色:深浅两份,挂在 ThemeData.extensions 上
// ---------------------------------------------------------------------------

/// 跟随亮度变化的那部分 token。组件里用 `context.palette.xxx` 取。
class Palette extends ThemeExtension<Palette> {
  final LinearGradient bgGradient; // 页面底
  final LinearGradient brandGradient; // app 标题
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

  /// 深色「深空玻璃」:海军蓝底 + 白色透明度派生层次
  static const dark = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFF0E1730), Color(0xFF0A0F1E), Color(0xFF070B16)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF22D3EE), Color(0xFF8B5CF6)],
    ),
    accent: Color(0xFF22D3EE),
    violet: Color(0xFF8B5CF6),
    accentPurpleLight: Color(0xFFC4B5FD),
    success: Color(0xFF34D399),
    warn: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    dangerText: Color(0xFFF87171),
    microInk: Color(0xBFE6EAF6), // onSurface α.75
    offline: Color(0xFF64748B),
    thinking: Color(0xFFA78BFA),
    tool: Color(0xFF2DD4BF),
    thinkingBg: Color(0x1FA78BFA),
    codeBg: Color(0xF20A1020),
    hairline: Color(0x14FFFFFF),
    stroke: Color(0x1FFFFFFF),
    fillSubtle: Color(0x0FFFFFFF),
    fillHover: Color(0x1AFFFFFF),
    shadowLift: [
      BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [
      BoxShadow(color: Color(0x33564FE8), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  /// 浅色「晨雾」:冷白底 + 黑色透明度派生层次;语义色加深一级保证对比度
  static const light = Palette(
    bgGradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF3F6FC), Color(0xFFEDF1F9), Color(0xFFE6EBF5)],
    ),
    brandGradient: LinearGradient(
      colors: [Color(0xFF0891B2), Color(0xFF7C3AED)],
    ),
    accent: Color(0xFF0E7490),
    violet: Color(0xFF7C3AED),
    accentPurpleLight: Color(0xFF6D28D9),
    success: Color(0xFF047857), // 白底 5.5:1
    warn: Color(0xFFB45309), // 白底 5.0:1
    danger: Color(0xFFDC2626),
    dangerText: Color(0xFFB91C1C), // 白底 6.5:1、errorContainer 5.7:1
    microInk: Color(0xFF475569), // = inkMuted,白底 7.6:1
    offline: Color(0xFF64748B),
    thinking: Color(0xFF7C3AED),
    tool: Color(0xFF0D9488),
    thinkingBg: Color(0x1A7C3AED),
    codeBg: Color(0xFFF8FAFC),
    hairline: Color(0x14000000),
    stroke: Color(0x1F000000),
    fillSubtle: Color(0x0D000000),
    fillHover: Color(0x17000000),
    shadowLift: [
      BoxShadow(color: Color(0x1A000000), blurRadius: 24, offset: Offset(0, 8)),
    ],
    shadowBrand: [
      BoxShadow(color: Color(0x33564FE8), blurRadius: 14, offset: Offset(0, 4)),
    ],
  );

  static Palette of(Brightness b) => b == Brightness.dark ? dark : light;

  @override
  Palette copyWith({
    LinearGradient? bgGradient,
    LinearGradient? brandGradient,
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
    List<BoxShadow> sh(List<BoxShadow> a, List<BoxShadow> b) =>
        BoxShadow.lerpList(a, b, t) ?? a;
    return Palette(
      bgGradient: LinearGradient.lerp(bgGradient, other.bgGradient, t)!,
      brandGradient: LinearGradient.lerp(
        brandGradient,
        other.brandGradient,
        t,
      )!,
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

/// 色阶深浅两份;名字跟 ColorScheme 角色走,尾部几个是组件级覆盖(面板/snackbar 等)。
class SchemeTones {
  final Color ink; // 正文(onSurface)
  final Color inkMuted; // 次要文字(onSurfaceVariant)
  final Color inkFaint; // hint/未选中态(浅色从 2.6:1 提到 4.8:1,深色不动)
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color secondaryContainer;
  final Color onSecondaryContainer;
  final Color tertiary;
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
  final Color sheetBg; // 底部面板
  final Color dragHandle; // 面板拖柄
  final Color snackbarBg;
  final Color onBrand; // 品牌渐变/主色实底上的文字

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
    required this.onBrand,
  });

  static const dark = SchemeTones(
    ink: Color(0xFFE6EAF6),
    inkMuted: Color(0xFFA5B1CC),
    inkFaint: Color(0xFF7484A8),
    onPrimary: Color(0xFF06202B),
    primaryContainer: Color(0x2422D3EE),
    onPrimaryContainer: Color(0xFF22D3EE), // 同 Palette.accent
    secondaryContainer: Color(0x248B5CF6),
    onSecondaryContainer: Color(0xFFC4B5FD), // 同 Palette.accentPurpleLight
    tertiary: Color(0xFF7DD3FC),
    surface: Color(0xFF161E38),
    surfaceContainerLowest: Color(0xFF0A0F1E),
    surfaceContainerLow: Color(0xFF111830),
    surfaceContainer: Color(0xFF161E38),
    surfaceContainerHigh: Color(0xFF1D2743),
    surfaceContainerHighest: Color(0xFF242F50),
    outline: Color(0x33FFFFFF),
    onError: Color(0xFF2A0A0A),
    errorContainer: Color(0x26F87171),
    onErrorContainer: Color(0xFFF87171), // 同 Palette.danger
    shadow: Color(0x66000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0FFFFFFF),
    splash: Color(0x14FFFFFF),
    sheetBg: Color(0xFF273252),
    dragHandle: Color(0x47FFFFFF),
    snackbarBg: Color(0xE61D2743),
    onBrand: Color(0xFFE6EAF6),
  );

  static const light = SchemeTones(
    ink: Color(0xFF0F172A),
    inkMuted: Color(0xFF475569),
    inkFaint: Color(0xFF64748B),
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFCFFAFE),
    onPrimaryContainer: Color(0xFF164E63),
    secondaryContainer: Color(0xFFEDE9FE),
    onSecondaryContainer: Color(0xFF4C1D95),
    tertiary: Color(0xFF0284C7),
    surface: Colors.white,
    surfaceContainerLowest: Colors.white,
    surfaceContainerLow: Color(0xFFF8FAFC),
    surfaceContainer: Color(0xFFF1F5F9),
    surfaceContainerHigh: Color(0xFFE9EEF6),
    surfaceContainerHighest: Color(0xFFDDE4F0),
    outline: Color(0x33000000),
    onError: Colors.white,
    errorContainer: Color(0xFFFEE2E2),
    onErrorContainer: Color(0xFF7F1D1D),
    shadow: Color(0x33000000),
    scrim: Color(0x99000000),
    highlight: Color(0x0F000000),
    splash: Color(0x14000000),
    sheetBg: Color(0xFF1E293B),
    dragHandle: Color(0x33000000),
    snackbarBg: Color(0xE61E293B),
    onBrand: Colors.white,
  );

  static SchemeTones of(Brightness b) => b == Brightness.dark ? dark : light;
}

extension PaletteContext on BuildContext {
  /// 当前主题的调色板(ThemeData 未注册时退回深色,测试里也安全)
  Palette get palette =>
      Theme.of(this).extension<Palette>() ??
      Palette.of(Theme.of(this).brightness);
}

// ---------------------------------------------------------------------------
// 外观模式:跟随系统 / 浅色 / 深色(全局单例,MaterialApp 监听它重建)
// ---------------------------------------------------------------------------

// 默认深色:"深空"是主视觉;跟随系统可在 设置 → 外观 里显式选择(会存偏好)
final ValueNotifier<ThemeMode> appThemeMode = ValueNotifier<ThemeMode>(
  ThemeMode.dark,
);

ThemeMode parseThemeMode(String? s) => switch (s) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  'system' => ThemeMode.system,
  _ => ThemeMode.dark, // 无记录/未知值 → 默认深色(主视觉)
};

String themeModeKey(ThemeMode m) => switch (m) {
  ThemeMode.light => 'light',
  ThemeMode.dark => 'dark',
  ThemeMode.system => 'system',
};

// ---------------------------------------------------------------------------
// 与亮度无关的 token:品牌渐变、字阶、间距、圆角、动效
// ---------------------------------------------------------------------------

abstract final class T {
  // ---- brand(深浅通用) ----
  static const logoGradient = LinearGradient(
    colors: [Color(0xFF6D5DF6), Color(0xFF22D3EE)],
  ); // empty-state logo
  static const bubbleGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF564FE8), Color(0xFF0C7488)],
  ); // user bubble + send button
  static const textOnGradient =
      Colors.white; // text & icons over brand gradients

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
  static const durDissolve = Duration(milliseconds: 380); // 消散:删除确认后行淡出模糊塌缩
  static const durScatter = Duration(milliseconds: 1300); // 弹窗风吹沙散:确认后原地化沙(轮廓保持)再被风按列吹走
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
