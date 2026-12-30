import 'dart:io';

import 'package:get/get.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:path/path.dart' as p;

/// Keep Windows Task Scheduler trigger aligned with [scheduleTimeLocal].
class WindowsDailyAutoDownloadTaskSync {
  static const String taskName = 'JHenTaiDailyAutoDownload';

  /// Scheduled task should always launch the stable fixed entry exe so self-update's
  /// `current.json` pointer dispatches to the active version instead of pinning to an
  /// old `versions\<old>\\jhentai.exe` that will run stale code after upgrades.
  static String resolveTaskExePath() {
    final String exe = Platform.resolvedExecutable;
    try {
      final String root = p.dirname(p.dirname(p.dirname(exe)));
      final String entry = p.normalize(p.join(root, 'entry', 'jhentai.exe'));
      if (File(entry).existsSync()) {
        return entry;
      }
    } catch (_) {}
    return exe;
  }

  /// Register/update daily task to run current exe with CLI flags at [hhmm] (HH:mm).
  /// Returns null on success, or an error message.
  static Future<String?> syncScheduleTime(String hhmm) async {
    if (!GetPlatform.isWindows) {
      return null;
    }

    final parts = hhmm.split(':');
    if (parts.length != 2) {
      return 'invalid time: $hhmm';
    }
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null || hour < 0 || hour > 23 || minute < 0 || minute > 59) {
      return 'invalid time: $hhmm';
    }

    final exe = resolveTaskExePath();
    // PowerShell single-quoted path; escape embedded single quotes.
    final exePs = exe.replaceAll("'", "''");
    final timePs = hhmm.replaceAll("'", "''");

    final script = '''
\$ErrorActionPreference = 'Stop'
\$taskName = '$taskName'
\$exe = '$exePs'
\$time = '$timePs'
\$action = New-ScheduledTaskAction -Execute \$exe -Argument '--daily-auto-download --force'
\$trigger = New-ScheduledTaskTrigger -Daily -At \$time
\$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 12)
Register-ScheduledTask -TaskName \$taskName -Action \$action -Trigger \$trigger -Settings \$settings -Force | Out-Null
Write-Output "OK \$taskName at \$time -> \$exe"
''';

    try {
      final result = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', script],
        runInShell: false,
      );
      final out = '${result.stdout}\n${result.stderr}'.trim();
      if (result.exitCode != 0) {
        log.error('Windows daily task sync failed: $out');
        return out.isEmpty ? 'exit ${result.exitCode}' : out;
      }
      log.info('Windows daily task synced: $out');
      return null;
    } catch (e, stack) {
      log.error('Windows daily task sync exception', e, stack);
      return e.toString();
    }
  }

  /// Remove the Windows scheduled task when daily auto download is disabled.
  /// Returns null on success (including task already absent), or an error message.
  static Future<String?> removeScheduleTime() async {
    if (!GetPlatform.isWindows) {
      return null;
    }

    final script = '''
\$ErrorActionPreference = 'Stop'
\$taskName = '$taskName'
\$task = Get-ScheduledTask -TaskName \$taskName -ErrorAction SilentlyContinue
if (\$null -ne \$task) {
  Unregister-ScheduledTask -TaskName \$taskName -Confirm:\$false
  Write-Output "OK \$taskName removed"
} else {
  Write-Output "OK \$taskName absent"
}
''';

    try {
      final result = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', script],
        runInShell: false,
      );
      final out = '${result.stdout}\n${result.stderr}'.trim();
      if (result.exitCode != 0) {
        log.error('Windows daily task remove failed: $out');
        return out.isEmpty ? 'exit ${result.exitCode}' : out;
      }
      log.info('Windows daily task remove check: $out');
      return null;
    } catch (e, stack) {
      log.error('Windows daily task remove exception', e, stack);
      return e.toString();
    }
  }
}
