import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as path;

import '../exception/upload_exception.dart';
import 'jh_service.dart';
import 'session_lifecycle_hooks.dart';
import '../utils/byte_util.dart';

bool _isNonFatalImageLoadError(Object error) {
  final String msg = error.toString();
  if (!msg.contains('Failed to load')) {
    return false;
  }
  // extended_image / 解码失败常见：Bad state: Failed to load .（无后缀、空 path）
  if (msg.contains('Bad state: Failed to load')) {
    return true;
  }
  return msg.contains('http://') ||
      msg.contains('https://') ||
      msg.contains('.webp') ||
      msg.contains('.jpg') ||
      msg.contains('.jpeg') ||
      msg.contains('.png') ||
      msg.contains('.gif');
}

LogService log = LogService();

class LogService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  String? logDirPath;

  Logger? _consoleLogger;
  Logger? _verboseFileLogger;
  Logger? _warningFileLogger;
  Logger? _downloadFileLogger;

  LogPrinter devPrinter = PrettyPrinter(stackTraceBeginIndex: 0, methodCount: 6, levelEmojis: {Level.trace: '✔ '});
  LogPrinter prodPrinterWithBox = PrettyPrinter(stackTraceBeginIndex: 0, methodCount: 6, colors: false, printTime: true, levelEmojis: {Level.trace: '✔ '});
  LogPrinter prodPrinterWithoutBox =
      PrettyPrinter(stackTraceBeginIndex: 0, methodCount: 6, colors: false, noBoxingByDefault: true, levelEmojis: {Level.trace: '✔ '});

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService];

  @override
  Future<void> doInitBean() async {
    PlatformDispatcher.instance.onError = (error, stack) {
      if (error is NotUploadException) {
        return true;
      }

      if (_isNonFatalImageLoadError(error)) {
        log.warning('Image load failed (non-fatal)', error);
        return true;
      }

      log.error('Global Error', error, stack);
      SessionLifecycleHooks.onFatal?.call(error, stack);
      return false;
    };

    FlutterError.onError = (FlutterErrorDetails details) {
      if (details.exception is NotUploadException) {
        return;
      }

      if (_isNonFatalImageLoadError(details.exception)) {
        log.warning('Image load failed (non-fatal)', details.exception);
        return;
      }

      log.error('Global Error', details.exception, details.stack);
      SessionLifecycleHooks.onFatal?.call(details.exception, details.stack);
    };
  }

  @override
  Future<void> doAfterBeanReady() async {}

  /// For actions that print params
  void trace(Object msg, [bool withStack = false]) async {
    await _initLogger();
    _consoleLogger?.t(msg, stackTrace: withStack ? null : StackTrace.empty);
    _verboseFileLogger?.t(msg, stackTrace: withStack ? null : StackTrace.empty);
  }

  /// For actions that is invisible to user
  void debug(Object msg, [bool withStack = false]) async {
    await _initLogger();
    _consoleLogger?.d(msg, stackTrace: withStack ? null : StackTrace.empty);
    _verboseFileLogger?.d(msg, stackTrace: withStack ? null : StackTrace.empty);
  }

  /// For actions that is visible to user
  void info(Object msg, [bool withStack = false]) async {
    await _initLogger();
    _consoleLogger?.i(msg, stackTrace: withStack ? null : StackTrace.empty);
    _verboseFileLogger?.i(msg, stackTrace: withStack ? null : StackTrace.empty);
  }

  void warning(Object msg, [Object? error, bool withStack = false]) async {
    await _initLogger();
    _consoleLogger?.w(msg, error: error, stackTrace: withStack ? null : StackTrace.empty);
    _verboseFileLogger?.w(msg, error: error, stackTrace: withStack ? null : StackTrace.empty);
    _warningFileLogger?.w(msg, error: error, stackTrace: withStack ? null : StackTrace.empty);
  }

  void error(Object msg, [Object? error, StackTrace? stackTrace]) async {
    await _initLogger();
    _consoleLogger?.e(msg, error: error, stackTrace: stackTrace);
    _verboseFileLogger?.e(msg, error: error, stackTrace: stackTrace);
    _warningFileLogger?.e(msg, error: error, stackTrace: stackTrace);
  }

  void download(Object msg) async {
    await _initLogger();
    _consoleLogger?.t(msg, stackTrace: StackTrace.empty);
    _downloadFileLogger?.t(msg, stackTrace: StackTrace.empty);
  }

  Future<void> uploadError(dynamic throwable, {dynamic stackTrace, Map<String, dynamic>? extraInfos}) async {
    /// sentry is removed
  }

  Future<String> getSize() async {
    return compute(
      (logDirPath) {
        Directory logDirectory = Directory(logDirPath!);
        return logDirectory.exists().then<int>((exist) {
          if (!exist) {
            return 0;
          }

          return logDirectory.list().fold<int>(0, (previousValue, element) => previousValue += (element as File).lengthSync());
        }).then<String>((totalBytes) => byte2String(totalBytes.toDouble()));
      },
      logDirPath,
    );
  }

  Future<void> clear() async {
    await _verboseFileLogger?.close();
    await _warningFileLogger?.close();
    await _downloadFileLogger?.close();

    _verboseFileLogger = null;
    _warningFileLogger = null;
    _downloadFileLogger = null;

    if (await Directory(logDirPath!).exists()) {
      await Directory(logDirPath!).delete(recursive: true);
    }
  }

  Future<void> _initLogDir() async {
    if (logDirPath != null) {
      return;
    }
    // 先建目录再赋值：并发日志调用会同时进入这里，若先赋值后建目录，
    // 后到的调用会跳过建目录并直接 openSync 日志文件，抛 PathNotFoundException。
    final String dirPath = path.join(pathService.getVisibleDir().path, 'logs');
    if (!await Directory(dirPath).exists()) {
      await Directory(dirPath).create(recursive: true);
    }
    logDirPath ??= dirPath;
  }

  Future<void> _initLogger() async {
    /// 热路径快速返回：logger 已建好（且 verbose 级别需求已满足）时直接退出。
    /// 原先每写一条日志都要重跑一次 `Directory.exists` + `DateFormat` + 4 个 `init`，
    /// 下载时每张图 2-3 条日志，累积成大量无谓的异步调度，会明显拖慢 UI。
    if (_verboseFileLogger != null &&
        (!advancedSetting.enableVerboseLogging.isTrue || _warningFileLogger != null)) {
      return;
    }
    _consoleLogger ??= Logger(printer: devPrinter);

    await _initLogDir();
    String fileName = DateFormat('yyyy-MM-dd_HH-mm-ss').format(DateTime.now());

    _verboseFileLogger ??= Logger(
      printer: HybridPrinter(prodPrinterWithBox, trace: prodPrinterWithoutBox, debug: prodPrinterWithoutBox, info: prodPrinterWithoutBox),
      filter: EHLogFilter(),
      output: _ImmediateFileOutput(file: File(path.join(logDirPath!, '$fileName.log'))),
    );
    if (advancedSetting.enableVerboseLogging.isTrue) {
      _warningFileLogger ??= Logger(
        level: Level.warning,
        printer: prodPrinterWithBox,
        filter: ProductionFilter(),
        output: _ImmediateFileOutput(file: File(path.join(logDirPath!, '${fileName}_error.log'))),
      );
      _downloadFileLogger ??= Logger(
        printer: prodPrinterWithoutBox,
        filter: ProductionFilter(),
        output: _ImmediateFileOutput(file: File(path.join(logDirPath!, '${fileName}_download.log'))),
      );
    }

    await Future.wait([
      _consoleLogger!.init,
      _verboseFileLogger!.init,
      if (_warningFileLogger != null) _warningFileLogger!.init,
      if (_downloadFileLogger != null) _downloadFileLogger!.init,
    ]);
  }
}

