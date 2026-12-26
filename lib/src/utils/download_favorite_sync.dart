import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:path/path.dart' as p;

/// 一次待重试的收藏/取消收藏操作（持久化到 download_favorite_sync_queue.json）。
class FavoriteSyncOp {
  final String op; // add | remove
  final int gid;
  final String galleryUrl;
  final int favIndex;
  final String at;

  const FavoriteSyncOp({
    required this.op,
    required this.gid,
    required this.galleryUrl,
    required this.favIndex,
    required this.at,
  });

  Map<String, dynamic> toJson() => {
        'op': op,
        'gid': gid,
        'galleryUrl': galleryUrl,
        'favIndex': favIndex,
        'at': at,
      };

  factory FavoriteSyncOp.fromJson(Map<String, dynamic> map) {
    return FavoriteSyncOp(
      op: map['op']?.toString() == 'remove' ? 'remove' : 'add',
      gid: (map['gid'] as num?)?.toInt() ?? 0,
      galleryUrl: map['galleryUrl']?.toString() ?? '',
      favIndex: (map['favIndex'] as num?)?.toInt() ?? 0,
      at: map['at']?.toString() ?? '',
    );
  }
}

/// 收藏/取消收藏成功后发给 UI 的状态事件，用于即时刷新详情页与卡片。
class FavoriteSyncEvent {
  final int gid;
  final bool isFavorite;
  final int favIndex;
  final String? favoriteTagName;

  const FavoriteSyncEvent({
    required this.gid,
    required this.isFavorite,
    required this.favIndex,
    this.favoriteTagName,
  });
}

typedef FavoriteSyncCallback = void Function(FavoriteSyncEvent event);

/// Site favorites sync for download lifecycle (enqueue / manual delete / retry queue).
class DownloadFavoriteSync {
  static const String queueFileName = 'download_favorite_sync_queue.json';

  /// EH gallerypopups.php 在 HTTP 200 时也可能返回这些错误正文，必须按失败处理。
  static const List<String> _errorMarkers = <String>[
    'Key missing, or incorrect key provided',
    'You are not logged in',
    'This gallery has been removed',
    'Page load has been aborted due to a fatal error',
    'You are opening pages too fast',
    'This gallery is unavailable',
  ];

  /// 重试退避（首次失败后等待该时长再试一次；仍失败则进持久队列等周期 flush）。
  static List<Duration> debugRetryDelays = const <Duration>[
    Duration(seconds: 3),
  ];

  /// 测试钩子：替换真实网络请求与队列文件路径。
  static Future<Response> Function(int gid, String token, int favIndex)? debugAddFavoriteOverride;
  static Future<Response> Function(int gid, String token)? debugRemoveFavoriteOverride;
  static String? debugQueueFileOverride;
  static Duration debugFlushOpSpacing = const Duration(milliseconds: 400);

  static Future<void> _serialTail = Future<void>.value();
  static Future<void> _queueTail = Future<void>.value();
  static Timer? _flushTimer;
  static bool _started = false;

  /// 串行执行收藏/取消收藏请求，避免批量下载时并发 act=addfav 触发 EH 限流。
  static Future<T> _serialized<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _serialTail = _serialTail.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  static Future<T> _queueLocked<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _queueTail = _queueTail.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  /// 校验收藏弹窗响应：返回 null 表示成功，否则返回错误原因。
  static String? favoriteResponseError(dynamic data) {
    if (data == null) {
      return 'empty response';
    }
    final String text = data is String ? data : data.toString();
    if (text.trim().isEmpty) {
      return 'empty response';
    }
    for (final String marker in _errorMarkers) {
      if (text.contains(marker)) {
        return marker;
      }
    }
    final String lower = text.toLowerCase();
    if (lower.contains('name="password"') || lower.contains('name="username"')) {
      return 'login form returned (not logged in)';
    }
    return null;
  }

  static Future<String?> _attemptAdd(GalleryUrl url, int favIndex) async {
    final Response response = debugAddFavoriteOverride != null
        ? await debugAddFavoriteOverride!(url.gid, url.token, favIndex)
        : await ehRequest.requestAddFavorite<Response>(url.gid, url.token, favIndex, '');
    final int? status = response.statusCode;
    if (status != null && (status < 200 || status >= 300)) {
      return 'http $status';
    }
    return favoriteResponseError(response.data);
  }

  static Future<String?> _attemptRemove(GalleryUrl url) async {
    final Response response = debugRemoveFavoriteOverride != null
        ? await debugRemoveFavoriteOverride!(url.gid, url.token)
        : await ehRequest.requestRemoveFavorite<Response>(url.gid, url.token);
    final int? status = response.statusCode;
    if (status != null && (status < 200 || status >= 300)) {
      return 'http $status';
    }
    return favoriteResponseError(response.data);
  }

