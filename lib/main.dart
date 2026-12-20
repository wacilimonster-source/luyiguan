import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import 'screens/connect_screen.dart';
import 'screens/desktop_shell.dart';
import 'screens/main_shell.dart';
import 'state/app_state.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(
    ChangeNotifierProvider(
      create: (_) => AppState()..init(),
      child: const AVPocketApp(),
    ),
  );
}

class AVPocketApp extends StatelessWidget {
  const AVPocketApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AV Pocket',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: Consumer<AppState>(
        builder: (context, state, _) {
          if (!state.initialized) {
            return const Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 14),
                    Text('正在初始化 AV Pocket…', style: TextStyle(color: AppColors.muted)),
                  ],
                ),
              ),
            );
          }
          if (Platform.isWindows) {
            return const DesktopShell();
          }
          if (state.activeProfile == null) {
            return const ConnectScreen();
          }
          return const MainShell();
        },
      ),
    );
  }
}
