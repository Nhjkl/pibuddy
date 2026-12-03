import 'package:flutter/material.dart';

/// PiBuddy design tokens — single source of truth for everything the M3
/// ColorScheme (ThemeData in main.dart) doesn't model: brand gradients,
/// status colors, lines, type & spacing scale, corner radii and motion.
/// Surfaces and text colors come from Theme.of(context).colorScheme;
/// don't hardcode Color(0x…) in widgets.
///
/// 用色原则(单色双色体系):全 app 只有青(动作/品牌)和紫(思考)两个彩色,
/// 其余层次由深蓝底 + 白色透明度派生;分组先用留白,最后才用线。
abstract final class T {
  // ---- brand ----
  static const bgGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF0E1730), Color(0xFF0A0F1E), Color(0xFF070B16)],
  );
  static const brandGradient = LinearGradient(
    colors: [Color(0xFF22D3EE), Color(0xFF8B5CF6)],
  ); // app title
  static const logoGradient = LinearGradient(
    colors: [Color(0xFF6D5DF6), Color(0xFF22D3EE)],
  ); // empty-state logo
  static const bubbleGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF564FE8), Color(0xFF0C7488)],
  ); // user bubble + send button
  static const accent = Color(0xFF22D3EE); // 主色:动作、选中、品牌
  static const violet = Color(0xFF8B5CF6); // 辅色:只用于思考/推理

  // ---- status / semantics ----
  static const textOnGradient =
      Colors.white; // text & icons over brand gradients
  static const accentPurpleLight = Color(
    0xFFC4B5FD,
  ); // selected thinking-chip label
  static const success = Color(0xFF34D399); // online dot, probe ok
  static const ok = success; // tool success
  static const warn = Color(0xFFFBBF24); // stop notes, context >70%
  static const danger = Color(0xFFF87171); // errors, failures
  static const offline = Color(0xFF64748B); // idle dot
  static const thinking = Color(0xFFA78BFA); // thinking meta
  static const tool = Color(0xFF2DD4BF); // tool meta
  static const thinkingBg = Color(0x1FA78BFA); // thinking container fill (12%)
  static const codeBg = Color(0xF20A1020); // inset code / tool-result surface

  // ---- lines:每条线只做一件事 ----
  static const hairline = Color(0x14FFFFFF); // 分隔线、输入卡边缘(8% 白)
  static const stroke = Color(0x1FFFFFFF); // 选中态描边、进度轨(12% 白)
  static const fillSubtle = Color(0x0FFFFFFF); // 无边框 chip / 卡片的底色(6% 白)
  static const fillHover = Color(0x1AFFFFFF); // chip hover / 按下(10% 白)

  // ---- type scale:五种角色,层级差要够大 ----
  static const fsMicro = 11.0; // 时间戳、计数、provider 名
  static const fsLabel = 12.5; // chips、折叠条、时间线行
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
  static const rCard = 12.0; // tool card, dialog
  static const rBubble = 16.0; // chat bubbles, list rows
  static const rChip = 20.0; // chips(高度 ≤40 时呈胶囊)
  static const rPanel = 18.0; // panels, bottom-sheet top
  static const rSheet = 24.0; // input card, bottom sheet

  // ---- elevation:两级阴影,不再各自调参 ----
  static const shadowLift = [
    BoxShadow(
      color: Color(0x40000000),
      blurRadius: 24,
      offset: Offset(0, 8),
    ), // 输入卡、悬浮胶囊
  ];
  static const shadowBrand = [
    BoxShadow(
      color: Color(0x33564FE8),
      blurRadius: 14,
      offset: Offset(0, 4),
    ), // 用户气泡、发送键的品牌光晕
  ];

  // ---- motion:按动作选参数 ----
  static const durFast = Duration(milliseconds: 150); // 按下、选中
  static const durBase = Duration(milliseconds: 220); // 展开、折叠、chip 切换
  static const durSlow = Duration(milliseconds: 320); // 面板、弹层内容
  static const curve = Curves.easeOutCubic;
  static const curveSpring = Curves.easeOutBack; // 只用于小物件的过冲
}
