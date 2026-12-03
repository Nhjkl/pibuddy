import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'chat_controller.dart' show ChatController;
import 'error_log.dart';
import 'tokens.dart';
import 'widgets/chat_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Android 状态栏融入深色背景
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Color(0xFF0E1730),
      statusBarIconBrightness: Brightness.light,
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
  runApp(const PiBuddyApp());
}

/// 深蓝底 + 青色动作色的全局主题。表面五级、文字三级、线两级全部来自
/// T.* 与 ColorScheme,组件不自己配色。
ThemeData buildTheme() {
  const ink = Color(0xFFE6EAF6);
  const inkMuted = Color(0xFFA5B1CC);
  const inkFaint = Color(0xFF7484A8);
  const cs = ColorScheme(
    brightness: Brightness.dark,
    primary: T.accent,
    onPrimary: Color(0xFF06202B),
    primaryContainer: Color(0x2422D3EE),
    onPrimaryContainer: T.accent,
    secondary: T.violet,
    onSecondary: Colors.white,
    secondaryContainer: Color(0x248B5CF6),
    onSecondaryContainer: T.accentPurpleLight,
    tertiary: Color(0xFF7DD3FC),
    surface: Color(0xFF161E38),
    onSurface: ink,
    onSurfaceVariant: inkMuted,
    surfaceContainerLowest: Color(0xFF0A0F1E),
    surfaceContainerLow: Color(0xFF111830),
    surfaceContainer: Color(0xFF161E38),
    surfaceContainerHigh: Color(0xFF1D2743),
    surfaceContainerHighest: Color(0xFF242F50),
    outline: Color(0x33FFFFFF),
    outlineVariant: Color(0x1FFFFFFF),
    error: T.danger,
    onError: Color(0xFF2A0A0A),
    errorContainer: Color(0x26F87171),
    onErrorContainer: T.danger,
    surfaceTint: Colors.transparent,
    shadow: Color(0x66000000),
    scrim: Color(0x99000000),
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
    borderSide: const BorderSide(color: T.hairline),
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: cs,
    scaffoldBackgroundColor: const Color(0xFF0A0F1E),
    canvasColor: cs.surfaceContainerLow,
    splashFactory: InkRipple.splashFactory,
    splashColor: const Color(0x14FFFFFF),
    highlightColor: const Color(0x0FFFFFFF),
    hoverColor: const Color(0x0FFFFFFF),
    textTheme: text(cs),
    iconTheme: const IconThemeData(color: inkMuted, size: 22),
    dividerTheme: const DividerThemeData(
      color: T.hairline,
      thickness: 1,
      space: 1,
    ),
    visualDensity: VisualDensity.standard,
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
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
        highlightColor: const Color(0x14FFFFFF),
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
        side: const BorderSide(color: T.stroke),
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
      backgroundColor: const Color(0xFF273252),
      contentTextStyle: const TextStyle(
        fontSize: 13.5,
        color: ink,
        height: 1.3,
      ),
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(T.rCard),
      ),
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 124), // 浮在输入卡上方
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF111830),
      modalBackgroundColor: Color(0xFF111830),
      surfaceTintColor: Colors.transparent,
      dragHandleColor: Color(0x47FFFFFF),
      dragHandleSize: Size(32, 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(T.rSheet)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: cs.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(T.rPanel),
      ),
      titleTextStyle: const TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
      contentTextStyle: const TextStyle(
        fontSize: T.fsBody,
        color: inkMuted,
        height: 1.45,
      ),
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: inkMuted,
      textColor: ink,
      titleTextStyle: TextStyle(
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
      fillColor: T.fillSubtle,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      hintStyle: const TextStyle(fontSize: T.fsBody, color: inkFaint),
      border: rField,
      enabledBorder: rField,
      focusedBorder: rField.copyWith(
        borderSide: const BorderSide(color: T.accent, width: 1.4),
      ),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: T.accent,
      selectionColor: Color(0x4022D3EE),
      selectionHandleColor: T.accent,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: T.accent,
      linearTrackColor: Color(0x1FFFFFFF),
      circularTrackColor: Color(0x1FFFFFFF),
      strokeWidth: 2,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: const Color(0xE61D2743),
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: const TextStyle(fontSize: T.fsLabel, color: ink),
      waitDuration: const Duration(milliseconds: 400),
    ),
    checkboxTheme: CheckboxThemeData(
      side: const BorderSide(color: Color(0x47FFFFFF), width: 1.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? cs.primary : inkFaint,
      ),
    ),
    bottomNavigationBarTheme: const BottomNavigationBarThemeData(
      backgroundColor: Color(0xFF111830),
    ),
  );
}

class PiBuddyApp extends StatelessWidget {
  const PiBuddyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PiBuddy',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const ChatScreen(),
    );
  }
}