  static Future<String?> _withRetry(Future<String?> Function() attempt) async {
    String? lastError;
    final int attempts = 1 + debugRetryDelays.length;
    for (int i = 0; i < attempts; i++) {
      try {
        lastError = await _serialized(attempt);
      } catch (e) {
        lastError = e.toString();
      }
      if (lastError == null) {
        return null;
      }
      if (i < debugRetryDelays.length) {
        await Future<void>.delayed(debugRetryDelays[i]);
      }
    }
    return lastError;
  }

  static String? _favoriteTagNameOf(int favIndex) {
    final List<String> names = favoriteSetting.favoriteTagNames;
    if (favIndex < 0 || favIndex >= names.length) {
      return null;
    }
    return names[favIndex];
  }

  static Future<bool> autoFavorite({
    required String galleryUrl,
    required int gid,
    FavoriteSyncCallback? onSynced,
  }) async {
    if (!userSetting.hasLoggedIn()) {
      log.info('Auto favorite skip: not logged in gid=$gid');
      return false;
    }
    final GalleryUrl? url = GalleryUrl.tryParse(galleryUrl);
    if (url == null) {
      log.warning('Auto favorite skip: bad galleryUrl gid=$gid url=$galleryUrl');
      return false;
    }
    final int favIndex = userSetting.defaultFavoriteIndex.value ?? 0;
    final String? error = await _withRetry(() => _attemptAdd(url, favIndex));
    if (error == null) {
      favoriteSetting.incrementFavByIndex(favIndex);
      await _removePendingForGid(gid);
      log.info('Auto favorite ok gid=$gid favIndex=$favIndex');
      onSynced?.call(FavoriteSyncEvent(
        gid: gid,
        isFavorite: true,
        favIndex: favIndex,
        favoriteTagName: _favoriteTagNameOf(favIndex),
      ));
      return true;
    }

    await _enqueuePending(FavoriteSyncOp(
      op: 'add',
      gid: gid,
      galleryUrl: galleryUrl,
      favIndex: favIndex,
      at: DateTime.now().toIso8601String(),
    ));
    log.error('Auto favorite failed gid=$gid error=$error (queued for retry)');
    return false;
  }

  static Future<bool> autoUnfavorite({
    required String? galleryUrl,
    required int gid,
    FavoriteSyncCallback? onSynced,
  }) async {
    if (!userSetting.hasLoggedIn()) {
      log.info('Auto unfavorite skip: not logged in gid=$gid');
      return false;
    }
    if (galleryUrl == null || galleryUrl.isEmpty) {
      log.warning('Auto unfavorite skip: empty galleryUrl gid=$gid');
      return false;
    }
    final GalleryUrl? url = GalleryUrl.tryParse(galleryUrl);
    if (url == null) {
      log.warning('Auto unfavorite skip: bad galleryUrl gid=$gid url=$galleryUrl');
      return false;
    }
    final int favIndex = userSetting.defaultFavoriteIndex.value ?? 0;
    final String? error = await _withRetry(() => _attemptRemove(url));
    if (error == null) {
      _decrementFavoriteCount(favIndex);
      await _removePendingForGid(gid);
      log.info('Auto unfavorite ok gid=$gid');
      onSynced?.call(FavoriteSyncEvent(gid: gid, isFavorite: false, favIndex: favIndex));
      return true;
    }

    await _enqueuePending(FavoriteSyncOp(
      op: 'remove',
      gid: gid,
      galleryUrl: galleryUrl,
      favIndex: favIndex,
      at: DateTime.now().toIso8601String(),
    ));
    log.error('Auto unfavorite failed gid=$gid error=$error (queued for retry)');
    return false;
  }

  static void _decrementFavoriteCount(int favIndex) {
    if (favIndex < 0 || favIndex >= favoriteSetting.favoriteCounts.length) {
      return;
    }
    if (favoriteSetting.favoriteCounts[favIndex] <= 0) {
      return;
    }
    favoriteSetting.decrementFavByIndex(favIndex);
  }

  static String? get _queueFilePath {
    if (debugQueueFileOverride != null) {
      return debugQueueFileOverride;
    }
    try {
      return p.join(pathService.getVisibleDir().path, queueFileName);
    } catch (e) {
      log.warning('Resolve favorite sync queue path failed', e);
      return null;
    }
  }

