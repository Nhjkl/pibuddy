import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';

import 'chat_controller.dart' show ChatController;
import 'deeplink.dart';
import 'error_log.dart';
import 'notify.dart';
import 'skill_prefs.dart';
import 'tokens.dart';
import 'util.dart';
import 'widget_sync.dart';
import 'widgets/chat_screen.dart';
import 'store.dart';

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
    // 全局兜底:未捕获异常进持久化错误日志(设置页可查)
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      ErrorLog.add('Flutter: ${details.exception}');
    };
    WidgetsBinding.instance.platformDispatcher.onError = (error, stack) {
      ErrorLog.add('Uncaught: $error');
      return true;
    };
  }
  // 外观模式与配色先于首帧读出,避免深浅/色系闪一下;震动开关一并读出
  try {
    final p = Store.instance;
    appThemeMode.value = parseThemeMode(await p.getString(K.themeMode));
    appColorTheme.value = parseColorTheme(await p.getString(K.colorTheme));
    Haptics.enabled = await p.getString(K.haptics) != 'off';
    await SkillPrefs.instance.load();
  } catch (_) {}
  WidgetSync.syncTheme(
    colorTheme: appColorTheme.value,
    themeMode: appThemeMode.value,
  );
  await Notifier.init(); // 决策卡后台通知(Android only,失败静默);须先于首帧拿到冷启动 payload
  await Deeplinker.init(); // 外部派活入口(pibuddy:// 链接/分享面板,Android only,失败静默);同上先拿到冷启动 intent
  runApp(const PiBuddyApp());
}

/// 全局主题:表面五级、文字三级、线两级全部来自 ColorScheme 与 Palette,
/// 组件不自己配色。四套配色 × 深浅共八份,仅数值不同。
ThemeData buildTheme(
  Brightness brightness, [
  AppColorTheme colorTheme = AppColorTheme.deepSpace,
]) {
  final dark = brightness == Brightness.dark;
  final p = Palette.of(brightness, colorTheme);
  final s = SchemeTones.of(brightness, colorTheme);
  final cs = ColorScheme(
    brightness: brightness,
    primary: p.accent,
    onPrimary: s.onPrimary,
    primaryContainer: s.primaryContainer,
    onPrimaryContainer: s.onPrimaryContainer,
    secondary: p.violet,
    onSecondary: Colors.white,
    secondaryContainer: s.secondaryContainer,
    onSecondaryContainer: s.onSecondaryContainer,
    tertiary: s.tertiary,
    surface: s.surface,
    onSurface: s.ink,
    onSurfaceVariant: s.inkMuted,
    surfaceContainerLowest: s.surfaceContainerLowest,
    surfaceContainerLow: s.surfaceContainerLow,
    surfaceContainer: s.surfaceContainer,
    surfaceContainerHigh: s.surfaceContainerHigh,
    surfaceContainerHighest: s.surfaceContainerHighest,
    outline: s.outline,
    outlineVariant: p.hairline,
    error: p.danger,
    onError: s.onError,
    errorContainer: s.errorContainer,
    onErrorContainer: s.onErrorContainer,
    surfaceTint: Colors.transparent,
    shadow: s.shadow,
    scrim: s.scrim,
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
  final snackBarText = TextStyle(fontSize: 13.5, color: s.onBrand, height: 1.3);

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: cs,
    scaffoldBackgroundColor: p.bgGradient.colors.last,
    canvasColor: cs.surfaceContainerLow,
    splashFactory: InkRipple.splashFactory,
    splashColor: s.splash,
    highlightColor: s.highlight,
    hoverColor: s.highlight,
    textTheme: text(cs),
    iconTheme: IconThemeData(color: s.inkMuted, size: 22),
    dividerTheme: DividerThemeData(color: p.hairline, thickness: 1, space: 1),
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: s.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      systemOverlayStyle: overlay,
      iconTheme: IconThemeData(color: s.inkMuted, size: 22),
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
        color: s.ink,
      ),
      titleSpacing: 16,
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: s.inkMuted,
        highlightColor: s.splash,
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
      backgroundColor: s.sheetBg,
      contentTextStyle: snackBarText,
      actionTextColor: s.snackbarAction,
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(T.rCard),
      ),
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 124), // 浮在输入卡上方
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: cs.surfaceContainerLow,
      modalBackgroundColor: dark ? s.surfaceContainerLow : s.surface,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: s.dragHandle,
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
        color: s.ink,
      ),
      contentTextStyle: TextStyle(
        fontSize: T.fsBody,
        color: s.inkMuted,
        height: 1.45,
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: s.inkMuted,
      textColor: s.ink,
      titleTextStyle: const TextStyle(
        fontSize: T.fsBody,
        fontWeight: FontWeight.w500,
        height: 1.3,
      ),
      subtitleTextStyle: TextStyle(
        fontSize: 11.5,
        color: s.inkMuted,
        height: 1.35,
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: p.fillSubtle,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      // hint 属信息性文字:两套主题都用 s.inkMuted 保证 ≥4.5:1
      hintStyle: TextStyle(fontSize: T.fsBody, color: s.inkMuted),
      labelStyle: TextStyle(fontSize: T.fsBody, color: s.inkMuted),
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
        color: s.snackbarBg,
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: TextStyle(fontSize: T.fsLabel, color: Colors.white),
      waitDuration: const Duration(milliseconds: 400),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (st) => st.contains(WidgetState.selected) ? cs.primary : s.inkFaint,
      ),
    ),
    extensions: [p],
  );
}

class PiBuddyApp extends StatelessWidget {
  const PiBuddyApp({super.key});

  // 按 (配色主题, 亮度) 懒缓存 ThemeData(最多 8 份),切外观/色系零重复构建
  static final Map<(AppColorTheme, Brightness), ThemeData> _cache = {};
  static final Listenable _appearance = Listenable.merge([
    appThemeMode,
    appColorTheme,
  ]);

  static ThemeData themeFor(AppColorTheme colorTheme, Brightness brightness) =>
      _cache.putIfAbsent(
        (colorTheme, brightness),
        () => buildTheme(brightness, colorTheme),
      );

  static ThemeData get light =>
      themeFor(AppColorTheme.deepSpace, Brightness.light);
  static ThemeData get dark =>
      themeFor(AppColorTheme.deepSpace, Brightness.dark);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _appearance,
      builder: (_, _) {
        final colorTheme = appColorTheme.value;
        final mode = appThemeMode.value;
        return MaterialApp(
          title: 'PiBuddy',
          debugShowCheckedModeBanner: false,
          theme: themeFor(colorTheme, Brightness.light),
          darkTheme: themeFor(colorTheme, Brightness.dark),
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
        );
      },
    );
  }
}
