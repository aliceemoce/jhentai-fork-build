import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/download_queue_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart' as p;

import 'package:retry/retry.dart';

DownloadQueueService downloadQueueService = DownloadQueueService();

class EnqueueResult {
  final bool ok;
  final int? gid;
  final String status;
  final String? error;
  final bool retainInQueue;

  const EnqueueResult({
    required this.ok,
    this.gid,
    required this.status,
    this.error,
    this.retainInQueue = false,
  });

  Map<String, dynamic> toJson() => {
        'ok': ok,
        if (gid != null) 'gid': gid,
        'status': status,
        if (error != null) 'error': error,
      };
}

class DownloadQueueService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String queueFileName = 'download_queue.jsonl';
  static const String doneFileName = 'download_queue.done.jsonl';
  static const String failedFileName = 'download_queue.failed.jsonl';

  HttpServer? _server;
  Timer? _pollTimer;
  bool _processingFile = false;
  final Set<String> _processingIds = {};

  @override
  List<JHLifeCircleBean> get initDependencies => [
        pathService,
        log,
        downloadSetting,
        downloadQueueSetting,
        ehSetting,
        galleryDownloadService,
        ehRequest,
      ];

  String get queueFilePath => p.join(pathService.getVisibleDir().path, queueFileName);

  String get doneFilePath => p.join(pathService.getVisibleDir().path, doneFileName);

  String get failedFilePath => p.join(pathService.getVisibleDir().path, failedFileName);

  @override
  Future<void> doInitBean() async {
    // 不能无限等：那边初始化一旦抛异常，完成信号永远不会来，
    // 启动链就会永久卡在这一步、界面再也出不来。等过上限就放弃等待。
    await galleryDownloadService.completed.timeout(
      const Duration(seconds: 120),
      onTimeout: () => false,
    );
  }

  @override
  Future<void> doAfterBeanReady() async {
    await restart();
    ever(downloadQueueSetting.enableQueueServer, (_) => restart());
    ever(downloadQueueSetting.queuePort, (_) => restart());
    ever(downloadQueueSetting.pollIntervalSeconds, (_) => _restartPollTimer());
  }

  Future<void> restart() async {
    await stop();
    if (!downloadQueueSetting.enableQueueServer.isTrue) {
      return;
    }
    if (!GetPlatform.isDesktop) {
      log.info('DownloadQueueService skipped: desktop only');
      return;
    }
    try {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, downloadQueueSetting.queuePort.value);
      _server!.listen(_handleRequest);
      log.info('DownloadQueueService listening on 127.0.0.1:${downloadQueueSetting.queuePort.value}');
      _restartPollTimer();
    } catch (e, stack) {
      log.error('DownloadQueueService bind failed', e, stack);
    }
  }

  Future<void> stop() async {
    _pollTimer?.cancel();
    _pollTimer = null;
    await _server?.close(force: true);
    _server = null;
  }

  void _restartPollTimer() {
    _pollTimer?.cancel();
    if (!downloadQueueSetting.enableQueueServer.isTrue) {
      return;
    }
    final seconds = downloadQueueSetting.pollIntervalSeconds.value;
    _pollTimer = Timer.periodic(Duration(seconds: seconds), (_) => processQueueFile());
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (request.method == 'GET' && path == '/health') {
        _jsonResponse(request, 200, {'ok': true});
        return;
      }

      if (!_authorize(request)) {
        _jsonResponse(request, 401, {'ok': false, 'error': 'unauthorized'});
        return;
      }

      if (request.method == 'GET' && path == '/queue/pending') {
        final count = await _pendingLineCount();
        _jsonResponse(request, 200, {'ok': true, 'pending': count, 'queueFile': queueFilePath});
        return;
      }
      if (request.method == 'POST' && path == '/gallery') {
        final body = await utf8.decoder.bind(request).join();
        final map = jsonDecode(body) as Map<String, dynamic>;
        final result = await enqueueFromMap(map);
        _jsonResponse(request, result.ok ? 200 : 400, result.toJson());
        return;
      }
      _jsonResponse(request, 404, {'ok': false, 'error': 'not_found'});
    } catch (e, stack) {
      log.error('DownloadQueueService request error', e, stack);
      _jsonResponse(request, 500, {'ok': false, 'error': e.toString()});
    }
  }

  bool _authorize(HttpRequest request) {
    final auth = request.headers.value(HttpHeaders.authorizationHeader);
    if (auth == null || !auth.startsWith('Bearer ')) {
      return false;
    }
    return auth.substring(7) == downloadQueueSetting.queueToken;
  }

  void _jsonResponse(HttpRequest request, int status, Map<String, dynamic> body) {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    request.response.close();
  }

  Future<int> _pendingLineCount() async {
    final file = File(queueFilePath);
    if (!file.existsSync()) {
      return 0;
    }
    final lines = await file.readAsLines();
    return lines.where((line) => line.trim().isNotEmpty).length;
  }

  Future<void> processQueueFile() async {
    if (_processingFile) {
      return;
    }
    final file = File(queueFilePath);
    if (!file.existsSync()) {
      return;
    }

    _processingFile = true;
    try {
      final lines = await file.readAsLines();
      if (lines.isEmpty) {
        return;
      }

      final remaining = <String>[];
      for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) {
          continue;
        }

        Map<String, dynamic> map;
        try {
          map = jsonDecode(trimmed) as Map<String, dynamic>;
        } catch (_) {
          await _appendLine(failedFilePath, jsonEncode({'line': trimmed, 'error': 'invalid_json'}));
          continue;
        }

        final id = map['id']?.toString() ?? trimmed;
        if (_processingIds.contains(id)) {
          remaining.add(trimmed);
          continue;
        }

        _processingIds.add(id);
        try {
          final result = await enqueueFromMap(map);
          if (result.retainInQueue) {
            remaining.add(trimmed);
            await _appendLine(failedFilePath, jsonEncode({...map, 'error': result.error}));
          } else {
            await _appendLine(doneFilePath, jsonEncode({...map, 'status': result.status, 'gid': result.gid, 'ok': result.ok}));
          }
        } finally {
          _processingIds.remove(id);
        }
      }

      if (remaining.isEmpty) {
        await file.writeAsString('');
      } else {
        await file.writeAsString('${remaining.join('\n')}\n');
      }
    } catch (e, stack) {
      log.error('DownloadQueueService processQueueFile failed', e, stack);
    } finally {
      _processingFile = false;
    }
  }

  Future<EnqueueResult> enqueueFromMap(Map<String, dynamic> map) async {
    try {
      final galleryUrl = _galleryUrlFromMap(map);
      final resume = map['resume'] == true;

      /// 队列入队来自用户/遥控时不得因手动删除标记静默 skip（原文三十三）。
      /// 无窗自动入队走 downloadGallery(applyBlockedTagRulesFilter: true)，仍会跳过手动删过的本。

      if (galleryDownloadService.containGallery(galleryUrl.gid)) {
        await _applyPriorityIfRequested(map, galleryUrl.gid);
        if (resume) {
          await galleryDownloadService.resumeDownloadGalleryByGid(galleryUrl.gid);
          return EnqueueResult(ok: true, gid: galleryUrl.gid, status: 'resumed');
        }
        return EnqueueResult(ok: true, gid: galleryUrl.gid, status: 'already_exists');
      }

      GalleryDetail galleryDetail;
      try {
        ({GalleryDetail galleryDetails, String apikey}) detailPageInfo = await retry(
          () => ehRequest.requestDetailPage(
            galleryUrl: galleryUrl.url,
            parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
          ),
          retryIf: (e) => e is DioException,
          maxAttempts: 3,
        );
        galleryDetail = detailPageInfo.galleryDetails;
      } on DioException catch (e) {
        return EnqueueResult(
          ok: false,
          gid: galleryUrl.gid,
          status: 'failed',
          error: e.errorMsg ?? e.message,
          retainInQueue: true,
        );
      } catch (e) {
        return EnqueueResult(
          ok: false,
          gid: galleryUrl.gid,
          status: 'failed',
          error: e.toString(),
          retainInQueue: true,
        );
      }

      final group = map['group']?.toString() ?? downloadSetting.defaultGalleryGroup.value ?? 'default'.tr;
      final downloadOriginalImage = map['downloadOriginalImage'] == true || downloadSetting.downloadOriginalImageByDefault.value;
      final priority = _priorityFromMap(map) ?? GalleryDownloadService.defaultDownloadGalleryPriority;

      final gallery = GalleryDownloadedData(
        gid: galleryDetail.galleryUrl.gid,
        token: galleryDetail.galleryUrl.token,
        title: galleryDetail.japaneseTitle ?? galleryDetail.rawTitle,
        category: galleryDetail.category,
        pageCount: galleryDetail.pageCount,
        galleryUrl: galleryDetail.galleryUrl.url,
        uploader: galleryDetail.uploader,
        publishTime: galleryDetail.publishTime,
        downloadStatusIndex: DownloadStatus.downloading.index,
        downloadOriginalImage: downloadOriginalImage,
        sortOrder: 0,
        groupName: group,
        insertTime: DateTime.now().toString(),
        priority: priority,
        tags: tagMap2TagString(galleryDetail.tags),
        tagRefreshTime: DateTime.now().toString(),
      );

      await galleryDownloadService.downloadGallery(gallery);
      if (priority != GalleryDownloadService.defaultDownloadGalleryPriority) {
        await _applyPriorityIfRequested(map, gallery.gid);
      }
      log.info('DownloadQueueService enqueued gallery ${gallery.gid}: ${gallery.title}');
      return EnqueueResult(ok: true, gid: gallery.gid, status: 'queued');
    } catch (e, stack) {
      log.error('DownloadQueueService enqueue failed', e, stack);
      return EnqueueResult(ok: false, status: 'failed', error: e.toString());
    }
  }

  int? _priorityFromMap(Map<String, dynamic> map) {
    final raw = map['priority'];
    if (raw == null) {
      return null;
    }
    return int.tryParse(raw.toString());
  }

  Future<void> _applyPriorityIfRequested(Map<String, dynamic> map, int gid) async {
    final priority = _priorityFromMap(map);
    if (priority == null || priority < 1) {
      return;
    }
    final gallery = galleryDownloadService.galleries.firstWhereOrNull((g) => g.gid == gid);
    if (gallery == null) {
      return;
    }
    await galleryDownloadService.assignPriority(gallery, priority);
  }

  GalleryUrl _galleryUrlFromMap(Map<String, dynamic> map) {
    if (map['url'] != null) {
      final parsed = GalleryUrl.tryParse(map['url'].toString());
      if (parsed == null) {
        throw ArgumentError('invalid gallery url');
      }
      return parsed;
    }

    final gidRaw = map['gid'];
    final token = map['token']?.toString();
    if (gidRaw == null || token == null || token.length != 10) {
      throw ArgumentError('url or gid+token required');
    }

    final isEH = map['isEH'] as bool? ?? ehSetting.site.value == 'EH';
    return GalleryUrl(isEH: isEH, gid: int.parse(gidRaw.toString()), token: token);
  }

  Future<void> _appendLine(String filePath, String line) async {
    final file = File(filePath);
    if (!file.existsSync()) {
      await file.create(recursive: true);
    }
    await file.writeAsString('$line\n', mode: FileMode.append);
  }

  Future<void> openQueueDirectory() async {
    if (!GetPlatform.isDesktop) {
      return;
    }
    final dir = pathService.getVisibleDir().path;
    if (Platform.isWindows) {
      await Process.run('explorer', [dir]);
    } else if (Platform.isMacOS) {
      await Process.run('open', [dir]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [dir]);
    }
  }
}
