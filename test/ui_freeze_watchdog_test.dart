import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/ui_freeze_watchdog.dart';

void main() {
  test('writes stall start/end when main isolate is blocked', () async {
    final Directory dir =
        Directory.systemTemp.createTempSync('jh_watchdog_test_');
    final UiFreezeWatchdogHandle? handle = await UiFreezeWatchdog.start(
      logDirPath: dir.path,
      stallThreshold: const Duration(milliseconds: 250),
      tick: const Duration(milliseconds: 50),
    );
    expect(handle, isNotNull);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      sleep(const Duration(milliseconds: 900));
      await Future<void>.delayed(const Duration(milliseconds: 300));

      final File logFile =
          File('${dir.path}${Platform.pathSeparator}ui_freeze.log');
      expect(logFile.existsSync(), isTrue);
      final String content = logFile.readAsStringSync();
      expect(content, contains('WATCHDOG START'));
      expect(content, contains('UI STALL START'));
      expect(content, contains('UI STALL END'));
    } finally {
      handle?.stop();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      try {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      } catch (_) {
        // 测试临时目录清理失败不影响结果
      }
    }
  });
}
