import 'dart:async';
import 'dart:convert';
import 'dart:core';
import 'dart:io' as io;
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:executor/executor.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:get/get_rx/get_rx.dart';
import 'package:get/get_state_manager/src/simple/get_controllers.dart';
import 'package:get/get_utils/get_utils.dart';
import 'package:get/get_utils/src/platform/platform.dart';
import 'package:jhentai/src/database/dao/gallery_dao.dart';
import 'package:jhentai/src/database/dao/gallery_group_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_image_exception.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_response/fetch_image_hashes_vo.dart';
import 'package:jhentai/src/model/jh_response/jh_response.dart';
import 'package:jhentai/src/service/gallery_title_service.dart';
import 'package:jhentai/src/service/google_drive_upload_service.dart';
import 'package:jhentai/src/setting/google_drive_setting.dart';
import 'package:jhentai/src/setting/bt_download_setting.dart';
import 'package:jhentai/src/utils/google_drive_cloud_path.dart';
import 'package:jhentai/src/utils/windows_reparse_util.dart';
import 'package:jhentai/src/service/bt_download_service.dart';
import 'package:jhentai/src/network/jh_request.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/download_completion_tracker.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/eh_limit_cooldown_parser.dart';
import 'package:jhentai/src/utils/gallery_cover_attach_util.dart';
import 'package:jhentai/src/utils/gallery_download_page_refresh_util.dart';
import 'package:jhentai/src/utils/jh_response_parser.dart';
import 'package:jhentai/src/utils/speed_computer.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:path/path.dart' as path;
import 'package:path/path.dart';
import 'package:retry/retry.dart';
import 'package:drift/drift.dart';

import '../consts/locale_consts.dart';
import '../database/dao/gallery_image_dao.dart';
import '../exception/cancel_exception.dart';
import '../exception/eh_site_exception.dart';
import '../model/comic_info.dart';
import '../model/detail_page_info.dart';
import '../model/gallery_detail.dart';
import '../model/gallery_image.dart';
import '../network/eh_request.dart';
import '../pages/download/grid/mixin/grid_download_page_service_mixin.dart';
import 'jh_service.dart';
import 'blocked_gallery_guard.dart';
import 'deleted_download_record_service.dart';
import 'local_block_rule_service.dart';
import 'manual_delete_record_service.dart';
import 'path_service.dart';
import '../utils/download_favorite_sync.dart';
import '../utils/eh_executor.dart';
import '../utils/eh_spider_parser.dart';
import '../utils/snack_util.dart';

/// Responsible for local images meta-data and download all images of a gallery
GalleryDownloadService galleryDownloadService = GalleryDownloadService();

