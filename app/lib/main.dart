import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'widgets/chat_screen.dart';

void main() {
  // Android 状态栏融入深色背景
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Color(0xFF0E1730),
    statusBarIconBrightness: Brightness.light,
  ));
  runApp(const PiBuddyApp());
}

class PiBuddyApp extends StatelessWidget {
  const PiBuddyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PiBuddy',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0A0F1E),
        colorScheme: const ColorScheme(
          brightness: Brightness.dark,
          primary: Color(0xFF22D3EE), onPrimary: Color(0xFF06202B),
          secondary: Color(0xFF8B5CF6), onSecondary: Colors.white,
          tertiary: Color(0xFF7DD3FC),
          surface: Color(0xFF131A2C), onSurface: Color(0xFFE6EAF6),
          surfaceContainerLowest: Color(0xFF0E1424),
          surfaceContainerLow: Color(0xFF141B30),
          surfaceContainer: Color(0xFF1A2238),
          surfaceContainerHigh: Color(0xFF202A44),
          surfaceContainerHighest: Color(0xFF252F4B),
          onSurfaceVariant: Color(0xFFA5B1CC),
          outlineVariant: Color(0xFF2C3A5C),
          error: Color(0xFFF87171), onError: Color(0xFF2A0A0A),
        ),
      ),
      home: const ChatScreen(),
    );
  }
}
