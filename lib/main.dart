import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import 'screens/connect_screen.dart';
import 'screens/desktop_shell.dart';
import 'screens/main_shell.dart';
import 'state/app_state.dart';
import 'theme/app_theme.dart';

String? _parseMediaRootArg(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a.startsWith('--media-root=')) {
      final v = a.substring('--media-root='.length).trim();
      if (v.isNotEmpty) return v;
    } else if (a == '--media-root' && i + 1 < args.length) {
      final v = args[i + 1].trim();
      if (v.isNotEmpty) return v;
    }
  }
  return null;
}

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final initialMediaRoot = _parseMediaRootArg(args);
  runApp(
    ChangeNotifierProvider(
      create: (_) => AppState()..init(initialMediaRoot: initialMediaRoot),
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
