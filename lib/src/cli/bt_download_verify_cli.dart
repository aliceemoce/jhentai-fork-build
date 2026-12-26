// ignore_for_file: avoid_print
import 'dart:convert';

import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/bt_task_state.dart';
import 'package:jhentai/src/service/bt_download_service.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/log.dart';

/// 无界面跑一次「BT 种子优先下载」全链路验证：
///
///   jhentai.exe --verify-bt-download <gid> <token> <pageCount> <title...>
///
/// 用和画廊详情页点下载完全相同的 [GalleryDownloadService.downloadGallery] 入口
/// 触发一次新下载，走真实镜像种子页查询 → .torrent / 磁力链 → aria2c → 导入；
/// 只适合在隔离的测试数据目录/数据库里跑，不要把测试画廊写进用户的正式库。
Future<void> runBtDownloadVerifyCli(List<String> args) async {
  final int index = args.indexOf('--verify-bt-download');
  final List<String> rest = index >= 0 && index + 1 < args.length ? args.sublist(index + 1) : <String>[];
  if (rest.length < 4) {
    log.warning('BtVerify: usage: --verify-bt-download <gid> <token> <pageCount> <title...>');
    return;
  }
  final int? gid = int.tryParse(rest[0]);
  final String token = rest[1];
  final int? pageCount = int.tryParse(rest[2]);
  final String title = rest.sublist(3).join(' ').trim();
  if (gid == null || pageCount == null || pageCount <= 0 || token.isEmpty || title.isEmpty) {
    log.warning('BtVerify: invalid arguments: $rest');
    return;
  }

  await galleryDownloadService.ensureTasksLoaded();
  if (galleryDownloadService.containGallery(gid)) {
    log.warning('BtVerify: gallery $gid already exists in this database; use an isolated test database');
    return;
  }

  final GalleryDownloadedData gallery = GalleryDownloadedData(
    gid: gid,
    token: token,
    title: title,
    category: 'doujinshi',
    pageCount: pageCount,
    galleryUrl: 'https://exhentai.org/g/$gid/$token/',
    uploader: null,
    publishTime: '',
    downloadStatusIndex: DownloadStatus.downloading.index,
    insertTime: DateTime.now().toString(),
    downloadOriginalImage: false,
    priority: GalleryDownloadService.defaultDownloadGalleryPriority,
    sortOrder: 0,
    groupName: 'Default',
    tags: '',
    tagRefreshTime: DateTime.now().toString(),
  );

  final Stopwatch watch = Stopwatch()..start();
  log.info('BtVerify: start gid=$gid pageCount=$pageCount title=$title');
  await galleryDownloadService.downloadGallery(gallery);

  /// F90：downloadGallery 只把画廊提交给下载执行器，种子页查询/中转派发/aria2 启动
  /// 都在执行器里异步进行；以前这里立刻检查 tasks 会抢跑成 FAILED 并 exit(0)，
  /// 截断刚发出的请求（慢网络/中转轮询下必现）。先等任务出现或画廊离开 downloading。
  final Stopwatch waitTaskWatch = Stopwatch()..start();
  while (!btDownloadService.tasks.containsKey(gid) && waitTaskWatch.elapsed < const Duration(seconds: 90)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final int waitIndex = galleryDownloadService.galleries.indexWhere((GalleryDownloadedData g) => g.gid == gid);
    final int? waitStatus = waitIndex >= 0 ? galleryDownloadService.galleries[waitIndex].downloadStatusIndex : null;
    if (waitStatus != null && waitStatus != DownloadStatus.downloading.index) {
      break;
    }
  }

  if (!btDownloadService.tasks.containsKey(gid)) {
    final Map<String, Object?> result = <String, Object?>{
      'ok': false,
      'gid': gid,
      'pageCount': pageCount,
      'elapsedSeconds': watch.elapsed.inSeconds,
      'sawTorrentTask': false,
      'error': 'no BT task created (lookup failed, no torrent, or aria2 failed); see logs above',
    };
    await btDownloadService.dispose();
    log.warning('BtVerify: FAILED ${jsonEncode(result)}');
    print('BtVerifyResult: ${jsonEncode(result)}');
    return;
  }

  bool sawTorrentTask = false;
  String lastSummary = '';
  bool success = false;
  String? failure;
  try {
    while (watch.elapsed < const Duration(minutes: 30)) {
      await Future<void>.delayed(const Duration(seconds: 1));
      final BtTaskState? task = btDownloadService.tasks[gid];
      if (task != null) {
        sawTorrentTask = true;
        final String summary = 'status=${task.statusText} progress=${task.completedBytes}/${task.totalBytes} speed=${task.downloadSpeed}';
        if (summary != lastSummary) {
          lastSummary = summary;
          log.info('BtVerify: task $summary');
        }
      }
      final int galleryIndex = galleryDownloadService.galleries.indexWhere((GalleryDownloadedData g) => g.gid == gid);
      final int? statusIndex = galleryIndex >= 0 ? galleryDownloadService.galleries[galleryIndex].downloadStatusIndex : null;
      if (statusIndex == DownloadStatus.downloaded.index) {
        success = true;
        break;
      }
      if (!sawTorrentTask && task == null && watch.elapsed > const Duration(seconds: 3)) {
        // 还没看到 BT 任务就离开 downloading：说明在线程/镜像/解析阶段就失败了。
        if (statusIndex != DownloadStatus.downloading.index) {
          failure = 'gallery left downloading before any BT task was created (statusIndex=$statusIndex)';
          break;
        }
      }
      if (sawTorrentTask && task == null) {
        // 任务已移除但未变 downloaded：aria2 报错或导入失败并回退普通下载了。
        await Future<void>.delayed(const Duration(seconds: 2));
        final int idx = galleryDownloadService.galleries.indexWhere((GalleryDownloadedData g) => g.gid == gid);
        final int? afterStatus = idx >= 0 ? galleryDownloadService.galleries[idx].downloadStatusIndex : null;
        if (afterStatus == DownloadStatus.downloaded.index) {
          success = true;
        } else {
          failure = 'BT task ended without imported status (statusIndex=$afterStatus, last=$lastSummary)';
        }
        break;
      }
    }
    if (!success && failure == null) {
      failure = 'timeout after ${watch.elapsed.inSeconds}s, sawTorrentTask=$sawTorrentTask last=$lastSummary';
    }
  } finally {
    await btDownloadService.dispose();
  }

  final Map<String, Object?> result = <String, Object?>{
    'ok': success,
    'gid': gid,
    'pageCount': pageCount,
    'elapsedSeconds': watch.elapsed.inSeconds,
    'sawTorrentTask': sawTorrentTask,
    'lastTask': lastSummary,
    if (failure != null) 'error': failure,
  };
  if (success) {
    log.info('BtVerify: SUCCESS ${jsonEncode(result)}');
  } else {
    log.warning('BtVerify: FAILED ${jsonEncode(result)}');
  }
  print('BtVerifyResult: ${jsonEncode(result)}');
}
