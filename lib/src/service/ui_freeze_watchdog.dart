import 'dart:async';
import 'dart:io';
import 'dart:isolate';

/// 前端无响应看门狗：在独立 isolate 里按固定节奏 ping 主 isolate，
/// 主 isolate 阻塞超过阈值时把起止时间、持续时长同步写入
/// `<visibleDir>/logs/ui_freeze.log`。
///
/// Flutter 窗口出现鼠标转圈、关闭按钮变红是 Windows 判定窗口 5 秒没有响应
/// 消息循环；主 isolate 被同步任务卡住时，本 isolate 自己的定时器和文件写入
/// 仍然能运行，因此能记录下每一次卡顿。
class UiFreezeWatchdogHandle {
  final Isolate isolate;
  final ReceivePort mainPort;
  final SendPort watchdogPort;

  UiFreezeWatchdogHandle(this.isolate, this.mainPort, this.watchdogPort);

  void stop() {
    watchdogPort.send(<Object?>['stop']);
    mainPort.close();
  }
}

class UiFreezeWatchdog {
  static const Duration defaultStallThreshold = Duration(milliseconds: 1500);
  static const Duration defaultTick = Duration(milliseconds: 500);
  static const Duration windowsNotRespondingThreshold = Duration(seconds: 5);

  static Future<UiFreezeWatchdogHandle?> start({
    required String logDirPath,
    Duration stallThreshold = defaultStallThreshold,
    Duration tick = defaultTick,
  }) async {
    try {
      final ReceivePort mainPort = ReceivePort();
      final Map<String, Object?> args = <String, Object?>{
        'mainSendPort': mainPort.sendPort,
        'logDirPath': logDirPath,
        'stallThresholdMs': stallThreshold.inMilliseconds,
        'tickMs': tick.inMilliseconds,
        'windowsThresholdMs': windowsNotRespondingThreshold.inMilliseconds,
        'pid': pid,
        'startedAt': DateTime.now().toIso8601String(),
      };
      final Isolate isolate = await Isolate.spawn<Map<String, Object?>>(
        _uiFreezeWatchdogMain,
        args,
        debugName: 'jh-ui-freeze-watchdog',
        errorsAreFatal: false,
      );

      final Completer<SendPort> ready = Completer<SendPort>();
      SendPort? watchdogPort;
      mainPort.listen((dynamic message) {
        if (message is List && message.length == 2) {
          if (message[0] == 'ready') {
            final dynamic port = message[1];
            if (port is SendPort) {
              watchdogPort = port;
              if (!ready.isCompleted) {
                ready.complete(port);
              }
            }
            return;
          }
          if (message[0] == 'ping') {
            watchdogPort?.send(<Object?>['pong', message[1]]);
          }
        }
      });
      final SendPort? readyPort = await ready.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => watchdogPort ?? const _NullSendPort(),
      );
      if (readyPort == null || readyPort is _NullSendPort) {
        isolate.kill(priority: Isolate.immediate);
        mainPort.close();
        return null;
      }
      return UiFreezeWatchdogHandle(isolate, mainPort, readyPort);
    } catch (_) {
      return null;
    }
  }
}

class _NullSendPort implements SendPort {
  const _NullSendPort();

  @override
  void send(Object? message) {}
}

void _uiFreezeWatchdogMain(Map<String, Object?> args) {
  final SendPort mainSendPort = args['mainSendPort']! as SendPort;
  final String logDirPath = args['logDirPath']! as String;
  final int thresholdMs = (args['stallThresholdMs'] as int?) ?? 1500;
  final int tickMs = (args['tickMs'] as int?) ?? 500;
  final int windowsThresholdMs = (args['windowsThresholdMs'] as int?) ?? 5000;
  final int processId = (args['pid'] as int?) ?? 0;
  final String startedAt = args['startedAt'] as String? ?? '';

  final ReceivePort port = ReceivePort();
  final SendPort selfSendPort = port.sendPort;
  RandomAccessFile? raf;

  void writeLine(String text) {
    try {
      if (raf == null) {
        final Directory dir = Directory(logDirPath);
        if (!dir.existsSync()) {
          dir.createSync(recursive: true);
        }
        final File file =
            File('$logDirPath${Platform.pathSeparator}ui_freeze.log');
        raf = file.openSync(mode: FileMode.writeOnlyAppend);
      }
      raf!.writeStringSync('${DateTime.now().toIso8601String()} $text\n');
      raf!.flushSync();
    } catch (_) {
      // 写日志失败不能影响看门狗本身
    }
  }

  writeLine(
      'WATCHDOG START pid=$processId threshold=${thresholdMs}ms tick=${tickMs}ms startedAt=$startedAt');
  mainSendPort.send(<Object?>['ready', selfSendPort]);

  int seq = 0;
  bool awaitingPong = false;
  int pendingSeq = -1;
  int pendingSentMono = DateTime.now().millisecondsSinceEpoch;
  int lastPongMono = DateTime.now().millisecondsSinceEpoch;
  String lastPongIso = DateTime.now().toIso8601String();
  bool inStall = false;
  int stallStartMono = lastPongMono;
  String stallStartIso = lastPongIso;
  int lastStillLogMono = 0;

  Timer? tickTimer;
  port.listen((dynamic message) {
    if (message is List && message.length == 1 && message[0] == 'stop') {
      tickTimer?.cancel();
      try {
        raf?.closeSync();
      } catch (_) {}
      raf = null;
      port.close();
      return;
    }
    if (message is! List || message.length != 2 || message[0] != 'pong') {
      return;
    }
    final int nowMono = DateTime.now().millisecondsSinceEpoch;
    final String nowIso = DateTime.now().toIso8601String();
    if (awaitingPong && message[1] == pendingSeq) {
      awaitingPong = false;
    }
    if (inStall) {
      final int duration = nowMono - stallStartMono;
      final bool notResponding = duration >= windowsThresholdMs;
      writeLine(
        'UI STALL END pid=$processId duration=${duration}ms '
        'startedAt=$stallStartIso endedAt=$nowIso'
        '${notResponding ? ' WINDOWS_NOT_RESPONDING=true' : ''}',
      );
      inStall = false;
    }
    lastPongMono = nowMono;
    lastPongIso = nowIso;
  });

  tickTimer = Timer.periodic(Duration(milliseconds: tickMs), (Timer timer) {
    final int nowMono = DateTime.now().millisecondsSinceEpoch;
    if (!awaitingPong) {
      seq++;
      pendingSeq = seq;
      pendingSentMono = nowMono;
      awaitingPong = true;
      mainSendPort.send(<Object?>['ping', seq]);
      return;
    }
    final int waited = nowMono - pendingSentMono;
    if (!inStall && waited >= thresholdMs) {
      inStall = true;
      stallStartMono = lastPongMono;
      stallStartIso = lastPongIso;
      lastStillLogMono = nowMono;
      writeLine(
        'UI STALL START pid=$processId noHeartbeatSince=$lastPongIso '
        'detectedAt=${DateTime.now().toIso8601String()} waited=${nowMono - lastPongMono}ms',
      );
    } else if (inStall &&
        nowMono - lastStillLogMono >=
            (windowsThresholdMs > 5000 ? windowsThresholdMs : 5000)) {
      lastStillLogMono = nowMono;
      writeLine(
        'UI STALL STILL pid=$processId duration=${nowMono - stallStartMono}ms '
        'startedAt=$stallStartIso checkedAt=${DateTime.now().toIso8601String()}',
      );
    }
  });
}
