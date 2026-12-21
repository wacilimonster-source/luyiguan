import 'dart:convert';
import 'dart:io';

import 'package:av_pocket/services/system_channel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Native-channel smoke test for the Windows self-update helper launcher.
/// Run manually on Windows with:
/// `flutter test integration_test/windows_updater_probe_test.dart -d windows`
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Windows reports its real version and launches the hidden helper',
    (tester) async {
      if (!Platform.isWindows) return;
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));

      final version = await SystemChannel.getAppVersion();
      expect(version.versionName, '1.1.5');
      expect(version.versionCode, 7);

      final dir = await Directory.systemTemp.createTemp('avp_native_helper_');
      try {
        final marker = File(
          '${dir.path}${Platform.pathSeparator}helper_ran.txt',
        );
        final script = File(
          '${dir.path}${Platform.pathSeparator}probe helper.ps1',
        );
        final content =
            "Set-Content -LiteralPath '${marker.path.replaceAll("'", "''")}' "
            "-Value 'native-helper-ok' -Encoding UTF8\r\n";
        await script.writeAsBytes([
          0xef,
          0xbb,
          0xbf,
          ...utf8.encode(content),
        ], flush: true);
        final launched = await SystemChannel.launchWindowsUpdateHelper(
          script.path,
        );
        expect(launched, isTrue);
        for (var i = 0; i < 40 && !await marker.exists(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(await marker.exists(), isTrue);
        expect(await marker.readAsString(), contains('native-helper-ok'));
      } finally {
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    },
  );
}
