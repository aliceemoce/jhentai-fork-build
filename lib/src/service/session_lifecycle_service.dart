import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import 'jh_service.dart';
import 'log.dart';
import 'path_service.dart';
import 'session_lifecycle_hooks.dart';

SessionLifecycleService sessionLifecycleService = SessionLifecycleService();

/// Persists how each process ended so restarts are not guessed from log tails.
///
/// Files under [PathService.getVisibleDir]:
/// - session_current.json — live session (pid, startedAt, lastHeartbeat, logStem)
/// - session_events.jsonl — one JSON line per start/end with classified reason
/// - external_termination_pending.json — written by automation BEFORE taskkill
/// - session_fatal_error.json — last uncaught Dart/Flutter error in this session
class SessionLifecycleService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String currentFileName = 'session_current.json';
  static const String eventsFileName = 'session_events.jsonl';
  static const String externalKillFileName = 'external_termination_pending.json';
  static const String fatalErrorFileName = 'session_fatal_error.json';

  Timer? _heartbeatTimer;
  String? _logStem;
  bool _exitRecorded = false;

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService, log];

  @override
  Future<void> doInitBean() async {
    SessionLifecycleHooks.onFatal = recordFatalError;
  }

  @override
  Future<void> doAfterBeanReady() async {
    _logStem = DateFormat('yyyy-MM-dd_HH-mm-ss').format(DateTime.now());
    await _finalizePreviousSessionIfNeeded();
    await _startNewSession();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 15), (_) => unawaited(_touchHeartbeat()));
  }

  Directory get _baseDir => pathService.getVisibleDir();

  File get _currentFile => File(p.join(_baseDir.path, currentFileName));
  File get _eventsFile => File(p.join(_baseDir.path, eventsFileName));
  File get _externalKillFile => File(p.join(_baseDir.path, externalKillFileName));
  File get _fatalErrorFile => File(p.join(_baseDir.path, fatalErrorFileName));

  Future<void> recordFatalError(Object error, StackTrace? stack) async {
    try {
      final payload = {
        'at': DateTime.now().toIso8601String(),
        'pid': pid,
        'error': error.toString(),
        'stack': stack?.toString(),
      };
      await _fatalErrorFile.writeAsString(jsonEncode(payload));
      log.error('SessionLifecycle fatal error recorded', error, stack);
    } catch (e, s) {
      log.error('SessionLifecycle recordFatalError failed', e, s);
    }
  }

  /// Call before [exit] or window close.
  Future<void> recordExit(String reason, {String? detail}) async {
    if (_exitRecorded) {
      return;
    }
    _exitRecorded = true;
    await _appendEvent(
      type: 'end',
      reason: reason,
      detail: detail,
      graceful: true,
    );
    try {
      if (await _currentFile.exists()) {
        await _currentFile.delete();
      }
    } catch (_) {}
    log.info('SessionLifecycle exit: $reason${detail != null ? ' ($detail)' : ''}');
  }

  Future<Map<String, dynamic>?> readLastEndedSummary() async {
    if (!await _eventsFile.exists()) {
      return null;
    }
    final lines = await _eventsFile.readAsLines();
    for (int i = lines.length - 1; i >= 0; i--) {
      final line = lines[i].trim();
      if (line.isEmpty) {
        continue;
      }
      try {
        final map = jsonDecode(line) as Map<String, dynamic>;
        if (map['type'] == 'end') {
          return map;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<Map<String, dynamic>> readCurrentSnapshot() async {
    if (!await _currentFile.exists()) {
      return {'running': false};
    }
    try {
      final map = jsonDecode(await _currentFile.readAsString()) as Map<String, dynamic>;
      map['running'] = true;
      return map;
    } catch (e) {
      return {'running': false, 'readError': e.toString()};
    }
  }

  Future<void> _finalizePreviousSessionIfNeeded() async {
    if (!await _currentFile.exists()) {
      return;
    }

    Map<String, dynamic>? previous;
    try {
      previous = jsonDecode(await _currentFile.readAsString()) as Map<String, dynamic>;
    } catch (e, s) {
      log.error('SessionLifecycle corrupt session_current.json', e, s);
      await _appendEvent(type: 'end', reason: 'unknown_abrupt', detail: 'corrupt_session_file', graceful: false);
      await _currentFile.delete();
      return;
    }

    final String reason = await _classifyAbruptEnd(previous);
    final String? detail = await _buildAbruptDetail(previous, reason);
    await _appendEvent(
      type: 'end',
      reason: reason,
      detail: detail,
      graceful: false,
      previous: previous,
    );
    await _currentFile.delete();

    if (await _externalKillFile.exists()) {
      try {
        await _externalKillFile.delete();
      } catch (_) {}
    }
  }

  Future<String> _classifyAbruptEnd(Map<String, dynamic> previous) async {
    final external = await _readExternalKillMarker();
    if (external != null && _markerMatchesPreviousSession(external, previous)) {
      return 'external_kill_marked';
    }

    if (await _fatalErrorFile.exists()) {
      try {
        final fatal = jsonDecode(await _fatalErrorFile.readAsString()) as Map<String, dynamic>;
        final fatalPid = fatal['pid'];
        if (fatalPid == previous['pid']) {
          return 'dart_fatal_error';
        }
      } catch (_) {}
    }

    return 'unknown_abrupt';
  }

  Future<String?> _buildAbruptDetail(Map<String, dynamic> previous, String reason) async {
    if (reason == 'external_kill_marked') {
      final external = await _readExternalKillMarker();
      return external?['source']?.toString();
    }
    if (reason == 'dart_fatal_error' && await _fatalErrorFile.exists()) {
      try {
        final fatal = jsonDecode(await _fatalErrorFile.readAsString()) as Map<String, dynamic>;
        return fatal['error']?.toString();
      } catch (_) {}
    }
    return 'logStem=${previous['logStem']} lastHeartbeat=${previous['lastHeartbeat']}';
  }

  Future<Map<String, dynamic>?> _readExternalKillMarker() async {
    if (!await _externalKillFile.exists()) {
      return null;
    }
    try {
      return jsonDecode(await _externalKillFile.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  bool _markerMatchesPreviousSession(Map<String, dynamic> marker, Map<String, dynamic> previous) {
    final markerAt = DateTime.tryParse(marker['at']?.toString() ?? '');
    final heartbeatAt = DateTime.tryParse(previous['lastHeartbeat']?.toString() ?? '');
    if (markerAt == null || heartbeatAt == null) {
      return true;
    }
    return markerAt.difference(heartbeatAt).inMinutes.abs() <= 5;
  }

  Future<void> _startNewSession() async {
    _exitRecorded = false;
    if (await _fatalErrorFile.exists()) {
      try {
        await _fatalErrorFile.delete();
      } catch (_) {}
    }

    final now = DateTime.now().toIso8601String();
    final payload = {
      'pid': pid,
      'startedAt': now,
      'lastHeartbeat': now,
      'logStem': _logStem,
    };
    await _currentFile.writeAsString(jsonEncode(payload));
    await _appendEvent(type: 'start', reason: 'session_start', detail: _logStem, graceful: true);
    log.info('SessionLifecycle start pid=$pid logStem=$_logStem');
  }

  Future<void> _touchHeartbeat() async {
    if (_exitRecorded || !await _currentFile.exists()) {
      return;
    }
    try {
      final map = jsonDecode(await _currentFile.readAsString()) as Map<String, dynamic>;
      map['lastHeartbeat'] = DateTime.now().toIso8601String();
      await _currentFile.writeAsString(jsonEncode(map));
    } catch (_) {}
  }

  Future<void> _appendEvent({
    required String type,
    required String reason,
    String? detail,
    required bool graceful,
    Map<String, dynamic>? previous,
  }) async {
    final event = {
      'at': DateTime.now().toIso8601String(),
      'type': type,
      'reason': reason,
      if (detail != null) 'detail': detail,
      'graceful': graceful,
      'pid': pid,
      if (_logStem != null) 'logStem': _logStem,
      if (previous != null) 'previousSession': previous,
    };
    await _eventsFile.writeAsString('${jsonEncode(event)}\n', mode: FileMode.append, flush: true);
  }
}