  static Future<List<FavoriteSyncOp>> _loadQueueUnlocked() async {
    final String? path = _queueFilePath;
    if (path == null) {
      return <FavoriteSyncOp>[];
    }
    try {
      final File file = File(path);
      if (!await file.exists()) {
        return <FavoriteSyncOp>[];
      }
      final dynamic decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) {
        return <FavoriteSyncOp>[];
      }
      return decoded
          .whereType<Map>()
          .map((e) => FavoriteSyncOp.fromJson(Map<String, dynamic>.from(e)))
          .where((e) => e.gid > 0 && e.galleryUrl.isNotEmpty)
          .toList();
    } catch (e, s) {
      log.warning('Read favorite sync queue failed', e);
      log.debug(s);
      return <FavoriteSyncOp>[];
    }
  }

  static Future<void> _saveQueueUnlocked(List<FavoriteSyncOp> ops) async {
    final String? path = _queueFilePath;
    if (path == null) {
      return;
    }
    try {
      final File file = File(path);
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      await file.writeAsString(jsonEncode(ops.map((e) => e.toJson()).toList()), flush: true);
    } catch (e, s) {
      log.warning('Write favorite sync queue failed', e);
      log.debug(s);
    }
  }

  /// 同一 gid 的待办只保留最后一次操作（例如删了又下，只重试 add）。
  static List<FavoriteSyncOp> mergePendingOps(List<FavoriteSyncOp> existing, FavoriteSyncOp latest) {
    final List<FavoriteSyncOp> merged = existing.where((e) => e.gid != latest.gid).toList();
    merged.add(latest);
    return merged;
  }

  static Future<void> _enqueuePending(FavoriteSyncOp op) async {
    await _queueLocked(() async {
      final List<FavoriteSyncOp> ops = await _loadQueueUnlocked();
      final List<FavoriteSyncOp> merged = mergePendingOps(ops, op);
      await _saveQueueUnlocked(merged);
    });
  }

  static Future<void> _removePendingForGid(int gid) async {
    await _queueLocked(() async {
      final List<FavoriteSyncOp> ops = await _loadQueueUnlocked();
      final int before = ops.length;
      ops.removeWhere((e) => e.gid == gid);
      if (ops.length != before) {
        await _saveQueueUnlocked(ops);
      }
    });
  }

  static Future<void> _removePendingOp(FavoriteSyncOp op) async {
    await _queueLocked(() async {
      final List<FavoriteSyncOp> ops = await _loadQueueUnlocked();
      final int before = ops.length;
      ops.removeWhere((e) => e.gid == op.gid && e.op == op.op && e.at == op.at);
      if (ops.length != before) {
        await _saveQueueUnlocked(ops);
      }
    });
  }

  static Future<List<FavoriteSyncOp>> pendingOps() async {
    return _queueLocked(() => _loadQueueUnlocked());
  }

  /// 启动后定时重试历史失败操作。
  static void start() {
    if (_started) {
      return;
    }
    _started = true;
    _flushTimer?.cancel();
    _flushTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      unawaited(flushPendingQueue());
    });
    Future<void>.delayed(const Duration(seconds: 10), () {
      unawaited(flushPendingQueue());
    });
  }

  static void stop() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _started = false;
  }

  static Future<int> flushPendingQueue({int maxOps = 20}) async {
    if (!userSetting.hasLoggedIn()) {
      return 0;
    }
    final List<FavoriteSyncOp> snapshot = await pendingOps();
    if (snapshot.isEmpty) {
      return 0;
    }

    int succeeded = 0;
    int processed = 0;
    for (final FavoriteSyncOp op in snapshot) {
      if (processed >= maxOps) {
        break;
      }
      final GalleryUrl? url = GalleryUrl.tryParse(op.galleryUrl);
      if (url == null) {
        await _removePendingOp(op);
        continue;
      }
      final String? error = await _withRetry(() => op.op == 'add' ? _attemptAdd(url, op.favIndex) : _attemptRemove(url));
      processed++;
      if (error != null) {
        log.warning('Favorite sync retry failed op=${op.op} gid=${op.gid} error=$error');
        break;
      }
      if (op.op == 'add') {
        favoriteSetting.incrementFavByIndex(op.favIndex);
        log.info('Auto favorite ok gid=${op.gid} favIndex=${op.favIndex} retry=1');
      } else {
        _decrementFavoriteCount(op.favIndex);
        log.info('Auto unfavorite ok gid=${op.gid} retry=1');
      }
      await _removePendingOp(op);
      succeeded++;
      await Future<void>.delayed(debugFlushOpSpacing);
    }
    return succeeded;
  }

  static Future<Map<String, dynamic>> queueStatus() async {
    final List<FavoriteSyncOp> ops = await pendingOps();
    return <String, dynamic>{
      'started': _started,
      'queueFilePath': _queueFilePath,
      'pendingCount': ops.length,
      'pending': ops.map((e) => e.toJson()).toList(),
    };
  }

  /// One-shot: put existing download-library items into the default favorite folder.
  /// Rate-limited to avoid hammering EH.
  static Future<int> backfillFavorites({
    required List<({String galleryUrl, int gid})> items,
    Duration delay = const Duration(milliseconds: 1200),
  }) async {
    if (!userSetting.hasLoggedIn()) {
      log.info('Favorite backfill skip: not logged in');
      return 0;
    }
    int ok = 0;
    for (final item in items) {
      final bool success = await autoFavorite(galleryUrl: item.galleryUrl, gid: item.gid);
      if (success) {
        ok++;
      }
      await Future<void>.delayed(delay);
    }
    log.info('Favorite backfill finished ok=$ok total=${items.length}');
    return ok;
  }
}