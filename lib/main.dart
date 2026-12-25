import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import 'screens/connect_screen.dart';
import 'screens/desktop_shell.dart';
import 'screens/main_shell.dart';
import 'services/tray_service.dart';
import 'state/app_state.dart';
import 'theme/app_theme.dart';

String? parseMediaRootArg(List<String> args) {
  String? result;
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a.startsWith('--media-root=')) {
      final v = a.substring('--media-root='.length).trim();
      if (v.isNotEmpty) result = v;
    } else if (a == '--media-root' && i + 1 < args.length) {
      final v = args[i + 1].trim();
      if (v.isNotEmpty) result = v;
    }
  }
  return result;
}

int? parseLanPortArg(List<String> args) {
  int? result;
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    String? raw;
    if (a.startsWith('--lan-port=')) {
      raw = a.substring('--lan-port='.length).trim();
    } else if (a == '--lan-port' && i + 1 < args.length) {
      raw = args[i + 1].trim();
    }
    if (raw == null || raw.isEmpty) continue;
    final port = int.tryParse(raw);
    if (port != null && port >= 1024 && port <= 65534) result = port;
  }
  return result;
}

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final initialMediaRoot = parseMediaRootArg(args);
  final initialLanPort = parseLanPortArg(args);
  runApp(
    ChangeNotifierProvider(
      create: (_) {
        final state = AppState();
        state.init(
          initialMediaRoot: initialMediaRoot,
          initialLanPort: initialLanPort,
        );
        TrayService.attach(state);
        return state;
      },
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
                    Text(
                      '正在初始化 AV Pocket…',
                      style: TextStyle(color: AppColors.muted),
                    ),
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
