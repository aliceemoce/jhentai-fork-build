import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:get/get_rx/get_rx.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/bt_task_state.dart';
import 'package:jhentai/src/model/gallery_torrent.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/aria2_client.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/github_bt_relay_service.dart';
import 'package:jhentai/src/service/google_drive_upload_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/bt_download_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/google_drive_setting.dart';
import 'package:jhentai/src/utils/archive_util.dart';
import 'package:jhentai/src/utils/bt_torrent_utils.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart' as p;

BtDownloadService btDownloadService = BtDownloadService();

/// F58 BT 种子优先下载服务（F73 改为 aria2 原生会话恢复）。
///
/// 引擎直接采用 GitHub 完整开源仓库 aria2/aria2 的官方 Windows 版 `aria2c.exe`
/// （assets/bt/aria2c.exe，1.37.0），通过 aria2 官方 JSON-RPC 驱动：
///
/// 1. 调度/恢复/断点续传交给 aria2 自己：启动参数带 `--save-session`、
///    `--input-file`、`--save-session-interval`、`--auto-save-interval`，退出前
///    `aria2.saveSession` + `aria2.shutdown` 优雅保存会话与 `.aria2` 控制文件；
/// 2. 轮询只做 3 次聚合 RPC（`tellActive` / `tellWaiting` / `tellStopped`），
///    不再逐任务 `tellStatus` / 重挂旧 GID；
/// 3. `bt_download_state.json` 只保存画廊元数据（gid → stagingDir/torrent 信息），
///    只有任务增减时才防抖落盘，进度/速度只存在内存；`progressRevision` 每轮最多 +1；
/// 4. 完成 → `GalleryDownloadService.importTorrentImages` 逐张事务入库；
///    超过设置天数、aria2 报错/移除、导入失败 → 回退普通逐图下载。
class BtDownloadService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String _stateFileName = 'bt_download_state.json';
  static const String _sessionFileName = 'aria2.session';
  static const String _aria2AssetPath = 'assets/bt/aria2c.exe';
  static const String _stagingDirName = '.bt_staging';
  static const Duration _pollInterval = Duration(seconds: 15);
  static const Duration _torrentPageTimeout = Duration(seconds: 30);
  static const Duration _persistDebounce = Duration(milliseconds: 800);
  static const int _maxConcurrentLegacyRestores = 4;
  static const List<String> _statusKeys = <String>[
    'gid',
    'status',
    'dir',
    'completedLength',
    'totalLength',
    'downloadSpeed',
    'connections',
    'numSeeders',
    'errorCode',
    'errorMessage',
  ];

  /// 当前活跃的 BT 种子优先任务（gid → 状态）。
  final Map<int, BtTaskState> tasks = <int, BtTaskState>{};

  /// 正在后台解压/导入的已完成任务，避免长时间上传阻塞其他任务重挂 aria2。
  final Set<int> _completingGids = <int>{};

  /// 本次运行中已经尝试过“清理 0 字节占位后重新加入 aria2”的 gid，失败任务不每轮重复重加。
  final Set<int> _reAddAttemptedGids = <int>{};

  /// 本轮运行中已经解压过但一张图片都没有的 gid：不再重复调度完成导入，也不再重新下载。
  final Set<int> _completeEmptyGids = <int>{};

  /// 状态页/下载页刷新信号：每轮聚合轮询结束最多自增一次。
  final RxInt progressRevision = 0.obs;

  final RxBool aria2Running = false.obs;
  final RxString aria2Version = ''.obs;
  final RxnString lastError = RxnString();

  @override
  List<JHLifeCircleBean> get initDependencies =>
      [pathService, downloadSetting, galleryDownloadService, ehRequest, btDownloadSetting, log];

  late io.File _stateFile;
  late String _sessionFilePath;
  Aria2Client? _client;
  io.Process? _process;
  Timer? _pollTimer;
  Timer? _persistTimer;
  Future<void> _cleanupChain = Future<void>.value();
  bool _polling = false;
  bool _sessionExistedBeforeStart = false;
  bool _sessionStartupSettled = false;
  bool _legacyRestoreDone = false;
  Future<bool>? _startingFuture;

  /// F86：启动时清理 bt_staging 下不再被任何 BT 任务跟踪的孤立目录（只执行一次）。
  Future<void>? _orphanCleanupFuture;

  /// F86：bt_staging 当前占用（字节）短时缓存，避免每个新任务都全量扫目录。
  int _stagingUsageCacheBytes = 0;
  DateTime? _stagingUsageCacheAt;

  /// F86：缓存刷新间隔内已批准新任务的预算预留（按种子体积预估），防止并发批次同时越过上限。
  int _stagingReservationBytes = 0;

  @override
  Future<void> doInitBean() async {
    final String visibleDir = pathService.getVisibleDir().path;
    _stateFile = io.File(p.join(visibleDir, _stateFileName));
    _sessionFilePath = p.join(visibleDir, 'bt', _sessionFileName);
    await _loadStates();
  }

  @override
  Future<void> doAfterBeanReady() async {
    // F86：即使当前没有任何 BT 任务（state 丢失/被清空），也要清理 bt_staging 里遗留的孤立暂存目录。
    unawaited(_ensureOrphanCleanup());
    if (tasks.isEmpty) {
      return;
    }
    try {
      await galleryDownloadService.ensureTasksLoaded();
    } catch (_) {}
    if (githubBtRelayService.isConfigured && googleDriveUploadService.isDirectCloudActive) {
      final List<BtTaskState> legacyLocalTasks = tasks.values.where((BtTaskState state) => !state.cloudRelay).toList();
      if (legacyLocalTasks.isNotEmpty) {
        log.info('Bt: F91 GitHub relay enabled, migrate ${legacyLocalTasks.length} legacy local task(s) to GitHub relay');
        for (final BtTaskState state in legacyLocalTasks) {
          if (!tasks.containsKey(state.gid)) {
            continue;
          }
          await _migrateLegacyLocalTaskToRelay(tasks[state.gid]!);
        }
      }
    }
    if (tasks.isNotEmpty) {
      _ensureMonitor();
      unawaited(pollNow());
    }
  }

  Future<void> _ensureOrphanCleanup() {
    return _orphanCleanupFuture ??= _cleanupOrphanStagingDirs();
  }

  /// F91：把旧的本机 BT 任务迁移到 GitHub 中转，不再降级成逐图直存。
  ///
  /// 旧任务原本走的就是 BT 种子；开启中转后应该继续走 BT，只是换到 GitHub runner
  /// 上整包下载。先派发新 run，成功后再停本机 aria2 任务、删本地暂存；派发期间保留
  /// 旧任务占位，避免下载执行器同时为同一画廊再派发一次。只有确实拿不到 `.torrent`
  /// 地址或 GitHub 连不上时才回退普通逐图下载，避免画廊永远卡在下载中。
  Future<void> _migrateLegacyLocalTaskToRelay(BtTaskState legacy) async {
    final int gid = legacy.gid;
    String title = legacy.title;
    String torrentTitle = legacy.torrentTitle;
    String torrentUrl = legacy.torrentUrl.trim();
    String magnetUrl = legacy.magnetUrl.trim();

    GalleryDownloadedData? gallery;
    for (final GalleryDownloadedData g in galleryDownloadService.galleries) {
      if (g.gid == gid) {
        gallery = g;
        break;
      }
    }
    if (title.isEmpty && gallery != null) {
      title = gallery.title;
    }

    // 旧任务都是按 .torrent 地址加入 aria2 的；若当时只存了磁力链，按画廊重新查一次种子页。
    if (torrentUrl.isEmpty && gallery != null) {
      final GalleryDownloadedData loadedGallery = gallery;
      try {
        final String token = loadedGallery.token;
        final List<GalleryTorrent> torrents = await _runLookupSlot(
          () => ehRequest
              .requestTorrentPage<List<GalleryTorrent>>(gid, token, EHSpiderParser.torrentPage2GalleryTorrent)
              .timeout(_torrentPageTimeout),
        );
        final GalleryTorrent? best = selectBestTorrent(torrents);
        if (best != null) {
          torrentTitle = best.title;
          torrentUrl = best.torrentUrl;
          magnetUrl = best.magnetUrl;
        }
      } catch (e) {
        log.debug('Bt: legacy task $gid torrent lookup failed during relay migration. reason: $e');
      }
    }

    if (torrentUrl.isNotEmpty && title.isNotEmpty) {
      final bool started = await _startCloudRelayTask(
        gid: gid,
        title: title,
        torrentUrl: torrentUrl,
        magnetUrl: magnetUrl,
        torrentTitle: torrentTitle,
        ensureMonitor: false,
      );
      if (started) {
        await _stopLegacyLocalTask(legacy);
        return;
      }
    }

    log.warning('Bt: legacy local task $gid has no usable GitHub relay torrent, fallback to normal download');
    final BtTaskState? removed = tasks.remove(gid);
    if (removed != null) {
      _schedulePersist();
      await _stopLegacyLocalTask(removed);
    }
    await galleryDownloadService.resumeNormalDownloadAfterTorrent(gid);
    progressRevision.value++;
    if (tasks.isEmpty) {
      _stopMonitor();
    }
  }

  Future<void> _stopLegacyLocalTask(BtTaskState legacy) async {
    try {
      await _client?.forceRemove(legacy.rpcGid).timeout(const Duration(seconds: 3));
    } catch (_) {}
    _enqueueCleanup(legacy.stagingDir);
  }

  /// F88/F91：派发 GitHub Actions BT 中转任务，成功返回 true 并登记为云端任务。
  Future<bool> _startCloudRelayTask({
    required int gid,
    required String title,
    required String torrentUrl,
    required String magnetUrl,
    required String torrentTitle,
    bool ensureMonitor = true,
  }) async {
    try {
      final String rootPath = GoogleDriveSetting.normalizeFolderPath(googleDriveSetting.folderName.value);
      final String driveDir = '$rootPath/${GoogleDriveUploadService.galleryFolderName(gid, title)}';
      final String jobTag = '$gid-${DateTime.now().millisecondsSinceEpoch}';
      final int runId = await githubBtRelayService.dispatch(
        torrentUrl: torrentUrl,
        driveDir: driveDir,
        jobTag: jobTag,
      );
      final BtTaskState state = BtTaskState(
        gid: gid,
        title: title,
        torrentTitle: torrentTitle,
        magnetUrl: magnetUrl,
        torrentUrl: torrentUrl,
        stagingDir: '',
        rpcGid: 'gh:$runId',
        startedAtMs: DateTime.now().millisecondsSinceEpoch,
        statusText: 'queued',
        cloudRelay: true,
        githubRunId: runId,
        githubJobTag: jobTag,
      );
      tasks[gid] = state;
      _schedulePersist();
      if (ensureMonitor) {
        _ensureMonitor();
      }
      progressRevision.value++;
      log.info(
        'Bt: GitHub relay start gallery $gid, run=$runId, driveDir=$driveDir, torrent="$torrentTitle"',
      );
      return true;
    } catch (e) {
      log.warning('Bt: GitHub relay dispatch failed for gallery $gid: $e');
      return false;
    }
  }

  /// F86：删除 bt_staging/<gid> 中 gid 不在 active [tasks] 里的目录。
  ///
  /// 历史版本在导入失败回退普通下载时保留了整个暂存目录（aria2 zip + 已解压图片），
  /// 而 state/aria2 session 都不再引用它们（实测单机遗留 97 个目录 / 42.24GB）。
  /// 新启动的 BT 任务会在创建暂存目录前 await 本方法，避免与清理竞态。
  Future<void> _cleanupOrphanStagingDirs() async {
    try {
      final io.Directory root = io.Directory(p.join(pathService.getVisibleDir().path, 'bt_staging'));
      if (!await root.exists()) {
        return;
      }
      final List<String> dirNames = <String>[];
      await for (final io.FileSystemEntity entity in root.list(recursive: false, followLinks: false)) {
        if (entity is io.Directory) {
          dirNames.add(p.basename(entity.path));
        }
      }
      final Set<int> orphanGids = findOrphanBtStagingGids(
        directoryNames: dirNames,
        trackedGids: tasks.keys.toSet(),
      );
      if (orphanGids.isEmpty) {
        return;
      }
      int removed = 0;
      int freedBytes = 0;
      for (final int gid in orphanGids) {
        if (tasks.containsKey(gid)) {
          continue;
        }
        final io.Directory dir = io.Directory(p.join(root.path, '$gid'));
        try {
          if (!await dir.exists()) {
            continue;
          }
          int size = 0;
          await for (final io.FileSystemEntity entity in dir.list(recursive: true, followLinks: false)) {
            if (entity is io.File) {
              try {
                size += await entity.length();
              } catch (_) {}
            }
          }
          await dir.delete(recursive: true);
          removed++;
          freedBytes += size;
        } catch (e) {
          log.debug('Bt: cleanup orphan staging dir $gid failed: $e');
        }
      }
      if (removed > 0) {
        _stagingUsageCacheAt = null;
        log.info(
          'Bt: cleaned $removed orphan staging dir(s) under bt_staging, '
          'freed ${(freedBytes / 1024 / 1024).toStringAsFixed(1)} MB',
        );
      }
    } catch (e, s) {
      log.warning('Bt: orphan staging cleanup failed: $e', e, true);
      log.debug('$s');
    }
  }

  Future<int> _currentStagingUsageBytes() async {
    final DateTime now = DateTime.now();
    final DateTime? measuredAt = _stagingUsageCacheAt;
    if (measuredAt != null && now.difference(measuredAt) < const Duration(seconds: 15)) {
      return _stagingUsageCacheBytes;
    }
    int total = 0;
    try {
      final io.Directory root = io.Directory(p.join(pathService.getVisibleDir().path, 'bt_staging'));
      if (await root.exists()) {
        await for (final io.FileSystemEntity entity in root.list(recursive: true, followLinks: false)) {
          if (entity is io.File) {
            try {
              total += await entity.length();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    _stagingUsageCacheBytes = total;
    _stagingUsageCacheAt = now;
    _stagingReservationBytes = 0;
    return total;
  }

  /// F86：BT 本地暂存已达上限时，新画廊不启动 BT，交给普通逐图下载（云端直存下零本地暂存）。
  ///
  /// 判定用「当前占用 + 已批准任务预留 + 本种子体积预估」，避免同一批并发启动的
  /// 多个种子在两次扫描之间一起越过上限。
  Future<bool> _hasStagingBudgetForNewTorrent(int gid, {String? torrentSize}) async {
    final int maxStagingGB = btDownloadSetting.maxStagingGB.value;
    if (maxStagingGB <= 0) {
      return true;
    }
    final int usage = await _currentStagingUsageBytes();
    final int? torrentBytes = parseBtTorrentSizeBytes(torrentSize ?? '');
    final int projected = usage + _stagingReservationBytes + (torrentBytes ?? 0);
    if (!isBtStagingOverBudget(stagingBytes: projected, maxStagingGB: maxStagingGB)) {
      _stagingReservationBytes += torrentBytes ?? 0;
      return true;
    }
    log.info(
      'Bt: staging usage ${(usage / btStagingBytesPerGB).toStringAsFixed(2)} GB '
      '+ reserved ${(_stagingReservationBytes / btStagingBytesPerGB).toStringAsFixed(2)} GB '
      '+ torrent ${((torrentBytes ?? 0) / btStagingBytesPerGB).toStringAsFixed(2)} GB reached cap $maxStagingGB GB; '
      'gallery $gid uses normal direct download (no local staging)',
    );
    return false;
  }

  bool hasTask(int gid) => tasks.containsKey(gid);

  /// 指定画廊的当前 BT 任务状态（没有则返回 null）。
  BtTaskState? taskOf(int gid) => tasks[gid];

  /// 所有 BT 任务当前总下载速度（字节/秒）。
  int get totalDownloadSpeed {
    int total = 0;
    for (final BtTaskState task in tasks.values) {
      if (task.downloadSpeed > 0) {
        total += task.downloadSpeed;
      }
    }
    return total;
  }

  Future<void> _loadStates() async {
    try {
      if (!await _stateFile.exists()) {
        return;
      }
      final dynamic decoded = jsonDecode(await _stateFile.readAsString());
      if (decoded is! Map) {
        return;
      }
      final dynamic list = decoded['tasks'];
      if (list is! List) {
        return;
      }
      int restored = 0;
      int dropped = 0;
      for (final dynamic item in list) {
        if (item is! Map) {
          continue;
        }
        final BtTaskState state = BtTaskState.fromJson(Map<String, dynamic>.from(item));
        // F91：云端中转任务没有本地暂存目录，不能按 stagingDir 为空丢弃，否则重启后
        // 正在跑的 GitHub run 会丢失跟踪，画廊重新入队又派一个重复 run。
        if (state.gid <= 0 ||
            (!state.cloudRelay && state.stagingDir.isEmpty) ||
            (state.magnetUrl.isEmpty && state.torrentUrl.isEmpty)) {
          continue;
        }
        // 暂存目录已被用户删除/清理的任务无法再由 aria2 恢复，直接丢弃元数据。
        bool stagingExists = state.cloudRelay;
        if (!state.cloudRelay) {
          try {
            stagingExists = await io.Directory(state.stagingDir).exists();
          } catch (_) {}
        }
        if (!stagingExists) {
          dropped++;
          continue;
        }
        tasks[state.gid] = state;
        restored++;
      }
      if (restored > 0 || dropped > 0) {
        log.info(
            'Bt: restored $restored torrent-first task(s) from $_stateFileName (dropped $dropped without staging dir)');
      }
    } catch (e, s) {
      log.error('Bt: load state failed', e, s);
    }
  }

  /// 防抖保存元数据：多个任务同时增减时合并成一次写盘（不阻塞 UI）。
  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(_persistDebounce, () {
      _persistTimer = null;
      unawaited(_persistNow());
    });
  }

  Future<void> _persistNow() async {
    try {
      final String content = jsonEncode({
        'tasks': tasks.values.map((BtTaskState s) => s.toJson()).toList(),
      });
      await _stateFile.parent.create(recursive: true);
      await _stateFile.writeAsString(content, flush: true);
    } catch (e, s) {
      log.error('Bt: persist state failed', e, s);
    }
  }

  static const int _maxConcurrentLookups = 2;
  int _activeLookupCount = 0;
  final List<Completer<void>> _lookupWaiters = <Completer<void>>[];

  /// 限制同时查询种子页的数量：排队等空位，完成/失败后释放并唤醒下一个。
  Future<T> _runLookupSlot<T>(Future<T> Function() action) async {
    while (_activeLookupCount >= _maxConcurrentLookups) {
      final Completer<void> waiter = Completer<void>();
      _lookupWaiters.add(waiter);
      await waiter.future;
    }
    _activeLookupCount++;
    try {
      return await action();
    } finally {
      _activeLookupCount--;
      if (_lookupWaiters.isNotEmpty) {
        _lookupWaiters.removeAt(0).complete();
      }
    }
  }

  /// 同一画廊的种子查询/启动去重：后到者直接等同一个结果。
  final Map<int, Future<bool>> _startFutures = <int, Future<bool>>{};

  /// 下载画廊时调用：存在可用种子则接管该画廊（返回 true，普通下载不再提交）。
  Future<bool> tryStartTorrentFirst(GalleryDownloadedData gallery, {bool allowLookup = true}) async {
    final int gid = gallery.gid;
    final Future<bool>? pending = _startFutures[gid];
    if (pending != null) {
      return pending;
    }
    final Completer<bool> completer = Completer<bool>();
    _startFutures[gid] = completer.future;
    try {
      final bool handled = await _tryStartTorrentFirstOnce(gallery, allowLookup: allowLookup);
      if (!completer.isCompleted) {
        completer.complete(handled);
      }
      return handled;
    } catch (e) {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      rethrow;
    } finally {
      _startFutures.remove(gid);
    }
  }

  Future<bool> _tryStartTorrentFirstOnce(GalleryDownloadedData gallery, {required bool allowLookup}) async {
    final int gid = gallery.gid;
    if (!btDownloadSetting.enableTorrentFirst.value) {
      return false;
    }

    // F86：先等启动时的孤立暂存清理完成，避免新任务目录被当成孤立目录删除或残留旧文件。
    await _ensureOrphanCleanup();

    final BtTaskState? existing = tasks[gid];
    if (existing != null) {
      if (existing.isExpired(DateTime.now(), btDownloadSetting.fallbackDays.value)) {
        await _fallbackToNormal(gid, 'timeout ${btDownloadSetting.fallbackDays.value}d');
        return false;
      }
      _ensureMonitor();
      return true;
    }

    if (!allowLookup) {
      return false;
    }

    List<GalleryTorrent> torrents;
    try {
      torrents = await _runLookupSlot(
        () => ehRequest
            .requestTorrentPage<List<GalleryTorrent>>(gid, gallery.token, EHSpiderParser.torrentPage2GalleryTorrent)
            .timeout(_torrentPageTimeout),
      );
    } catch (e) {
      log.debug('Bt: torrent lookup failed for gallery $gid, use normal download. reason: $e');
      return false;
    }

    log.debug('Bt: torrent lookup for gallery $gid returned ${torrents.length} torrent(s)');
    final GalleryTorrent? torrent = selectBestTorrent(torrents);
    if (torrent == null) {
      log.debug('Bt: no usable torrent for gallery $gid, use normal download');
      return false;
    }

    // F88/F91：云端直存 + GitHub BT 中转启用时，种子下载/解压/上传都在 GitHub runner 完成，
    // 本机只轮询 run 并登记 Drive fileId，不再启动本地 aria2c 或写 bt_staging。
    // 派发失败也不再回落本机 BT，直接返回 false 让画廊走普通逐图直存。
    if (githubBtRelayService.isConfigured && googleDriveUploadService.isDirectCloudActive) {
      return _startCloudRelayTask(
        gid: gid,
        title: gallery.title,
        torrentUrl: torrent.torrentUrl,
        magnetUrl: torrent.magnetUrl,
        torrentTitle: torrent.title,
      );
    }

    // F86：bt_staging 已达上限时不再开新 BT 任务，直接走逐图直存 Google Drive（不占本地暂存）。
    if (!await _hasStagingBudgetForNewTorrent(gid, torrentSize: torrent.size)) {
      return false;
    }

    if (!await _ensureAria2Running()) {
      log.warning('Bt: aria2 engine unavailable, gallery $gid falls back to normal download');
      return false;
    }

    final String stagingDir = galleryDownloadService.isCloudDirectDownloadActive

        /// 云端直存时正式下载根目录（SMB）可能离线且图片不会落本地；
        /// BT 临时文件放到应用数据目录，完成后由 importTorrentImages 直接上传 Google Drive。
        ? p.join(pathService.getVisibleDir().path, 'bt_staging', gid.toString())
        : p.join(galleryDownloadService.computeGalleryDownloadAbsolutePath(gallery.title, gid), _stagingDirName);
    String rpcGid;
    try {
      await io.Directory(stagingDir).create(recursive: true);
      rpcGid = await _addToAria2(torrentUrl: torrent.torrentUrl, magnetUrl: torrent.magnetUrl, stagingDir: stagingDir);
    } catch (e) {
      log.warning('Bt: add torrent failed for gallery $gid, use normal download. reason: $e', e, true);
      await _cleanupStaging(stagingDir);
      return false;
    }

    final BtTaskState state = BtTaskState(
      gid: gid,
      title: gallery.title,
      torrentTitle: torrent.title,
      magnetUrl: torrent.magnetUrl,
      torrentUrl: torrent.torrentUrl,
      stagingDir: stagingDir,
      rpcGid: rpcGid,
      startedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    tasks[gid] = state;
    _schedulePersist();
    _ensureMonitor();
    progressRevision.value++;
    log.info(
      'Bt: torrent-first start gallery $gid, torrent="${torrent.title}", seeds=${torrent.seeds}, peers=${torrent.peers}, size=${torrent.size}',
    );
    return true;
  }

  /// 优先用 `.torrent` 文件（`addTorrent`），拿不到再用磁力链（`addUri`）。
  Future<String> _addToAria2(
      {required String torrentUrl,
      required String magnetUrl,
      required String stagingDir,
      String? localTorrentFilePath}) async {
    final Aria2Client client = _client!;
    final Map<String, String> options = <String, String>{
      'dir': stagingDir,
      'seed-time': '0',
    };
    if (localTorrentFilePath != null && localTorrentFilePath.isNotEmpty) {
      try {
        final Uint8List bytes = await io.File(localTorrentFilePath).readAsBytes();
        if (bytes.isNotEmpty && bytes[0] == 0x64) {
          return await client.addTorrent(base64Encode(bytes), options: options);
        }
      } catch (e) {
        log.debug('Bt: load local torrent failed ($localTorrentFilePath), try remote. reason: $e');
      }
    }
    if (torrentUrl.isNotEmpty) {
      try {
        final Uint8List bytes = await ehRequest.requestTorrentBytes(torrentUrl, receiveTimeout: 30 * 1000);
        if (bytes.isNotEmpty && bytes[0] == 0x64) {
          return await client.addTorrent(base64Encode(bytes), options: options);
        }
        log.debug('Bt: .torrent response is not bencode (firstByte=${bytes.isEmpty ? 'empty' : bytes[0]}), try magnet');
      } catch (e) {
        log.debug('Bt: download .torrent failed, try magnet. reason: $e');
      }
    }
    if (magnetUrl.isEmpty) {
      throw StateError('empty magnet url');
    }
    return client.addUri(<String>[magnetUrl], options: options);
  }

  Future<String?> _findLocalTorrentFile(String stagingDir) async {
    try {
      final io.Directory dir = io.Directory(stagingDir);
      if (!await dir.exists()) {
        return null;
      }
      await for (final io.FileSystemEntity entity in dir.list(recursive: false, followLinks: false)) {
        if (entity is io.File && entity.path.toLowerCase().endsWith('.torrent')) {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<bool> _hasAria2ControlFile(String stagingDir) async {
    try {
      final io.Directory dir = io.Directory(stagingDir);
      if (!await dir.exists()) {
        return false;
      }
      await for (final io.FileSystemEntity entity in dir.list(recursive: false, followLinks: false)) {
        if (entity is io.File && entity.path.toLowerCase().endsWith('.aria2')) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// 将状态文件里残留、但当前 aria2 会话没有的任务用本地 .torrent 直接交回 aria2 原生续传。
  Future<bool> _tryReattachRestoredTask(BtTaskState state) async {
    if (_client == null) {
      return false;
    }
    if (!await _hasAria2ControlFile(state.stagingDir)) {
      return false;
    }
    final String? localTorrent = await _findLocalTorrentFile(state.stagingDir);
    if (localTorrent == null) {
      return false;
    }
    try {
      final String gid = await _addToAria2(
        torrentUrl: state.torrentUrl,
        magnetUrl: state.magnetUrl,
        stagingDir: state.stagingDir,
        localTorrentFilePath: localTorrent,
      );
      state.rpcGid = gid;
      state.statusText = 'waiting';
      log.info('Bt: reattached gallery ${state.gid} from local torrent to aria2 (gid=$gid)');
      return true;
    } catch (e) {
      log.warning('Bt: reattach gallery ${state.gid} failed: $e');
      return false;
    }
  }

  Future<bool> _ensureAria2Running() async {
    final Aria2Client? existing = _client;
    if (existing != null && _process != null) {
      try {
        await existing.getVersion().timeout(const Duration(seconds: 30));
        return true;
      } catch (_) {
        await _killProcess();
      }
    }
    final Future<bool>? pending = _startingFuture;
    if (pending != null) {
      return pending;
    }
    final Future<bool> startFuture = _startAria2();
    _startingFuture = startFuture;
    try {
      return await startFuture;
    } finally {
      _startingFuture = null;
    }
  }

  Future<String?> _ensureAria2Exe() async {
    final String custom = btDownloadSetting.aria2Path.value.trim();
    if (custom.isNotEmpty && io.File(custom).existsSync()) {
      return custom;
    }
    if (!io.Platform.isWindows) {
      return null;
    }
    final String btDir = p.join(pathService.getVisibleDir().path, 'bt');
    final String exePath = p.join(btDir, 'aria2c.exe');
    final io.File exe = io.File(exePath);
    final ByteData data = await rootBundle.load(_aria2AssetPath);
    if (!exe.existsSync() || exe.lengthSync() != data.lengthInBytes) {
      io.Directory(btDir).createSync(recursive: true);
      exe.writeAsBytesSync(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    }
    return exePath;
  }

  Future<int> _findFreePort() async {
    final io.ServerSocket socket = await io.ServerSocket.bind(io.InternetAddress.loopbackIPv4, 0);
    final int port = socket.port;
    await socket.close();
    return port;
  }

  String _randomSecret() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  Future<bool> _startAria2() async {
    try {
      final String? exe = await _ensureAria2Exe();
      if (exe == null) {
        log.warning('Bt: aria2c.exe not available on this platform or asset missing');
        return false;
      }
      final int port = await _findFreePort();
      final String secret = _randomSecret();
      final String btRoot = p.join(pathService.getVisibleDir().path, 'bt');
      await io.Directory(btRoot).create(recursive: true);
      _sessionFilePath = p.join(btRoot, _sessionFileName);
      bool hasSession = false;
      try {
        final io.File sessionFile = io.File(_sessionFilePath);
        hasSession = await sessionFile.exists() && await sessionFile.length() > 0;
      } catch (_) {}
      _sessionExistedBeforeStart = hasSession;
      _sessionStartupSettled = false;

      final List<String> args = <String>[
        '--enable-rpc',
        '--rpc-listen-port=$port',
        '--rpc-secret=$secret',
        '--rpc-listen-all=false',
        '--no-conf=true',
        '--continue=true',
        '--summary-interval=0',
        '--console-log-level=warn',
        '--show-console-readout=false',
        '--dir=$btRoot',
        // F73：会话与断点恢复交给 aria2 原生机制，不再自写 430 任务重挂循环。
        '--save-session=$_sessionFilePath',
        '--save-session-interval=30',
        '--auto-save-interval=30',
        if (hasSession) '--input-file=$_sessionFilePath',
        '--stop-with-process=${io.pid}',
        '--max-concurrent-downloads=96',
        // 完成后不继续做种；不要设置 --bt-stop-timeout（它会把 0 速度的正常等待任务停掉，
        // 造成大量 errorCode=7 并错误回退普通下载）。
        '--seed-time=0',
      ];
      log.info('Bt: starting aria2c exe=$exe port=$port pid=${io.pid} btRoot=$btRoot hasSession=$hasSession');
      final io.Process process = await io.Process.start(exe, args, runInShell: false);
      _process = process;
      log.info('Bt: aria2c launched pid=${process.pid}');
      final StringBuffer aria2Output = StringBuffer();
      void rememberAria2Line(String line) {
        final String trimmed = line.trim();
        if (trimmed.isEmpty) {
          return;
        }
        aria2Output.writeln(trimmed);
        if (aria2Output.length > 4000) {
          final String text = aria2Output.toString();
          aria2Output
            ..clear()
            ..write(text.substring(text.length - 2000));
        }
      }

      process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((String line) {
        // aria2 控制台进度输出（[#gid ...]）每秒每任务都可能刷新，绝不能再逐行写日志：
        // 191 个 BT 任务时日志 IO 会把 UI 拖到数秒无响应。只留在内存环形缓冲里，RPC 启动失败时一并输出。
        rememberAria2Line(line);
      });
      process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((String line) {
        rememberAria2Line(line);
      });
      unawaited(process.exitCode.then((int code) {
        log.info('Bt: aria2c exited with code $code');
        aria2Running.value = false;
        if (_process == process) {
          _process = null;
        }
        _client?.close();
        _client = null;
      }));

      final Aria2Client client = Aria2Client(port: port, secret: secret);
      String? lastRpcError;
      for (int i = 0; i < 60; i++) {
        try {
          final String version = await client.getVersion();
          _client = client;
          aria2Version.value = version;
          aria2Running.value = true;
          lastError.value = null;
          log.info('Bt: aria2 RPC ready, version=$version, port=$port, exe=$exe');
          return true;
        } catch (e) {
          lastRpcError = '$e';
          await Future<void>.delayed(const Duration(milliseconds: 500));
          if (_process == null) {
            break;
          }
        }
      }
      log.warning(
        'Bt: aria2 RPC not ready in time (port=$port, lastRpcError=$lastRpcError, '
        'processAlive=${_process != null}, output="${aria2Output.toString().trim()}")',
      );
      client.close();
      await _killProcess();
      return false;
    } catch (e, s) {
      log.error('Bt: start aria2 failed', e, s);
      lastError.value = '$e';
      return false;
    }
  }

  Future<void> _killProcess() async {
    final io.Process? process = _process;
    _process = null;
    _client?.close();
    _client = null;
    aria2Running.value = false;
    if (process != null) {
      try {
        process.kill(io.ProcessSignal.sigkill);
      } catch (_) {}
    }
  }

  void _ensureMonitor() {
    _pollTimer ??= Timer.periodic(_pollInterval, (_) => unawaited(pollNow()));
  }

  void _stopMonitor() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// 立即轮询一次所有 BT 任务（定时器也会调用）。
  Future<void> pollNow() async {
    if (_polling || tasks.isEmpty) {
      return;
    }
    _polling = true;
    try {
      final DateTime now = DateTime.now();
      final int fallbackDays = btDownloadSetting.fallbackDays.value;
      final List<BtTaskState> cloudTasks = tasks.values.where((BtTaskState state) => state.cloudRelay).toList();
      final bool hasLocalTasks = tasks.values.any((BtTaskState state) => !state.cloudRelay);
      bool cloudChanged = false;
      bool cloudTaskSetChanged = false;
      for (final BtTaskState state in cloudTasks) {
        if (!tasks.containsKey(state.gid)) {
          continue;
        }
        final bool taskSetChanged = await _pollCloudRelayTask(state, now: now, fallbackDays: fallbackDays);
        cloudChanged = true;
        if (taskSetChanged) {
          cloudTaskSetChanged = true;
        }
      }
      if (cloudTaskSetChanged) {
        _schedulePersist();
      }
      if (!hasLocalTasks) {
        if (cloudChanged) {
          progressRevision.value++;
        }
        if (tasks.isEmpty) {
          _stopMonitor();
        }
        return;
      }

      final bool running = await _ensureAria2Running();
      if (!running) {
        for (final BtTaskState state in tasks.values.toList()) {
          if (state.cloudRelay) {
            continue;
          }
          if (state.isExpired(now, fallbackDays)) {
            await _fallbackToNormal(state.gid, 'aria2 unavailable and timeout ${fallbackDays}d', notify: false);
          }
        }
        progressRevision.value++;
        return;
      }

      // 画廊已从下载列表删除时，对应的 aria2 任务/暂存目录也不该继续占资源。
      await _pruneOrphanTasks();
      if (tasks.isEmpty) {
        return;
      }

      // 旧版没有 aria2 会话文件：首次迁移只做一次后台把含 .aria2 控制文件的任务交回 aria2；
      // 之后全部由 aria2 的 --save-session / --input-file 原生恢复。
      if (!_legacyRestoreDone && !_sessionExistedBeforeStart) {
        await _migrateLegacyTasksOnce();
      }

      Map<String, Map<String, dynamic>> statusByGid = await _fetchStatusMap();
      Map<String, Map<String, dynamic>> statusByDir = _indexStatusByDir(statusByGid);
      if (!_sessionStartupSettled && _sessionExistedBeforeStart && tasks.isNotEmpty) {
        _sessionStartupSettled = true;
        final bool hasUnmatched = tasks.values.any((BtTaskState state) {
          final String? gid = state.rpcGid;
          if (gid != null && statusByGid.containsKey(gid)) {
            return false;
          }
          return !statusByDir.containsKey(_normalizeDir(state.stagingDir));
        });
        if (hasUnmatched) {
          // aria2 通过 --input-file 载入会话是异步的：等它把旧任务全部登记后再判定缺失，
          // 避免把仍在会话里的种子重复 addTorrent（errorCode=12 InfoHash already registered）。
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          statusByGid = await _fetchStatusMap();
          statusByDir = _indexStatusByDir(statusByGid);
        }
      } else if (!_sessionExistedBeforeStart) {
        _sessionStartupSettled = true;
      }

      bool changed = cloudChanged;
      bool taskSetChanged = cloudTaskSetChanged;
      for (final BtTaskState state in tasks.values.toList()) {
        if (!tasks.containsKey(state.gid) || state.cloudRelay) {
          continue;
        }
        Map<String, dynamic>? status = statusByGid[state.rpcGid];
        status ??= statusByDir[_normalizeDir(state.stagingDir)];
        if (status == null) {
          // aria2 当前进程里没有这个任务：不能直接当成“已完成”或“下载失败”。
          // 1) 有 .aria2 控制文件 + 本地 .torrent：交回 aria2 原生断点续传；
          // 2) 暂存目录里已有图片/非空归档：按已完成任务解压导入；
          // 3) 只有 0 字节占位（或空目录）：清掉占位后重新加入 aria2 继续 BT；
          // 4) 有非零残片但无法续传：标记 error，按超时天数到期再回退普通下载。
          // 解压/上传可能耗时几十秒：后台执行并限制并发，不能阻塞其它本地种子重挂回 aria2。
          final _AbsentTaskOutcome outcome = await _recoverAbsentTask(state, now: now, fallbackDays: fallbackDays);
          if (outcome == _AbsentTaskOutcome.progressChanged) {
            changed = true;
          } else if (outcome == _AbsentTaskOutcome.taskSetChanged) {
            taskSetChanged = true;
            changed = true;
          }
          continue;
        }

        final String? newGid = status['gid']?.toString();
        if (newGid != null && newGid.isNotEmpty && newGid != state.rpcGid) {
          state.rpcGid = newGid;
          changed = true;
        }
        final String newStatus = status['status']?.toString() ?? state.statusText;
        final int newCompleted = int.tryParse('${status['completedLength']}') ?? state.completedBytes;
        final int newTotal = int.tryParse('${status['totalLength']}') ?? state.totalBytes;
        final int newSpeed = int.tryParse('${status['downloadSpeed']}') ?? 0;
        if (newStatus != state.statusText ||
            newCompleted != state.completedBytes ||
            newTotal != state.totalBytes ||
            newSpeed != state.downloadSpeed) {
          state.statusText = newStatus;
          state.completedBytes = newCompleted;
          state.totalBytes = newTotal;
          state.downloadSpeed = newSpeed;
          changed = true;
        }

        if (newStatus == 'complete') {
          // 不能在这里 await 导入：几百张图上传 Google Drive 会阻塞轮询，
          // 导致其它完成任务和断点续传全部停摆。
          _scheduleCompleteTask(state);
          continue;
        }
        if (newStatus == 'error' || newStatus == 'removed') {
          final String errorCode = '${status['errorCode'] ?? ''}'.trim();
          final String errorMessage = '${status['errorMessage'] ?? ''}'.trim();
          // aria2 errorCode=13：数据文件已存在但缺少 .aria2 控制文件（多为历史版本/异常退出留下的
          // 0 字节占位）。清掉 0 字节占位后重新加入 aria2 再下一次；其它错误或重加失败仍回退普通下载。
          if (newStatus == 'error' &&
              errorCode == '13' &&
              await _reAddAfterClearingPlaceholders(state, reason: 'aria2 errorCode=13')) {
            changed = true;
          } else {
            await _fallbackToNormal(state.gid, 'aria2 status=$newStatus errorCode=$errorCode $errorMessage',
                notify: false);
            taskSetChanged = true;
            changed = true;
          }
          continue;
        }
        if (state.isExpired(now, fallbackDays)) {
          await _fallbackToNormal(state.gid, 'timeout ${fallbackDays}d', notify: false);
          taskSetChanged = true;
          changed = true;
          continue;
        }
      }

      if (changed) {
        progressRevision.value++;
      }
      if (taskSetChanged) {
        _schedulePersist();
      }
      if (tasks.isEmpty) {
        _stopMonitor();
      }
    } catch (e) {
      log.warning('Bt: poll failed: $e');
    } finally {
      _polling = false;
    }
  }

  String _normalizeDir(String dir) {
    String normalized = dir.replaceAll('/', '\\').toLowerCase();
    while (normalized.endsWith('\\')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  Map<String, Map<String, dynamic>> _indexStatusByDir(Map<String, Map<String, dynamic>> statusByGid) {
    final Map<String, Map<String, dynamic>> statusByDir = <String, Map<String, dynamic>>{};
    for (final Map<String, dynamic> status in statusByGid.values) {
      final String? dir = status['dir']?.toString();
      if (dir != null && dir.isNotEmpty) {
        statusByDir[_normalizeDir(dir)] = status;
      }
    }
    return statusByDir;
  }

  void _scheduleCompleteTask(BtTaskState state) {
    if (_completingGids.contains(state.gid) || _completingGids.length >= 2) {
      return;
    }
    _completingGids.add(state.gid);
    unawaited(
      _completeTask(state).whenComplete(() {
        _completingGids.remove(state.gid);
        progressRevision.value++;
      }),
    );
  }

  Future<bool> _pollCloudRelayTask(BtTaskState state, {required DateTime now, required int fallbackDays}) async {
    if (_completingGids.contains(state.gid)) {
      return false;
    }
    final int? runId = state.githubRunId;
    if (runId == null) {
      await _fallbackToNormal(state.gid, 'GitHub relay run id missing', notify: false);
      return true;
    }
    try {
      final GitHubBtRelayRun run = await githubBtRelayService.getRun(runId);
      final String displayStatus = run.displayStatus;
      if (state.statusText != displayStatus) {
        state.statusText = displayStatus;
      }
      state.downloadSpeed = 0;
      if (run.isSuccess) {
        state.statusText = 'completed';
        _scheduleCloudRelayComplete(state);
        return false;
      }
      if (run.isFailed) {
        await _fallbackToNormal(state.gid, 'GitHub relay ${run.displayStatus}', notify: false);
        return true;
      }
    } catch (e) {
      log.warning('Bt: GitHub relay poll failed for gallery ${state.gid}, run=$runId: $e');
    }
    if (state.isExpired(now, fallbackDays)) {
      await _fallbackToNormal(state.gid, 'GitHub relay timeout ${fallbackDays}d', notify: false);
      return true;
    }
    return false;
  }

  void _scheduleCloudRelayComplete(BtTaskState state) {
    if (_completingGids.contains(state.gid) || _completingGids.length >= 2) {
      return;
    }
    _completingGids.add(state.gid);
    unawaited(
      _completeCloudRelayTask(state).whenComplete(() {
        _completingGids.remove(state.gid);
        progressRevision.value++;
      }),
    );
  }

  Future<void> _completeCloudRelayTask(BtTaskState state) async {
    if (!tasks.containsKey(state.gid)) {
      return;
    }
    final int gid = state.gid;
    int pageCount = -1;
    for (final GalleryDownloadedData gallery in galleryDownloadService.galleries) {
      if (gallery.gid == gid) {
        pageCount = gallery.pageCount;
        break;
      }
    }
    try {
      final Map<String, String> driveFiles = await googleDriveUploadService.listDirectGalleryFiles(gid, state.title);
      final Map<int, String> fileIds = <int, String>{};
      final Map<int, String> fileNames = <int, String>{};
      bool invalid = false;
      final RegExp namePattern = RegExp(r'^(\d+)\.([A-Za-z0-9]+)$');
      for (final MapEntry<String, String> entry in driveFiles.entries) {
        final RegExpMatch? match = namePattern.firstMatch(entry.key);
        if (match == null) {
          continue;
        }
        final int? serialNo = int.tryParse(match.group(1)!);
        if (serialNo == null || fileIds.containsKey(serialNo)) {
          invalid = true;
          break;
        }
        fileIds[serialNo] = entry.value;
        fileNames[serialNo] = entry.key;
      }
      if (!invalid && pageCount > 0 && fileIds.length == pageCount) {
        for (int serialNo = 0; serialNo < pageCount; serialNo++) {
          if (!fileIds.containsKey(serialNo) || !fileNames.containsKey(serialNo)) {
            invalid = true;
            break;
          }
        }
      } else {
        invalid = true;
      }
      if (invalid || pageCount <= 0) {
        log.warning(
          'Bt: GitHub relay Drive import count mismatch for gallery $gid, '
          'files=${fileIds.length}, pageCount=$pageCount, invalid=$invalid',
        );
        await _fallbackToNormal(
            gid, 'GitHub relay Drive import count mismatch (files=${fileIds.length}, pageCount=$pageCount)',
            notify: false);
        return;
      }
      bool ok = false;
      for (int attempt = 1; attempt <= 3; attempt++) {
        try {
          ok = await galleryDownloadService.importTorrentImagesFromDrive(
            gid,
            fileIds: fileIds,
            fileNames: fileNames,
            sourceUrl: state.magnetUrl.isNotEmpty ? state.magnetUrl : state.torrentUrl,
          );
        } catch (e, s) {
          log.error('Bt: GitHub relay Drive import failed for gallery $gid', e, s);
          ok = false;
        }
        if (ok || attempt == 3) {
          break;
        }
        log.warning('Bt: GitHub relay Drive import attempt $attempt/3 failed for gallery $gid, retrying');
        await Future<void>.delayed(Duration(seconds: attempt == 1 ? 3 : 8));
      }
      if (ok) {
        tasks.remove(gid);
        await _persistNow();
        log.info('Bt: gallery $gid imported from GitHub relay (${fileIds.length} images)');
        if (tasks.isEmpty) {
          _stopMonitor();
        }
        return;
      }
    } catch (e, s) {
      log.error('Bt: GitHub relay Drive import error for gallery $gid', e, s);
    }
    await _fallbackToNormal(gid, 'GitHub relay Drive import failed', notify: false);
  }

  Future<Map<String, Map<String, dynamic>>> _fetchStatusMap() async {
    final Aria2Client client = _client!;
    final List<Map<String, dynamic>> active = await client.tellActive(keys: _statusKeys);
    final List<Map<String, dynamic>> waiting = await client.tellWaiting(0, 2000, keys: _statusKeys);
    final List<Map<String, dynamic>> stopped = await client.tellStopped(0, 2000, keys: _statusKeys);
    final Map<String, Map<String, dynamic>> map = <String, Map<String, dynamic>>{};
    for (final List<Map<String, dynamic>> list in <List<Map<String, dynamic>>>[active, waiting, stopped]) {
      for (final Map<String, dynamic> status in list) {
        final String? gid = status['gid']?.toString();
        if (gid != null && gid.isNotEmpty) {
          map[gid] = status;
        }
      }
    }
    return map;
  }

  /// 清理暂存目录排队串行执行：一次回退上百个任务时避免几十个大目录同时删除把磁盘打满。
  void _enqueueCleanup(String stagingDir) {
    _cleanupChain = _cleanupChain.then((_) => _cleanupStaging(stagingDir)).catchError((_) {});
  }

  /// 画廊已经不在下载列表里的 BT 任务：停掉 aria2 任务并清理暂存目录。
  Future<void> _pruneOrphanTasks() async {
    if (!galleryDownloadService.isDownloadTaskDetailLoaded || tasks.isEmpty) {
      return;
    }
    bool changed = false;
    for (final BtTaskState state in tasks.values.toList()) {
      if (galleryDownloadService.galleryDownloadInfos.containsKey(state.gid)) {
        continue;
      }
      tasks.remove(state.gid);
      if (!state.cloudRelay) {
        try {
          await _client?.forceRemove(state.rpcGid).timeout(const Duration(seconds: 2));
        } catch (_) {}
      } else if (state.githubRunId != null) {
        unawaited(githubBtRelayService.cancelRun(state.githubRunId!));
      }
      _enqueueCleanup(state.stagingDir);
      changed = true;
      log.info('Bt: drop orphan task for gallery ${state.gid} (not in download list)');
    }
    if (changed) {
      _schedulePersist();
      progressRevision.value++;
      if (tasks.isEmpty) {
        _stopMonitor();
      }
    }
  }

  /// 旧版本没有 aria2 原生会话文件时的单次迁移：
  /// - 暂存目录里已有 `.aria2` 控制文件的任务：限流交回 aria2 继续续下；
  /// - 控制文件缺失（aria2 必然报 errorCode=13）或没有种源信息的任务：清理暂存并回退普通下载。
  Future<void> _migrateLegacyTasksOnce() async {
    if (_legacyRestoreDone) {
      return;
    }
    _legacyRestoreDone = true;
    final List<BtTaskState> snapshot = tasks.values.toList();
    final List<BtTaskState> resumable = <BtTaskState>[];
    final List<BtTaskState> nonResumable = <BtTaskState>[];
    for (final BtTaskState state in snapshot) {
      if (state.cloudRelay) {
        continue;
      }
      bool hasControlFile = false;
      try {
        final io.Directory dir = io.Directory(state.stagingDir);
        if (await dir.exists()) {
          await for (final io.FileSystemEntity entity in dir.list(recursive: false, followLinks: false)) {
            if (entity is io.File && entity.path.toLowerCase().endsWith('.aria2')) {
              hasControlFile = true;
              break;
            }
          }
        }
      } catch (_) {}
      if (hasControlFile &&
          state.statusText != 'error' &&
          (state.torrentUrl.isNotEmpty || state.magnetUrl.isNotEmpty)) {
        resumable.add(state);
      } else {
        nonResumable.add(state);
      }
    }
    log.info(
        'Bt: legacy state migration: ${resumable.length} resumable via aria2, ${nonResumable.length} fallback to normal');

    // 画廊已从下载列表删除时，对应的 aria2 任务/暂存目录也不该继续占资源。
    await _pruneOrphanTasks();

    for (final BtTaskState state in nonResumable) {
      if (!tasks.containsKey(state.gid)) {
        continue;
      }
      // 没有 .aria2 控制文件的任务无法安全续传：先尝试把目录里已经完整的图片导入
      // （例如上次已完成但导入失败的），图片不全时 _completeTask 会回退普通下载。
      await _completeTask(state);
    }

    int nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        if (nextIndex >= resumable.length) {
          return;
        }
        final BtTaskState state = resumable[nextIndex++];
        if (!tasks.containsKey(state.gid)) {
          continue;
        }
        try {
          final String? localTorrent = await _findLocalTorrentFile(state.stagingDir);
          final String gid = await _addToAria2(
            torrentUrl: state.torrentUrl,
            magnetUrl: state.magnetUrl,
            stagingDir: state.stagingDir,
            localTorrentFilePath: localTorrent,
          );
          state.rpcGid = gid;
          state.statusText = 'waiting';
        } catch (e) {
          // F86：回退普通下载后暂存目录不会再被任何流程使用（逐图下载直接从网络/直存 Google Drive），
          // 必须随回退清理，不能把整包 zip + 解压图片留在 bt_staging 里。
          await _fallbackToNormal(state.gid, 'legacy restore failed: $e', notify: false);
        }
      }
    }

    await Future.wait(List<Future<void>>.generate(_maxConcurrentLegacyRestores, (_) => worker()));
    await _persistNow();
    progressRevision.value++;
    log.info('Bt: legacy state migration finished, remaining ${tasks.length} task(s)');
  }

  Future<void> _completeTask(BtTaskState state) async {
    await _extractTorrentArchives(state.stagingDir);
    final List<String> files = await _collectImageFiles(state.stagingDir);
    log.info('Bt: torrent complete for gallery ${state.gid}, imageFiles=${files.length}');
    if (files.isEmpty) {
      // 没有任何可用图片：既不能当成完成导入，也不能直接回退普通下载（aria2 里缺失/异常退出
      // 留下的 0 字节占位任务会被批量误判成“完成→0 图→回退”，形成普通下载风暴）。
      // 交给缺失任务恢复流程：清占位重加 aria2 / 标记 error 等超时；这里不重复调度完成也不再重下。
      _completeEmptyGids.add(state.gid);
      log.warning('Bt: gallery ${state.gid} has no local image files after extraction, recover instead of import');
      final _AbsentTaskOutcome outcome = await _recoverAbsentTask(
        state,
        now: DateTime.now(),
        fallbackDays: btDownloadSetting.fallbackDays.value,
        scheduleComplete: false,
        allowReAdd: false,
      );
      if (outcome == _AbsentTaskOutcome.taskSetChanged) {
        _schedulePersist();
      }
      progressRevision.value++;
      return;
    }
    int pageCount = -1;
    for (final GalleryDownloadedData gallery in galleryDownloadService.galleries) {
      if (gallery.gid == state.gid) {
        pageCount = gallery.pageCount;
        break;
      }
    }
    bool ok = false;
    const int maxImportAttempts = 3;
    for (int attempt = 1; attempt <= maxImportAttempts; attempt++) {
      try {
        ok = await galleryDownloadService.importTorrentImages(state.gid, files, sourceUrl: state.magnetUrl);
      } catch (e, s) {
        log.error('Bt: import torrent images failed for gallery ${state.gid}', e, s);
        ok = false;
      }
      if (ok || files.length != pageCount || attempt == maxImportAttempts) {
        break;
      }
      log.warning('Bt: import attempt $attempt/$maxImportAttempts failed for gallery ${state.gid}, retrying');
      await Future<void>.delayed(Duration(seconds: attempt == 1 ? 3 : 8));
    }
    if (ok) {
      tasks.remove(state.gid);
      await _persistNow();
      await _cleanupStaging(state.stagingDir);
      progressRevision.value++;
      log.info('Bt: gallery ${state.gid} imported from torrent (${files.length} images)');
      if (tasks.isEmpty) {
        _stopMonitor();
      }
      return;
    }
    // F86：导入失败回退逐图下载时同步清理暂存目录，避免 zip + 解压图片长期占满本地磁盘。
    await _fallbackToNormal(state.gid, 'import failed (imageFiles=${files.length})', notify: false);
  }

  /// 画廊种子通常打包成单个 zip/cbz，先把压缩包解开再收集图片；
  /// 种子本身就是散图时不产生作用。解压到压缩包所在目录。
  Future<void> _extractTorrentArchives(String stagingDir) async {
    final io.Directory dir = io.Directory(stagingDir);
    final List<io.File> archives = <io.File>[];
    try {
      if (!await dir.exists()) {
        return;
      }
      await for (final io.FileSystemEntity entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is io.File) {
          final String ext = p.extension(entity.path).toLowerCase();
          if (ext == '.zip' || ext == '.cbz') {
            archives.add(entity);
          }
        }
      }
    } catch (e) {
      log.warning('Bt: scan torrent archives failed: $e');
      return;
    }
    for (final io.File archive in archives) {
      final String targetDir = p.dirname(archive.path);
      try {
        if (!await hasZipEndOfCentralDirectory(archive.path)) {
          log.warning(
            'Bt: skip incomplete archive ${p.basename(archive.path)} '
            '(no ZIP EOCD, size=${await archive.length()})',
          );
          continue;
        }
        final bool ok = await extractZipArchive(archive.path, targetDir);
        log.info('Bt: extract archive ${p.basename(archive.path)} -> $targetDir, ok=$ok');
        if (ok) {
          // F86：图片已解压到同目录，原压缩包（常为数 GB）不再需要，立即删除以降低暂存峰值。
          try {
            final int archiveBytes = await archive.length();
            await archive.delete();
            _stagingUsageCacheAt = null;
            log.info(
                'Bt: removed extracted archive ${p.basename(archive.path)} (${(archiveBytes / 1024 / 1024).toStringAsFixed(1)} MB)');
          } catch (e) {
            log.debug('Bt: remove extracted archive failed (${archive.path}): $e');
          }
        } else {
          log.warning('Bt: extract archive failed: ${archive.path}');
        }
      } catch (e) {
        log.warning('Bt: extract archive error: ${archive.path}, $e', e, true);
      }
    }
  }

  Future<List<String>> _collectImageFiles(String stagingDir) async {
    final List<String> files = <String>[];
    try {
      final io.Directory dir = io.Directory(stagingDir);
      if (!await dir.exists()) {
        return files;
      }
      await for (final io.FileSystemEntity entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is io.File && isBtImageFile(entity.path)) {
          files.add(entity.path);
        }
      }
    } catch (e) {
      log.warning('Bt: list staging dir failed: $e');
    }
    return sortBtImagePaths(files);
  }

  /// 暂存目录里是否有可导入的完成产物：已解压的图片，或非空的 zip/cbz 归档。
  Future<bool> _hasStagingImportableArtifacts(String stagingDir) async {
    try {
      final io.Directory dir = io.Directory(stagingDir);
      if (!await dir.exists()) {
        return false;
      }
      await for (final io.FileSystemEntity entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! io.File) {
          continue;
        }
        if (isBtImageFile(entity.path)) {
          return true;
        }
        final String lower = entity.path.toLowerCase();
        if (lower.endsWith('.zip') || lower.endsWith('.cbz')) {
          try {
            // 非 0 字节不代表可用：aria2 预分配/取消留下的全 0 占位文件同样
            // 没有 EOCD，交给 ZipDecoder 会逐字节扫完整个大文件占满一个核。
            if (await hasZipEndOfCentralDirectory(entity.path)) {
              return true;
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
    return false;
  }

  /// 统计暂存目录里的数据文件（排除 .torrent / .aria2 元数据）：是否有非零残片、多少 0 字节占位。
  Future<_StagingDataSummary> _summarizeStagingData(String stagingDir) async {
    int fileCount = 0;
    int totalBytes = 0;
    int zeroByteCount = 0;
    try {
      final io.Directory dir = io.Directory(stagingDir);
      if (!await dir.exists()) {
        return const _StagingDataSummary(fileCount: 0, totalBytes: 0, zeroByteCount: 0);
      }
      await for (final io.FileSystemEntity entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! io.File) {
          continue;
        }
        final String lower = entity.path.toLowerCase();
        if (lower.endsWith('.torrent') || lower.endsWith('.aria2')) {
          continue;
        }
        fileCount++;
        try {
          final int length = await entity.length();
          totalBytes += length;
          if (length == 0) {
            zeroByteCount++;
          }
        } catch (_) {}
      }
    } catch (_) {}
    return _StagingDataSummary(fileCount: fileCount, totalBytes: totalBytes, zeroByteCount: zeroByteCount);
  }

  /// 删除暂存目录里的 0 字节数据占位文件（保留 .torrent / .aria2），返回删除数量。
  Future<int> _removeZeroByteDataFiles(String stagingDir) async {
    int removed = 0;
    try {
      final io.Directory dir = io.Directory(stagingDir);
      if (!await dir.exists()) {
        return 0;
      }
      final List<io.File> toDelete = <io.File>[];
      await for (final io.FileSystemEntity entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! io.File) {
          continue;
        }
        final String lower = entity.path.toLowerCase();
        if (lower.endsWith('.torrent') || lower.endsWith('.aria2')) {
          continue;
        }
        try {
          if (await entity.length() == 0) {
            toDelete.add(entity);
          }
        } catch (_) {}
      }
      for (final io.File file in toDelete) {
        try {
          await file.delete();
          removed++;
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }

  /// 清掉 0 字节占位后把任务重新加入 aria2 重新 BT 下载；每个 gid 每次运行最多尝试一次。
  Future<bool> _reAddAfterClearingPlaceholders(BtTaskState state, {required String reason}) async {
    if (_reAddAttemptedGids.contains(state.gid)) {
      return false;
    }
    final Aria2Client? client = _client;
    if (client == null) {
      return false;
    }
    if (state.torrentUrl.isEmpty && state.magnetUrl.isEmpty) {
      return false;
    }
    _reAddAttemptedGids.add(state.gid);
    try {
      final int removed = await _removeZeroByteDataFiles(state.stagingDir);
      final String? localTorrent = await _findLocalTorrentFile(state.stagingDir);
      final String oldGid = state.rpcGid;
      if (oldGid.isNotEmpty) {
        try {
          await client.forceRemove(oldGid).timeout(const Duration(seconds: 2));
        } catch (_) {}
      }
      final String gid = await _addToAria2(
        torrentUrl: state.torrentUrl,
        magnetUrl: state.magnetUrl,
        stagingDir: state.stagingDir,
        localTorrentFilePath: localTorrent,
      );
      state.rpcGid = gid;
      state.statusText = 'waiting';
      state.completedBytes = 0;
      state.downloadSpeed = 0;
      log.info(
        'Bt: re-added gallery ${state.gid} to aria2 ($reason; cleared $removed zero-byte placeholder(s), '
        'localTorrent=${localTorrent != null}, gid=$gid)',
      );
      return true;
    } catch (e) {
      log.warning('Bt: re-add gallery ${state.gid} failed ($reason): $e');
      return false;
    }
  }

  /// aria2 找不到任务（或完成导入时没有任何图片）时的恢复：
  /// 续传 → 导入已完成产物 → 清 0 字节占位重加 aria2 → 标记 error 等超时回退，避免批量回退风暴。
  Future<_AbsentTaskOutcome> _recoverAbsentTask(
    BtTaskState state, {
    required DateTime now,
    required int fallbackDays,
    bool scheduleComplete = true,
    bool allowReAdd = true,
  }) async {
    if (!tasks.containsKey(state.gid)) {
      return _AbsentTaskOutcome.unchanged;
    }
    if (await _tryReattachRestoredTask(state)) {
      return _AbsentTaskOutcome.taskSetChanged;
    }
    if (scheduleComplete &&
        !_completeEmptyGids.contains(state.gid) &&
        await _hasStagingImportableArtifacts(state.stagingDir)) {
      _scheduleCompleteTask(state);
      return _AbsentTaskOutcome.unchanged;
    }

    final _StagingDataSummary summary = await _summarizeStagingData(state.stagingDir);
    if (summary.hasNonZeroData) {
      // 有非零数据文件却缺少 .aria2 控制文件：aria2 无法安全续传，也不能立刻回退普通下载。
      // 标记 error，等用户设置的超时天数到期后再回退。
      final bool firstMark = state.statusText != 'error' || state.downloadSpeed != 0;
      if (firstMark) {
        state.statusText = 'error';
        state.downloadSpeed = 0;
        log.warning(
          'Bt: gallery ${state.gid} has ${summary.fileCount} data file(s) (${summary.totalBytes}B) in staging '
          'without aria2 control file, cannot resume; mark error',
        );
      }
      if (!state.isExpired(now, fallbackDays)) {
        return firstMark ? _AbsentTaskOutcome.progressChanged : _AbsentTaskOutcome.unchanged;
      }
      await _fallbackToNormal(state.gid, 'staging data cannot resume and timeout ${fallbackDays}d', notify: false);
      return _AbsentTaskOutcome.taskSetChanged;
    }

    if (allowReAdd && !_completeEmptyGids.contains(state.gid)) {
      if (await _reAddAfterClearingPlaceholders(state, reason: 'missing from aria2 with empty staging')) {
        return _AbsentTaskOutcome.taskSetChanged;
      }
    }
    final bool firstMark = state.statusText != 'error' || state.downloadSpeed != 0;
    if (firstMark) {
      state.statusText = 'error';
      state.downloadSpeed = 0;
      log.warning('Bt: gallery ${state.gid} missing from aria2 and cannot be re-added; mark error');
    }
    if (!state.isExpired(now, fallbackDays)) {
      return firstMark ? _AbsentTaskOutcome.progressChanged : _AbsentTaskOutcome.unchanged;
    }
    await _fallbackToNormal(state.gid, 'missing from aria2 and re-add unavailable, timeout ${fallbackDays}d',
        notify: false);
    return _AbsentTaskOutcome.taskSetChanged;
  }

  /// 回退普通下载：停掉 aria2 任务、删暂存，让画廊回到原有逐图下载流程。
  Future<void> _fallbackToNormal(int gid, String reason, {bool notify = true, bool cleanupStaging = true}) async {
    final BtTaskState? state = tasks.remove(gid);
    if (state == null) {
      return;
    }
    log.info('Bt: fallback to normal download for gallery $gid, reason: $reason');
    if (state.cloudRelay) {
      if (state.githubRunId != null) {
        unawaited(githubBtRelayService.cancelRun(state.githubRunId!));
      }
    } else {
      try {
        await _client?.forceRemove(state.rpcGid).timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    _schedulePersist();
    if (cleanupStaging) {
      _enqueueCleanup(state.stagingDir);
    }
    await galleryDownloadService.resumeNormalDownloadAfterTorrent(gid);
    if (notify) {
      progressRevision.value++;
    }
    if (tasks.isEmpty) {
      _stopMonitor();
    }
  }

  /// 用户暂停 / 删除画廊：停止对应 BT 任务并清理暂存（不回退普通下载）。
  Future<void> stopTask(int gid, {bool deleteStaging = true}) async {
    final BtTaskState? state = tasks.remove(gid);
    if (state == null) {
      return;
    }
    log.info('Bt: stop task for gallery $gid');
    if (state.cloudRelay) {
      if (state.githubRunId != null) {
        unawaited(githubBtRelayService.cancelRun(state.githubRunId!));
      }
    } else {
      try {
        await _client?.forceRemove(state.rpcGid).timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    if (deleteStaging) {
      await _cleanupStaging(state.stagingDir);
    }
    _schedulePersist();
    progressRevision.value++;
    if (tasks.isEmpty) {
      _stopMonitor();
    }
  }

  Future<void> _cleanupStaging(String stagingDir) async {
    if (stagingDir.isEmpty) {
      return;
    }
    try {
      final io.Directory dir = io.Directory(stagingDir);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (e) {
      log.debug('Bt: cleanup staging failed: $e');
    }
    _stagingUsageCacheAt = null;
  }

  /// 应用退出：先把会话写进 aria2 原生 session 文件、再优雅关闭 aria2（写完 .aria2 控制文件）。
  Future<void> dispose() async {
    _stopMonitor();
    _persistTimer?.cancel();
    _persistTimer = null;
    await _persistNow();

    final Aria2Client? client = _client;
    final io.Process? process = _process;
    if (client != null && process != null) {
      try {
        await client.saveSession().timeout(const Duration(seconds: 3));
      } catch (_) {}
      try {
        await client.shutdown().timeout(const Duration(seconds: 3));
      } catch (_) {}
      try {
        await process.exitCode.timeout(const Duration(seconds: 5));
      } catch (_) {
        try {
          await client.forceShutdown().timeout(const Duration(seconds: 1));
        } catch (_) {}
      }
    }
    if (_process != null) {
      await _killProcess();
    }
    _client?.close();
    _client = null;
  }
}

/// `_recoverAbsentTask` 的处理结果：是否需要刷新进度、是否需要落盘任务集合。
enum _AbsentTaskOutcome { unchanged, progressChanged, taskSetChanged }

/// 暂存目录数据文件统计（排除 .torrent / .aria2 元数据）。
class _StagingDataSummary {
  final int fileCount;
  final int totalBytes;
  final int zeroByteCount;

  const _StagingDataSummary({
    required this.fileCount,
    required this.totalBytes,
    required this.zeroByteCount,
  });

  bool get hasNonZeroData => totalBytes > 0;
}