class GalleryDownloadService extends GetxController
    with GridBasePageServiceMixin, JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  final String downloadImageId = 'downloadImageId';
  final String downloadImageUrlId = 'downloadImageUrlId';
  final String galleryDownloadProgressId = 'galleryDownloadProgressId';
  final String galleryDownloadSpeedComputerId = 'galleryDownloadSpeedComputerId';
  final String galleryDownloadSuccessId = 'galleryDownloadSuccessId';
  final String downloadSpeedSummaryId = 'downloadSpeedSummaryId';

  /// Coalesce AppBar summary rebuilds when many gallery speed timers fire together.
  Timer? _speedSummaryCoalesceTimer;

  late EHExecutor executor;

  List<String> allGroups = [];
  List<GalleryDownloadedData> galleries = [];
  Map<int, GalleryDownloadInfo> galleryDownloadInfos = {};
  final Map<String, List<GalleryDownloadedData>> _groupGalleriesCache = <String, List<GalleryDownloadedData>>{};

  void _invalidateGroupCache() => _groupGalleriesCache.clear();

  List<GalleryDownloadedData> galleriesWithGroup(String group) => _groupGalleriesCache.putIfAbsent(
        group,
        () => galleries.where((g) => galleryDownloadInfos[g.gid]?.group == group).toList(),
      );

  static const int _maxRetryTimes = 3;
  static const int _maxRetryTimes4FetchImageHashes = 1;
  static const String metadataFileName = 'metadata';
  static const int _maxTitleLength = 85;

  /// 下载根目录不可用（外接盘未连接、设备未就绪等）时的错误描述；空串表示当前可用。
  /// 下载目录可能是指向外部盘的 junction，盘不在时连 existsSync 都会抛
  /// FileSystemException(errno=21 设备未就绪)，所以必须前置探测，不能让
  /// 每个图片状态更新都去撞一次 IO 异常。
  final RxString downloadStorageError = ''.obs;

  /// 本地下载根目录当前是否「可读」——独立于云端直存开关的探测结果。
  ///
  /// 下载根目录可能是指向离线 SMB（`\\192.168.1.12\...`）的符号链接；对里面
  /// 的文件做 `existsSync` / 读字节会在 IO 线程池里阻塞几十秒，图片一多就把
  /// 阅读页和界面卡成 Windows 未响应。默认 false：后台独立 isolate 探测通过
  /// 之前，所有指向该根目录的本地图片一律显示占位、绝不触碰网络盘。
  final RxBool localDownloadStorageReadable = false.obs;

  Timer? _localReadProbeTimer;
  bool _localReadProbeInFlight = false;
  int _localReadProbeFailStreak = 0;
  DateTime? _localReadProbeLastFailLogAt;

  /// 连续探测失败多少次才把「可读」翻成不可读。
  /// SMB（`\\192.168.1.8\F$`）在 rclone 同步/批量下载争用时，单次目录列举偶发超过
  /// 超时线很常见；一次抖动就翻转状态会让上千张本地图同时变云朵叉号并重建，
  /// 既误报不可用又造成 2–4 秒 UI 卡顿。连续 3 次（约 30–45 秒）失败才真正门禁。
  static const int _localReadProbeFailThreshold = 3;

  /// 在独立 isolate 里真正列一次下载根目录（带超时），结果写回 [localDownloadStorageReadable]。
  /// 目录尚不存在（普通本地新装）视为可读；离线的 SMB 符号链接会超时/抛异常，判定不可读。
  Future<bool> probeLocalDownloadStorage({bool force = false}) async {
    /// 云端直存激活时新下载/续传图片都直接写 Google Drive，不读写本地下载根目录。
    /// 本地下载根目录可能是指向离线 SMB 的符号链接，继续周期探测只会超时并刷
    /// 「Local download storage probe failed」告警；此时与 startAutoDownloads/
    /// directory watcher 一样直接跳过本地目录探测与门禁。
    if (isCloudDirectDownloadActive) {
      _localReadProbeFailStreak = 0;
      _localReadProbeLastFailLogAt = null;
      return localDownloadStorageReadable.value;
    }
    final String root = downloadSetting.downloadPath.value;
    if (_localReadProbeInFlight) {
      return localDownloadStorageReadable.value;
    }
    _localReadProbeInFlight = true;
    bool readable = false;
    try {
      /// 下载根目录（或其符号链接目标）是 UNC 网络路径时，先用异步 TCP 445 探活。
      /// 绝不能直接对离线 SMB 路径做 `existsSync`/`listSync`（哪怕放进 Isolate.run）：
      /// 网络提供程序会阻塞系统调用几十秒，反复探测会让窗口周期性无响应。
      final String resolved = await _resolveDownloadRootTarget(root);
      final String? uncHost = _extractUncHost(resolved);
      bool smbUnreachable = false;
      if (uncHost != null) {
        smbUnreachable = !await _isSmbPortReachable(uncHost);
      }
      if (smbUnreachable) {
        readable = false;
      } else {
        /// 注意：不能在本实例方法里直接写 `Isolate.run(() => ...)`——闭包会捕获 `this`
        /// （GalleryDownloadService 不可跨 isolate 发送），Release 下 `Isolate.run` 直接抛
        /// `Illegal argument in isolate message: object is unsendable`，探测永远失败。
        /// 必须经顶层/静态包装函数只捕获 rootPath 字符串；超时直接 kill 探测 isolate，
        /// 避免被 SMB 卡死的 isolate 永久占住 `_localReadProbeInFlight`。
        readable = await _runProbeDownloadRootReadable(root);
      }
    } catch (_) {
      readable = false;
    } finally {
      _localReadProbeInFlight = false;
    }

    final bool current = localDownloadStorageReadable.value;
    if (readable) {
      _localReadProbeFailStreak = 0;
      _localReadProbeLastFailLogAt = null;
      if (!current) {
        localDownloadStorageReadable.value = true;
        log.info('Local download storage readable=true (root=$root)');
      }
      return true;
    }

    _localReadProbeFailStreak++;
    final DateTime now = DateTime.now();
    if (_localReadProbeLastFailLogAt == null ||
        now.difference(_localReadProbeLastFailLogAt!) > const Duration(minutes: 5)) {
      _localReadProbeLastFailLogAt = now;
      log.warning(
        'Local download storage probe failed ($_localReadProbeFailStreak/$_localReadProbeFailThreshold), '
        'current=${current ? 'readable' : 'gated'}: $root',
      );
    }

    /// 之前可读时给 SMB 抖动留连续失败窗口；之前就不可读则保持门禁。
    if (current) {
      if (_localReadProbeFailStreak < _localReadProbeFailThreshold) {
        return true;
      }
      localDownloadStorageReadable.value = false;
      log.warning(
        'Local download storage unavailable (failStreak=$_localReadProbeFailStreak), local images gated: $root',
      );
      return false;
    }
    return false;
  }

  /// 该本地绝对路径是否位于下载根目录（或 UNC 网络路径）下——这类路径必须等探测可用后才能碰。
  bool isLocalStoragePathAvailable(String absolutePath) {
    final String root = path.normalize(downloadSetting.downloadPath.value);
    final String absolute = path.normalize(absolutePath);
    final String absLower = absolute.toLowerCase();
    final String rootLower = root.toLowerCase();
    final bool underRoot =
        absLower == rootLower || absLower.startsWith('$rootLower\\') || absLower.startsWith('$rootLower/');
    final bool unc = absLower.startsWith(r'\\');
    if (!underRoot && !unc) {
      return true;
    }
    return localDownloadStorageReadable.value;
  }

  /// 云端直存已开启时，新下载的图片直接写入本机已挂载的 Google Drive 盘，
  /// 不依赖本地下载根目录（该目录可能是离线的 SMB 符号链接）。
  bool get isCloudDirectDownloadActive => googleDriveSetting.enableDirectCloudDownload.value;

  String? _lastStorageErrorText;
  DateTime? _lastStorageErrorLogAt;
  DateTime? _lastStorageProbeOkAt;

  /// 探测下载根目录是否真实可写。返回 null 表示可用，否则返回可直接展示的错误描述。
  ///
  /// 下载根目录在 SMB 上（`\\192.168.1.12\F$\...`），建目录 + 写探针文件的
  /// 每一次同步调用都是一次网络往返。成功结果缓存 30 秒，批量开始/恢复下载
  /// 时不再逐本探测；UI 的「重新检测」传 [force] 强制刷新。
  String? probeDownloadStorage({bool force = false}) {
    /// 云端直存激活时图片直接写 Google Drive，不依赖本地下载根目录。
    /// 本地根目录可能是离线 SMB，探测它只会白等几十秒并误报不可用。
    if (isCloudDirectDownloadActive) {
      if (downloadStorageError.value.isNotEmpty) {
        downloadStorageError.value = '';
      }
      return null;
    }
    final String root = downloadSetting.downloadPath.value;
    final DateTime now = DateTime.now();
    if (!force &&
        downloadStorageError.value.isEmpty &&
        _lastStorageProbeOkAt != null &&
        now.difference(_lastStorageProbeOkAt!) < const Duration(seconds: 30)) {
      return null;
    }

    try {
      final io.Directory dir = io.Directory(root);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final io.File probe = io.File(path.join(root, '.jhentai_write_probe'));
      probe.writeAsStringSync('ok', flush: true);
      _lastStorageProbeOkAt = now;
      _storageFailureStreak = 0;
      _storageRecoveryDelaySeconds = 30;
      _lastRecoveryProbeLogAt = null;
      if (downloadStorageError.value.isNotEmpty) {
        downloadStorageError.value = '';
        log.info('Download storage recovered: $root');
      }
      return null;
    } on io.FileSystemException catch (e) {
      final String detail = e.osError?.message ?? e.message;
      return '$root（$detail）';
    } on Exception catch (e) {
      return '$root（$e）';
    }
  }

  /// UI 上「重新检测」用：探测成功则清空错误并恢复可下载状态。
  Future<bool> retryDownloadStorage() async {
    final String? error = await probeDownloadStorageAsync(force: true);
    if (error == null) {
      return true;
    }
    _onDownloadStorageFailure(error);
    return false;
  }

  /// 异步版探测：SMB 上建目录 + 写探针文件是两次网络往返，
  /// 同步调用会把 UI isolate 卡住（启动时恢复下载任务实测卡 2 秒）。
  Future<String?> probeDownloadStorageAsync({bool force = false}) async {
    /// 云端直存激活时跳过本地目录探测，避免离线 SMB 超时阻断云端下载。
    if (isCloudDirectDownloadActive) {
      if (downloadStorageError.value.isNotEmpty) {
        downloadStorageError.value = '';
      }
      return null;
    }
    final String root = downloadSetting.downloadPath.value;
    final DateTime now = DateTime.now();
    if (!force &&
        downloadStorageError.value.isEmpty &&
        _lastStorageProbeOkAt != null &&
        now.difference(_lastStorageProbeOkAt!) < const Duration(seconds: 30)) {
      return null;
    }

    try {
      final io.Directory dir = io.Directory(root);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final io.File probe = io.File(path.join(root, '.jhentai_write_probe'));
      await probe.writeAsString('ok', flush: true);
      _lastStorageProbeOkAt = now;
      _storageFailureStreak = 0;
      _storageRecoveryDelaySeconds = 30;
      _lastRecoveryProbeLogAt = null;
      if (downloadStorageError.value.isNotEmpty) {
        downloadStorageError.value = '';
        log.info('Download storage recovered: $root');
      }
      return null;
    } on io.FileSystemException catch (e) {
      final String detail = e.osError?.message ?? e.message;
      return '$root（$detail）';
    } on Exception catch (e) {
      return '$root（$e）';
    }
  }

  /// 连续几次落盘失败才认定「下载目录真的不可用」。
  /// SMB（`\\192.168.1.12\F$`）上单个写请求偶发超时很常见，一次失败就
  /// `pauseAll` 会表现成「用户刚点的下载又被暂停」，与
  /// `.workbuddy/rules/never-block-user-manual-actions.md` 冲突。
  static const int _maxStorageFailureStreak = 3;
  int _storageFailureStreak = 0;
  DateTime? _lastStorageFailureAt;
  Timer? _storageRecoveryTimer;
  bool _storageRecoveryInFlight = false;
  int _storageRecoveryDelaySeconds = 30;
  DateTime? _lastRecoveryProbeLogAt;

  /// 落盘失败时的统一处理：节流日志、只提示一次、连续失败才暂停所有下载，
  /// 避免每张图刷一条异常，也避免一次 SMB 抖动停掉整队。
  void _onDownloadStorageFailure(String errorText) {
    /// 云端直存开启且已授权时，本地下载目录失败不应暂停/阻断云端下载。
    if (isCloudDirectDownloadActive) {
      if (downloadStorageError.value.isNotEmpty) {
        downloadStorageError.value = '';
      }
      return;
    }
    final bool isNewError = downloadStorageError.value != errorText;
    downloadStorageError.value = errorText;
    if (isNewError) {
      _storageRecoveryDelaySeconds = 30;
      _lastRecoveryProbeLogAt = null;
      toast('下载目录不可用：$errorText，请重新连接磁盘后再继续');
    }

    final DateTime now = DateTime.now();
    if (_lastStorageErrorText != errorText ||
        _lastStorageErrorLogAt == null ||
        now.difference(_lastStorageErrorLogAt!) > const Duration(seconds: 30)) {
      _lastStorageErrorText = errorText;
      _lastStorageErrorLogAt = now;
      log.error('Download storage unavailable: $errorText');
    }

    _scheduleStorageRecoveryProbe();

    /// 30 秒内的连续失败才算同一次故障；隔太久重新从 1 数。
    if (_lastStorageFailureAt == null || now.difference(_lastStorageFailureAt!) > const Duration(seconds: 30)) {
      _storageFailureStreak = 1;
    } else {
      _storageFailureStreak += 1;
    }
    _lastStorageFailureAt = now;

    if (_storageFailureStreak < _maxStorageFailureStreak) {
      log.warning(
        'Download storage write failed ($_storageFailureStreak/$_maxStorageFailureStreak), retry before pausing queue: $errorText',
      );
      return;
    }

    /// 只在刚好跨过阈值时暂停一次。以前每次后续失败都会再次 pauseAll，
    /// 离线 SMB 目录下 1253 个画廊的 metadata 并发失败会把暂停队列表刷爆。
    if (_storageFailureStreak != _maxStorageFailureStreak) {
      return;
    }
    final bool hasRunning = galleries.any(
      (GalleryDownloadedData g) =>
          galleryDownloadInfos[g.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloading,
    );
    if (hasRunning) {
      unawaited(pauseAllDownloadGallery(reason: 'download storage unavailable x$_storageFailureStreak'));
    }
  }

  /// 下载目录离线时定时异步探测；恢复后把排队的 leftover 和暂停队列接回来。
  /// 探测失败只做静默退避重试（30s→60s→…上限 5 分钟），不再每 30 秒
  /// 重复 toast、写一次 error 日志和重置失败计数。
  void _scheduleStorageRecoveryProbe() {
    if (_storageRecoveryTimer?.isActive ?? false) {
      return;
    }
    _storageRecoveryTimer = Timer(Duration(seconds: _storageRecoveryDelaySeconds), () {
      _storageRecoveryTimer = null;
      unawaited(_retryStorageRecovery());
    });
  }

  Future<void> _retryStorageRecovery() async {
    if (isCloudDirectDownloadActive) {
      if (downloadStorageError.value.isNotEmpty) {
        downloadStorageError.value = '';
      }
      await _submitLeftoverDownloads();
      return;
    }
    if (_storageRecoveryInFlight || downloadStorageError.value.isEmpty) {
      return;
    }
    _storageRecoveryInFlight = true;
    try {
      final String? error = await probeDownloadStorageAsync(force: true);
      if (error != null) {
        final int nextDelay = _storageRecoveryDelaySeconds >= 300 ? 300 : _storageRecoveryDelaySeconds * 2;
        _storageRecoveryDelaySeconds = nextDelay;
        final DateTime now = DateTime.now();
        if (_lastRecoveryProbeLogAt == null || now.difference(_lastRecoveryProbeLogAt!) > const Duration(minutes: 5)) {
          _lastRecoveryProbeLogAt = now;
          log.warning('Download storage still unavailable, retry in ${_storageRecoveryDelaySeconds}s: $error');
        }
        _scheduleStorageRecoveryProbe();
        return;
      }
      _storageRecoveryDelaySeconds = 30;
      _lastRecoveryProbeLogAt = null;
      log.info('Download storage recovered, resume auto downloads');
      await _submitLeftoverDownloads();
    } finally {
      _storageRecoveryInFlight = false;
    }
  }

  /// 单张图片「重新解析」的次数上限。以前这条链没有上限：网络一直失败
  /// （实测是 H@H 节点握手被断开）就会「解析 → 失败 → 再解析」无限空转，
  /// 每次都要重新解析一遍画廊页 HTML，主线程被占满，界面排不出帧。
  static const int _maxImageReParseTimes = 5;

  /// 全部阶段跑完后，对失败图片做补漏的轮数上限（每轮间隔递增）。
  /// 补漏轮次**没有上限**：只要还有缺图就一直补下去，间隔按 3s→6s→12s…封顶 10 分钟递增。
  /// 以前这里有 `_maxRepairRounds = 3`，3 轮补不回来就把画廊标成 `downloadFailed`，
  /// 用户看到的就是「这本没下全、缺图」（2026-12-15 20:45「标记失败的话，那不就让不完整了吗？」）。
  /// 现在永远不交枪：状态保持 `downloading`，缺图在后台一轮轮重试，直到补齐。
  static const Duration _maxRepairBackoff = Duration(minutes: 10);

  Duration _repairBackoff(int rounds) {
    if (rounds < 1) {
      return const Duration(seconds: 3);
    }

    /// 3s * 2^(rounds-1)，quickly 到顶后保持 10 分钟
    final int seconds = 3 * (1 << (rounds - 1 > 20 ? 20 : rounds - 1));
    return seconds >= _maxRepairBackoff.inSeconds ? _maxRepairBackoff : Duration(seconds: seconds);
  }

  /// key: "$gid:$serialNo"，成功下载后清掉。
  final Map<String, int> _imageReParseCounts = <String, int>{};

  static final RegExp _hathKeystampPattern = RegExp(r'keystamp=(\d+)-');

  /// H@H image URLs carry a UNIX timestamp (`keystamp=<ts>-<token>`). Historical DB
  /// rows resumed days/months later still hold expired URLs that fail on every node.
  @visibleForTesting
  static bool isExpiredHathImageUrl(
    String? url, {
    DateTime? now,
    Duration grace = const Duration(minutes: 2),
  }) {
    if (url == null || url.isEmpty) {
      return false;
    }
    final Match? match = _hathKeystampPattern.firstMatch(url);
    if (match == null) {
      return false;
    }
    final int? keystampSeconds = int.tryParse(match.group(1)!);
    if (keystampSeconds == null) {
      return false;
    }
    final int nowSeconds = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    return nowSeconds > keystampSeconds + grace.inSeconds;
  }

  /// Coalesce concurrent detail-page requests for the same `(gid, pageIndex)` across workers.
  final Map<String, Future<DetailPageInfo>> _inFlightDetailPages = <String, Future<DetailPageInfo>>{};

  /// 单张图「因 IP 限流换节点」的次数，key: "$gid:$serialNo"。
  ///
  /// 与 [_imageReParseCounts] 分开计：换节点是站点按出口 IP 限流，不是这张图
  /// 有问题，不该消耗「重新解析 URL」的配额。上限取节点数量级（21 个节点），
  /// 超过说明这一轮所有节点都没额度了，只放弃这张，不暂停整张画廊。
  final Map<String, int> _imageNodeSwitchCounts = <String, int>{};
  static const int _maxImageNodeSwitches = 24;

  /// 已经放弃、但连图片行都不存在的槽位，key: "$gid:$serialNo"。
  ///
  /// 画廊页数和图片行数对不上时（更新过的本、历史断点），这些槽位既没有
  /// [GalleryImage] 可写状态，也不会变成 downloaded —— 阶段判定会把整张
  /// 画廊永久卡住。这里单独记一份，让它们算「已处理」。
  final Set<String> _failedImageKeys = <String>{};

  static const int defaultDownloadGalleryPriority = 4;

  /// 与上游一致：高优先级画廊的区间必须压过插入时间项，否则优先级设置失效。
  static const int _priorityBase = 1000000000000000;

  /// 用户定的渐进下载节点：每本画廊先下 0~19，再补到 0~99，之后每 100 张一阶段。
  /// 阶段越靠后优先级越低，全队列先拿预览页再逐阶段补全。
  static const int _phase0EndExclusive = 20;
  static const int _phase1EndExclusive = 100;
  static const int _phaseSize = 100;
  static const int _phasePriorityStep = 10000000;

  /// 已从种子优先回退到普通逐图下载的画廊：本次运行内不再重复查种子页。
  final Set<int> _torrentFallbackGids = <int>{};

  /// 单图补漏的轮次记录，key: gid。
  final Map<int, int> _repairRounds = <int, int>{};

  /// 正在补漏的画廊，避免同一画廊并发进入补漏流程。
  final Set<int> _repairingGids = <int>{};

  final Completer<bool> _completer = Completer();

  Future<bool> get completed => _completer.future;

  Worker? _downloadSettingListener;
  Worker? _downloadPathWatcher;
  StreamSubscription<io.FileSystemEvent>? _downloadDirWatcher;
  Timer? _pruneDebounceTimer;
  final Set<String> _pendingExternalDeletePaths = <String>{};

  /// 服务启动时刻。用于「启动宽限期」判断：网络盘目录缓存在启动初期不可信。
  final DateTime _serviceStartedAt = DateTime.now();

  static final RegExp _galleryDirNamePattern = RegExp(r'^(\d+) - ');

  @override
  List<JHLifeCircleBean> get initDependencies =>
      [pathService, log, downloadSetting, manualDeleteRecordService, mirrorDownloadSetting];

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);

    // 这里不再读下载任务明细。那一步要把三十三万条图片记录拉进内存，实测占掉启动
    // 总耗时四点二秒中的绝大部分，而界面并不需要等它 —— 放在界面之前等于让用户对着
    // 空白干等。先放行等待本服务的下游，明细留到界面就绪后（doAfterBeanReady）再读。
    // 无界面模式走不到界面那一步，由入口在开始下载前主动调用。
    _completer.complete(true);

    _downloadSettingListener = everAll(
      [downloadSetting.downloadTaskConcurrency, downloadSetting.maximum, downloadSetting.period],
      (_) {
        updateExecutor();
      },
    );

    _downloadPathWatcher = ever(downloadSetting.downloadPath, (_) {
      _startDownloadDirectoryWatcher();
      unawaited(probeLocalDownloadStorage(force: true));
    });

    // 本地下载根目录可读性探测：放在独立 isolate，离线 SMB 不会卡住 UI 线程；
    // 每 15 秒复测，网络盘恢复后本地图片自动显示（Obx/GetBuilder 重新构建）。
    // 首次探测延后到 doAfterBeanReady（Google 授权/云端直存开关已初始化）之后再决定
    // 是否需要探测，避免启动早期误对云端直存模式下的离线 SMB 目录发起 6 秒探测。
    _localReadProbeTimer?.cancel();
    _localReadProbeTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(probeLocalDownloadStorage());
    });
  }

  /// 任务明细是否已经读进内存。
  bool _tasksLoaded = false;

  /// 下载任务明细是否已经完整加载（加载失败会重置为 false）。
  bool get isDownloadTaskDetailLoaded => _tasksLoaded;

  /// 把本地下载任务读进内存，随后启动下载执行器。重复调用只会真正执行一次。
  ///
  /// 这一步很重（图片记录三十三万条），所以界面模式下放到界面出来之后再做。
  /// 无界面模式（每日自动下载）走不到界面那一步，必须在开始下载前主动调用，
  /// 否则拿不到任务、会一直空转。
  Future<void> ensureTasksLoaded() async {
    if (_tasksLoaded) {
      return;
    }
    _tasksLoaded = true;
    try {
      final Stopwatch loadWatch = Stopwatch()..start();
      await _instantiateFromDB();
      _requestMissingCoversInBackground();
      final Stopwatch healWatch = Stopwatch()..start();
      await _healCompletedButMarkedDownloading();
      log.info('Startup: heal completed-incomplete in ${healWatch.elapsedMilliseconds}ms');
      final Stopwatch executorWatch = Stopwatch()..start();
      await _startExecutor();
      log.info('Startup: download executor started in ${executorWatch.elapsedMilliseconds}ms');
      log.info('Startup: download task detail loaded in ${loadWatch.elapsedMilliseconds}ms');
      log.debug('Gallery download task count: ${galleries.length}');
      // 通知界面重建列表，否则下载列表会停在空状态
      update([galleryCountChangedId]);

      /// 页数缺失的那批不动手修就永远卡在暂停，见 [_healGalleriesWithoutPageCount]。
      /// 后台跑，不拖慢启动。
      unawaited(_healGalleriesWithoutPageCount());
    } catch (e, s) {
      log.error('Instantiate download tasks failed', e, s);
      // 失败时放开标记，后面的调用还能再试一次
      _tasksLoaded = false;
    }
  }

  @override
  Future<void> doAfterBeanReady() async {
    DownloadFavoriteSync.start();
    /// 不阻塞启动。历史库有几千本下载/几十万张图片行时，读任务明细和一致性
    /// 检查会花数秒；把它放到首帧之后后台执行，界面和在线阅读先可用。
    unawaited(_initDownloadTasksInBackground());
  }

  Future<void> _initDownloadTasksInBackground() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));

    /// 此时 Google 授权与云端直存开关都已初始化；云端直存模式不探测本地下载根目录。
    if (!isCloudDirectDownloadActive) {
      unawaited(probeLocalDownloadStorage(force: true));
    }

    // 界面已经出来了，现在才把下载任务读进内存
    await ensureTasksLoaded();

    /// 云端直存激活或本地下载根目录（可能是离线 SMB 符号链接）不可读时，
    /// 扫描下载目录恢复 metadata 没有任何意义，还会在网络盘上阻塞 IO 线程。
    if (downloadSetting.restoreTasksAutomatically.isTrue &&
        !isCloudDirectDownloadActive &&
        localDownloadStorageReadable.value) {
      await restoreTasks();
    }

    // 启动时绝不按「磁盘上找不到」推断手动删除。
    // 下载目录是指向外接盘/网络盘的软链接，盘掉线、挂载点变化、权限异常都会让
    // 全部目录瞬间「不存在」，据此删记录会把整库清空（2026-10-30 事故）。
    // 只有文件系统监视器上报的真实 delete 事件才视为用户手动删除。

    // Do NOT whole-library Favorite backfill on every launch.
    // That fired hundreds of act=addfav and triggered EH temporary IP bans
    // (excessive request rate). New downloads still autoFavorite below.

    // 下载目录监听会 stat 根目录；SMB 上同步 stat 可能卡住 UI，延后到首帧之后异步启动。
    Future<void>.delayed(const Duration(seconds: 3)).then((_) => _startDownloadDirectoryWatcher());
  }

  void _startDownloadDirectoryWatcher() {
    if (!GetPlatform.isDesktop || isCloudDirectDownloadActive || downloadStorageError.value.isNotEmpty) {
      return;
    }

    _stopDownloadDirectoryWatcher();
    unawaited(_startDownloadDirectoryWatcherAsync());
  }

  Future<void> _startDownloadDirectoryWatcherAsync() async {
    if (isCloudDirectDownloadActive) {
      return;
    }
    final String downloadPath = downloadSetting.downloadPath.value;
    final io.Directory dir = io.Directory(downloadPath);
    try {
      if (!await dir.exists()) {
        if (isCloudDirectDownloadActive) {
          return;
        }
        await dir.create(recursive: true);
      }
      if (isCloudDirectDownloadActive) {
        return;
      }
    } catch (e) {
      log.warning('Cannot watch download directory, missing: $downloadPath ($e)');
      return;
    }

    try {
      _downloadDirWatcher = dir.watch(recursive: false).listen(
        (io.FileSystemEvent event) {
          if (event.type == io.FileSystemEvent.delete) {
            log.debug('Download directory watch delete: ${event.path}');
            _schedulePruneAfterExternalFileChange(deletedPath: event.path);
          }
        },
        onError: (Object e) {
          log.warning('Download directory watch error: $e');
        },
      );
      log.info('Watching download directory for external deletes: $downloadPath');
    } catch (e) {
      log.warning('Failed to start download directory watch: $e');
    }
  }

  void _stopDownloadDirectoryWatcher() {
    _pruneDebounceTimer?.cancel();
    _pruneDebounceTimer = null;
    _downloadDirWatcher?.cancel();
    _downloadDirWatcher = null;
  }

  void _schedulePruneAfterExternalFileChange({String? deletedPath}) {
    if (deletedPath != null && deletedPath.isNotEmpty) {
      _pendingExternalDeletePaths.add(path.normalize(deletedPath));
      final int? gid = _parseGidFromGalleryDirectoryPath(deletedPath);
      if (gid != null) {
        unawaited(pauseDownloadGalleryByGid(gid, reason: 'external directory delete'));
      }
    }

    _pruneDebounceTimer?.cancel();
    _pruneDebounceTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(() async {
        // 下载根目录不可达（外接盘掉线/软链接失效）时，任何 delete 事件都不可信，
        // 一律不删记录，只记日志。等盘回来由 restoreTasks 重新灌回。
        if (!await _isDownloadRootReachable()) {
          log.warning('Download root unreachable, skip prune after external file change');
          _pendingExternalDeletePaths.clear();
          return;
        }

        final Set<String> paths = Set<String>.from(_pendingExternalDeletePaths);
        _pendingExternalDeletePaths.clear();

        int pruned = 0;
        for (final String deletedDirectoryPath in paths) {
          final int? gid = _parseGidFromGalleryDirectoryPath(deletedDirectoryPath);
          if (gid != null && await _pruneGalleryAfterExternalDirectoryDelete(gid, deletedDirectoryPath)) {
            pruned++;
          }
        }

        if (pruned > 0) {
          update([galleryCountChangedId]);
          refreshGalleryDownloadPagesAfterPrune();
          log.info('Pruned after external file change: $pruned');
        }
      }());
    });
  }

  /// 下载根目录是否真的可用。
  ///
  /// `Directory.existsSync()` 对「软链接指向的盘不在」会返回 false，这与「目录被删」在
  /// 文件系统层面无法区分，所以凡是「按磁盘状态推断删除」的逻辑，都必须先过这道门禁。
  Future<bool> _isDownloadRootReachable() async {
    try {
      final io.Directory dir = io.Directory(downloadSetting.downloadPath.value);

      /// 网络盘上同步 stat/列目录会阻塞主 isolate 几十到上百毫秒，这里全部走异步 IO。
      if (!await dir.exists()) {
        return false;
      }
      await dir.list(followLinks: false).take(1).toList();
      return true;
    } catch (e) {
      log.warning('Download root not reachable: $e');
      return false;
    }
  }

  /// 判定某个画廊目录是否「真的被删了」。
  ///
  /// 下载目录可能在 SMB 网络盘上，单次 stat 会因一次网络往返失败就返回 false，
  /// 据此删记录会误删用户的库。所以：异步探测 + 三次递进重试，任何一次报错或
  /// 报告存在都直接返回 false（即「不删」）。
  Future<bool> _galleryDirectoryReallyMissing(String absolutePath) async {
    final io.Directory dir = io.Directory(absolutePath);
    for (int attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
      }
      try {
        if (await dir.exists()) {
          return false;
        }
      } catch (e) {
        log.warning('Stat gallery dir failed, treat as existing: $absolutePath ($e)');
        return false;
      }
    }
    return true;
  }

  int? _parseGidFromGalleryDirectoryPath(String eventPath) {
    final String normalized = path.normalize(eventPath);
    final String downloadRoot = path.normalize(downloadSetting.downloadPath.value);
    if (!normalized.startsWith(downloadRoot)) {
      return null;
    }

    final String name = path.basename(normalized);
    final Match? match = _galleryDirNamePattern.firstMatch(name);
    if (match == null) {
      return null;
    }

    return int.tryParse(match.group(1)!);
  }

  bool _isGalleryRootDirectoryPath(String eventPath, GalleryDownloadedData gallery) {
    // Folder name on disk is `"{gid} - {title}"`, where `{title}` is already stored in DB (usually
    // sanitized/truncated). In practice, filesystem watcher eventPath may have small diffs from the
    // computed absolute path (e.g. title casing/normalization). For external-delete prune we only
    // need to know "this root directory belongs to this gid".
    final String normalized = path.normalize(eventPath);
    final String downloadRoot = path.normalize(downloadSetting.downloadPath.value);
    if (!normalized.startsWith(downloadRoot)) {
      return false;
    }

    // Ensure it's a direct child of downloadRoot (gallery root folder), not a file under it.
    final String parent = path.normalize(path.dirname(normalized));
    if (parent != downloadRoot) {
      return false;
    }

    final String name = path.basename(normalized);
    final Match? match = _galleryDirNamePattern.firstMatch(name);
    if (match == null) {
      return false;
    }

    final int? parsedGid = int.tryParse(match.group(1)!);
    return parsedGid == gallery.gid;
  }

  /// 资源管理器/阅读器删掉整本文件夹时，下载任务可能正在重建目录；以监视 delete 为准强制离表。
  Future<bool> _pruneGalleryAfterExternalDirectoryDelete(int gid, String deletedDirectoryPath) async {
    await completed;

    // 盘掉线时 watcher 会成片报 delete，此时不能当用户删了。
    if (!await _isDownloadRootReachable()) {
      return false;
    }

    /// 启动宽限窗口：下载目录在网络盘（SMB）时，程序刚起来那段时间挂载/目录缓存还没热，
    /// 子目录 stat 会短暂失败，watcher 也会成片上报假 delete。此时按磁盘状态删记录会
    /// 误删用户的下载记录并连带取消收藏，所以启动 120 秒内只记日志、不动数据。
    if (DateTime.now().difference(_serviceStartedAt).inSeconds < 120) {
      log.info('Skip prune during startup grace window, gid=$gid path=$deletedDirectoryPath');
      return false;
    }

    GalleryDownloadedData? gallery = galleries.firstWhereOrNull((GalleryDownloadedData g) => g.gid == gid);
    if (gallery == null) {
      return false;
    }

    GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
    if (info == null) {
      return false;
    }

    if (!_isGalleryRootDirectoryPath(deletedDirectoryPath, gallery)) {
      return false;
    }

    /// 必须是「这个画廊根目录此刻确实不存在」才算用户删掉了它。
    /// 网络盘上单次 `existsSync()` 不可信（一次往返失败就是 false），改为异步探测 + 三次
    /// 递进重试；任何一次抛异常都按「存在」处理，宁可漏删也绝不误删。
    if (!await _galleryDirectoryReallyMissing(
      computeGalleryDownloadAbsolutePath(gallery.title, gallery.gid),
    )) {
      return false;
    }

    if (!_galleryEligibleForDiskMissingPrune(gallery)) {
      return false;
    }

    await pauseDownloadGallery(gallery, reason: 'gallery pruned after external directory delete');

    final bool isDownloaded = info.downloadProgress.downloadStatus == DownloadStatus.downloaded;
    log.info(
      'Prune download gallery after external directory delete: ${gallery.title} gid=$gid completed=$isDownloaded',
    );
    await deleteGallery(gallery, deleteImages: false, isManual: true);
    return true;
  }

  @override
  void onClose() {
    super.onClose();

    DownloadFavoriteSync.stop();
    _storageRecoveryTimer?.cancel();
    _storageRecoveryTimer = null;
    _localReadProbeTimer?.cancel();
    _localReadProbeTimer = null;
    _downloadSettingListener?.dispose();
    _downloadPathWatcher?.dispose();
    _stopDownloadDirectoryWatcher();
  }

  bool containGallery(int gid) => galleryDownloadInfos.containsKey(gid);

  /// 上游做法：为一个画廊提交一条画廊任务，真正的并发由 EHExecutor 的
  /// concurrency/rate 与优先级统一调度；不额外限制「同时活跃画廊数」。
  ///
  /// F58 种子优先查询放到 [_downloadGalleryTask] 里：执行器按优先级真正轮到
  /// 这本画廊时才查种子页，启动恢复的 leftover 画廊同样会先试 BT，再回退逐图。
  Future<void> _submitGalleryDownload(GalleryDownloadedData gallery, {bool fromLeftover = false}) async {
    if (_taskHasBeenPausedOrRemoved(gallery)) {
      return;
    }

    final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
    if (info == null || info.downloadProgress.downloadStatus != DownloadStatus.downloading) {
      return;
    }

    info.speedComputer.start();
    log.info(
        'Begin to download gallery: ${gallery.title}, original: ${gallery.downloadOriginalImage}, leftover=$fromLeftover');
    _submitTask(
      gid: gallery.gid,
      priority: _computeGalleryTaskPriority(gallery),
      task: _downloadGalleryTask(gallery),
    );
  }

  Future<void> downloadGallery(
    GalleryDownloadedData gallery, {
    bool resume = false,
    bool applyBlockedTagRulesFilter = false,
    bool fromLeftover = false,
    FavoriteSyncCallback? onFavoriteSynced,
  }) async {
    if (!resume && containGallery(gallery.gid)) {
      return;
    }

    /// 只允许在“无窗自动入队”场景跳过手动删除过的本 / 命中屏蔽规则的本；
    /// 用户手动点下载不得静默 skip（原文三十三）。
    if (!resume && applyBlockedTagRulesFilter) {
      if (manualDeleteRecordService.wasManuallyDeleted(gallery.gid, kind: 'gallery')) {
        log.info('Skip auto download gallery ${gallery.gid}: previously manually deleted');
        return;
      }
      if (await blockedGalleryGuard.isGalleryDownloadBlocked(gallery)) {
        log.info('Skip download gallery ${gallery.gid}: blocked by tag rules');
        return;
      }
    }

    /// 云端直存开启且已授权时不需要本地下载目录；BT 临时文件也会放到应用数据目录。
    if (!isCloudDirectDownloadActive) {
      final String? storageError = await probeDownloadStorageAsync();
      if (storageError != null) {
        _onDownloadStorageFailure(storageError);
        return;
      }
    }

    /// If it's a new download task, record info.
    if (!resume) {
      _torrentFallbackGids.remove(gallery.gid);
      if (!await _initGalleryInfo(gallery)) {
        return;
      }
      _generateComicInfoInDisk(gallery);

      /// 重新下载之前被「手动删除并屏蔽」过的画廊：下载代表用户要它，清掉旧 gid 删除屏蔽与台账。
      if (manualDeleteRecordService.wasManuallyDeleted(gallery.gid, kind: 'gallery') ||
          manualDeleteRecordService.wasManuallyDeleted(gallery.gid, kind: 'archive')) {
        await localBlockRuleService.removeGalleryGidBlockRule(gallery.gid);
        log.info('Re-download cleared delete block gid=${gallery.gid}');
      }
      unawaited(DownloadFavoriteSync.autoFavorite(
        galleryUrl: gallery.galleryUrl,
        gid: gallery.gid,
        onSynced: onFavoriteSynced,
      ));

      /// 入队时先把标题记下来（封面 URL 由列表页解析时通过
      /// `GalleryTitleService.rememberCover` 写入，见 `postHandleNewGalleries`）。
      galleryTitleService.remember(gid: gallery.gid, english: gallery.title);
    }

    await _submitGalleryDownload(gallery, fromLeftover: fromLeftover);
  }

  Future<void> pauseAllDownloadGallery({String? reason}) async {
    await Future.wait(galleries.map((g) => pauseDownloadGallery(g, reason: reason)).toList());
  }

  Future<void> pauseDownloadGalleryByGid(int gid, {String? reason}) async {
    GalleryDownloadedData? gallery = galleries.firstWhereOrNull((gallery) => gallery.gid == gid);
    if (gallery != null) {
      return pauseDownloadGallery(gallery, reason: reason);
    }
  }

  Future<void> pauseDownloadGallery(GalleryDownloadedData gallery, {String? reason}) async {
    GalleryDownloadInfo galleryDownloadInfo = galleryDownloadInfos[gallery.gid]!;
    GalleryDownloadProgress downloadProgress = galleryDownloadInfo.downloadProgress;

    if (downloadProgress.downloadStatus != DownloadStatus.downloading) {
      return;
    }

    if (!await _updateGalleryInDatabase(
      GalleryDownloadedCompanion(gid: Value(gallery.gid), downloadStatusIndex: Value(DownloadStatus.paused.index)),
    )) {
      return;
    }

    downloadProgress.downloadStatus = DownloadStatus.paused;
    update(['$galleryDownloadProgressId::${gallery.gid}']);

    for (AsyncTask task in galleryDownloadInfo.tasks) {
      executor.cancelTask(task);
    }

    galleryDownloadInfo.tasks.clear();
    galleryDownloadInfo.cancelToken.cancel();
    galleryDownloadInfo.speedComputer.pause();

    update([downloadSpeedSummaryId]);

    /// F58 若该画廊正走 BT 种子优先，暂停时一并停掉 aria2 任务并清理暂存。
    unawaited(btDownloadService.stopTask(gallery.gid));

    for (GalleryImage? image in galleryDownloadInfo.images) {
      /// no need to update db
      if (image?.downloadStatus == DownloadStatus.downloading) {
        image?.downloadStatus = DownloadStatus.paused;
        update(['$downloadImageId::${gallery.gid}']);
      }
    }

    _saveGalleryMetadataInDisk(gallery);

    log.info('Pause download gallery: ${gallery.title}${reason == null ? '' : ' | reason: $reason'}');
  }

  Future<void> resumeAllDownloadGallery() async {
    await Future.wait(galleries.map(resumeDownloadGallery).toList());
  }

  int get activeDownloadingCount {
    int count = 0;
    for (final MapEntry<int, GalleryDownloadInfo> entry in galleryDownloadInfos.entries) {
      if (entry.value.downloadProgress.downloadStatus == DownloadStatus.downloading) {
        count++;
      }
    }
    return count;
  }

  /// Sum of [SpeedComputer.bytesPerSecond] for downloading gallery tasks.
  int get totalBytesPerSecond {
    int total = 0;
    for (final MapEntry<int, GalleryDownloadInfo> entry in galleryDownloadInfos.entries) {
      if (entry.value.downloadProgress.downloadStatus == DownloadStatus.downloading) {
        total += entry.value.speedComputer.bytesPerSecond;
      }
    }
    return total;
  }

  String get totalSpeedFormatted => SpeedComputer.formatBytesPerSecond(totalBytesPerSecond);

  /// Gids that are downloading and currently transferring bytes (fastest first).
  List<int> get gidsWithTraffic {
    final List<MapEntry<int, int>> scored = [];
    for (final entry in galleryDownloadInfos.entries) {
      final info = entry.value;
      if (info.downloadProgress.downloadStatus == DownloadStatus.downloading && info.speedComputer.bytesPerSecond > 0) {
        scored.add(MapEntry(entry.key, info.speedComputer.bytesPerSecond));
      }
    }
    scored.sort((a, b) => b.value.compareTo(a.value));
    return scored.map((e) => e.key).toList();
  }

  Future<void> resumeDownloadGalleryByGid(int gid) async {
    GalleryDownloadedData? gallery = galleries.firstWhereOrNull((gallery) => gallery.gid == gid);
    if (gallery != null) {
      return resumeDownloadGallery(gallery);
    }
  }

  Future<void> resumeDownloadGallery(GalleryDownloadedData gallery) async {
    GalleryDownloadInfo galleryDownloadInfo = galleryDownloadInfos[gallery.gid]!;
    GalleryDownloadProgress downloadProgress = galleryDownloadInfo.downloadProgress;

    if (downloadProgress.downloadStatus != DownloadStatus.paused &&
        downloadProgress.downloadStatus != DownloadStatus.downloadFailed) {
      return;
    }

    /// 下载目录离线时不要先把状态写成 downloading：resume 会触发 metadata 落盘
    /// 和下载任务提交，SMB 不可用时会把界面 isolate 卡死，还会把整队状态改乱。
    /// 云端直存开启且已授权时图片直接写 Google Drive，不再被本地目录阻塞。
    if (!isCloudDirectDownloadActive) {
      final String? storageError = await probeDownloadStorageAsync();
      if (storageError != null) {
        _onDownloadStorageFailure(storageError);
        return;
      }
    }

    /// Completed galleries keep only the cover in memory; resuming rewrites
    /// per-image statuses, so pull the full list first.
    await ensureGalleryImagesLoaded(gallery.gid);

    if (!await _updateGalleryInDatabase(
      GalleryDownloadedCompanion(gid: Value(gallery.gid), downloadStatusIndex: Value(DownloadStatus.downloading.index)),
    )) {
      return;
    }

    downloadProgress.downloadStatus = DownloadStatus.downloading;
    update(['$galleryDownloadProgressId::${gallery.gid}']);

    /// can't reuse
    galleryDownloadInfo.cancelToken = CancelToken();
    galleryDownloadInfo.speedComputer.start();

    /// 手动/自动恢复都重新给一轮补漏机会
    _repairRounds.remove(gallery.gid);
    _failedImageKeys.removeWhere((String key) => key.startsWith('${gallery.gid}:'));

    /// 恢复时把上次被判失败的图片一起放回队列，并清掉它们的重解析计数，
    /// 否则「部分失败」的画廊点恢复也不会再试那几张。
    for (int serialNo = 0; serialNo < galleryDownloadInfo.images.length; serialNo++) {
      final GalleryImage? image = galleryDownloadInfo.images[serialNo];
      if (image?.downloadStatus == DownloadStatus.paused || image?.downloadStatus == DownloadStatus.downloadFailed) {
        image?.downloadStatus = DownloadStatus.downloading;
        _imageReParseCounts.remove('${gallery.gid}:$serialNo');
        update(['$downloadImageId::${gallery.gid}', '$galleryDownloadProgressId::${gallery.gid}']);
      }
    }

    log.info('Resume download gallery: ${gallery.title}');

    _saveGalleryMetadataInDisk(gallery);

    downloadGallery(gallery, resume: true);
  }

  Future<void> deleteGalleryByGid(int gid, {bool deleteImages = true, bool isManual = false}) async {
    GalleryDownloadedData? gallery = galleries.firstWhereOrNull((gallery) => gallery.gid == gid);
    if (gallery != null) {
      return deleteGallery(gallery, deleteImages: deleteImages, isManual: isManual);
    }
  }

  Future<void> deleteGallery(GalleryDownloadedData gallery, {bool deleteImages = true, bool isManual = false}) async {
    await pauseDownloadGallery(gallery, reason: 'delete gallery');

    log.info('Delete download gallery: ${gallery.title}, deleteImages:$deleteImages, isManual:$isManual');

    if (isManual) {
      await manualDeleteRecordService.recordManualDelete(
        kind: 'gallery',
        gid: gallery.gid,
        title: gallery.title,
        galleryUrl: gallery.galleryUrl,
        deleteLocalFiles: deleteImages,
      );
      await deletedDownloadRecordService.recordDeleted(
        gid: gallery.gid,
        title: gallery.title,
        galleryUrl: gallery.galleryUrl,
      );
      unawaited(DownloadFavoriteSync.autoUnfavorite(galleryUrl: gallery.galleryUrl, gid: gallery.gid));
    }

    await superResolutionService.deleteSuperResolve(gallery.gid, SuperResolutionType.gallery);

    await _clearGalleryDownloadInfoInDatabase(gallery.gid);
    if (deleteImages) {
      /// 磁盘清理由异步任务执行并吞掉所有异常：离线 SMB 符号链接或 rclone 挂载盘慢 IO
      /// 绝不能阻塞 UI isolate，更不能在 _clearGalleryInfoInMemory 之前抛错导致卡片不消失。
      _clearDownloadedImageInDisk(gallery);
    }
    _clearGalleryInfoInMemory(gallery);
  }

  /// Update local downloaded gallery if there's a new version.
  Future<void> updateGallery(GalleryDownloadedData oldGallery, GalleryUrl newVersionGalleryUrl) async {
    log.info('update gallery: ${oldGallery.title}');

    GalleryDetail newGalleryDetail;
    try {
      ({GalleryDetail galleryDetails, String apikey}) detailPageInfo = await retry(
        () => ehRequest.requestDetailPage(
            galleryUrl: newVersionGalleryUrl.url, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey),
        retryIf: (e) => e is DioException,
        maxAttempts: _maxRetryTimes,
      );
      newGalleryDetail = detailPageInfo.galleryDetails;
    } on DioException catch (e) {
      log.info('${'updateGalleryError'.tr}, reason: ${e.errorMsg}');
      snack('updateGalleryError'.tr, e.errorMsg ?? '', isShort: true);
      return;
    } on EHSiteException catch (e) {
      log.info('${'updateGalleryError'.tr}, reason: ${e.message}');
      snack('updateGalleryError'.tr, e.message, isShort: true);
      _scheduleQueueResumeAfterPause(e.message);
      pauseAllDownloadGallery(reason: 'update gallery: site-wide block');
      return;
    }

    GalleryDownloadedData newGallery = GalleryDownloadedData(
      gid: newGalleryDetail.galleryUrl.gid,
      token: newGalleryDetail.galleryUrl.token,
      title: newGalleryDetail.japaneseTitle ?? newGalleryDetail.rawTitle,
      category: newGalleryDetail.category,
      pageCount: newGalleryDetail.pageCount,
      oldVersionGalleryUrl: oldGallery.galleryUrl,
      galleryUrl: newGalleryDetail.galleryUrl.url,
      uploader: newGalleryDetail.uploader,
      publishTime: newGalleryDetail.publishTime,
      downloadStatusIndex: DownloadStatus.downloading.index,
      insertTime: DateTime.now().toString(),
      downloadOriginalImage: oldGallery.downloadOriginalImage,
      priority: GalleryDownloadService.defaultDownloadGalleryPriority,
      sortOrder: 0,
      groupName: galleryDownloadInfos[oldGallery.gid]!.group,
      tags: tagMap2TagString(newGalleryDetail.tags),
      tagRefreshTime: DateTime.now().toString(),
    );

    downloadGallery(newGallery);
  }

  Future<void> importGallery(GalleryDownloadedData gallery, List<GalleryImage> images) async {
    if (containGallery(gallery.gid)) {
      return;
    }

    log.info('Import gallery: ${gallery.title}');

    _ensureDownloadDirExists();

    io.Directory galleryDir = io.Directory(computeGalleryDownloadAbsolutePath(gallery.title, gallery.gid));
    if (!galleryDir.existsSync()) {
      galleryDir.createSync(recursive: true);
    }

    List<Future> futures = [];
    List<GalleryImage> copiedImages = [];
    for (int i = 0; i < images.length; i++) {
      GalleryImage image = images[i];
      String oldPath = computeImageDownloadAbsolutePathFromRelativePath(image.path!);
      String newPath = _computeImageDownloadAbsolutePath(gallery.title, gallery.gid, image.url, i);
      futures.add(io.File(oldPath).copy(newPath));

      copiedImages
          .add(image.copyWith(path: _computeImageDownloadRelativePath(gallery.title, gallery.gid, image.url, i)));
    }

    await Future.wait(futures);

    if (!await _restoreInfoInDatabase(gallery, copiedImages)) {
      log.error('Import gallery failed: ${gallery.title}');
      _clearGalleryDownloadInfoInDatabase(gallery.gid);
      return;
    }

    _initGalleryInfoInMemory(gallery, images: copiedImages);

    _saveGalleryMetadataInDisk(gallery);
  }

  Future<void> reDownloadGalleryByGid(int gid) async {
    GalleryDownloadedData? gallery = galleries.firstWhereOrNull((gallery) => gallery.gid == gid);
    if (gallery != null) {
      return reDownloadGallery(gallery);
    }
  }

  Future<void> reDownloadGallery(GalleryDownloadedData gallery) async {
    log.info('Re-download gallery: ${gallery.gid}');

    await deleteGallery(gallery);

    downloadGallery(gallery);
  }

  Future<void> reDownloadImage(int gid, int serialNo) async {
    GalleryDownloadedData? gallery = galleries.singleWhereOrNull((g) => g.gid == gid);
    GalleryDownloadInfo? galleryDownloadInfo = galleryDownloadInfos[gid];

    if (gallery == null || galleryDownloadInfo == null) {
      return;
    }

    await ensureGalleryImagesLoaded(gid);
    GalleryImage? image = galleryDownloadInfo.images[serialNo];

    if (image == null) {
      return;
    }

    log.info('Re-download image, gid: $gid, index: $serialNo');

    if (galleryDownloadInfo.downloadProgress.hasDownloaded[serialNo] == true) {
      galleryDownloadInfo.downloadProgress.curCount--;
    }
    galleryDownloadInfo.downloadProgress.hasDownloaded[serialNo] = false;
    galleryDownloadInfo.speedComputer.resetProgress(serialNo);
    galleryDownloadInfo.speedComputer.start();
    await _updateImageStatus(gallery, image, serialNo, DownloadStatus.downloading);
    await _updateGalleryDownloadStatus(gallery, DownloadStatus.downloading);
    unawaited(_deleteImageInDisk(image, gid: gallery.gid));

    update(['$galleryDownloadSuccessId::${gallery.gid}', '$galleryDownloadProgressId::${gallery.gid}']);

    _reParseImageUrlAndDownload(gallery, serialNo);
  }

  Future<void> assignPriority(GalleryDownloadedData gallery, int priority) async {
    if (priority == galleryDownloadInfos[gallery.gid]?.priority) {
      return;
    }

    log.info('Assign priority, gid: ${gallery.gid}, priority: $priority');

    if (!await _updateGalleryInDatabase(
      GalleryDownloadedCompanion(gid: Value(gallery.gid), priority: Value(priority)),
    )) {
      return;
    }

    galleryDownloadInfos[gallery.gid]!.priority = priority;

    if (galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloading) {
      await pauseDownloadGallery(gallery, reason: 'priority changed, will resume immediately');
      await resumeDownloadGallery(gallery);
    }
  }

  Future<bool> updateGroupByGid(int gid, String group) async {
    GalleryDownloadedData? gallery = galleries.firstWhereOrNull((gallery) => gallery.gid == gid);
    if (gallery != null) {
      return updateGroup(gallery, group);
    }
    return false;
  }

  Future<bool> updateGroup(GalleryDownloadedData gallery, String group) async {
    galleryDownloadInfos[gallery.gid]?.group = group;
    _invalidateGroupCache();

    if (!allGroups.contains(group) && !await _addGroup(group)) {
      return false;
    }

    _sortGallerys();

    bool success = await _updateGalleryInDatabase(
      GalleryDownloadedCompanion(gid: Value(gallery.gid), groupName: Value(group)),
    );

    if (!success) {
      return false;
    }

    _saveGalleryMetadataInDisk(gallery);

    return true;
  }

  Future<void> renameGroup(String oldGroup, String newGroup) async {
    List<GalleryDownloadedData> galleryDownloadedDatas =
        galleries.where((g) => galleryDownloadInfos[g.gid]!.group == oldGroup).toList();

    await appDb.transaction(() async {
      if (!allGroups.contains(newGroup) && !await _addGroup(newGroup)) {
        return;
      }

      for (GalleryDownloadedData g in galleryDownloadedDatas) {
        galleryDownloadInfos[g.gid]!.group = newGroup;
        await _updateGalleryInDatabase(
          GalleryDownloadedCompanion(gid: Value(g.gid), groupName: Value(newGroup)),
        );
        _saveGalleryMetadataInDisk(g);
      }

      await _deleteGroup(oldGroup);
    });

    _sortGallerys();
  }

  Future<void> deleteGroup(String group) {
    return _deleteGroup(group);
  }

  Future<void> updateGalleryOrder(List<GalleryDownloadedData> galleries) async {
    await appDb.transaction(() async {
      for (GalleryDownloadedData gallery in galleries) {
        await _updateGalleryInDatabase(
          GalleryDownloadedCompanion(
              gid: Value(gallery.gid), sortOrder: Value(galleryDownloadInfos[gallery.gid]!.sortOrder)),
        );
      }
    });

    _sortGallerys();

    for (GalleryDownloadedData gallery in galleries) {
      _saveGalleryMetadataInDisk(gallery);
    }
  }

  Future<void> updateGroupOrder(int beforeIndex, int afterIndex) async {
    if (afterIndex == allGroups.length - 1) {
      allGroups.add(allGroups.removeAt(beforeIndex));
    } else {
      allGroups.insert(afterIndex, allGroups.removeAt(beforeIndex));
    }

    log.info('Update group order: $allGroups');

    await appDb.transaction(() async {
      for (int i = 0; i < allGroups.length; i++) {
        await GalleryGroupDao.updateGalleryGroupOrder(allGroups[i], i);
      }
    });
  }

  bool isUpdatingDependent(int gid) {
    GalleryDownloadedData? gallery = galleries.firstWhereOrNull((g) => g.gid == gid);
    if (gallery == null) {
      return false;
    }

    GalleryDownloadedData? oldGallery = galleries.firstWhereOrNull((g) => g.oldVersionGalleryUrl == gallery.galleryUrl);
    if (oldGallery == null) {
      return false;
    }

    return galleryDownloadInfos[oldGallery.gid]!.downloadProgress.downloadStatus != DownloadStatus.downloaded;
  }

  /// Use metadata in each gallery folder to restore download status, then sync to database.
  /// This is used after re-install app, or share download folder to another user.
  Future<int> restoreTasks() async {
    await completed;

    final Stopwatch restoreWatch = Stopwatch()..start();
    io.Directory downloadDir = io.Directory(downloadSetting.downloadPath.value);
    if (!await downloadDir.exists()) {
      return 0;
    }

    int restoredCount = 0;
    int scannedDirs = 0;
    int skippedKnown = 0;

    /// 以前这里对下载根目录做 `listSync()`，再对每个子目录
    /// `metadata.existsSync()` + `readAsStringSync()`，全部同步跑在 UI isolate。
    /// 库里有 2,641 本、90 万文件，根目录在 SMB 上，冷启动这一圈能把界面冻住
    /// 几十秒到几分钟，而其中 99% 的目录在启动前就已经从数据库加载过了。
    /// 现在：异步枚举 → 先按目录名解析 gid 并和已加载记录比对 → 已知的直接跳过，
    /// 不 stat、不读 metadata；只有数据库里没有的“遗留目录”才走完整恢复。
    await for (io.FileSystemEntity galleryDir in downloadDir.list(followLinks: false)) {
      if (galleryDir is! io.Directory) {
        continue;
      }
      scannedDirs++;

      final Match? nameMatch = _galleryDirNamePattern.firstMatch(path.basename(galleryDir.path));
      final int? dirGid = nameMatch == null ? null : int.tryParse(nameMatch.group(1)!);
      if (dirGid != null && galleryDownloadInfos.containsKey(dirGid)) {
        skippedKnown++;
        continue;
      }

      io.File metadataFile = io.File(path.join(galleryDir.path, metadataFileName));

      /// metadata file does not exist
      if (!await metadataFile.exists()) {
        continue;
      }

      Map metadata = jsonDecode(await metadataFile.readAsString());

      /// compatible with new field
      (metadata['gallery'] as Map).putIfAbsent('downloadOriginalImage', () => false);
      (metadata['gallery'] as Map).putIfAbsent('sortOrder', () => 0);
      if ((metadata['gallery'] as Map)['insertTime'] == null) {
        (metadata['gallery'] as Map)['insertTime'] = DateTime.now().toString();
      }
      if ((metadata['gallery'] as Map)['priority'] == null) {
        (metadata['gallery'] as Map)['priority'] = defaultDownloadGalleryPriority;
      }
      if ((metadata['gallery'] as Map)['groupName'] == null) {
        (metadata['gallery'] as Map)['groupName'] = 'default'.tr;
      }
      if (metadata['tags'] == null) {
        (metadata['gallery'] as Map)['tags'] = '';
      }
      if (metadata['tagRefreshTime'] == null) {
        (metadata['gallery'] as Map)['tagRefreshTime'] = DateTime.now().toString();
      }

      late GalleryDownloadedData gallery;
      late List<GalleryImage?> images;
      try {
        gallery = GalleryDownloadedData.fromJson(metadata['gallery']);
        images = (jsonDecode(metadata['images']) as List)
            .map((_map) => _map == null ? null : GalleryImage.fromJson(_map))
            .toList();
      } on Object catch (e) {
        log.error('Restore parse failed, skip leftover: ${galleryDir.path}', e);
        continue;
      }

      /// skip if exists
      if (galleryDownloadInfos.containsKey(gallery.gid)) {
        continue;
      }

      /// Manual delete marker wins over disk metadata restore (deleteImages:false left folder).
      if (manualDeleteRecordService.wasManuallyDeleted(gallery.gid, kind: 'gallery')) {
        log.info('Skip restore gallery ${gallery.gid}: previously manually deleted');
        continue;
      }

      /// To deal with changed download location, compute download path again.
      for (int serialNo = 0; serialNo < images.length; serialNo++) {
        if (images[serialNo] == null) {
          continue;
        }
        images[serialNo]!.path =
            _computeImageDownloadRelativePath(gallery.title, gallery.gid, images[serialNo]!.url, serialNo);
        images[serialNo]!.imageHash ??= '';
      }

      /// For some reason, downloaded status is not updated correctly, check it again
      if (gallery.downloadStatusIndex != DownloadStatus.downloaded.index) {
        int downloadedImageCount =
            images.fold(0, (total, image) => total + (image?.downloadStatus == DownloadStatus.downloaded ? 1 : 0));
        if (downloadedImageCount == gallery.pageCount) {
          gallery = gallery.copyWith(downloadStatusIndex: DownloadStatus.downloaded.index);
        }
      }

      /// 目录还在但图没了：照样把记录恢复回来，**不**记台账、**不**写屏蔽、**不**取消收藏。
      /// 「本地没图」可能是盘没挂好、路径变了、被别的程序动了，不能据此认定用户删除。
      /// 记录留着，用户在下载页看到条目后自己决定是重新下载还是移除。
      if (_restoreCandidateHadAnyDownloadedImage(images) &&
          _restoreCandidateGalleryHasNoLocalImages(gallery, images, io.Directory(galleryDir.path))) {
        log.warning(
          'Restore gallery ${gallery.gid}: local images missing, keep record for user decision',
        );
      }

      if (!await _restoreInfoInDatabase(gallery, images)) {
        log.error('Restore download failed. Gallery: ${gallery.title}');
        _clearGalleryDownloadInfoInDatabase(gallery.gid);
        continue;
      }

      _initGalleryInfoInMemory(gallery, images: images, sort: false);

      restoredCount++;
    }

    if (restoredCount > 0) {
      _sortGallerys();
    }

    log.info(
      'Startup: restoreTasks scanned=$scannedDirs skippedKnown=$skippedKnown restored=$restoredCount '
      'in ${restoreWatch.elapsedMilliseconds}ms',
    );

    return restoredCount;
  }

  /// 用户显式点「同步磁盘上已移除的下载」时才执行：把磁盘上确实不存在的记录从列表移除。
  ///
  /// 这里**不再**把它当成「手动删除」处理（不写台账、不写 gid 屏蔽、不取消收藏），
  /// 因为「磁盘上没有」和「用户删了」是两件事：外接盘掉线、挂载点变化、路径改名都会
  /// 让整库瞬间「不存在」。判定为删除的动作只能来自用户：应用内删除，或文件系统
  /// 监视器上报的真实 delete 事件（见 [_pruneGalleryAfterExternalDirectoryDelete]）。
  Future<int> pruneGalleriesRemovedFromDisk() async {
    await completed;

    // 根目录不可达时一律不动：这是 2026-10-30 清空整库事故的直接防线。
    if (!await _isDownloadRootReachable()) {
      log.warning('Download root unreachable, skip pruneGalleriesRemovedFromDisk');
      return 0;
    }

    int prunedCount = 0;
    for (GalleryDownloadedData gallery in List<GalleryDownloadedData>.from(galleries)) {
      GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
      if (info == null) {
        continue;
      }

      if (!_galleryEligibleForDiskMissingPrune(gallery)) {
        continue;
      }

      if (!_isGalleryRemovedFromDisk(gallery)) {
        continue;
      }

      final bool completed = info.downloadProgress.downloadStatus == DownloadStatus.downloaded;
      log.info('Prune download gallery missing on disk: ${gallery.title} completed=$completed');
      await deleteGallery(gallery, deleteImages: false, isManual: false);
      prunedCount++;
    }

    if (prunedCount > 0) {
      update([galleryCountChangedId]);
      refreshGalleryDownloadPagesAfterPrune();
    }

    return prunedCount;
  }

  /// 从未开始下图（排队/暂停且零张已下）→ 目录缺失不算手动删，不得离表。
  /// 已完成，或曾经下过至少一张图后本地没了 → 按手动删除离表。
  bool _galleryEligibleForDiskMissingPrune(GalleryDownloadedData gallery) {
    final DownloadStatus status = DownloadStatus.values[gallery.downloadStatusIndex];
    if (status == DownloadStatus.downloaded) {
      return true;
    }
    return _galleryHadAnyDownloadedImage(gallery);
  }

  bool _galleryHadAnyDownloadedImage(GalleryDownloadedData gallery) {
    GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
    if (info == null) {
      return false;
    }
    if (info.downloadProgress.curCount > 0) {
      return true;
    }
    for (GalleryImage? image in info.images) {
      if (image?.downloadStatus == DownloadStatus.downloaded) {
        return true;
      }
    }
    return false;
  }

  bool _isGalleryRemovedFromDisk(GalleryDownloadedData gallery) {
    io.Directory galleryDir = io.Directory(computeGalleryDownloadAbsolutePath(gallery.title, gallery.gid));
    if (!galleryDir.existsSync()) {
      return true;
    }

    GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
    if (info == null) {
      return true;
    }

    for (GalleryImage? image in info.images) {
      if (image == null || image.path == null || image.path!.isEmpty) {
        continue;
      }
      if (image.downloadStatus != DownloadStatus.downloaded) {
        continue;
      }

      io.File file = io.File(computeImageDownloadAbsolutePathFromRelativePath(image.path!));
      if (file.existsSync()) {
        return false;
      }
    }

    return !_directoryHasGalleryImageFiles(galleryDir);
  }

  bool _directoryHasGalleryImageFiles(io.Directory directory) {
    for (io.FileSystemEntity entity in directory.listSync(followLinks: false)) {
      if (entity is! io.File) {
        continue;
      }

      String lowerPath = entity.path.toLowerCase();
      if (lowerPath.endsWith('.jpg') ||
          lowerPath.endsWith('.jpeg') ||
          lowerPath.endsWith('.png') ||
          lowerPath.endsWith('.webp') ||
          lowerPath.endsWith('.gif')) {
        return true;
      }
    }

    return false;
  }

  /// restore 门禁：已完成且盘上无图 → 不得写回。
  bool _restoreCandidateGalleryHasNoLocalImages(
    GalleryDownloadedData gallery,
    List<GalleryImage?> images,
    io.Directory galleryDir,
  ) {
    if (!galleryDir.existsSync()) {
      return true;
    }

    for (int serialNo = 0; serialNo < images.length; serialNo++) {
      GalleryImage? image = images[serialNo];
      if (image == null || image.path == null || image.path!.isEmpty) {
        continue;
      }
      if (image.downloadStatus != DownloadStatus.downloaded) {
        continue;
      }

      io.File file = io.File(computeImageDownloadAbsolutePathFromRelativePath(image.path!));
      if (file.existsSync()) {
        return false;
      }
    }

    return !_directoryHasGalleryImageFiles(galleryDir);
  }

  bool _restoreCandidateHadAnyDownloadedImage(List<GalleryImage?> images) {
    for (GalleryImage? image in images) {
      if (image?.downloadStatus == DownloadStatus.downloaded) {
        return true;
      }
    }
    return false;
  }

  Future<void> updateImagePathAfterDownloadPathChanged() async {
    await appDb.transaction(() async {
      for (GalleryDownloadedData gallery in galleries) {
        List<GalleryImage?> images = galleryDownloadInfos[gallery.gid]!.images;

        for (int serialNo = 0; serialNo < images.length; serialNo++) {
          if (images[serialNo] == null) {
            continue;
          }

          String newPath =
              _computeImageDownloadRelativePath(gallery.title, gallery.gid, images[serialNo]!.url, serialNo);

          if (!await _updateImageInDatabase(
            ImageCompanion(gid: Value(gallery.gid), serialNo: Value(serialNo), path: Value(newPath)),
          )) {
            log.error('Update image path after download path changed failed');
          }
          images[serialNo]!.path = newPath;

          update(['$downloadImageId::${gallery.gid}::$serialNo', '$downloadImageUrlId::${gallery.gid}::$serialNo']);
        }
      }
    });
  }

  static EHImageException? imageData2Exception(String imageFileData) {
    if (imageFileData.isEmpty) {
      return EHImageException(
        type: EHImageExceptionType.blankImage,
        message: 'blankImageHint'.tr,
        operation: EHImageExceptionAfterOperation.reParse,
      );
    }

    /// 站点按出口 IP 限流：换节点能解决，不能把整个画廊暂停。
    if (_isIpLimitText(imageFileData)) {
      return EHImageException(
        type: EHImageExceptionType.serverError,
        message: '当前出口 IP 被站点限流，切换到其它节点重试',
        operation: EHImageExceptionAfterOperation.switchNode,
      );
    }

    if (imageFileData.contains(
        'Downloading original files of this gallery during peak hours requires GP, and you do not have enough.')) {
      return EHImageException(
        type: EHImageExceptionType.peakHours,
        message: 'peakHoursHint'.tr,
        operation: EHImageExceptionAfterOperation.pause,
      );
    }

    if (imageFileData.contains('Downloading original files of this gallery requires GP, and you do not have enough.')) {
      return EHImageException(
        type: EHImageExceptionType.peakHours,
        message: 'oldGalleryHint'.tr,
        operation: EHImageExceptionAfterOperation.pause,
      );
    }

    if (imageFileData
        .contains('You have reached the image limit, and do not have sufficient GP to buy a download quota.')) {
      return EHImageException(
        type: EHImageExceptionType.peakHours,
        message: 'exceedLimitHint'.tr,
        operation: EHImageExceptionAfterOperation.pauseAll,
      );
    }

    /// We need a token in url to get the original image download url, expired token will leads to a failed request,
    if (imageFileData.contains('Invalid token')) {
      return EHImageException(
        type: EHImageExceptionType.invalidToken,
        message: '',
        operation: EHImageExceptionAfterOperation.reParse,
      );
    }

    /// H@H node error
    if (imageFileData.contains('Invalid request')) {
      return EHImageException(
        type: EHImageExceptionType.serverError,
        message: '',
        operation: EHImageExceptionAfterOperation.reParse,
      );
    }

    /// H@H node error
    if (imageFileData.contains('An error has occurred')) {
      return EHImageException(
        type: EHImageExceptionType.serverError,
        message: '',
        operation: EHImageExceptionAfterOperation.reParse,
      );
    }

    return EHImageException(
      type: EHImageExceptionType.serverError,
      message: imageFileData,
      operation: EHImageExceptionAfterOperation.pause,
    );
  }

  Future<void> _generateComicInfoInDisk(GalleryDownloadedData gallery) async {
    GalleryDetail galleryDetail;
    try {
      ({GalleryDetail galleryDetails, String apikey}) detailPageInfo = await retry(
        () => ehRequest.requestDetailPage(
            galleryUrl: gallery.galleryUrl, parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey),
        retryIf: (e) => e is DioException,
        maxAttempts: _maxRetryTimes,
      );
      galleryDetail = detailPageInfo.galleryDetails;
    } catch (e) {
      log.error('Get gallery detail failed, gallery: ${gallery.gid}', e);
      return;
    }

    if (_taskHasBeenRemoved(gallery)) {
      return;
    }

    EHGalleryComicInfo galleryComicInfo = EHGalleryComicInfo(
      rawTitle: galleryDetail.rawTitle,
      japaneseTitle: galleryDetail.japaneseTitle,
      category: galleryDetail.category,
      pageCount: galleryDetail.pageCount,
      galleryUrl: galleryDetail.galleryUrl.url,
      uploader: galleryDetail.uploader,
      publishTime: galleryDetail.publishTime,
      languageAbbreviation: LocaleConsts.language2Abbreviation[galleryDetail.language]?.toLowerCase(),
      tagDatas: galleryDetail.tags.values.flattened.map((galleryTag) => galleryTag.tagData).toList(),
      rating: galleryDetail.realRating,
    );

    if (_isCloudDirectGalleryForStorage(gallery.gid)) {
      return;
    }

    try {
      io.File file =
          io.File(path.join(computeGalleryDownloadAbsolutePath(gallery.title, gallery.gid), 'ComicInfo.xml'));
      if (!await file.exists()) {
        await file.create(recursive: true);
      }
      await file.writeAsString(galleryComicInfo.toXmlDocument().toXmlString(pretty: true));
    } catch (e) {
      log.error('Write comic info failed, gallery: ${gallery.gid}', e);
    }
  }

  /// 云端直存执行并发只按用户配置执行，不自动放大。
  ///
  /// 2026-12-18 01:24 实测 E-Hentai 返回「This IP address has been temporarily
  /// banned due to an excessive request rate ... ban expires in 13 hours and
  /// 58 minutes」；该提示说明可能共用出口 IP，无法证明是本客户端触发。
  /// 此前 00:53 上线的 ×2 并发未经用户授权，属于擅自改动，故撤回；
  /// 直存提速保留 multipart 单请求与连接复用。
  int get _effectiveDownloadTaskConcurrency {
    return downloadSetting.downloadTaskConcurrency.value;
  }

  void updateExecutor() {
    executor.concurrency = _effectiveDownloadTaskConcurrency;
    executor.rate = Rate(downloadSetting.maximum.value, downloadSetting.period.value);
    log.info(
        'Update download executor: concurrency=${executor.concurrency} (configured=${downloadSetting.downloadTaskConcurrency.value})');
  }

  /// start executor
  ///
  /// 对齐上游做法：执行器按 concurrency/rate 统一调度所有任务，
  /// 每个 downloading 画廊只提交一条画廊任务，不为「活跃画廊数」另造上限或内存队列。
  Future<void> _startExecutor() async {
    log.debug('start download executor');

    executor = EHExecutor(
      concurrency: _effectiveDownloadTaskConcurrency,
      rate: Rate(downloadSetting.maximum.value, downloadSetting.period.value),
    );
    log.info(
        'Download executor concurrency=${executor.concurrency} (configured=${downloadSetting.downloadTaskConcurrency.value}, cloudDirect=${googleDriveSetting.enableDirectCloudDownload.value})');

    /// 云端直存开关变化后，实际并发要跟着更新（用户配置值不变）。
    ever<bool>(googleDriveSetting.enableDirectCloudDownload, (_) => updateExecutor());

    unawaited(_startAutoDownloads());
  }

  Future<void> _startAutoDownloads() async {
    /// 云端直存激活时下载直接写 Google Drive，不依赖本地下载目录；
    /// 绝不因为历史遗留的离线 SMB 路径跳过自动下载。
    if (isCloudDirectDownloadActive) {
      log.info('Startup: cloud direct download active, skip local download storage probe');
      if (downloadStorageError.value.isNotEmpty) {
        downloadStorageError.value = '';
      }
    } else {
      /// 本地下载模式：启动时先异步确认下载目录可用；SMB 离线时不提交任务，避免整队空转。
      final Stopwatch storageWatch = Stopwatch()..start();
      final String? storageError = await probeDownloadStorageAsync(force: true);
      log.info(
          'Startup: download storage probe done in ${storageWatch.elapsedMilliseconds}ms, ok=${storageError == null}');
      if (storageError != null) {
        log.warning('Skip auto downloads: download storage unavailable: $storageError');
        _onDownloadStorageFailure(storageError);
        return;
      }
    }

    if (GetPlatform.isWindows) {
      await clashBridgeService.setupDone.timeout(const Duration(seconds: 15), onTimeout: () {});
    }
    await _submitLeftoverDownloads();
  }

  /// 把上次退出时仍为 downloading 的画廊按上游语义全部提交给执行器。
  /// 真正的网络并发由 [executor] 控制；这里只分批让出事件循环，避免提交千本时饿死首帧。
  Future<void> _submitLeftoverDownloads() async {
    final List<GalleryDownloadedData> leftovers =
        galleries.where((g) => g.downloadStatusIndex == DownloadStatus.downloading.index).toList();
    if (leftovers.isEmpty) {
      return;
    }

    int submitted = 0;
    for (final GalleryDownloadedData gallery in leftovers) {
      if (!isCloudDirectDownloadActive && downloadStorageError.value.isNotEmpty) {
        break;
      }
      final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
      if (info == null || info.downloadProgress.downloadStatus != DownloadStatus.downloading || info.tasks.isNotEmpty) {
        continue;
      }
      await _submitGalleryDownload(gallery, fromLeftover: true);
      submitted++;
      if (submitted % 25 == 0) {
        await Future<void>.delayed(Duration.zero);
      }
    }
    log.info('Submitted $submitted leftover downloading gallery task(s) to executor');
    update([downloadSpeedSummaryId]);
  }

  /// 上游不自动恢复 paused 画廊；站点限流暂停后由用户手动恢复。
  void _scheduleQueueResumeAfterPause(String? message) {}

  /// 修历史脏数据：图片已经全部下完、状态却还停在 downloading / paused 的画廊。
  ///
  /// 这类画廊既不可能再「完成」（完成判定是 curCount == totalCount，而历史行数已经够），
  /// 又会被当成未完成任务反复恢复，白耗网络和主线程。启动时把它们就地纠正为已完成。
  Future<void> _healCompletedButMarkedDownloading() async {
    int healed = 0;
    for (final GalleryDownloadedData gallery in List<GalleryDownloadedData>.from(galleries)) {
      if (gallery.downloadStatusIndex == DownloadStatus.downloaded.index) {
        continue;
      }
      final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
      if (info == null) {
        continue;
      }
      if (info.downloadProgress.totalCount <= 0 || info.downloadProgress.curCount < info.downloadProgress.totalCount) {
        continue;
      }

      await _updateGalleryDownloadStatus(gallery, DownloadStatus.downloaded);
      healed++;
    }

    if (healed > 0) {
      log.info('Healed $healed galleries: all images downloaded but status was still incomplete');
      update([galleryCountChangedId]);
    }
  }

  bool _healingPageCount = false;

  /// 修历史断点：`page_count = 0` 的暂停画廊（本机 166 本，都是 2026-10-30 13:25 那批
  /// 批量入队的记录，一张图片行都没有）。
  ///
  /// 补位候选要 `totalCount > 0`，这类记录永远不满足，于是永远停在 paused —— 用户看到
  /// 的就是「暂停的不会启动」。启动后异步把详情页页数取回来写进库，取到之后它们就能
  /// 正常进队列；网络不通就只记日志，下次启动再试。
  ///
  /// 只处理 paused 的：downloading 的可能有任务在跑，替换 [GalleryDownloadInfo] 会把
  /// 正在跑的任务上下文弄丢（本机数据里也不存在这种记录）。
  Future<void> _healGalleriesWithoutPageCount() async {
    if (_healingPageCount) {
      return;
    }
    final List<GalleryDownloadedData> targets = galleries
        .where((g) =>
            g.pageCount <= 0 && galleryDownloadInfos[g.gid]?.downloadProgress.downloadStatus == DownloadStatus.paused)
        .toList();
    if (targets.isEmpty) {
      return;
    }

    _healingPageCount = true;
    log.info('Heal ${targets.length} paused galleries without page count');
    int healed = 0;
    try {
      for (int i = 0; i < targets.length; i++) {
        final GalleryDownloadedData gallery = targets[i];
        if (_taskHasBeenRemoved(gallery)) {
          continue;
        }

        try {
          final detailPageInfo = await retry(
            () => ehRequest.requestDetailPage(
              galleryUrl: gallery.galleryUrl,
              parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
            ),
            retryIf: (e) => e is DioException,
            maxAttempts: 2,
          );
          final int pageCount = detailPageInfo.galleryDetails.pageCount;
          if (pageCount <= 0) {
            log.warning('Heal page count failed, gallery ${gallery.gid} detail has no page count');
            continue;
          }
          if (!await _updateGalleryInDatabase(
            GalleryDownloadedCompanion(gid: Value(gallery.gid), pageCount: Value(pageCount)),
          )) {
            continue;
          }

          final int index = galleries.indexWhere((GalleryDownloadedData g) => g.gid == gallery.gid);
          if (index >= 0) {
            galleries[index] = galleries[index].copyWith(pageCount: pageCount);
            _initGalleryInfoInMemory(galleries[index], sort: false);
          }
          healed++;
        } catch (e) {
          log.warning('Heal page count failed, gallery ${gallery.gid}: $e');
        }

        if (i % 10 == 9) {
          await Future<void>.delayed(Duration.zero);
        }
      }
    } finally {
      _healingPageCount = false;
    }

    log.info('Healed $healed galleries page count');
    if (healed > 0) {
      update([galleryCountChangedId]);
    }
  }

  /// 返回 true 表示还可以再解析一次。
  ///
  /// 达到上限时只放弃这一张图，不再 `pauseDownloadGallery` 把整个画廊拖停：
  /// 以前一张图握手失败 5 次就让同画廊其余图片全部停摆，下载速度直接归零。
  bool _allowImageReParse(GalleryDownloadedData gallery, int serialNo) {
    final String key = '${gallery.gid}:$serialNo';
    final int count = (_imageReParseCounts[key] ?? 0) + 1;
    _imageReParseCounts[key] = count;

    if (count <= _maxImageReParseTimes) {
      return true;
    }

    _imageReParseCounts.remove(key);
    unawaited(_markImageDownloadFailed(gallery, serialNo, count));
    return false;
  }

  /// 单张图失败时唯一的合法处理：只重试这一张，绝不停整张画廊。
  ///
  /// 镜像图页 6 秒超时（`Mirror imagePage error ... The request took longer than
  /// 0:00:06.000000`）在镜像模式下会冒泡成 `EHSiteException(shouldPauseAllDownloadTasks: false)`。
  /// 以前这里走 `pauseDownloadGallery`，于是**一次超时就把用户手动点的整本下载停掉**，
  /// 主日志里只有一行 `Pause download gallery`，看不出原因。
  /// 现在统一交给 [_reParseImageUrlAndDownload]：它按 `_maxImageReParseTimes` 限量重试，
  /// 超限只把这张写 `downloadFailed`（[_markImageDownloadFailed]），画廊继续下别的图。
  Future<void> _retryImageAfterFailure(GalleryDownloadedData gallery, int serialNo, String reason) {
    log.warning('Image $serialNo of gallery ${gallery.gid} failed, retry this image only: $reason');
    return _reParseImageUrlAndDownload(gallery, serialNo);
  }

  /// 单张图连续失败达到上限：**不标失败**，只把它挂到补漏队列，其余图片继续下载。
  ///
  /// 用户 2026-12-15 20:45：「标记失败的话，那不就让不完整了吗？」——所以这里既不动
  /// 数据库里的图片状态（保持 `downloading`，界面上是「还没下好」而不是红叉），
  /// 也不让阶段判定一直等它：`_failedImageKeys` 里记一笔，等所有阶段跑完由
  /// [_finishGalleryOrRepair] 一轮轮补回来（补漏无上限）。
  Future<void> _markImageDownloadFailed(GalleryDownloadedData gallery, int serialNo, int attempts) async {
    final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
    if (info == null) {
      return;
    }

    _failedImageKeys.add('${gallery.gid}:$serialNo');

    log.info(
      'Image $serialNo of gallery ${gallery.gid} failed $attempts fast attempts, hand over to repair rounds (not marked failed)',
    );
    update(['$galleryDownloadProgressId::${gallery.gid}']);

    /// 失败图已挂进补漏队列、不再挡阶段推进，通知阶段机复查一次。
    _schedulePhaseAdvance(gallery.gid);
  }

  /// shutdown executor
  Future<void> _shutdownExecutor() async {
    log.info('Shutdown download executor');

    /// 关闭时只在内存里停任务，**绝不**把 `downloading` 写回 `paused`。
    ///
    /// 以前这里是 `await pauseAllDownloadGallery()`：每关一次程序（换构建、重启电脑），
    /// 用户手动点的下载全被写成「暂停」，下次启动 `_startExecutor` 只按 `download_status_index
    /// == downloading` 重新提交，于是只剩 `_fillActiveGallerySlots` 补的 6 个位置，用户就
    /// 看到「我手动下载的又被暂停了」（`.workbuddy/rules/never-block-user-manual-actions.md`）。
    /// 状态属于用户，数据库保持 `downloading`，下次启动由 leftover 逻辑原样接回。
    for (final GalleryDownloadInfo info in galleryDownloadInfos.values) {
      for (final AsyncTask<void> task in List<AsyncTask<void>>.from(info.tasks)) {
        executor.cancelTask(task);
      }
      info.tasks.clear();
      info.cancelToken.cancel();
      info.speedComputer.pause();
    }
    executor.close();
  }

  void _submitTask({
    required int gid,
    required int priority,
    required AsyncTask<void> task,
  }) {
    galleryDownloadInfos[gid]?.tasks.add(task);

    void onTaskDone() {
      final GalleryDownloadInfo? info = galleryDownloadInfos[gid];
      info?.tasks.remove(task);
      update([downloadSpeedSummaryId]);

      /// 本批任务结束：复查这张画廊的阶段是否已处理完，推进到下一阶段或进入补漏/完成判定。
      _schedulePhaseAdvance(gid);
    }

    executor.scheduleTask(priority, task).then((_) => onTaskDone()).onError((e, stackTrace) {
      onTaskDone();
      if (e is! CancelException) {
        log.error('Executor exception!', e, stackTrace);
        log.uploadError(e);
      }
    });
  }

  /// Rules:
  /// 1. If [downloadAllGalleriesOfSamePriority] is false
  ///   1.1 Galleries download order:
  ///     1.1.1 gallery with high priority
  ///     1.1.2 gallery with low priority
  ///     1.1.3 if priority is same, download only 1 gallery simultaneously in the order of insert time ASC
  ///   1.2 For each gallery, previous image should be downloaded earlier
  /// 2. If [downloadAllGalleriesOfSamePriority] is true
  ///   2.1 Galleries download order:
  ///     2.1.1 gallery with high priority
  ///     2.1.2 gallery with low priority
  ///     2.1.3 if priority is same, download all galleries simultaneously
  ///   2.2 For each gallery, previous image should be downloaded earlier and images with same [serialNo] has the same priority no matter which gallery they belong to
  ///
  /// Because a gallery has most 2000 images, we assign 2000 numbers to each gallery
  /// 同一本画廊的基准优先级缓存。`_scheduleImagesInPhase` 一阶段最多连续算 100 次
  /// 图片优先级，每次都 `DateFormat.parse + format + int.parse` 太浪费；
  /// 优先级/插入时间/「同优先级并发」设置不变时直接复用。
  final Map<int, ({bool allSame, int priority, String insertTime, int timePriority})> _galleryTaskPriorityCache =
      <int, ({bool allSame, int priority, String insertTime, int timePriority})>{};

  int _computeGalleryTaskPriority(GalleryDownloadedData gallery) {
    if (_taskHasBeenPausedOrRemoved(gallery)) {
      return 0;
    }

    final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
    if (info == null) {
      return 0;
    }
    final int groupPriority = info.priority * _priorityBase;
    final bool allSame = downloadSetting.downloadAllGalleriesOfSamePriority.isTrue;

    final ({bool allSame, int priority, String insertTime, int timePriority})? cached =
        _galleryTaskPriorityCache[gallery.gid];
    if (cached != null &&
        cached.allSame == allSame &&
        cached.priority == info.priority &&
        cached.insertTime == gallery.insertTime) {
      return allSame ? groupPriority : groupPriority + cached.timePriority;
    }

    if (allSame) {
      /// 所有画廊同优先级并发：同一画廊内所有图片共用一个基准优先级
      return groupPriority;
    }

    /// priority is same, order by insert time (epoch seconds, monotonic across years)
    DateTime insertTime;
    try {
      insertTime = DateTime.parse(gallery.insertTime.replaceFirst(' ', 'T'));
    } on FormatException {
      insertTime = DateTime.fromMillisecondsSinceEpoch(0);
    }
    int timePriority = (insertTime.millisecondsSinceEpoch ~/ 1000) * 2000;
    _galleryTaskPriorityCache[gallery.gid] =
        (allSame: allSame, priority: info.priority, insertTime: gallery.insertTime, timePriority: timePriority);

    return groupPriority + timePriority;
  }

  int _computeImageTaskPriority(GalleryDownloadedData gallery, int serialNo) {
    final int phase = _serialNoPhase(serialNo);
    final int phasePriority = phase * _phasePriorityStep;
    return _computeGalleryTaskPriority(gallery) - phasePriority + serialNo;
  }

  String _computeGalleryTitle(String rawTitle) {
    String title = rawTitle.replaceAll(RegExp(r'[/|?,:*"<>\\.]'), ' ').trim();

    if (title.length > _maxTitleLength) {
      title = title.substring(0, _maxTitleLength).trim();
    }

    return title;
  }

  String computeGalleryDownloadAbsolutePath(String rawTitle, int gid) {
    String title = _computeGalleryTitle(rawTitle);
    return path.join(downloadSetting.downloadPath.value, '$gid - $title');
  }

  String _computeImageDownloadAbsolutePath(String title, int gid, String imageUrl, int serialNo) {
    /// original image's url doesn't have an ext
    ///
    /// 镜像 URL 形如 `https://proxy.xxx/h/abc/19.webp?proxy_host=...`，
    /// 旧的 `imageUrl.split('.').last` 会把 query 当成扩展名，生成
    /// `1877.network&proxy_scheme=https` 这种文件，重试时路径每次不同、
    /// 同一 serialNo 反复 INSERT 撞 UNIQUE，日志被刷爆。只从 path 段取扩展名。
    String ext = 'jpg';
    if (!imageUrl.contains('fullimg.php')) {
      final Uri? uri = Uri.tryParse(imageUrl);
      String lastSegment = uri != null && uri.pathSegments.isNotEmpty
          ? uri.pathSegments.last
          : imageUrl.split('/').last.split('?').first;
      final int dot = lastSegment.lastIndexOf('.');
      if (dot >= 0 && dot < lastSegment.length - 1) {
        final String candidate = lastSegment.substring(dot + 1).toLowerCase();
        if (RegExp(r'^[a-z0-9]{1,5}$').hasMatch(candidate)) {
          ext = candidate;
        }
      }
    }

    return path.join(
      computeGalleryDownloadAbsolutePath(title, gid),
      '$serialNo.$ext',
    );
  }

  String _computeImageDownloadRelativePath(String title, int gid, String imageUrl, int serialNo) {
    return path.relative(
      _computeImageDownloadAbsolutePath(title, gid, imageUrl, serialNo),
      from: pathService.getVisibleDir().path,
    );
  }

  static String computeImageDownloadAbsolutePathFromRelativePath(String imageRelativePath) {
    String path = join(pathService.getVisibleDir().path, imageRelativePath);

    /// I don't know why some images can't be loaded on Windows... If you knows, please tell me
    if (!GetPlatform.isWindows) {
      return path;
    }

    return join(rootPrefix(path), relative(path, from: rootPrefix(path)));
  }

  void _sortGallerys() {
    _invalidateGroupCache();

    /// 比较器里绝不能做重活：`'default'.tr` 是本地化查表，
    /// `DateFormat('yyyy-MM-dd HH:mm:ss').parse()` 每次都要建格式器再解析。
    /// 2,649 本排序约 3 万次比较，逐次解析字符串实测占掉 2.4 秒，
    /// 正好卡在启动读库之后、下载列表出来之前。这里先把排序键算好再排。
    final String defaultGroup = 'default'.tr;
    final Map<int, (String, int, int)> sortKeys = <int, (String, int, int)>{};
    for (final GalleryDownloadedData gallery in galleries) {
      final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
      if (info == null) {
        continue;
      }
      int insertTime = 0;
      try {
        insertTime = DateTime.parse(gallery.insertTime.replaceFirst(' ', 'T')).millisecondsSinceEpoch;
      } on FormatException {
        insertTime = 0;
      }
      sortKeys[gallery.gid] = (info.group, info.sortOrder, insertTime);
    }

    galleries.sort((a, b) {
      final (String, int, int)? aKey = sortKeys[a.gid];
      final (String, int, int)? bKey = sortKeys[b.gid];
      if (aKey == null || bKey == null) {
        return 0;
      }

      final String aGroup = aKey.$1;
      final String bGroup = bKey.$1;
      if (!(aGroup == defaultGroup && bGroup == defaultGroup)) {
        if (aGroup == defaultGroup) {
          return 1;
        }
        if (bGroup == defaultGroup) {
          return -1;
        }
      }

      int gResult = aGroup.compareTo(bGroup);
      if (gResult != 0) {
        return gResult;
      }

      if (aKey.$2 != bKey.$2) {
        return aKey.$2 - bKey.$2;
      }

      return bKey.$3.compareTo(aKey.$3);
    });
  }

  bool _taskHasBeenPausedOrRemoved(GalleryDownloadedData gallery) {
    return galleryDownloadInfos[gallery.gid] == null ||
        galleryDownloadInfos[gallery.gid]!.downloadProgress.downloadStatus == DownloadStatus.paused;
  }

  bool _taskHasBeenRemoved(GalleryDownloadedData gallery) {
    return galleryDownloadInfos[gallery.gid] == null;
  }

  // Task

  (int start, int endExclusive) _getPhaseRange(int phase) {
    if (phase == 0) {
      return (0, _phase0EndExclusive);
    }
    if (phase == 1) {
      return (_phase0EndExclusive, _phase1EndExclusive);
    }
    final int start = _phase1EndExclusive + (phase - 2) * _phaseSize;
    return (start, start + _phaseSize);
  }

  int _serialNoPhase(int serialNo) {
    if (serialNo < _phase0EndExclusive) {
      return 0;
    }
    if (serialNo < _phase1EndExclusive) {
      return 1;
    }
    return 2 + ((serialNo - _phase1EndExclusive) ~/ _phaseSize);
  }

  /// 从已有的图片记录推断这张画廊该从哪个阶段接着下。
  int _computeInitialPhase(GalleryDownloadInfo info) {
    for (int serialNo = 0; serialNo < info.pageCount; serialNo++) {
      if (info.images[serialNo]?.downloadStatus == DownloadStatus.downloaded) {
        continue;
      }
      return _serialNoPhase(serialNo);
    }
    return _serialNoPhase(info.pageCount);
  }

  void _scheduleImagesInPhase(GalleryDownloadedData gallery, int phase) {
    final (int start, int endExclusive) = _getPhaseRange(phase);
    final int end = endExclusive.clamp(0, gallery.pageCount);
    for (int serialNo = start; serialNo < end; serialNo++) {
      _processImage(gallery, serialNo);
    }
  }

  /// 这个画廊的第 [phase] 阶段是否已经没有待下载的图。
  ///
  /// 挂进 [_failedImageKeys] 的图和历史上写过 `downloadFailed` 的图都不再挡住
  /// 阶段推进，由 [_finishGalleryOrRepair] 在所有阶段跑完后一轮轮补回来。
  bool _isGalleryPhaseFinished(int gid, GalleryDownloadInfo info, int phase) {
    final (int start, int endExclusive) = _getPhaseRange(phase);
    final int end = endExclusive.clamp(0, info.pageCount);
    for (int serialNo = start; serialNo < end; serialNo++) {
      if (_failedImageKeys.isNotEmpty && _failedImageKeys.contains('$gid:$serialNo')) {
        continue;
      }
      final DownloadStatus? status = info.images[serialNo]?.downloadStatus;
      if (status == DownloadStatus.downloaded || status == DownloadStatus.downloadFailed) {
        continue;
      }
      return false;
    }
    return true;
  }

  /// 每张图下完都会请求一次阶段推进；200 毫秒内最多真正检查一轮。
  Timer? _phaseAdvanceTimer;

  /// 本轮待检查的画廊 gid。只有状态真的变过的画廊才需要复查，
  /// 否则活跃 1100+ 本时每 200ms 都要把 2700 本全部扫一遍。
  final Set<int> _phaseAdvanceDirtyGids = <int>{};

  /// 需要整表扫一遍（新任务接入、恢复、补漏等非单张图变化）。
  bool _phaseAdvanceSweepAll = false;

  /// 不传 [gid] 表示整表扫；传了 [gid] 只复查这一本。
  void _schedulePhaseAdvance([int? gid]) {
    if (gid == null) {
      _phaseAdvanceSweepAll = true;

      /// 已经有整表扫，零散 gid 不用再记
      _phaseAdvanceDirtyGids.clear();
    } else if (!_phaseAdvanceSweepAll) {
      _phaseAdvanceDirtyGids.add(gid);
    }
    if (_phaseAdvanceTimer?.isActive ?? false) {
      return;
    }
    _phaseAdvanceTimer = Timer(const Duration(milliseconds: 200), () {
      _phaseAdvanceTimer?.cancel();
      _phaseAdvanceTimer = null;
      final bool sweepAll = _phaseAdvanceSweepAll;
      final Set<int> dirty = sweepAll ? const <int>{} : Set<int>.of(_phaseAdvanceDirtyGids);
      _phaseAdvanceSweepAll = false;
      _phaseAdvanceDirtyGids.clear();
      _advanceAllGallerysPhase(sweepAll ? null : dirty);
    });
  }

  void _advanceAllGallerysPhase([Set<int>? onlyGids]) {
    if (onlyGids != null && onlyGids.isEmpty) {
      return;
    }
    for (final GalleryDownloadedData gallery in List<GalleryDownloadedData>.from(galleries)) {
      if (onlyGids != null && !onlyGids.contains(gallery.gid)) {
        continue;
      }
      final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
      if (info == null) {
        continue;
      }
      if (btDownloadService.hasTask(gallery.gid)) {
        continue;
      }
      if (info.downloadProgress.downloadStatus != DownloadStatus.downloading) {
        continue;
      }
      _advanceGalleryPhase(gallery, info);
    }
  }

  void _advanceGalleryPhase(GalleryDownloadedData gallery, GalleryDownloadInfo info) {
    int guard = 0;
    while (guard++ < 1000 && _isGalleryPhaseFinished(gallery.gid, info, info.downloadPhase)) {
      final int nextPhase = info.downloadPhase + 1;
      final (int start, _) = _getPhaseRange(nextPhase);
      if (start >= info.pageCount) {
        unawaited(_finishGalleryOrRepair(gallery, info));
        return;
      }
      info.downloadPhase = nextPhase;
      _scheduleImagesInPhase(gallery, nextPhase);
      log.info('Advanced download to phase $nextPhase, gallery: ${gallery.gid}');
    }

    /// 阶段还没跑完就什么都不做；全部跑完则进入「完成 / 补漏」判定。
    unawaited(_finishGalleryOrRepair(gallery, info));
  }

  /// F127: 判断图片槽位是否属于「非完成态但已经没有在途任务」的孤儿。
  static bool isOrphanDownloadSlot({
    required DownloadStatus? status,
    required bool hasActiveTask,
  }) {
    return status != DownloadStatus.downloaded &&
        status != DownloadStatus.downloadFailed &&
        !hasActiveTask;
  }

  /// 该画廊所有阶段都已处理完：全下完就落完成态，还有失败图/缺行就进入补漏。
  ///
  /// 旧逻辑的完成判定是 `curCount == totalCount`，只要有一张图永久失败就
  /// 永远等不到这个等号，画廊会一直显示「未完成」。现在失败图先补漏，
  /// 补不回来才把画廊标成部分失败（点恢复可以再来一轮）。
  Future<void> _finishGalleryOrRepair(GalleryDownloadedData gallery, GalleryDownloadInfo info) async {
    if (info.downloadProgress.downloadStatus != DownloadStatus.downloading) {
      return;
    }

    /// BT 种子任务接管期间不进入逐图完成/补漏判定。
    if (btDownloadService.hasTask(gallery.gid)) {
      return;
    }
    if (info.downloadProgress.totalCount <= 0) {
      return;
    }
    if (_repairingGids.contains(gallery.gid)) {
      return;
    }

    final List<int> failed = <int>[];
    for (int serialNo = 0; serialNo < info.images.length; serialNo++) {
      /// 补漏队列里的（连续失败 / 没有图片行）和历史上写过 `downloadFailed` 的都要补
      if (_failedImageKeys.isNotEmpty && _failedImageKeys.contains('${gallery.gid}:$serialNo')) {
        failed.add(serialNo);
        continue;
      }
      final DownloadStatus? status = info.images[serialNo]?.downloadStatus;
      if (status == DownloadStatus.downloaded) {
        continue;
      }
      if (status == DownloadStatus.downloadFailed) {
        failed.add(serialNo);
        continue;
      }

      /// F127: 兜底孤儿图片槽位。异常逃出 executor 时任务已被移除，但图片状态
      /// 还停在 downloading / switching，旧逻辑见到非完成态直接 return，画廊就
      /// 永久停住（日志表现是 Executor exception 后再无任何该画廊进展）。
      /// 没有任何在途任务时把它记进补漏队列，交给 Repair round 重新解析/下载。
      if (isOrphanDownloadSlot(status: status, hasActiveTask: info.tasks.isNotEmpty)) {
        _failedImageKeys.add('${gallery.gid}:$serialNo');
        log.warning(
          'Orphan image $serialNo of gallery ${gallery.gid} has status $status but no active task, hand over to repair round',
        );
        failed.add(serialNo);
        continue;
      }

      /// 还有图在排队 / 下载 / 等待解析，先不判定
      return;
    }

    if (failed.isEmpty) {
      if (info.downloadProgress.curCount != info.downloadProgress.totalCount) {
        log.warning(
          'All images downloaded but curCount mismatch, fix it. gallery: ${gallery.gid}, cur: ${info.downloadProgress.curCount}, total: ${info.downloadProgress.totalCount}',
        );
        info.downloadProgress.curCount = info.downloadProgress.totalCount;
      }
      info.downloadProgress.downloadStatus = DownloadStatus.downloaded;
      await _updateGalleryDownloadStatus(gallery, DownloadStatus.downloaded);
      info.speedComputer.dispose();
      update(['$galleryDownloadSuccessId::${gallery.gid}', '$galleryDownloadProgressId::${gallery.gid}']);
      return;
    }

    final int rounds = (_repairRounds[gallery.gid] ?? 0) + 1;
    _repairRounds[gallery.gid] = rounds;
    final Duration backoff = _repairBackoff(rounds);

    _repairingGids.add(gallery.gid);
    try {
      log.info(
        'Repair round $rounds for gallery ${gallery.gid}, ${failed.length} images still missing, wait ${backoff.inSeconds}s',
      );
      await Future<void>.delayed(backoff);
      if (info.downloadProgress.downloadStatus != DownloadStatus.downloading) {
        return;
      }

      for (final int serialNo in failed) {
        final GalleryImage? image = info.images[serialNo];
        _imageReParseCounts.remove('${gallery.gid}:$serialNo');
        _failedImageKeys.remove('${gallery.gid}:$serialNo');
        if (image == null) {
          /// 槽位连图片行都没有，只能整条重新解析
          _processImage(gallery, serialNo);
          continue;
        }
        image.downloadStatus = DownloadStatus.downloading;
        await _updateImageStatus(gallery, image, serialNo, DownloadStatus.downloading);
        _processImage(gallery, serialNo);
      }
      update(['$galleryDownloadProgressId::${gallery.gid}']);
    } finally {
      _repairingGids.remove(gallery.gid);
    }
  }

  AsyncTask<void> _downloadGalleryTask(GalleryDownloadedData gallery) {
    return () async {
      if (_taskHasBeenPausedOrRemoved(gallery)) {
        return;
      }

      /// Phase scheduling below reads [GalleryDownloadInfo.images] to skip
      /// already-downloaded slots; make sure the full list is resident.
      await ensureGalleryImagesLoaded(gallery.gid);

      if (_taskHasBeenPausedOrRemoved(gallery)) {
        return;
      }

      /// If this is a update from old gallery, try to fetch image hashes from JHenTai Server
      if (gallery.oldVersionGalleryUrl != null && downloadSetting.useJH2UpdateGallery.isTrue) {
        List<String> imageHashes = await _fetchImageHashesFromJHenTaiServer(gallery);

        if (imageHashes.length == gallery.pageCount) {
          await _tryCopyImageInfosFromImageHashes(gallery, imageHashes);
        } else {
          log.error(
              'Image hashes count mismatch, gid: ${gallery.gid}, expected: ${gallery.pageCount}, actual: ${imageHashes.length}');
        }
      }

      /// F58 种子优先：真正轮到这本画廊时先查种子页（含启动恢复的 leftover），
      /// 有可用种子交给 aria2 BT；已回退过的画廊本次运行内不再重复查种子页。
      if (btDownloadSetting.enableTorrentFirst.value && !_torrentFallbackGids.contains(gallery.gid)) {
        final bool handledByTorrent = await btDownloadService.tryStartTorrentFirst(gallery);
        if (handledByTorrent) {
          if (_taskHasBeenPausedOrRemoved(gallery)) {
            await btDownloadService.stopTask(gallery.gid);
          }
          return;
        }
        if (_taskHasBeenPausedOrRemoved(gallery)) {
          return;
        }
      }

      final GalleryDownloadInfo info = galleryDownloadInfos[gallery.gid]!;

      /// 从这张画廊自己的阶段开始。前面的阶段理论上已完成，这里照样补一遍
      /// 只是为了捡回上次失败、还没补上的那几张（已下完的会被 [_processImage] 跳过）。
      for (int phase = 0; phase <= info.downloadPhase; phase++) {
        final (int start, _) = _getPhaseRange(phase);
        if (start >= gallery.pageCount) {
          break;
        }
        _scheduleImagesInPhase(gallery, phase);
      }

      /// 只复查这一本，避免每启动一本就触发一次全表阶段扫描。
      _schedulePhaseAdvance(gallery.gid);
    };
  }

  /// F58 BT 种子超时 / 失败 / 导入失败后，回退到普通逐图下载。
  Future<void> resumeNormalDownloadAfterTorrent(int gid) async {
    _torrentFallbackGids.add(gid);
    final int index = galleries.indexWhere((GalleryDownloadedData g) => g.gid == gid);
    if (index < 0) {
      return;
    }
    final GalleryDownloadedData gallery = galleries[index];
    final GalleryDownloadInfo? info = galleryDownloadInfos[gid];
    if (info == null || info.downloadProgress.downloadStatus != DownloadStatus.downloading) {
      return;
    }
    info.cancelToken = CancelToken();
    info.speedComputer.start();
    log.info('Bt fallback: submit normal download for gallery $gid (${gallery.title})');
    _submitTask(
      gid: gid,
      priority: _computeGalleryTaskPriority(gallery),
      task: _downloadGalleryTask(gallery),
    );
  }

  /// F58 BT 种子下载完成：把暂存目录中自然排序后的图片按 `serialNo` 导入画廊。
  ///
  /// - 图片数必须等于画廊 `pageCount`，否则返回 false（调用方回退普通下载）；
  /// - 本地模式：移动到 `<画廊目录>/<serialNo>.<ext>` 并把相对路径写库；
  /// - 云端直存开启且已授权：逐张上传 Google Drive，写 `gdrive:<fileId>/<fileName>`；
  /// - 全部图片行写入 `downloaded`，画廊置 `downloaded` 并刷新内存进度/界面。
  Future<bool> importTorrentImages(int gid, List<String> imageFiles, {required String sourceUrl}) async {
    final int index = galleries.indexWhere((GalleryDownloadedData g) => g.gid == gid);
    if (index < 0) {
      return false;
    }
    final GalleryDownloadedData gallery = galleries[index];
    final GalleryDownloadInfo? info = galleryDownloadInfos[gid];
    if (info == null || info.downloadProgress.downloadStatus != DownloadStatus.downloading) {
      return false;
    }
    if (!await ensureGalleryImagesLoaded(gid)) {
      return false;
    }
    if (gallery.pageCount <= 0 || imageFiles.length != gallery.pageCount) {
      log.warning(
          'Bt import: image count mismatch for gallery $gid, files=${imageFiles.length}, pageCount=${gallery.pageCount}');
      return false;
    }

    final bool cloudDirect = googleDriveSetting.enableDirectCloudDownload.value;
    final String galleryDir = computeGalleryDownloadAbsolutePath(gallery.title, gid);
    int importedNow = 0;
    int alreadyImported = 0;
    int failedSerialNo = -1;

    /// F73：逐张事务入库。每张图片上传/移动成功并写库后才算导入完成；
    /// 中途失败时保留已入库的图片和内存进度，回退的普通下载只会补缺失的 serialNo，
    /// 不会再出现「Drive 有 N 张、库里 0 行」的半成品状态。
    for (int serialNo = 0; serialNo < imageFiles.length; serialNo++) {
      final GalleryImage? existing = info.images[serialNo];
      if (existing != null &&
          existing.downloadStatus == DownloadStatus.downloaded &&
          (existing.path?.isNotEmpty ?? false)) {
        alreadyImported++;
        continue;
      }
      final io.File source = io.File(imageFiles[serialNo]);
      final String fileName = '$serialNo.${_btImageExtension(source.path)}';
      final GalleryImage image;
      try {
        if (cloudDirect) {
          final Uint8List bytes = await source.readAsBytes();
          final String targetPath = await googleDriveUploadService.writeMountedImage(
            gid: gid,
            title: gallery.title,
            fileName: fileName,
            bytes: bytes,
          );
          image = GalleryImage(
            url: sourceUrl,
            path: targetPath,
            downloadStatus: DownloadStatus.downloaded,
          );
        } else {
          final String targetPath = path.join(galleryDir, fileName);
          final io.File target = io.File(targetPath);
          await io.Directory(galleryDir).create(recursive: true);
          if (await target.exists()) {
            await target.delete();
          }
          try {
            await source.rename(targetPath);
          } on io.FileSystemException {
            await source.copy(targetPath);
            await source.delete();
          }
          image = GalleryImage(
            url: sourceUrl,
            path: path.relative(targetPath, from: pathService.getVisibleDir().path),
            downloadStatus: DownloadStatus.downloaded,
          );
        }
      } catch (e, s) {
        failedSerialNo = serialNo;
        log.error('Bt import: write image $serialNo for gallery $gid failed', e, s);
        break;
      }

      final bool saved = await _saveNewImageInfoInDatabase(image, serialNo, gid);
      if (!saved) {
        failedSerialNo = serialNo;
        log.error('Bt import: save image $serialNo for gallery $gid to database failed');
        break;
      }
      info.images[serialNo] = image;
      info.downloadProgress.hasDownloaded[serialNo] = true;
      info.downloadProgress.curCount =
          info.downloadProgress.hasDownloaded.where((bool downloaded) => downloaded).length;
      _failedImageKeys.remove('$gid:$serialNo');
      _imageReParseCounts.remove('$gid:$serialNo');
      _imageNodeSwitchCounts.remove('$gid:$serialNo');
      update([
        '$downloadImageId::$gid::$serialNo',
        '$downloadImageUrlId::$gid::$serialNo',
        '$galleryDownloadProgressId::$gid'
      ]);
      importedNow++;
      await Future<void>.delayed(Duration.zero);
    }

    if (failedSerialNo >= 0) {
      log.warning(
        'Bt import: gallery $gid partially imported (new=$importedNow, existing=$alreadyImported, '
        'failed at $failedSerialNo/${imageFiles.length}); fallback normal download fills the rest',
      );
      return false;
    }

    info.imagesLoaded = true;
    info.downloadProgress.curCount = gallery.pageCount;
    info.downloadProgress.downloadStatus = DownloadStatus.downloaded;

    if (cloudDirect) {
      try {
        await googleDriveUploadService.markDirectGalleryUploaded(gid, totalFiles: gallery.pageCount);
      } catch (e) {
        log.warning('Bt import: markDirectGalleryUploaded failed for gallery $gid: $e');
      }
    }

    await _updateGalleryDownloadStatus(gallery, DownloadStatus.downloaded);
    info.speedComputer.dispose();
    update(['$galleryDownloadSuccessId::$gid', '$galleryDownloadProgressId::$gid', '$downloadImageId::$gid']);
    log.info(
      'Bt import: gallery $gid imported ${importedNow + alreadyImported} images '
      '(new=$importedNow, existing=$alreadyImported, cloudDirect=$cloudDirect)',
    );
    return true;
  }

  /// GitHub Actions/挂载盘已把种子图片放到画廊目录，这里按序号登记本地文件路径入库。
  Future<bool> importTorrentImagesFromMountedDrive(
    int gid, {
    required Map<int, String> fileNames,
    required String sourceUrl,
  }) async {
    final int index = galleries.indexWhere((GalleryDownloadedData g) => g.gid == gid);
    if (index < 0) {
      return false;
    }
    final GalleryDownloadedData gallery = galleries[index];
    final GalleryDownloadInfo? info = galleryDownloadInfos[gid];
    if (info == null || info.downloadProgress.downloadStatus != DownloadStatus.downloading) {
      return false;
    }
    if (!await ensureGalleryImagesLoaded(gid)) {
      return false;
    }
    final int pageCount = gallery.pageCount;
    if (pageCount <= 0 || fileNames.length != pageCount) {
      log.warning(
        'Mounted Drive import: count mismatch for gallery $gid, files=${fileNames.length}, pageCount=$pageCount',
      );
      return false;
    }
    final List<String> fileList = <String>[];
    for (int serialNo = 0; serialNo < pageCount; serialNo++) {
      final String? fileName = fileNames[serialNo];
      if (fileName == null || fileName.isEmpty) {
        log.warning('Mounted Drive import: missing serialNo $serialNo for gallery $gid');
        return false;
      }
      fileList.add(fileName);
    }

    final bool cloudDirect = googleDriveSetting.enableDirectCloudDownload.value;
    if (!cloudDirect) {
      log.warning('Bt Drive import: cloud direct download is not active for gallery $gid');
      return false;
    }

    try {
      await googleDriveUploadService.registerMountedGalleryFiles(gid, gallery.title, fileList);
    } catch (e, s) {
      log.error('Mounted Drive import: register mounted files failed for gallery $gid', e, s);
      return false;
    }

    int importedNow = 0;
    int alreadyImported = 0;
    int failedSerialNo = -1;
    for (int serialNo = 0; serialNo < pageCount; serialNo++) {
      final GalleryImage? existing = info.images[serialNo];
      if (existing != null &&
          existing.downloadStatus == DownloadStatus.downloaded &&
          (existing.path?.isNotEmpty ?? false)) {
        alreadyImported++;
        continue;
      }
      final String fileName = fileNames[serialNo]!;
      final String absolutePath = googleDriveUploadService.mountedImagePath(gid, gallery.title, fileName);
      final GalleryImage image = GalleryImage(
        url: sourceUrl,
        path: absolutePath,
        downloadStatus: DownloadStatus.downloaded,
      );
      final bool saved = await _saveNewImageInfoInDatabase(image, serialNo, gid);
      if (!saved) {
        failedSerialNo = serialNo;
        log.error('Bt Drive import: save image $serialNo for gallery $gid to database failed');
        break;
      }
      info.images[serialNo] = image;
      info.downloadProgress.hasDownloaded[serialNo] = true;
      info.downloadProgress.curCount =
          info.downloadProgress.hasDownloaded.where((bool downloaded) => downloaded).length;
      _failedImageKeys.remove('$gid:$serialNo');
      _imageReParseCounts.remove('$gid:$serialNo');
      update([
        '$downloadImageId::$gid::$serialNo',
        '$downloadImageUrlId::$gid::$serialNo',
        '$galleryDownloadProgressId::$gid'
      ]);
      importedNow++;
      await Future<void>.delayed(Duration.zero);
    }

    if (failedSerialNo >= 0) {
      log.warning(
        'Bt Drive import: gallery $gid partially imported (new=$importedNow, existing=$alreadyImported, '
        'failed at $failedSerialNo/$pageCount)',
      );
      return false;
    }

    info.imagesLoaded = true;
    info.downloadProgress.curCount = pageCount;
    info.downloadProgress.downloadStatus = DownloadStatus.downloaded;
    try {
      await googleDriveUploadService.markDirectGalleryUploaded(gid, totalFiles: pageCount);
    } catch (e) {
      log.warning('Bt Drive import: markDirectGalleryUploaded failed for gallery $gid: $e');
    }
    await _updateGalleryDownloadStatus(gallery, DownloadStatus.downloaded);
    info.speedComputer.dispose();
    update(['$galleryDownloadSuccessId::$gid', '$galleryDownloadProgressId::$gid', '$downloadImageId::$gid']);
    log.info(
      'Bt Drive import: gallery $gid imported ${importedNow + alreadyImported} images '
      '(new=$importedNow, existing=$alreadyImported)',
    );
    return true;
  }

  String _btImageExtension(String filePath) {
    final String ext = path.extension(filePath).replaceFirst('.', '').toLowerCase();
    if (ext == 'jpeg') {
      return 'jpg';
    }
    if (ext.isEmpty) {
      return 'jpg';
    }
    return ext;
  }

  Future<List<String>> _fetchImageHashesFromJHenTaiServer(GalleryDownloadedData gallery) async {
    if (_taskHasBeenPausedOrRemoved(gallery)) {
      return [];
    }

    String? cachedImageHashes =
        await localConfigService.read(configKey: ConfigEnum.galleryImageHash, subConfigKey: gallery.gid.toString());
    if (cachedImageHashes != null) {
      return jsonDecode(cachedImageHashes).cast<String>();
    }

    GalleryDownloadInfo galleryDownloadInfo = galleryDownloadInfos[gallery.gid]!;

    try {
      JHResponse response = await retry(
        () => jhRequest.requestGalleryImageHashes(
          gid: gallery.gid,
          token: gallery.token,
          cancelToken: galleryDownloadInfo.cancelToken,
          parser: JHResponseParser.commonParse,
        ),
        retryIf: (e) => e is DioException && e.type != DioExceptionType.cancel,
        onRetry: (e) => log.download('Failed to fetch image hashes, retry. Reason: ${(e as DioException).message}'),
        maxAttempts: _maxRetryTimes4FetchImageHashes,
      );

      log.debug('Fetch image hashes response: $response');
      if (response.isSuccess) {
        FetchImageHashesVO fetchImageHashesVO = FetchImageHashesVO.fromResponse(response.data);
        localConfigService.write(
            configKey: ConfigEnum.galleryImageHash,
            subConfigKey: gallery.gid.toString(),
            value: jsonEncode(fetchImageHashesVO.hashes));
        return fetchImageHashesVO.hashes;
      } else {
        return [];
      }
    } on DioException catch (e) {
      log.error('Failed to fetch image hashes', e.errorMsg, e.stackTrace);
      return [];
    } catch (e) {
      log.error('Failed to fetch image hashes', e.toString(), StackTrace.current);
      return [];
    }
  }

  Future<void> _processImage(GalleryDownloadedData gallery, int serialNo) async {
    if (_taskHasBeenPausedOrRemoved(gallery)) {
      return;
    }

    GalleryDownloadInfo galleryDownloadInfo = galleryDownloadInfos[gallery.gid]!;

    /// has downloaded this image => nothing to do
    if (galleryDownloadInfo.images[serialNo]?.downloadStatus == DownloadStatus.downloaded) {
      return;
    }

    /// url has been parsed => download directly
    if (galleryDownloadInfo.images[serialNo]?.url != null) {
      return _submitTask(
        gid: gallery.gid,
        priority: _computeImageTaskPriority(gallery, serialNo),
        task: _downloadImageTask(gallery, serialNo),
      );
    }

    /// has parsed href => parse url
    if (galleryDownloadInfo.imageHrefs[serialNo] != null) {
      return _submitTask(
        gid: gallery.gid,
        priority: _computeImageTaskPriority(gallery, serialNo),
        task: _parseImageUrlTask(gallery, serialNo),
      );
    }

    /// has not parsed href => parse href
    _submitTask(
      gid: gallery.gid,
      priority: _computeImageTaskPriority(gallery, serialNo),
      task: _parseImageHrefTask(gallery, serialNo),
    );
  }

  Future<DetailPageInfo> _fetchDetailPageOnce(
    GalleryDownloadedData gallery,
    GalleryDownloadInfo galleryDownloadInfo,
    int requestPageIndex,
  ) {
    final String dedupKey = '${gallery.gid}:$requestPageIndex';
    return _inFlightDetailPages.putIfAbsent(dedupKey, () async {
      try {
        return await retry(
          () async {
            if (mirrorDownloadSetting.enableMirrorDownload.isTrue) {
              final DetailPageInfo? mirrorDetail = await mirrorDownloadService.tryFetchDetailPage(
                gid: gallery.gid,
                galleryUrl: gallery.galleryUrl,
                thumbnailsPageIndex: requestPageIndex,
                cancelToken: galleryDownloadInfo.cancelToken,
              );
              if (mirrorDetail != null) {
                return mirrorDetail;
              }
            }
            return ehRequest.requestDetailPage(
              galleryUrl: gallery.galleryUrl,
              thumbnailsPageIndex: requestPageIndex,
              cancelToken: galleryDownloadInfo.cancelToken,
              bypassMirror: true,
              parser: EHSpiderParser.detailPage2RangeAndThumbnails,
            );
          },
          retryIf: (e) => e is DioException && e.type != DioExceptionType.cancel,
          onRetry: (e) => log.download('Parse image hrefs failed, retry. Reason: ${(e as DioException).toString()}'),
          maxAttempts: _maxRetryTimes,
        );
      } finally {
        _inFlightDetailPages.remove(dedupKey);
      }
    });
  }

  AsyncTask<void> _parseImageHrefTask(GalleryDownloadedData gallery, int serialNo) {
    return () async {
      if (_taskHasBeenPausedOrRemoved(gallery)) {
        return;
      }

      GalleryDownloadInfo galleryDownloadInfo = galleryDownloadInfos[gallery.gid]!;
      if (galleryDownloadInfo.imageHrefs[serialNo] != null) {
        await _parseImageUrlTask(gallery, serialNo)();
        return;
      }

      int requestPageIndex = serialNo ~/ galleryDownloadInfo.thumbnailsCountPerPage;

      DetailPageInfo detailPageInfo;
      try {
        detailPageInfo = await _fetchDetailPageOnce(gallery, galleryDownloadInfo, requestPageIndex);
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) {
          return;
        }
        if (!_allowImageReParse(gallery, serialNo)) {
          return;
        }
        return _submitTask(
          gid: gallery.gid,
          priority: _computeImageTaskPriority(gallery, serialNo),
          task: _parseImageHrefTask(gallery, serialNo),
        );
      } on EHSiteException catch (e) {
        log.download('Parse image href error, reason: ${e.message}, gallery url: ${gallery.galleryUrl}');

        // 解析画廊详情页同样会吃到站点按出口 IP 算的真 ban（"This IP address has
        // been temporarily banned ... The ban expires in ..."）。这和图片下载层是
        // 同一类错误：IP 用不了就换 IP 重试，而不是暂停整个队列。
        // 之前这里漏了 _isIpLimitText 分支，直接走 pauseAllDownloadGallery，
        // 于是拦截器层已经换了 IP、这里又把队列锁死 15 分钟，界面就是 0 B/s。
        if (_isIpLimitText(e.message)) {
          final Duration switchCooldown = parseEhLimitCooldown(e.message) ?? defaultLimitCooldown;
          final bool switched = await clashBridgeService.forceSwitchNode(
            cooldown: switchCooldown,
            originNode: e.exitNode,
            originPort: e.exitPort,
            originExitIp: e.exitIp,
            punishActiveWhenOriginUnknown: false,
          );
          if (switched && !_taskHasBeenPausedOrRemoved(gallery)) {
            return _submitTask(
              gid: gallery.gid,
              priority: _computeImageTaskPriority(gallery, serialNo),
              task: _parseImageHrefTask(gallery, serialNo),
            );
          }
          // 换不动（所有出口都在缓冲或 error）：按最早恢复的时间退避，并弹窗展示节点真实状态。
          if (!switched) {
            final Duration? earliest = clashBridgeService.earliestCooldownRemaining();
            final Duration wait =
                (earliest == null || earliest < const Duration(minutes: 1)) ? const Duration(minutes: 1) : earliest;
            final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.message);
            snack('error'.tr, '${e.message}$clashDiag', isShort: false);
            _scheduleQueueResumeAfterPause('ban expires in ${wait.inMinutes} minutes');
            pauseAllDownloadGallery(reason: 'parse image href: IP limit, no switchable node');
          }
          return;
        }

        if (e.shouldPauseAllDownloadTasks) {
          snack('error'.tr, e.message, isShort: true);
          _scheduleQueueResumeAfterPause(e.message);
          pauseAllDownloadGallery(reason: 'parse image href: site-wide block');
        } else {
          /// 单张图的 href 解析失败（镜像详情页超时 / 5xx）不许停整本，也不弹错误窗。
          return _retryImageAfterFailure(gallery, serialNo, 'parse image href: ${e.message}');
        }
        return;
      }

      /// some gallery's [thumbnailsCountPerPage] is not equal to default setting, we need to compute and update it.
      /// For example, default setting is 40, but some galleries' thumbnails has only high quality thumbnails, which results in 20.
      bool thumbnailsCountPerPageChanged =
          galleryDownloadInfo.thumbnailsCountPerPage != detailPageInfo.thumbnailsCountPerPage;
      galleryDownloadInfo.thumbnailsCountPerPage = detailPageInfo.thumbnailsCountPerPage;

      for (int i = detailPageInfo.imageNoFrom; i <= detailPageInfo.imageNoTo; i++) {
        galleryDownloadInfo.imageHrefs[i] = detailPageInfo.thumbnails[i - detailPageInfo.imageNoFrom];
      }

      /// if gallery's [thumbnailsCountPerPage] is not equal to default setting, we probably can't get target thumbnails this turn
      /// because the [thumbnailsPageIndex] we computed before is wrong, so we need to parse again
      if (galleryDownloadInfo.imageHrefs[serialNo] == null) {
        log.download(
          'Parse image hrefs error, thumbnails count per page is not equal to default setting, parse again. Thumbnails count per page: ${detailPageInfo.thumbnailsCountPerPage}, changed: $thumbnailsCountPerPageChanged',
        );
        await ehRequest.removeCacheByGalleryUrlAndPage(gallery.galleryUrl, requestPageIndex);
        if (!_allowImageReParse(gallery, serialNo)) {
          return;
        }
        return _submitTask(
          gid: gallery.gid,
          priority: _computeImageTaskPriority(gallery, serialNo),
          task: _parseImageHrefTask(gallery, serialNo),
        );
      }

      /// Next step: parse image url directly in the same executor slot
      await _parseImageUrlTask(gallery, serialNo)();
    };
  }

  AsyncTask<void> _parseImageUrlTask(GalleryDownloadedData gallery, int serialNo,
      {bool reParse = false, String? reloadKey}) {
    return () async {
      if (_taskHasBeenPausedOrRemoved(gallery)) {
        return;
      }

      GalleryDownloadInfo galleryDownloadInfo = galleryDownloadInfos[gallery.gid]!;

      /// If this is a update from old gallery, try to copy from existing old image first
      if (gallery.oldVersionGalleryUrl != null) {
        await _tryCopyImageInfoFromHref(gallery.oldVersionGalleryUrl!, gallery, serialNo);

        if (galleryDownloadInfo.images[serialNo] != null) {
          return;
        }
      }

      GalleryImage image;
      try {
        final String targetHref = galleryDownloadInfo.imageHrefs[serialNo]!.replacedMPVHref(serialNo + 1);
        final bool downloadOriginal = gallery.downloadOriginalImage && userSetting.hasLoggedIn();
        image = await retry(
          () async {
            if (mirrorDownloadSetting.enableMirrorDownload.isTrue) {
              final GalleryImage? mirrorImage = await mirrorDownloadService.tryFetchImagePage(
                gid: gallery.gid,
                imagePageHref: targetHref,
                reloadKey: reloadKey,
                downloadOriginal: downloadOriginal,
                cancelToken: galleryDownloadInfo.cancelToken,
              );
              if (mirrorImage != null) {
                return mirrorImage;
              }
            }
            return ehRequest.requestImagePage(
              targetHref,
              reloadKey: reloadKey,
              cancelToken: galleryDownloadInfo.cancelToken,
              useCacheIfAvailable: !reParse,
              bypassMirror: true,
              parser: downloadOriginal
                  ? EHSpiderParser.imagePage2OriginalGalleryImage
                  : EHSpiderParser.imagePage2GalleryImage,
            );
          },
          retryIf: (e) => e is DioException && e.type != DioExceptionType.cancel,
          onRetry: (e) => log.download('Parse image url failed, retry. Reason: ${(e as DioException).errorMsg}'),
          maxAttempts: _maxRetryTimes,
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) {
          return;
        }

        if (!_allowImageReParse(gallery, serialNo)) {
          return;
        }
        return _submitTask(
          gid: gallery.gid,
          priority: _computeImageTaskPriority(gallery, serialNo),
          task: _parseImageUrlTask(gallery, serialNo, reParse: true, reloadKey: reloadKey),
        );
      } on EHParseException catch (e) {
        log.download('Parse image url error, reason: ${e.message.tr}');

        /// 站点级（配额用尽等）才允许暂停整个队列；单张图解析失败只重试这一张。
        if (e.shouldPauseAllDownloadTasks) {
          snack('error'.tr, e.message.tr, isShort: true);
          _scheduleQueueResumeAfterPause(e.message);
          pauseAllDownloadGallery(reason: 'parse image url: site-wide block');
          return;
        }

        /// 解析到坏页面就清掉缓存，否则重试还会命中同一份坏页面。
        ehRequest.removeCacheByUrl(galleryDownloadInfo.imageHrefs[serialNo]!.replacedMPVHref(serialNo + 1));

        return _retryImageAfterFailure(gallery, serialNo, 'parse image url: ${e.message.tr}');
      } on EHSiteException catch (e) {
        log.download('Parse image url error, reason: ${e.message.tr}');

        /// 镜像图页超时（`所有已启用镜像站均不可用（… 0:00:06 …）`）就是这条路径：
        /// `shouldPauseAllDownloadTasks == false`，只重试这一张，绝不把整本停下。
        if (e.shouldPauseAllDownloadTasks) {
          snack('error'.tr, e.message.tr, isShort: true);
          _scheduleQueueResumeAfterPause(e.message);
          pauseAllDownloadGallery(reason: 'parse image url: site-wide block');
          return;
        }

        return _retryImageAfterFailure(gallery, serialNo, 'parse image url: ${e.message.tr}');
      }

      /// F128：落库保留图页解析出的原始图片地址，不再把单点镜像代理写死进 DB。
      /// 下载阶段由 [_downloadBytesWithMirrorFallback] / [_downloadToFileWithMirrorFallback]
      /// 生成「原始直链优先、镜像代理回退」的候选列表；旧库里的代理 URL 也会先反解。
      image.path = _computeImageDownloadRelativePath(gallery.title, gallery.gid, image.url, serialNo);
      image.downloadStatus = DownloadStatus.downloading;

      await _saveNewImageInfoInDatabase(image, serialNo, gallery.gid);

      galleryDownloadInfo.images[serialNo] = image;

      log.download('Parse image url success, index: $serialNo, url: ${image.url}');

      /// Next step: download image directly in the same executor slot
      await _downloadImageTask(gallery, serialNo)();
    };
  }

  AsyncTask<void> _downloadImageTask(GalleryDownloadedData gallery, int serialNo) {
    return () async {
      if (_taskHasBeenPausedOrRemoved(gallery)) {
        return;
      }

      GalleryDownloadInfo galleryDownloadInfo = galleryDownloadInfos[gallery.gid]!;
      GalleryImage? image = galleryDownloadInfo.images[serialNo];
      if (image == null) {
        // 这个槽位已被 _reParseImageUrlAndDownload 清空，并且那边已经重新排队了
        // _parseImageUrlTask / _parseImageHrefTask。当前这个是旧的下载任务副本，
        // 直接退出即可；否则 images[serialNo]! 空指针会让整个 executor 任务抛异常，
        // 那张图既下不下来、也不会被重新排队，正是落盘数掉档的原因之一。
        return;
      }

      _updateImageStatus(gallery, image, serialNo, DownloadStatus.downloading);

      /// 云端直存：图片字节直接写入本机已挂载的 Google Drive 盘（G:）。
      if (googleDriveSetting.enableDirectCloudDownload.value) {
        return _downloadCloudDirectImageTask(gallery, serialNo, image, galleryDownloadInfo);
      }

      /// If this is a update from old gallery, try to copy from existing old image first
      if (gallery.oldVersionGalleryUrl != null) {
        await _tryCopyImageInfoFromImage(gallery.oldVersionGalleryUrl!, gallery, serialNo);

        if (image.downloadStatus == DownloadStatus.downloaded) {
          return;
        }
      }

      String path = _computeImageDownloadAbsolutePath(gallery.title, gallery.gid, image.url, serialNo);

      await _tryLoadFromCacheInsteadDownload(gallery, image, serialNo, path);
      if (image.downloadStatus == DownloadStatus.downloaded) {
        return;
      }

      Response response;
      try {
        response = await _downloadToFileWithMirrorFallback(
          gallery,
          image,
          serialNo,
          galleryDownloadInfo,
          path,
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) {
          return;
        }

        log.download(
            'Download ${gallery.title} image: $serialNo failed, try re-parse. Reason: ${e.errorMsg}. Url:${image.url}');
        return _reParseImageUrlAndDownload(gallery, serialNo);
      } on EHSiteException catch (e) {
        log.download('Download Error, reason: ${e.message}');

        /// 站点级（配额 / 封禁）暂停整队；单张图下载失败只重试这一张。
        if (e.shouldPauseAllDownloadTasks) {
          snack('error'.tr, e.message, isShort: true);
          _scheduleQueueResumeAfterPause(e.message);
          pauseAllDownloadGallery(reason: 'download image: site-wide block');
          return;
        }

        return _retryImageAfterFailure(gallery, serialNo, 'download image: ${e.message}');
      } catch (e, s) {
        if (e is CancelException) {
          return;
        }
        // F127: 任何未包装异常（原始 HttpException/SocketException 等）都不能逃出
        // executor，否则图片状态悬挂、画廊再也不推进。
        log.download(
            'Download ${gallery.title} image: $serialNo failed unexpectedly, try re-parse. Reason: $e. Url:${image.url}');
        log.debug(s);
        return _reParseImageUrlAndDownload(gallery, serialNo);
      }

      /// what we downloaded is not an valid image
      if (!response.isRedirect &&
          (response.headers[Headers.contentTypeHeader]?.contains("text/html; charset=UTF-8") ?? false)) {
        String data = io.File(path).readAsStringSync();

        EHImageException? exception = imageData2Exception(data);
        log.error('Download ${gallery.title} image: $serialNo failed: $exception');

        if (exception != null) {
          if (exception.operation == EHImageExceptionAfterOperation.pause) {
            snack('error'.tr, exception.message, isShort: true);
            _scheduleQueueResumeAfterPause(exception.message);
            return pauseDownloadGallery(gallery, reason: 'image page site message: ${exception.message}');
          } else if (exception.operation == EHImageExceptionAfterOperation.pauseAll) {
            snack('error'.tr, exception.message, isShort: true);
            _scheduleQueueResumeAfterPause(exception.message);
            return pauseAllDownloadGallery(reason: 'image page site message: ${exception.message}');
          } else if (exception.operation == EHImageExceptionAfterOperation.reParse) {
            return _reParseImageUrlAndDownload(gallery, serialNo);
          } else if (exception.operation == EHImageExceptionAfterOperation.switchNode) {
            return _switchNodeAndRetryImage(gallery, serialNo, data);
          }
        } else {
          /// 认不出来的 HTML（镜像 5xx 错误页、Cloudflare 页）只说明**这一张**没拿到图，
          /// 不能据此停掉整本：只重试这张，重试用尽就标失败继续。
          return _retryImageAfterFailure(gallery, serialNo, 'unrecognized image body');
        }
      }

      log.download('Download ${gallery.title} image: $serialNo success');
      _imageReParseCounts.remove('${gallery.gid}:$serialNo');
      _imageNodeSwitchCounts.remove('${gallery.gid}:$serialNo');
      _failedImageKeys.remove('${gallery.gid}:$serialNo');

      await _updateImageStatus(gallery, image, serialNo, DownloadStatus.downloaded);

      await _updateProgressAfterImageDownloaded(gallery, serialNo);
    };
  }

  /// F127/F130: 云端直存取字节：镜像图片代理（直连出口）优先，原始直链作为回退。
  ///
  /// 历史库中图片 URL 已改写成单点 `proxy.4545810.xyz`，候选列表会先反解出
  /// 原始 H@H 链接；单候选失败不会丢掉整张图，而是切到下一个候选。
  Future<Uint8List> _downloadBytesWithMirrorFallback(
    GalleryDownloadedData gallery,
    GalleryImage image,
    int serialNo,
    GalleryDownloadInfo info,
  ) async {
    final List<String> candidates = mirrorDownloadService.imageDownloadCandidateUrls(
      gallery.gid,
      image.url,
      allowProxy: mirrorDownloadSetting.enableMirrorDownload.isTrue,
    );
    final List<String> urls = candidates.isEmpty ? <String>[image.url] : candidates;
    Object? lastError;
    StackTrace? lastStack;
    for (int i = 0; i < urls.length; i++) {
      final String url = urls[i];
      try {
        final Uint8List bytes = await retry(
          () => ehRequest.downloadBytes(
            url: url,
            receiveTimeout: 3 * 60 * 1000,
            cancelToken: info.cancelToken,
            onReceiveProgress: (int count, int total) =>
                info.speedComputer.updateProgress(count, total, serialNo),
          ),
          maxAttempts: _maxRetryTimes,
          retryIf: (e) =>
              e is DioException &&
              e.type != DioExceptionType.cancel &&
              (e.response == null || e.response!.statusCode != 403) &&
              info.speedComputer.getImageDownloadedBytes(serialNo) > 0,
          onRetry: (e) {
            log.download(
                'Download ${gallery.title} image: $serialNo failed, retry. Reason: ${(e as DioException).errorMsg}. Url:$url');
            info.speedComputer.resetProgress(serialNo);
          },
        );
        if (i > 0) {
          log.download(
              'Download ${gallery.title} image: $serialNo succeeded via fallback candidate ${i + 1}/${urls.length}: $url');
        }
        return bytes;
      } on DioException catch (e, s) {
        if (e.type == DioExceptionType.cancel) {
          rethrow;
        }
        lastError = e;
        lastStack = s;
        if (i < urls.length - 1) {
          log.download(
              'Download ${gallery.title} image: $serialNo candidate failed, try next (${i + 2}/${urls.length}). Reason: ${e.errorMsg}. Url:$url');
          info.speedComputer.resetProgress(serialNo);
          continue;
        }
        rethrow;
      } catch (e, s) {
        if (e is CancelException) {
          rethrow;
        }
        lastError = e;
        lastStack = s;
        if (i < urls.length - 1) {
          log.download(
              'Download ${gallery.title} image: $serialNo candidate failed unexpectedly, try next (${i + 2}/${urls.length}). Reason: $e. Url:$url');
          info.speedComputer.resetProgress(serialNo);
          continue;
        }
        rethrow;
      }
    }
    Error.throwWithStackTrace(lastError ?? StateError('no download candidate'), lastStack ?? StackTrace.current);
  }

  /// F127/F130: 本地模式下载到文件：同一份候选列表，候选失败自动切换。
  Future<Response> _downloadToFileWithMirrorFallback(
    GalleryDownloadedData gallery,
    GalleryImage image,
    int serialNo,
    GalleryDownloadInfo info,
    String path,
  ) async {
    final List<String> candidates = mirrorDownloadService.imageDownloadCandidateUrls(
      gallery.gid,
      image.url,
      allowProxy: mirrorDownloadSetting.enableMirrorDownload.isTrue,
    );
    final List<String> urls = candidates.isEmpty ? <String>[image.url] : candidates;
    Object? lastError;
    StackTrace? lastStack;
    for (int i = 0; i < urls.length; i++) {
      final String url = urls[i];
      try {
        final Response response = await retry(
          () => ehRequest.download(
            url: url,
            path: path,
            receiveTimeout: 3 * 60 * 1000,
            cancelToken: info.cancelToken,
            onReceiveProgress: (int count, int total) =>
                info.speedComputer.updateProgress(count, total, serialNo),
          ),
          maxAttempts: _maxRetryTimes,
          retryIf: (e) =>
              e is DioException &&
              e.type != DioExceptionType.cancel &&
              (e.response == null || e.response!.statusCode != 403) &&
              info.speedComputer.getImageDownloadedBytes(serialNo) > 0,
          onRetry: (e) {
            log.download(
                'Download ${gallery.title} image: $serialNo failed, retry. Reason: ${(e as DioException).errorMsg}. Url:$url');
            info.speedComputer.resetProgress(serialNo);
          },
        );
        if (i > 0) {
          log.download(
              'Download ${gallery.title} image: $serialNo succeeded via fallback candidate ${i + 1}/${urls.length}: $url');
        }
        return response;
      } on DioException catch (e, s) {
        if (e.type == DioExceptionType.cancel) {
          rethrow;
        }
        lastError = e;
        lastStack = s;
        if (i < urls.length - 1) {
          log.download(
              'Download ${gallery.title} image: $serialNo candidate failed, try next (${i + 2}/${urls.length}). Reason: ${e.errorMsg}. Url:$url');
          info.speedComputer.resetProgress(serialNo);
          continue;
        }
        rethrow;
      } catch (e, s) {
        if (e is CancelException) {
          rethrow;
        }
        lastError = e;
        lastStack = s;
        if (i < urls.length - 1) {
          log.download(
              'Download ${gallery.title} image: $serialNo candidate failed unexpectedly, try next (${i + 2}/${urls.length}). Reason: $e. Url:$url');
          info.speedComputer.resetProgress(serialNo);
          continue;
        }
        rethrow;
      }
    }
    Error.throwWithStackTrace(lastError ?? StateError('no download candidate'), lastStack ?? StackTrace.current);
  }

  /// 云端直存：从网络取图片字节后直接上传 Google Drive，全程不在本地写图片文件。
  Future<void> _downloadCloudDirectImageTask(
    GalleryDownloadedData gallery,
    int serialNo,
    GalleryImage image,
    GalleryDownloadInfo galleryDownloadInfo,
  ) async {
    final String localPath = _computeImageDownloadAbsolutePath(gallery.title, gallery.gid, image.url, serialNo);
    final String fileName = path.basename(localPath);

    Uint8List bytes;
    try {
      bytes = await _downloadBytesWithMirrorFallback(
        gallery,
        image,
        serialNo,
        galleryDownloadInfo,
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        return;
      }
      log.download(
          'Download ${gallery.title} image: $serialNo failed, try re-parse. Reason: ${e.errorMsg}. Url:${image.url}');
      return _reParseImageUrlAndDownload(gallery, serialNo);
    } on EHSiteException catch (e) {
      log.download('Download Error, reason: ${e.message}');
      if (e.shouldPauseAllDownloadTasks) {
        snack('error'.tr, e.message, isShort: true);
        _scheduleQueueResumeAfterPause(e.message);
        pauseAllDownloadGallery(reason: 'download image: site-wide block');
        return;
      }
      return _retryImageAfterFailure(gallery, serialNo, 'download image: ${e.message}');
    } catch (e, s) {
      if (e is CancelException) {
        return;
      }
      // F127: 原始 HttpException/SocketException 等统一转补漏，不允许逃出 executor。
      log.download(
          'Download ${gallery.title} image: $serialNo failed unexpectedly, try re-parse. Reason: $e. Url:${image.url}');
      log.debug(s);
      return _reParseImageUrlAndDownload(gallery, serialNo);
    }

    // 站点报错/镜像错误页检测（原本读本地文件，这里直接按内存字节判断）。
    final String bodyText = _looksLikeHtmlBytes(bytes) ? utf8.decode(bytes, allowMalformed: true) : '';
    if (bodyText.isNotEmpty) {
      EHImageException? exception = imageData2Exception(bodyText);
      log.error('Download ${gallery.title} image: $serialNo failed: $exception');
      if (exception != null) {
        if (exception.operation == EHImageExceptionAfterOperation.pause) {
          snack('error'.tr, exception.message, isShort: true);
          _scheduleQueueResumeAfterPause(exception.message);
          return pauseDownloadGallery(gallery, reason: 'image page site message: ${exception.message}');
        } else if (exception.operation == EHImageExceptionAfterOperation.pauseAll) {
          snack('error'.tr, exception.message, isShort: true);
          _scheduleQueueResumeAfterPause(exception.message);
          return pauseAllDownloadGallery(reason: 'image page site message: ${exception.message}');
        } else if (exception.operation == EHImageExceptionAfterOperation.reParse) {
          return _reParseImageUrlAndDownload(gallery, serialNo);
        } else if (exception.operation == EHImageExceptionAfterOperation.switchNode) {
          return _switchNodeAndRetryImage(gallery, serialNo, bodyText);
        }
      }
      return _retryImageAfterFailure(gallery, serialNo, 'unrecognized image body');
    }

    String targetPath;
    try {
      targetPath = await retry(
        () => googleDriveUploadService.writeMountedImage(
          gid: gallery.gid,
          title: gallery.title,
          fileName: fileName,
          bytes: bytes,
        ),
        maxAttempts: 3,
        retryIf: (e) => e is! DioException || e.type != DioExceptionType.cancel,
        onRetry: (e) =>
            log.download('Write ${gallery.title} image: $serialNo to mounted drive failed, retry. Reason: $e'),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        return;
      }
      return _retryImageAfterFailure(gallery, serialNo, 'write to mounted drive: $e');
    } catch (e) {
      return _retryImageAfterFailure(gallery, serialNo, 'write to mounted drive: $e');
    }

    await _updateCloudImagePathAndStatus(gallery, image, serialNo, targetPath);

    log.download(
        'Download ${gallery.title} image: $serialNo directly to mounted drive success (${bytes.length} bytes) -> $targetPath');
    _imageReParseCounts.remove('${gallery.gid}:$serialNo');
    _imageNodeSwitchCounts.remove('${gallery.gid}:$serialNo');
    _failedImageKeys.remove('${gallery.gid}:$serialNo');

    await _updateProgressAfterImageDownloaded(gallery, serialNo);
  }

  bool _looksLikeHtmlBytes(Uint8List bytes) {
    if (bytes.isEmpty) {
      return false;
    }
    final String head = utf8
        .decode(bytes.sublist(0, bytes.length < 64 ? bytes.length : 64), allowMalformed: true)
        .trimLeft()
        .toLowerCase();
    return head.startsWith('<!doctype html') ||
        head.startsWith('<html') ||
        head.startsWith('<head') ||
        head.startsWith('<body');
  }

  Future<void> _updateCloudImagePathAndStatus(
    GalleryDownloadedData gallery,
    GalleryImage image,
    int serialNo,
    String cloudPath,
  ) async {
    await _updateImageInDatabase(
      ImageCompanion(
        gid: Value(gallery.gid),
        serialNo: Value(serialNo),
        path: Value(cloudPath),
        downloadStatusIndex: Value(DownloadStatus.downloaded.index),
      ),
    );
    image.path = cloudPath;
    image.downloadStatus = DownloadStatus.downloaded;
    update([
      '$downloadImageId::${gallery.gid}::$serialNo',
      '$downloadImageUrlId::${gallery.gid}::$serialNo',
      '$galleryDownloadProgressId::${gallery.gid}'
    ]);
    _saveGalleryMetadataInDisk(gallery);
  }

  /// 站点原文是否是「按出口 IP 限流」。
  ///
  /// 只认这一种。GP 不足、配额用尽、H@H 节点故障都不是换节点能解决的，
  /// 它们继续走原来的暂停 / 重解析分支。
  static bool _isIpLimitText(String text) {
    return text.contains('This IP address has been temporarily banned') ||
        text.contains('temporarily banned due to an excessive request rate');
  }

  /// 图片被站点按出口 IP 限流 → 换一个没被冷却的节点，再重试这一张。
  ///
  /// 之前的链路：`imageData2Exception` 里没有 "temporarily banned" 这一条，
  /// 响应落到兜底分支变成 `operation: pause`，于是「一张图撞上限流」直接把
  /// 整个画廊暂停。程序自建的 jhentai 组里有 21 个节点，一个都没用上 ——
  /// 队列每 15 分钟补位一次、挑回同一张画廊、同一个节点、再被限流一次，
  /// 界面上就是永久 0 B/s。
  ///
  /// 这里必须 `await` 切换：`autoSwitchProxyNode` 是 fire-and-forget，
  /// 不等它切完就重试，请求还会落在同一个被限流的节点上。
  Future<void> _switchNodeAndRetryImage(
    GalleryDownloadedData gallery,
    int serialNo,
    String body, {
    String? originNode,
    int? originPort,
    String? originExitIp,
  }) async {
    final String key = '${gallery.gid}:$serialNo';
    final int attempts = (_imageNodeSwitchCounts[key] ?? 0) + 1;
    _imageNodeSwitchCounts[key] = attempts;

    // 站点原文里有剩余时间（"The ban expires in 54 minutes and 24 seconds"），
    // 按它冷却发出该请求的真实出口；解析不出来退回默认值。
    final Duration cooldown = parseEhLimitCooldown(body) ?? defaultLimitCooldown;

    if (attempts > _maxImageNodeSwitches) {
      // 24 次换节点全都又撞上限流：这一轮所有出口都没额度了，不是这张图坏了。
      // 不要把图标记成永久失败（那要手动刷新才能救），交给队列按冷却时间回来再试。
      _imageNodeSwitchCounts.remove(key);
      log.warning(
        'All $_maxImageNodeSwitches node switches hit IP limit for image $serialNo of ${gallery.gid}, '
        'defer queue for ${cooldown.inMinutes}min',
      );
      _scheduleQueueResumeAfterPause('ban expires in ${cooldown.inMinutes} minutes');
      return pauseDownloadGallery(gallery, reason: 'IP limit: all $_maxImageNodeSwitches node switches exhausted');
    }

    log.info(
      'Image $serialNo of ${gallery.gid} hit IP limit (origin=${originNode ?? 'unknown'}:${originPort ?? '-'}), '
      'switch node (attempt $attempts/$_maxImageNodeSwitches, cooldown=${cooldown.inSeconds}s)',
    );

    final bool switched = await clashBridgeService.forceSwitchNode(
      cooldown: cooldown,
      originNode: originNode,
      originPort: originPort,
      originExitIp: originExitIp,
      punishActiveWhenOriginUnknown: false,
    );
    if (!switched) {
      // 一个可用节点都挑不出来：只可能是所有出口都在缓冲或 error。
      // 按最早恢复的节点时间等待，并在前端显示实际节点状态。
      _imageNodeSwitchCounts.remove(key);
      final Duration? earliest = clashBridgeService.earliestCooldownRemaining();
      final Duration wait =
          (earliest == null || earliest < const Duration(minutes: 1)) ? const Duration(minutes: 1) : earliest;
      final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(body);
      snack(
        'error'.tr,
        // Android 等没有本机代理池的平台不能声称「所有代理节点均不可用」：
        // 这里只是当前网络出口被站点限流，按恢复时间暂停后可自动重试。
        (ClashBridgeService.isProxyPoolSupported ? '所有代理节点均不可用，已按最早恢复时间暂停下载' : '当前网络出口被站点限流，已暂停下载并按恢复时间自动重试') +
            clashDiag,
        isShort: false,
      );
      log.warning(
        'No available node to switch for image $serialNo of ${gallery.gid}, '
        'defer queue ${wait.inSeconds}s (earliest node cooldown)',
      );
      _scheduleQueueResumeAfterPause('ban expires in ${wait.inMinutes} minutes');
      return pauseDownloadGallery(gallery, reason: 'IP limit: no available proxy node');
    }

    if (_taskHasBeenPausedOrRemoved(gallery)) {
      return;
    }

    // 换节点不是这张图坏了，清掉「重新解析」配额，交给换节点计数管上限。
    _imageReParseCounts.remove(key);
    return _reParseImageUrlAndDownload(gallery, serialNo);
  }

  /// the image's url may be invalid, try re-parse and then download
  Future<void> _reParseImageUrlAndDownload(
    GalleryDownloadedData gallery,
    int serialNo, {
    bool bypassBudget = false,
  }) async {
    if (_taskHasBeenPausedOrRemoved(gallery)) {
      return;
    }

    if (!bypassBudget && !_allowImageReParse(gallery, serialNo)) {
      return;
    }

    GalleryDownloadInfo galleryDownloadInfo = galleryDownloadInfos[gallery.gid]!;

    String? reloadKey = galleryDownloadInfo.images[serialNo]?.reloadKey;
    log.download('Re-parse image $serialNo of ${gallery.gid} with reloadKey=${reloadKey ?? "-"}');
    galleryDownloadInfo.images[serialNo] = null;
    await GalleryImageDao.deleteImage(gallery.gid, serialNo);

    /// has parsed href => parse url
    if (galleryDownloadInfo.imageHrefs[serialNo] != null) {
      return _submitTask(
        gid: gallery.gid,
        priority: _computeImageTaskPriority(gallery, serialNo),
        task: _parseImageUrlTask(gallery, serialNo, reParse: true, reloadKey: reloadKey),
      );
    }

    /// has not parsed href => parse href
    return _submitTask(
      gid: gallery.gid,
      priority: _computeImageTaskPriority(gallery, serialNo),
      task: _parseImageHrefTask(gallery, serialNo),
    );
  }

  Future<void> _tryCopyImageInfoFromHref(
      String oldVersionGalleryUrl, GalleryDownloadedData newGallery, int newImageSerialNo) async {
    GalleryDownloadedData? oldGallery = galleries.firstWhereOrNull((e) => e.galleryUrl == oldVersionGalleryUrl);
    if (oldGallery == null) {
      return;
    }

    await ensureGalleryImagesLoaded(oldGallery.gid);

    String? newImageHash = galleryDownloadInfos[newGallery.gid]!.imageHrefs[newImageSerialNo]!.originImageHash;
    if (newImageHash == null) {
      return;
    }

    int? oldImageSerialNo =
        galleryDownloadInfos[oldGallery.gid]?.images.firstIndexWhereOrNull((e) => e?.imageHash == newImageHash);
    if (oldImageSerialNo == null) {
      return;
    }

    GalleryImage oldImage = galleryDownloadInfos[oldGallery.gid]!.images[oldImageSerialNo]!;
    GalleryImage newImage = oldImage.copyWith(
      path: _computeImageDownloadRelativePath(newGallery.title, newGallery.gid, oldImage.url, newImageSerialNo),
      downloadStatus: DownloadStatus.downloading,
    );

    await _saveNewImageInfoInDatabase(newImage, newImageSerialNo, newGallery.gid);
    galleryDownloadInfos[newGallery.gid]!.images[newImageSerialNo] = newImage;

    await _copyImageInfo(oldImage, newGallery, newImageSerialNo);
    await superResolutionService.copyImageInfo(oldGallery, newGallery, oldImageSerialNo, newImageSerialNo);
  }

  /// If two images' [imageHash] is equal, they are the same image.
  Future<void> _tryCopyImageInfoFromImage(
      String oldVersionGalleryUrl, GalleryDownloadedData newGallery, int newImageSerialNo) async {
    GalleryDownloadedData? oldGallery = galleries.firstWhereOrNull((e) => e.galleryUrl == oldVersionGalleryUrl);
    if (oldGallery == null) {
      return;
    }

    await ensureGalleryImagesLoaded(oldGallery.gid);

    String newImageHash = galleryDownloadInfos[newGallery.gid]!.images[newImageSerialNo]!.imageHash!;
    int? oldImageSerialNo =
        galleryDownloadInfos[oldGallery.gid]?.images.firstIndexWhereOrNull((e) => e?.imageHash == newImageHash);
    if (oldImageSerialNo == null) {
      return;
    }

    GalleryImage oldImage = galleryDownloadInfos[oldGallery.gid]!.images[oldImageSerialNo]!;

    await _copyImageInfo(oldImage, newGallery, newImageSerialNo);
    await superResolutionService.copyImageInfo(oldGallery, newGallery, oldImageSerialNo, newImageSerialNo);
  }

  Future<void> _tryCopyImageInfosFromImageHashes(GalleryDownloadedData newGallery, List<String> imageHashes) async {
    GalleryDownloadedData? oldGallery =
        galleries.firstWhereOrNull((e) => e.galleryUrl == newGallery.oldVersionGalleryUrl);
    if (oldGallery == null) {
      return;
    }

    for (int serialNo = 0; serialNo < newGallery.pageCount; serialNo++) {
      if (_taskHasBeenPausedOrRemoved(newGallery)) {
        break;
      }

      GalleryDownloadInfo newGalleryDownloadInfo = galleryDownloadInfos[newGallery.gid]!;
      if (newGalleryDownloadInfo.images[serialNo]?.downloadStatus == DownloadStatus.downloaded) {
        continue;
      }

      int? oldImageSerialNo = galleryDownloadInfos[oldGallery.gid]
          ?.images
          .firstIndexWhereOrNull((e) => e?.imageHash == imageHashes[serialNo]);
      if (oldImageSerialNo == null) {
        continue;
      }

      GalleryImage oldImage = galleryDownloadInfos[oldGallery.gid]!.images[oldImageSerialNo]!;

      GalleryImage newImage = oldImage.copyWith(
        path: _computeImageDownloadRelativePath(newGallery.title, newGallery.gid, oldImage.url, serialNo),
        downloadStatus: DownloadStatus.downloaded,
      );

      log.download('Copy old image, new serialNo: $serialNo');
      io.File oldFile = io.File(path.join(pathService.getVisibleDir().path, oldImage.path!));
      await oldFile.copy(path.join(pathService.getVisibleDir().path, newImage.path!));

      if (newGalleryDownloadInfo.images[serialNo] == null) {
        await _saveNewImageInfoInDatabase(newImage, serialNo, newGallery.gid);
        newGalleryDownloadInfo.images[serialNo] = newImage;
      } else {
        await _updateImageStatus(newGallery, newImage, serialNo, DownloadStatus.downloaded);
      }

      await _updateProgressAfterImageDownloaded(newGallery, serialNo);

      await superResolutionService.copyImageInfo(oldGallery, newGallery, oldImageSerialNo, serialNo);
    }

    _saveGalleryMetadataInDisk(newGallery);
  }

  Future<void> _copyImageInfo(GalleryImage oldImage, GalleryDownloadedData newGallery, int newImageSerialNo) async {
    log.download('Copy old image, new serialNo: $newImageSerialNo');

    GalleryImage newImage = galleryDownloadInfos[newGallery.gid]!.images[newImageSerialNo]!;

    io.File oldFile = io.File(path.join(pathService.getVisibleDir().path, oldImage.path!));
    await oldFile.copy(path.join(pathService.getVisibleDir().path, newImage.path!));

    await _updateImageStatus(newGallery, newImage, newImageSerialNo, DownloadStatus.downloaded);

    await _updateProgressAfterImageDownloaded(newGallery, newImageSerialNo);
  }

  Future<void> _tryLoadFromCacheInsteadDownload(
      GalleryDownloadedData gallery, GalleryImage image, int serialNo, String path) async {
    io.File? cachedImageFile = await getCachedImageFile(image.url);
    if (cachedImageFile != null && await cachedImageFile.exists()) {
      log.debug('download image from cache, gallery: ${gallery.gid}, serialNo:$serialNo');
      await cachedImageFile.copy(path);
      await _updateImageStatus(gallery, image, serialNo, DownloadStatus.downloaded);
      await _updateProgressAfterImageDownloaded(gallery, serialNo);
    }
  }

  Future<void> _updateProgressAfterImageDownloaded(GalleryDownloadedData gallery, int serialNo) async {
    if (_taskHasBeenRemoved(gallery)) {
      return;
    }

    GalleryDownloadProgress downloadProgress = galleryDownloadInfos[gallery.gid]!.downloadProgress;
    if (serialNo < 0 || serialNo >= downloadProgress.hasDownloaded.length) {
      return;
    }
    if (DownloadCompletionTracker.markSerialDownloaded(downloadProgress.hasDownloaded, serialNo)) {
      downloadProgress.curCount++;
    }

    final bool allImagesDownloaded = DownloadCompletionTracker.isComplete(
      curCount: downloadProgress.curCount,
      totalCount: downloadProgress.totalCount,
      hasDownloaded: downloadProgress.hasDownloaded,
    );
    if (downloadProgress.downloadStatus != DownloadStatus.downloaded && allImagesDownloaded) {
      downloadProgress.downloadStatus = DownloadStatus.downloaded;
      await _updateGalleryDownloadStatus(gallery, DownloadStatus.downloaded);
      galleryDownloadInfos[gallery.gid]!.speedComputer.dispose();
      update(['$galleryDownloadSuccessId::${gallery.gid}']);
    }

    update(['$galleryDownloadProgressId::${gallery.gid}']);

    /// 这张图下完：本画廊当前阶段可能已处理完，通知阶段机推进。
    _schedulePhaseAdvance(gallery.gid);
  }

  // ALL

  Future<void> _instantiateFromDB() async {
    allGroups = (await GalleryGroupDao.selectGalleryGroups()).map((e) => e.groupName).toList();
    log.debug('init Gallery groups: $allGroups');

    /// Get download info from database
    final Stopwatch galleryWatch = Stopwatch()..start();
    List<GalleryDownloadedData> galleries = await GalleryDao.selectGalleries();
    final int galleryQueryMs = galleryWatch.elapsedMilliseconds;

    /// 启动纠偏：status=4 的画廊必须页数齐全且每页 downloaded。
    /// 历史脏数据若不先降级，会被下面的 completed 分支直接补满进度并显示 100%。
    final Stopwatch consistencyWatch = Stopwatch()..start();
    final Set<int> inconsistentCompletedGids = await GalleryImageDao.selectInconsistentCompletedGalleryGids();
    int reconciledCompleted = 0;
    if (inconsistentCompletedGids.isNotEmpty) {
      final Map<int, GalleryDownloadedData> byGid = {
        for (final GalleryDownloadedData gallery in galleries) gallery.gid: gallery
      };
      for (final int gid in inconsistentCompletedGids) {
        final GalleryDownloadedData? gallery = byGid[gid];
        if (gallery == null || gallery.downloadStatusIndex != DownloadStatus.downloaded.index) {
          continue;
        }
        await GalleryDao.updateGallery(
          GalleryDownloadedCompanion(
            gid: Value(gid),
            downloadStatusIndex: Value(DownloadStatus.paused.index),
          ),
          fromStatusIndex: DownloadStatus.downloaded.index,
        );
        byGid[gid] = gallery.copyWith(downloadStatusIndex: DownloadStatus.paused.index);
        reconciledCompleted++;
      }
      galleries = galleries.map((GalleryDownloadedData gallery) => byGid[gallery.gid] ?? gallery).toList();
      log.warning(
        'Reconciled $reconciledCompleted completed gallery status(es) with incomplete image rows: '
        '${inconsistentCompletedGids.join(',')} (query ${consistencyWatch.elapsedMilliseconds}ms)',
      );
    }

    _bulkInstantiating = true;
    final Stopwatch instantiateWatch = Stopwatch()..start();
    int loadedImageRows = 0;
    int coverRows = 0;
    final Set<int> completedGids = <int>{};
    try {
      /// 先把每个画廊的壳建起来（每个壳按页数预分配图片槽位）。
      int shellCount = 0;
      for (GalleryDownloadedData gallery in galleries) {
        _initGalleryInfoInMemory(gallery, sort: false);
        if (++shellCount % 128 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }
      final int shellsMs = instantiateWatch.elapsedMilliseconds;

      /// 已完成的画廊不需要把整本图片装进内存：阅读、详情、缩略图、超分
      /// 真正打开时会走 [ensureGalleryImagesLoaded] 按需加载。这里只给它们
      /// 补第 0 张封面行，下载页网格/列表因此能立刻显示封面。
      final List<int> incompleteGids = <int>[];
      for (GalleryDownloadedData gallery in galleries) {
        GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
        if (info == null) {
          continue;
        }
        if (gallery.downloadStatusIndex == DownloadStatus.downloaded.index) {
          completedGids.add(gallery.gid);
          info.downloadProgress.curCount = gallery.pageCount;
          info.downloadProgress.hasDownloaded.fillRange(0, info.downloadProgress.hasDownloaded.length, true);
        } else {
          incompleteGids.add(gallery.gid);
        }
      }

      /// 封面行：一次 `serial_no = 0` 的索引查询，代替整库扫盘。
      await Future<void>.delayed(Duration.zero);
      final Map<int, GalleryImage> covers = await GalleryImageDao.selectCoverImages();
      coverRows = covers.length;
      covers.forEach((int gid, GalleryImage cover) {
        GalleryDownloadInfo? info = galleryDownloadInfos[gid];
        if (info == null || info.images.isEmpty) {
          return;
        }
        info.images[0] = cover;
        if (cover.downloadStatus == DownloadStatus.downloaded) {
          info.downloadProgress.hasDownloaded[0] = true;
        }
      });
      final int coversMs = instantiateWatch.elapsedMilliseconds;

      /// 未完成的画廊（暂停/下载中/失败）才把整本图片明细装进内存，
      /// 它们要参与续传、补漏和完成判定。库里这部分约 2.5 万行，不再是 26 万行。
      if (incompleteGids.isNotEmpty) {
        await Future<void>.delayed(Duration.zero);
        final List<ImageData> rows = await GalleryImageDao.selectImagesByGalleryIds(incompleteGids);
        loadedImageRows = rows.length;
        int appliedRows = 0;
        for (ImageData image in rows) {
          GalleryDownloadInfo? info = galleryDownloadInfos[image.gid];
          if (info == null || image.serialNo >= info.images.length) {
            continue;
          }
          GalleryImage galleryImage = GalleryImage(
            url: image.url,
            path: image.path,
            imageHash: image.imageHash,
            downloadStatus: DownloadStatus.values[image.downloadStatusIndex],
          );
          info.images[image.serialNo] = galleryImage;
          if (galleryImage.downloadStatus == DownloadStatus.downloaded) {
            info.downloadProgress.curCount++;
            info.downloadProgress.hasDownloaded[image.serialNo] = true;
          }

          /// 暂停中的画廊可能根本没有第 0 张（用户从中间开始下），
          /// 用第一张已下载的图当封面，别让卡片空白。
          info.fallbackCover ??= image.serialNo == 0 ? null : galleryImage;
          if (++appliedRows % 2000 == 0) {
            await Future<void>.delayed(Duration.zero);
          }
        }
      }

      for (int gid in incompleteGids) {
        galleryDownloadInfos[gid]?.imagesLoaded = true;
      }

      log.info(
        'Startup: download galleries=${galleries.length} completed=${completedGids.length} '
        'incomplete=${incompleteGids.length} reconciled=$reconciledCompleted '
        'imageRows=$loadedImageRows covers=$coverRows '
        'dbQuery=${galleryQueryMs}ms shells=${shellsMs}ms coversAt=${coversMs}ms '
        'total=${instantiateWatch.elapsedMilliseconds}ms',
      );
    } finally {
      _bulkInstantiating = false;
    }

    // sort after instantiated
    _sortGallerys();
    update([galleryCountChangedId]);
  }

  /// 为「一张图都没下」的画廊补远程封面。
  ///
  /// 这类画廊本地没有 `image` 行，封面只能向站点的 `gdata` 要。请求在后台
  /// 分批跑（标题服务里有限速、失败冷却），拿到后写进 `gallery_covers.json`，
  /// 下载页卡片随即从灰底占位换成真封面；失败也不影响首屏。
  void _requestMissingCoversInBackground() {
    final List<({int gid, String token})> missing = <({int gid, String token})>[];
    for (final GalleryDownloadedData gallery in galleries) {
      final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
      if (info == null) {
        continue;
      }
      if (info.coverImage?.path != null) {
        continue;
      }
      missing.add((gid: gallery.gid, token: gallery.token));
      if (missing.length >= 50) {
        break;
      }
    }
    if (missing.isEmpty) {
      return;
    }
    galleryTitleService.requestBackfillForGids(missing);
  }

  /// Load the full image list of one gallery on demand.
  ///
  /// Completed galleries are no longer materialised at startup (their rows are
  /// 90% of the `image` table). Readers, details, thumbnails and
  /// super-resolution call this through [GalleryImagesRetainer] before doing
  /// synchronous [GalleryDownloadInfo.imageAtSync] reads.
  Future<bool> ensureGalleryImagesLoaded(int gid) async {
    final GalleryDownloadInfo? info = galleryDownloadInfos[gid];
    if (info == null) {
      return false;
    }
    if (info.imagesLoaded) {
      return true;
    }

    final Future<bool>? inFlight = _imageLoadFutures[gid];
    if (inFlight != null) {
      return inFlight;
    }

    final Future<bool> loadFuture = _loadGalleryImages(gid, info);
    _imageLoadFutures[gid] = loadFuture;
    try {
      return await loadFuture;
    } finally {
      _imageLoadFutures.remove(gid);
    }
  }

  final Map<int, Future<bool>> _imageLoadFutures = <int, Future<bool>>{};

  Future<bool> _loadGalleryImages(int gid, GalleryDownloadInfo info) async {
    try {
      final List<ImageData> rows = await GalleryImageDao.selectImagesByGalleryId(gid);
      int downloadedCount = 0;
      for (ImageData image in rows) {
        if (image.serialNo >= info.images.length) {
          continue;
        }
        GalleryImage galleryImage = GalleryImage(
          url: image.url,
          path: image.path,
          imageHash: image.imageHash,
          downloadStatus: DownloadStatus.values[image.downloadStatusIndex],
        );
        info.images[image.serialNo] = galleryImage;
        if (galleryImage.downloadStatus == DownloadStatus.downloaded) {
          downloadedCount++;
          info.downloadProgress.hasDownloaded[image.serialNo] = true;
        }
      }
      info.downloadProgress.curCount = downloadedCount;
      info.imagesLoaded = true;
      update(['$galleryDownloadProgressId::$gid', '$downloadImageId::$gid']);
      return true;
    } catch (e) {
      log.error('Load gallery images failed, gid=$gid', e);
      return false;
    }
  }

  Future<bool> _initGalleryInfo(GalleryDownloadedData gallery) async {
    if (!await _saveGalleryInfoAndGroupInDB(gallery)) {
      return false;
    }

    _initGalleryInfoInMemory(gallery);

    _saveGalleryMetadataInDisk(gallery);

    return true;
  }

  Future<void> _updateGalleryDownloadStatus(GalleryDownloadedData gallery, DownloadStatus downloadStatus) async {
    await _updateGalleryInDatabase(
      GalleryDownloadedCompanion(gid: Value(gallery.gid), downloadStatusIndex: Value(downloadStatus.index)),
    );

    galleries[galleries.indexWhere((e) => e.gid == gallery.gid)] =
        gallery.copyWith(downloadStatusIndex: downloadStatus.index);
    galleryDownloadInfos[gallery.gid]!.downloadProgress.downloadStatus = downloadStatus;

    _saveGalleryMetadataInDisk(gallery);

    /// 画廊下载完成后自动加入 Google Drive 上传队列（未开启自动上传或未登录时服务内部静默跳过）。
    if (downloadStatus == DownloadStatus.downloaded) {
      unawaited(_cleanupBtStagingAfterNormalDownload(gallery.gid));
      unawaited(googleDriveUploadService.enqueueGallery(gallery.gid));
    }
  }

  /// 回退普通下载后保留 BT 暂存目录以防误删已下好的种子文件；
  /// 等普通下载完成入库后再清掉该画廊的 bt_staging/<gid>。
  Future<void> _cleanupBtStagingAfterNormalDownload(int gid) async {
    try {
      final io.Directory dir = io.Directory(path.join(pathService.getVisibleDir().path, 'bt_staging', '$gid'));
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (e) {
      log.debug('cleanup bt staging failed for gallery $gid: $e');
    }
  }

  Future<bool> _updateImageStatus(
      GalleryDownloadedData gallery, GalleryImage image, int serialNo, DownloadStatus downloadStatus) async {
    if (!await _updateImageInDatabase(
      ImageCompanion(
          gid: Value(gallery.gid), serialNo: Value(serialNo), downloadStatusIndex: Value(downloadStatus.index)),
    )) {
      return false;
    }

    image.downloadStatus = downloadStatus;

    update(['$downloadImageId::${gallery.gid}::$serialNo', '$downloadImageUrlId::${gallery.gid}::$serialNo']);

    _saveGalleryMetadataInDisk(gallery);

    return true;
  }

  Future<bool> _addGroup(String group) async {
    if (!allGroups.contains(group)) {
      allGroups.add(group);
    }

    return (await GalleryGroupDao.insertGalleryGroup(GalleryGroupData(groupName: group, sortOrder: 0)) > 0);
  }

  Future<bool> _deleteGroup(String group) async {
    allGroups.remove(group);

    try {
      return (await GalleryGroupDao.deleteGalleryGroup(group) > 0);
    } on SqliteException catch (e) {
      log.info(e);
      return false;
    }
  }

  // MEMORY

  /// 批量建内存期间不逐个通知界面，否则两千多次 update() 会把重建排满主线程。
  bool _bulkInstantiating = false;

  void _initGalleryInfoInMemory(GalleryDownloadedData gallery, {List<GalleryImage?>? images, bool sort = true}) {
    _invalidateGroupCache();
    if (!allGroups.contains(gallery.groupName)) {
      allGroups.add(gallery.groupName);
    }
    galleries.add(gallery);
    galleryDownloadInfos[gallery.gid] = GalleryDownloadInfo(
      thumbnailsCountPerPage: SiteSetting.thumbnailsCountPerPage.value,
      tasks: [],
      cancelToken: CancelToken(),
      downloadProgress: GalleryDownloadProgress(
        curCount: images?.fold<int>(
                0, (total, image) => total + (image?.downloadStatus == DownloadStatus.downloaded ? 1 : 0)) ??
            0,
        totalCount: gallery.pageCount,
        downloadStatus: DownloadStatus.values[gallery.downloadStatusIndex],
        hasDownloaded: images?.map((image) => image?.downloadStatus == DownloadStatus.downloaded).toList() ??
            List.generate(gallery.pageCount, (_) => false),
      ),
      imageHrefs: List.generate(gallery.pageCount, (_) => null),
      images: images ?? List.generate(gallery.pageCount, (_) => null),
      speedComputer: GalleryDownloadSpeedComputer(
        gallery.pageCount,
        () {
          update(['$galleryDownloadSpeedComputerId::${gallery.gid}']);
          _scheduleSpeedSummaryUpdate();
        },
      ),
      priority: gallery.priority,
      sortOrder: gallery.sortOrder,
      group: gallery.groupName,
      imagesLoaded: images != null,
    );

    final GalleryDownloadInfo createdInfo = galleryDownloadInfos[gallery.gid]!;
    createdInfo.downloadPhase = _computeInitialPhase(createdInfo);

    if (sort) {
      _sortGallerys();
    }

    if (!_bulkInstantiating) {
      update([galleryCountChangedId, '$galleryDownloadProgressId::${gallery.gid}']);
    }
  }

  void _clearGalleryInfoInMemory(GalleryDownloadedData gallery) {
    _invalidateGroupCache();
    galleries.removeWhere((g) => g.gid == gallery.gid);
    GalleryDownloadInfo? galleryDownloadInfo = galleryDownloadInfos.remove(gallery.gid);
    galleryDownloadInfo?.speedComputer.dispose();

    update([galleryCountChangedId, '$galleryDownloadProgressId::${gallery.gid}']);
  }

  void _scheduleSpeedSummaryUpdate() {
    if (_speedSummaryCoalesceTimer?.isActive ?? false) {
      return;
    }
    _speedSummaryCoalesceTimer = Timer(const Duration(milliseconds: 250), () {
      update([downloadSpeedSummaryId]);
    });
  }

  // DB

  Future<bool> _saveGalleryInfoAndGroupInDB(GalleryDownloadedData gallery) async {
    return appDb.transaction(() async {
      await GalleryGroupDao.insertGalleryGroup(GalleryGroupData(groupName: gallery.groupName, sortOrder: 0));

      return await GalleryDao.insertGallery(
            GalleryDownloadedCompanion.insert(
              gid: Value(gallery.gid),
              token: gallery.token,
              title: gallery.title,
              category: gallery.category,
              pageCount: gallery.pageCount,
              galleryUrl: gallery.galleryUrl,
              oldVersionGalleryUrl: Value(gallery.oldVersionGalleryUrl),
              uploader: Value(gallery.uploader),
              publishTime: gallery.publishTime,
              downloadStatusIndex: gallery.downloadStatusIndex,
              insertTime: gallery.insertTime,
              downloadOriginalImage: Value(gallery.downloadOriginalImage),
              priority: gallery.priority,
              sortOrder: Value(gallery.sortOrder),
              groupName: gallery.groupName,
              tags: Value(gallery.tags),
              tagRefreshTime: Value(gallery.tagRefreshTime),
            ),
          ) >
          0;
    });
  }

  Future<bool> _saveNewImageInfoInDatabase(GalleryImage image, int serialNo, int gid) async {
    return await GalleryImageDao.insertImage(
          ImageData(
            gid: gid,
            serialNo: serialNo,
            url: image.url,
            path: image.path!,
            imageHash: image.imageHash ?? '',
            downloadStatusIndex: image.downloadStatus.index,
          ),
        ) >
        0;
  }

  Future<bool> _updateGalleryInDatabase(GalleryDownloadedCompanion gallery) async {
    return await GalleryDao.updateGallery(gallery) > 0;
  }

  Future<bool> _updateImageInDatabase(ImageCompanion image) async {
    return await GalleryImageDao.updateImage(image) > 0;
  }

  Future<void> _clearGalleryDownloadInfoInDatabase(int gid) {
    return appDb.transaction(() async {
      await GalleryImageDao.deleteImagesWithGid(gid);
      await GalleryDao.deleteGallery(gid);
    });
  }

  Future<bool> _restoreInfoInDatabase(GalleryDownloadedData gallery, List<GalleryImage?> images) async {
    if (gallery.downloadStatusIndex == DownloadStatus.downloading.index) {
      gallery = gallery.copyWith(downloadStatusIndex: DownloadStatus.paused.index);
    }

    if (!await _saveGalleryInfoAndGroupInDB(gallery)) {
      return false;
    }

    return await appDb.transaction(() async {
      int serialNo = 0;

      Iterator iterator = images.iterator;
      while (iterator.moveNext()) {
        GalleryImage? image = iterator.current;

        if (image == null) {
          serialNo++;
          continue;
        }

        if (!await _saveNewImageInfoInDatabase(image, serialNo++, gallery.gid)) {
          return false;
        }
      }

      return true;
    }).catchError((e) {
      log.error('Restore images into database error}', e);
      log.uploadError(e);
      return false;
    });
  }

  // Disk

  /// Per-gallery debounce timers for the on-disk `metadata` sidecar.
  ///
  /// Every downloaded image used to rewrite the whole JSON synchronously on
  /// the UI isolate. On the SMB download root (192.168.1.12) that is one
  /// network round-trip per image and freezes the window for seconds per
  /// gallery. The DB is authoritative; this file only lets a leftover folder
  /// be restored. Coalescing a gallery's writes to one every 2s is enough.
  final Map<int, Timer> _metadataSaveTimers = <int, Timer>{};
  final Set<int> _metadataSaveInFlight = <int>{};
  final Set<int> _metadataSaveDirty = <int>{};

  bool _isCloudDirectGalleryForStorage(int gid) {
    return googleDriveUploadService.isCloudDirectGallery(gid) ||
        googleDriveSetting.enableDirectCloudDownload.value;
  }

  void _saveGalleryMetadataInDisk(GalleryDownloadedData gallery) {
    final int gid = gallery.gid;
    final bool cloudDirect = _isCloudDirectGalleryForStorage(gid);

    /// 云端直存画廊的图片在 Google Drive，DB 与 google_drive_upload_state.json 是权威数据；
    /// 以前这里每个画廊变更都排 2 秒定时器并在 UI isolate 同步 jsonEncode 200+ 张图片、
    /// 再写一份从未被读取的 google_drive_gallery_metadata/*.json。上千个 leftover 同时
    /// 到期会在一个事件循环里连做上千次 jsonEncode，直接把主线程卡死数秒。
    if (cloudDirect) {
      return;
    }

    /// DB 是权威数据；下载目录已知不可用时不要再排 2 秒后的落盘定时器，
    /// 否则上千本画廊同时到期会在 SMB 上并发写并卡死 UI。
    if (downloadStorageError.value.isNotEmpty) {
      return;
    }
    _metadataSaveDirty.add(gid);
    _metadataSaveTimers[gid]?.cancel();
    _metadataSaveTimers[gid] = Timer(const Duration(seconds: 2), () {
      _metadataSaveTimers.remove(gid);
      unawaited(_flushGalleryMetadata(gid));
    });
  }

  Future<void> _flushGalleryMetadata(int gid) async {
    if (_metadataSaveInFlight.contains(gid)) {
      /// A flush is already running; it will pick up [_metadataSaveDirty].
      return;
    }
    _metadataSaveInFlight.add(gid);
    try {
      while (_metadataSaveDirty.remove(gid)) {
        final GalleryDownloadedData? gallery = galleries.firstWhereOrNull((g) => g.gid == gid);
        final GalleryDownloadInfo? info = galleryDownloadInfos[gid];
        if (gallery == null || info == null) {
          break;
        }

        final Map<String, Object> metadata = {
          'gallery': gallery
              .copyWith(
                downloadStatusIndex: info.downloadProgress.downloadStatus.index,
                priority: info.priority,
                groupName: info.group,
              )
              .toJson(),
          'images': jsonEncode(info.images),
        };

        final bool cloudDirect = _isCloudDirectGalleryForStorage(gid);
        if (cloudDirect) {
          // 云端直存画廊不占用下载目录（SMB/本地）空间，metadata 只写 app support 小 JSON。
          try {
            final io.Directory dir =
                io.Directory(path.join(pathService.getVisibleDir().path, 'google_drive_gallery_metadata'));
            if (!await dir.exists()) {
              await dir.create(recursive: true);
            }
            final io.File file = io.File(path.join(dir.path, '$gid.json'));
            await file.writeAsString(jsonEncode(metadata), flush: true);
          } catch (e) {
            log.error('Save cloud gallery metadata failed, gid=$gid', e);
            break;
          }
          continue;
        }

        final io.Directory dir = io.Directory(computeGalleryDownloadAbsolutePath(gallery.title, gallery.gid));
        final io.File file = io.File(path.join(dir.path, metadataFileName));
        try {
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          await file.writeAsString(jsonEncode(metadata), flush: true);
        } on io.FileSystemException catch (e) {
          final String detail = e.osError?.message ?? e.message;

          /// 这里绝不能同步 probe 网络盘：SMB 离线时一次 stat 就能阻塞 UI isolate。
          final String error =
              downloadStorageError.value.isNotEmpty ? downloadStorageError.value : '${dir.path}（$detail）';
          _onDownloadStorageFailure(error);
          break;
        } on Exception catch (e) {
          log.error('Save gallery metadata failed, gid=$gid', e);
          break;
        }
      }
    } finally {
      _metadataSaveInFlight.remove(gid);
    }
  }

  /// 异步清理画廊磁盘文件；调用方无需等待，异常只记日志，绝不向 UI 抛出。
  void _clearDownloadedImageInDisk(GalleryDownloadedData gallery) {
    unawaited(_clearDownloadedImageInDiskAsync(gallery));
  }

  Future<void> _clearDownloadedImageInDiskAsync(GalleryDownloadedData gallery) async {
    final Set<String> mountedDirs = <String>{};

    /// 云端直存：图片在挂载盘画廊目录下（可能是旧相对路径映射或 G:\ 绝对路径）。
    if (isCloudDirectDownloadActive) {
      try {
        mountedDirs.add(googleDriveUploadService.mountedGalleryDirPath(gallery.gid, gallery.title));
      } catch (e) {
        log.warning('Resolve mounted gallery dir failed, gid=${gallery.gid}: $e');
      }
    }
    final GalleryDownloadInfo? info = galleryDownloadInfos[gallery.gid];
    if (info != null) {
      for (final GalleryImage? image in info.images) {
        final String? storedPath = image?.path;
        final String? mounted = googleDriveUploadService.resolveMountedDriveAbsolutePath(storedPath);
        if (mounted != null) {
          mountedDirs.add(path.dirname(mounted));
        }
      }
    }

    for (final String dirPath in mountedDirs) {
      try {
        final io.Directory dir = io.Directory(dirPath);
        if (await dir.exists().timeout(const Duration(seconds: 20))) {
          await dir.delete(recursive: true).timeout(const Duration(minutes: 2));
          log.info('Deleted mounted gallery dir: $dirPath');
        }
      } catch (e) {
        log.warning('Delete mounted gallery dir skipped/failed: $dirPath ($e)');
      }
    }

    /// 云端直存激活时本地下载根目录可能是指向离线 SMB 的符号链接，跳过对它的删除，
    /// 避免网络盘同步/挂起占用 IO 线程；权威数据在挂载盘，上面已清理。
    if (isCloudDirectDownloadActive) {
      return;
    }

    if (!localDownloadStorageReadable.value) {
      log.info('Skip local gallery dir delete while download storage unavailable, gid=${gallery.gid}');
      return;
    }
    final String localDirPath = computeGalleryDownloadAbsolutePath(gallery.title, gallery.gid);
    try {
      final io.Directory dir = io.Directory(localDirPath);
      if (await dir.exists().timeout(const Duration(seconds: 20))) {
        await dir.delete(recursive: true).timeout(const Duration(minutes: 2));
      }
    } catch (e) {
      log.warning('Delete local gallery dir failed: $localDirPath ($e)');
    }
  }

  Future<void> _deleteImageInDisk(GalleryImage image, {int? gid}) async {
    String? storedPath = image.path;
    if (isGoogleDriveCloudPath(storedPath)) {
      storedPath = googleDriveUploadService.resolveMountedPathForCloudPath(storedPath, gid: gid);
      if (storedPath == null) {
        return;
      }
    } else {
      storedPath = googleDriveUploadService.resolveMountedDriveAbsolutePath(storedPath) ?? storedPath;
    }
    final String path = storedPath ?? '';
    if (path.isEmpty) {
      return;
    }
    try {
      final String resolved = resolveGalleryImageAbsolutePath(path, gid: gid);
      if (!isLocalStoragePathAvailable(resolved)) {
        return;
      }
      final io.File file = io.File(resolved);
      if (await file.exists().timeout(const Duration(seconds: 20))) {
        await file.delete().timeout(const Duration(seconds: 60));
      }
    } catch (e) {
      log.error('Delete image in disk error', e);
      log.uploadError(e);
    }
  }

  void _ensureDownloadDirExists() {
    final String? error = probeDownloadStorage();
    if (error != null) {
      _onDownloadStorageFailure(error);
    }
  }
}

enum DownloadStatus {
  none,
  switching,
  paused,
  downloading,
  downloaded,
  downloadFailed,
}

class GalleryDownloadInfo {
  /// 20, 40 and so on
  int thumbnailsCountPerPage;

  /// Tasks in Executor
  List<AsyncTask> tasks;

  /// Token for cancel all tasks related to a gallery
  CancelToken cancelToken;

  GalleryDownloadProgress downloadProgress;

  /// Thumbnail related to a image, whose property [href] is the page url which contains the image
  List<GalleryThumbnail?> imageHrefs;

  List<GalleryImage?> images;

  GalleryDownloadSpeedComputer speedComputer;

  /// Whether [images] holds every row from the database. Completed galleries
  /// start with only the cover loaded (`false`) and are filled on demand by
  /// [GalleryDownloadService.ensureGalleryImagesLoaded].
  bool imagesLoaded;

  /// First locally downloaded row when the gallery has no `serialNo == 0` row
  /// (paused galleries where page 0 was skipped). Used only for the cover.
  GalleryImage? fallbackCover;

  int priority;

  int sortOrder;

  String group;

  /// 这张画廊自己的下载阶段：0 = 0~19，1 = 20~99，2 起每 100 张一阶段。
  int downloadPhase;

  GalleryDownloadInfo({
    required this.thumbnailsCountPerPage,
    required this.tasks,
    required this.cancelToken,
    required this.downloadProgress,
    required this.imageHrefs,
    required this.images,
    required this.speedComputer,
    required this.priority,
    required this.sortOrder,
    required this.group,
    this.downloadPhase = 0,
    this.imagesLoaded = false,
  });

  /// Total number of images in this gallery.
  int get pageCount => images.length;

  /// The cover image (serialNo == 0) of this gallery, or null when it has not
  /// been downloaded yet. Kept as a dedicated accessor so the list/grid pages
  /// do not need to know how the image list is laid out.
  GalleryImage? get coverImage {
    if (images.isEmpty) {
      return fallbackCover;
    }
    return images.first ?? fallbackCover;
  }

  /// Synchronously return the image at [serialNo], or null when it is not
  /// downloaded (or the index is out of range).
  GalleryImage? imageAtSync(int serialNo) {
    if (serialNo < 0 || serialNo >= images.length) {
      return null;
    }
    return images[serialNo];
  }
}

class GalleryDownloadProgress {
  /// downloaded images count
  int curCount;

  /// total images count
  int totalCount;

  DownloadStatus downloadStatus;

  List<bool> hasDownloaded;

  GalleryDownloadProgress({
    required this.curCount,
    required this.totalCount,
    required this.downloadStatus,
    required this.hasDownloaded,
  });

  Map<String, dynamic> toJson() {
    return {
      "curCount": curCount,
      "totalCount": totalCount,
      "downloadStatus": downloadStatus.index,
      "hasDownloaded": jsonEncode(hasDownloaded),
    };
  }

  factory GalleryDownloadProgress.fromJson(Map<String, dynamic> json) {
    return GalleryDownloadProgress(
      curCount: json["curCount"],
      totalCount: json["totalCount"],
      downloadStatus: DownloadStatus.values[json["downloadStatus"]],
      hasDownloaded: (jsonDecode(json["hasDownloaded"]) as List).cast<bool>(),
    );
  }
}

/// Compute gallery download speed during last period every second
class GalleryDownloadSpeedComputer extends SpeedComputer {
  List<int> imageDownloadedBytes;
  List<int> imageTotalBytes;

  /// 本次任务累计收到的字节，只增不减。失败重试、断点回退都不清它，
  /// 专供测速使用，避免「一失败就把这一秒刷成 0 B/s」。
  int receivedBytes = 0;

  GalleryDownloadSpeedComputer(int pageCount, VoidCallback updateCallback)
      : imageDownloadedBytes = List.generate(pageCount, (_) => 0),
        imageTotalBytes = List.generate(pageCount, (_) => 1),
        super(updateCallback: updateCallback);

  @override
  int get speedSampleBytes => receivedBytes;

  @override
  void resetDownloadedBytes(int bytes) {
    super.resetDownloadedBytes(bytes);
    receivedBytes = bytes;
  }

  void updateProgress(int current, int total, int serialNo) {
    if (serialNo < 0 || serialNo >= imageDownloadedBytes.length) {
      return;
    }
    imageTotalBytes[serialNo] = total;

    final int previous = imageDownloadedBytes[serialNo];
    downloadedBytes -= previous;
    imageDownloadedBytes[serialNo] = current;
    downloadedBytes += current;
    if (current > previous) {
      receivedBytes += current - previous;
    }
    ensureRunning();
  }

  /// one image download failed
  void resetProgress(int serialNo) {
    if (serialNo < 0 || serialNo >= imageDownloadedBytes.length) {
      return;
    }
    downloadedBytes -= imageDownloadedBytes[serialNo];
    imageDownloadedBytes[serialNo] = 0;
    // 故意不回扣 receivedBytes：已经收到的字节不该从测速里消失。
  }

  int getImageDownloadedBytes(int serialNo) {
    if (serialNo < 0 || serialNo >= imageDownloadedBytes.length) {
      return 0;
    }
    return imageDownloadedBytes[serialNo];
  }
}

/// 解析下载根目录的符号链接目标（最多 4 层），解析到 UNC 网络路径立即停止。
///
/// 为什么所有步骤都异步 + 独立 isolate：
/// - `Link.targetSync()` 会同步跟随重解析点到离线 SMB，卡住主 isolate 10–50 秒；
/// - 即使在 Windows 上只读重解析点元数据（`FILE_FLAG_OPEN_REPARSE_POINT`），
///   实测打开该符号链接本身仍会偶发阻塞约 11 秒（SMB 重试周期），放主 isolate 同样导致窗口“未响应”。
/// 所以链接目标读取放到独立 isolate，最多等 800ms，超时按“未解析出”处理（下一轮探测再试），
/// 已解析出的结果短时缓存，避免每 15 秒都去碰这个符号链接。
String? _resolvedDownloadRootInput;
String? _resolvedDownloadRootValue;
DateTime? _resolvedDownloadRootAt;
const Duration _resolvedDownloadRootTtl = Duration(minutes: 5);

Future<String> _resolveDownloadRootTarget(String root) async {
  final DateTime now = DateTime.now();
  final String? cachedInput = _resolvedDownloadRootInput;
  final String? cachedValue = _resolvedDownloadRootValue;
  final DateTime? cachedAt = _resolvedDownloadRootAt;
  if (cachedInput == root &&
      cachedValue != null &&
      cachedAt != null &&
      now.difference(cachedAt) < _resolvedDownloadRootTtl) {
    return cachedValue;
  }
  final String resolved = await _resolveSymlinkTargets(root);
  if (resolved != root) {
    _resolvedDownloadRootInput = root;
    _resolvedDownloadRootValue = resolved;
    _resolvedDownloadRootAt = now;
  }
  return resolved;
}

Future<String> _resolveSymlinkTargets(String rootPath) async {
  String current = rootPath;
  for (int i = 0; i < 4; i++) {
    // 解析到 UNC 网络路径后立刻停止：绝不能再对 `\\host\share\...` 做任何本地路径调用
    // （isLinkSync / targetSync / CreateFileW 等），否则同步 SMB 访问会在主线程阻塞
    // 10–50 秒（窗口红叉未响应）；网络共享路径本身也不会是本机 NTFS 符号链接。
    if (current.startsWith(r'\\') || current.startsWith('//')) {
      break;
    }
    try {
      if (!await io.FileSystemEntity.isLink(current)) {
        break;
      }
      final String target = await _readLinkTargetOffMainThread(current);
      if (target.isEmpty) {
        break;
      }
      current = target;
    } catch (_) {
      break;
    }
  }
  return current;
}

/// 在独立 isolate 里读符号链接目标，主 isolate 最多等 800ms。
/// 超时说明底层打开被 SMB 阻塞，本次按空处理，绝不把等待转移到 UI 线程。
Future<String> _readLinkTargetOffMainThread(String path) async {
  if (!io.Platform.isWindows) {
    try {
      return await io.Link(path).target();
    } catch (_) {
      return '';
    }
  }
  return await _runReadWindowsReparseTargetOffMainThread(path) ?? '';
}

/// 用可 kill 的 spawn isolate 读重解析点，800ms 超时立即终止。
/// `Isolate.run` 超时后无法 kill，SMB 掉线时每 15s 会遗留一个卡在
/// `CreateFileW` 里的线程/isolate，几分钟后把系统/NTFS 重解析点队列拖慢成
/// 20 秒以上的 UI 卡顿，必须避免累积。
Future<String?> _runReadWindowsReparseTargetOffMainThread(String path) {
  const Duration timeout = Duration(milliseconds: 800);
  final ReceivePort receivePort = ReceivePort();
  final Completer<String?> completer = Completer<String?>();
  Isolate? isolate;
  Timer? timer;
  bool timedOut = false;

  void finish(String? value) {
    if (!completer.isCompleted) {
      completer.complete(value);
    }
  }

  receivePort.listen((Object? message) {
    finish(message is String ? message : null);
  });
  timer = Timer(timeout, () {
    timedOut = true;
    isolate?.kill(priority: Isolate.immediate);
    finish(null);
  });
  Isolate.spawn<List<Object?>>(
    _readWindowsReparseTargetEntry,
    <Object?>[path, receivePort.sendPort],
  ).then((Isolate spawned) {
    if (timedOut) {
      spawned.kill(priority: Isolate.immediate);
    } else {
      isolate = spawned;
    }
  }).catchError((Object _) {
    finish(null);
  });

  return completer.future.whenComplete(() {
    timer?.cancel();
    receivePort.close();
  });
}

void _readWindowsReparseTargetEntry(List<Object?> args) {
  final String path = args[0] as String;
  final SendPort sendPort = args[1] as SendPort;
  sendPort.send(readWindowsReparseTarget(path));
}

/// 从 `\\host\share\...` 取出 host；不是 UNC 路径返回 null。
String? _extractUncHost(String pathValue) {
  final RegExpMatch? match = RegExp(r'^[\\/]{2}([^\\/]+)[\\/]').firstMatch(pathValue);
  if (match == null) {
    return null;
  }
  final String host = match.group(1) ?? '';
  return host.isEmpty ? null : host;
}

/// 异步探测 SMB 端口，最多等 800ms，不阻塞 UI isolate，也不会把系统调用挂到离线网络盘上。
Future<bool> _isSmbPortReachable(String host) async {
  try {
    final io.Socket socket = await io.Socket.connect(host, 445, timeout: const Duration(milliseconds: 800));
    socket.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

/// 顶层包装，保证 spawn 的 isolate 只收到 rootPath 字符串，不会捕获服务实例 `this`。
/// 超时后主动 kill 探测 isolate：SMB 系统调用可能卡住几十秒，不 kill 会一直占住
/// `_localReadProbeInFlight`，让后续探测全部跳过、状态永远停在旧值。
Future<bool> _runProbeDownloadRootReadable(String rootPath) {
  const Duration timeout = Duration(seconds: 6);
  final ReceivePort receivePort = ReceivePort();
  final Completer<bool> completer = Completer<bool>();
  Isolate? isolate;
  Timer? timer;
  bool timedOut = false;

  void finish(bool value) {
    if (!completer.isCompleted) {
      completer.complete(value);
    }
  }

  receivePort.listen((Object? message) {
    if (message is bool) {
      finish(message);
    }
  });
  timer = Timer(timeout, () {
    timedOut = true;
    isolate?.kill(priority: Isolate.immediate);
    finish(false);
  });
  Isolate.spawn<List<Object?>>(
    _probeDownloadRootReadableEntry,
    <Object?>[rootPath, receivePort.sendPort],
  ).then((Isolate spawned) {
    if (timedOut) {
      spawned.kill(priority: Isolate.immediate);
    } else {
      isolate = spawned;
    }
  }).catchError((Object _) {
    finish(false);
  });

  return completer.future.whenComplete(() {
    timer?.cancel();
    receivePort.close();
  });
}

void _probeDownloadRootReadableEntry(List<Object?> args) {
  final String rootPath = args[0] as String;
  final SendPort sendPort = args[1] as SendPort;
  sendPort.send(_probeDownloadRootReadableInIsolate(rootPath));
}

/// 在独立 isolate 里真实列一次目录（会触发 SMB/网络盘访问）。
/// 返回 false 表示抛异常；阻塞超时由调用方 [GalleryDownloadService.probeLocalDownloadStorage] 兜底。
bool _probeDownloadRootReadableInIsolate(String rootPath) {
  try {
    final io.Directory dir = io.Directory(rootPath);
    if (!dir.existsSync()) {
      return true;
    }
    dir.listSync(followLinks: false);
    return true;
  } catch (_) {
    return false;
  }
}