/// 异步串行落盘的日志输出：保留日志实时性，但绝不在 UI isolate 上做同步文件写入。
/// 高并发下载/导入时每秒可能有数百条日志，曾经每条 `writeStringSync` 直接写盘，
/// 磁盘队列高时为一次小写入把主线程卡住 3~6 秒（窗口无响应、阅读滚动卡死）。
/// 这里把一次事件循环内的日志合并成一批，在 IO 线程池按顺序异步写入。
class _ImmediateFileOutput extends LogOutput {
  final File file;
  RandomAccessFile? _raf;
  final List<String> _pending = <String>[];
  bool _draining = false;

  _ImmediateFileOutput({required this.file});

  @override
  Future<void> init() async {
    try {
      await _raf?.close();
    } catch (_) {}
    _raf = await file.open(mode: FileMode.writeOnlyAppend);
  }

  @override
  void output(OutputEvent event) {
    _pending.add('${event.lines.join('\n')}\n');
    if (!_draining) {
      _draining = true;
      // ignore: discarded_futures
      _drain();
    }
  }

  Future<void> _drain() async {
    try {
      while (_pending.isNotEmpty) {
        final RandomAccessFile? raf = _raf;
        if (raf == null) {
          _pending.clear();
          break;
        }
        final String batch = _pending.join();
        _pending.clear();
        try {
          await raf.writeString(batch);
        } catch (_) {
          // 日志写失败不能反过来影响业务
        }
      }
    } finally {
      _draining = false;
      if (_pending.isNotEmpty && _raf != null) {
        _draining = true;
        // ignore: discarded_futures
        _drain();
      }
    }
  }

  @override
  Future<void> destroy() async {
    // 再让出一轮事件循环，确保退出前把已排队日志写完。
    await Future<void>.delayed(const Duration(milliseconds: 10));
    try {
      await _raf?.close();
    } catch (_) {}
    _raf = null;
  }
}

class EHLogFilter extends LogFilter {
  @override
  bool shouldLog(LogEvent event) {
    if (advancedSetting.enableVerboseLogging.isTrue) {
      return event.level.index >= level!.index;
    }
    return event.level.index >= level!.index && event.level != Level.trace;
  }
}

T callWithParamsUploadIfErrorOccurs<T>(T Function() func, {dynamic params, T? defaultValue}) {
  try {
    return func.call();
  } on Exception catch (e) {
    if (e is DioException || e is EHSiteException) {
      rethrow;
    }

    log.error('operationFailed'.tr, e);
    log.uploadError(e, extraInfos: {'params': params});
    if (defaultValue == null) {
      throw NotUploadException(e);
    }
    return defaultValue;
  } on Error catch (e) {
    log.error('operationFailed'.tr, e);
    log.uploadError(e, extraInfos: {'params': params});
    if (defaultValue == null) {
      throw NotUploadException(e);
    }
    return defaultValue;
  }
}
