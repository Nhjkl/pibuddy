import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_controller.dart' show ChatController;
import 'error_log.dart';
import 'notify.dart';
import 'tokens.dart';
import 'util.dart';
import 'widgets/chat_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 状态栏透明融入页面底色渐变;图标明暗随主题(AppBar 主题里再按亮度设一次)
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
    ),
  );
  if (!ChatController.demo) {
    // 全局兜底:未捕获异常进持久化错误日志(设置页可查),不再静默丢失
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      ErrorLog.add('Flutter: ${details.exception}');
    };
    WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
      ErrorLog.add('Uncaught: $error');
      return true;
    };
  }
  // 外观模式先于首帧读出,避免深浅闪一下;震动开关一并读出
  try {
    final p = await SharedPreferences.getInstance();
    appThemeMode.value = parseThemeMode(p.getString('themeMode'));
    Haptics.enabled = p.getString('haptics') != 'off';
  } catch (_) {}
  await Notifier.init(); // 决策卡后台通知(Android only,失败静默);须先于首帧拿到冷启动 payload
  runApp(const PiBuddyApp());
}

/// 全局主题:表面五级、文字三级、线两级全部来自 ColorScheme 与 Palette,
/// 组件不自己配色。深浅各一份,仅数值不同。
ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final p = Palette.of(brightness);
  final ink = dark ? const Color(0xFFE6EAF6) : const Color(0xFF0F172A);
  final inkMuted = dark ? const Color(0xFFA5B1CC) : const Color(0xFF475569);
  // 浅色 hint/未选中态从 2.6:1 提到 4.8:1;深色不动
  final inkFaint = dark ? const Color(0xFF7484A8) : const Color(0xFF64748B);
  final cs = ColorScheme(
    brightness: brightness,
    primary: p.accent,
    onPrimary: dark ? const Color(0xFF06202B) : Colors.white,
    primaryContainer: dark ? const Color(0x2422D3EE) : const Color(0xFFCFFAFE),
    onPrimaryContainer: dark ? p.accent : const Color(0xFF164E63),
    secondary: p.violet,
    onSecondary: Colors.white,
    secondaryContainer: dark
        ? const Color(0x248B5CF6)
        : const Color(0xFFEDE9FE),
    onSecondaryContainer: dark ? p.accentPurpleLight : const Color(0xFF4C1D95),
    tertiary: dark ? const Color(0xFF7DD3FC) : const Color(0xFF0284C7),
    surface: dark ? const Color(0xFF161E38) : Colors.white,
    onSurface: ink,
    onSurfaceVariant: inkMuted,
    surfaceContainerLowest: dark ? const Color(0xFF0A0F1E) : Colors.white,
    surfaceContainerLow: dark
        ? const Color(0xFF111830)
        : const Color(0xFFF8FAFC),
    surfaceContainer: dark ? const Color(0xFF161E38) : const Color(0xFFF1F5F9),
    surfaceContainerHigh: dark
        ? const Color(0xFF1D2743)
        : const Color(0xFFE9EEF6),
    surfaceContainerHighest: dark
        ? const Color(0xFF242F50)
        : const Color(0xFFDDE4F0),
    outline: dark ? const Color(0x33FFFFFF) : const Color(0x33000000),
    outlineVariant: p.hairline,
    error: p.danger,
    onError: dark ? const Color(0xFF2A0A0A) : Colors.white,
    errorContainer: dark ? const Color(0x26F87171) : const Color(0xFFFEE2E2),
    onErrorContainer: dark ? p.danger : const Color(0xFF7F1D1D),
    surfaceTint: Colors.transparent,
    shadow: Color(dark ? 0x66000000 : 0x33000000),
    scrim: const Color(0x99000000),
  );

  TextTheme text(ColorScheme c) => const TextTheme()
      .copyWith(
        displaySmall: const TextStyle(
          fontSize: T.fsTitle,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
          height: 1.2,
        ),
        titleLarge: const TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
          height: 1.3,
        ),
        titleMedium: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
          height: 1.3,
        ),
        titleSmall: const TextStyle(
          fontSize: T.fsBody,
          fontWeight: FontWeight.w600,
          height: 1.3,
        ),
        bodyLarge: const TextStyle(
          fontSize: T.fsRead,
          fontWeight: FontWeight.w400,
          height: T.lhRead,
        ),
        bodyMedium: const TextStyle(
          fontSize: T.fsBody,
          fontWeight: FontWeight.w400,
          height: 1.45,
        ),
        bodySmall: const TextStyle(
          fontSize: T.fsLabel,
          fontWeight: FontWeight.w400,
          height: 1.4,
        ),
        labelLarge: const TextStyle(
          fontSize: T.fsBody,
          fontWeight: FontWeight.w600,
          height: 1.2,
        ),
        labelMedium: const TextStyle(
          fontSize: T.fsLabel,
          fontWeight: FontWeight.w500,
          height: 1.2,
        ),
        labelSmall: const TextStyle(
          fontSize: T.fsMicro,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.3,
          height: 1.2,
        ),
      )
      .apply(
        bodyColor: c.onSurface,
        displayColor: c.onSurface,
        decorationColor: c.primary,
      );

  final rBubble = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(T.rBubble),
  );
  final rField = OutlineInputBorder(
    borderRadius: BorderRadius.circular(T.rBubble),
    borderSide: BorderSide(color: p.hairline),
  );
  final overlay = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: dark
        ? Brightness.light
        : Brightness.dark,
  );
  final snackBarText = TextStyle(
    fontSize: 13.5,
    color: dark ? ink : Colors.white,
    height: 1.3,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: cs,
    scaffoldBackgroundColor: p.bgGradient.colors.last,
    canvasColor: cs.surfaceContainerLow,
    splashFactory: InkRipple.splashFactory,
    splashColor: Color(dark ? 0x14FFFFFF : 0x14000000),
    highlightColor: Color(dark ? 0x0FFFFFFF : 0x0F000000),
    hoverColor: Color(dark ? 0x0FFFFFFF : 0x0F000000),
    textTheme: text(cs),
    iconTheme: IconThemeData(color: inkMuted, size: 22),
    dividerTheme: DividerThemeData(color: p.hairline, thickness: 1, space: 1),
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      systemOverlayStyle: overlay,
      iconTheme: IconThemeData(color: inkMuted, size: 22),
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
        color: ink,
      ),
      titleSpacing: 16,
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: inkMuted,
        highlightColor: Color(dark ? 0x14FFFFFF : 0x14000000),
        minimumSize: const Size(40, 40),
        iconSize: 22,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: cs.primary,
        textStyle: const TextStyle(
          fontSize: T.fsLabel,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: cs.primary,
        foregroundColor: cs.onPrimary,
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        shape: rBubble,
        textStyle: const TextStyle(
          fontSize: T.fsRead,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
        elevation: 0,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: cs.onSurface,
        side: BorderSide(color: p.stroke),
        minimumSize: const Size(0, 44),
        shape: rBubble,
        textStyle: const TextStyle(
          fontSize: T.fsBody,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF273252) : const Color(0xFF1E293B),
      contentTextStyle: snackBarText,
      actionTextColor: cs.primary,
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(T.rCard),
      ),
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 124), // 浮在输入卡上方
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: cs.surfaceContainerLow,
      modalBackgroundColor: dark ? const Color(0xFF111830) : Colors.white,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: Color(dark ? 0x47FFFFFF : 0x33000000),
      dragHandleSize: const Size(32, 4),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(T.rSheet)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dark ? cs.surfaceContainerHigh : Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(T.rPanel),
      ),
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
      contentTextStyle: TextStyle(
        fontSize: T.fsBody,
        color: inkMuted,
        height: 1.45,
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: inkMuted,
      textColor: ink,
      titleTextStyle: const TextStyle(
        fontSize: T.fsBody,
        fontWeight: FontWeight.w500,
        height: 1.3,
      ),
      subtitleTextStyle: TextStyle(
        fontSize: 11.5,
        color: inkMuted,
        height: 1.35,
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: p.fillSubtle,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      // hint 属信息性文字:两套主题都用 inkMuted 保证 ≥4.5:1
      hintStyle: TextStyle(fontSize: T.fsBody, color: inkMuted),
      labelStyle: TextStyle(fontSize: T.fsBody, color: inkMuted),
      floatingLabelStyle: TextStyle(fontSize: T.fsLabel, color: cs.primary),
      border: rField,
      enabledBorder: rField,
      focusedBorder: rField.copyWith(
        borderSide: BorderSide(color: p.accent, width: 1.4),
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.accent,
      selectionColor: p.accent.withValues(alpha: 0.25),
      selectionHandleColor: p.accent,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: p.accent,
      linearTrackColor: p.stroke,
      circularTrackColor: p.stroke,
      strokeWidth: 2,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: Color(dark ? 0xE61D2743 : 0xE61E293B),
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: TextStyle(fontSize: T.fsLabel, color: Colors.white),
      waitDuration: const Duration(milliseconds: 400),
    ),
    checkboxTheme: CheckboxThemeData(
      side: BorderSide(
        color: Color(dark ? 0x47FFFFFF : 0x66000000),
        width: 1.5,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? cs.primary : inkFaint,
      ),
    ),
    bottomNavigationBarTheme: BottomNavigationBarThemeData(
      backgroundColor: cs.surfaceContainerLow,
    ),
    extensions: [p],
  );
}

class PiBuddyApp extends StatelessWidget {
  const PiBuddyApp({super.key});

  // 主题对象只在启动时各建一次;切换外观只是换 MaterialApp 的 themeMode
  static final light = buildTheme(Brightness.light);
  static final dark = buildTheme(Brightness.dark);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: appThemeMode,
      builder: (_, mode, _) => MaterialApp(
        title: 'PiBuddy',
        debugShowCheckedModeBanner: false,
        theme: light,
        darkTheme: dark,
        themeMode: mode,
        // 外观切换不做渐变:渐变中途(亮度刚翻转那帧)重建的子树会烘进插值色,
        // 且 200ms 内每帧都要重烘全部可见气泡(markdown 重解析);直接瞬切
        themeAnimationDuration: Duration.zero,
        // 系统文案(选词菜单/日期/对话框按钮)全中文
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('zh')],
        locale: const Locale('zh'),
        // 无障碍:超大系统字体钳到 1.4×,避免固定高度布局崩坏
        builder: (ctx, child) => MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.4,
          child: child!,
        ),
        home: const ChatScreen(),
      ),
    );
  }
}
