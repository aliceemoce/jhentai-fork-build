import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/google_drive_api.dart';
import 'package:jhentai/src/service/google_drive_auth_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/google_drive_setting.dart';
import 'package:jhentai/src/utils/google_drive_cloud_path.dart';
import 'package:path/path.dart' as p;

import 'jh_service.dart';
import 'log.dart';
import 'path_service.dart';

GoogleDriveUploadService googleDriveUploadService = GoogleDriveUploadService();

/// 单个画廊的云端上传状态（持久化到 JSON，重启后可续传）。
class GoogleGalleryUploadState {
  static const String statusPending = 'pending';
  static const String statusUploading = 'uploading';
  static const String statusUploaded = 'uploaded';
  static const String statusFailed = 'failed';

  final int gid;
  String status;
  int totalFiles;
  int uploadedFiles;
  String? rootFolderId;
  String? remoteFolderId;
  List<String> uploadedFileNames;

  /// 是否走「挂载盘直存」下载：图片字节直接写入本机已挂载的 Google Drive 盘。
  bool directCloud;

  /// 旧版云端直存文件名 → Drive 文件 id；仅用于兼容解析旧 DB 记录。
  Map<String, String> fileIds;

  /// 挂载盘画廊目录名：`<gid> - <sanitized title>`。
  String? galleryFolderName;

  String? error;
  String updatedAt;

  GoogleGalleryUploadState({
    required this.gid,
    this.status = statusPending,
    this.totalFiles = 0,
    this.uploadedFiles = 0,
    this.rootFolderId,
    this.remoteFolderId,
    List<String>? uploadedFileNames,
    this.directCloud = false,
    Map<String, String>? fileIds,
    this.galleryFolderName,
    this.error,
    String? updatedAt,
  })  : uploadedFileNames = uploadedFileNames ?? <String>[],
        fileIds = fileIds ?? <String, String>{},
        updatedAt = updatedAt ?? DateTime.now().toIso8601String();

  Map<String, dynamic> toJson() => {
        'gid': gid,
        'status': status,
        'totalFiles': totalFiles,
        'uploadedFiles': uploadedFiles,
        'rootFolderId': rootFolderId,
        'remoteFolderId': remoteFolderId,
        'uploadedFileNames': uploadedFileNames,
        'directCloud': directCloud,
        'fileIds': fileIds,
        'galleryFolderName': galleryFolderName,
        'error': error,
        'updatedAt': updatedAt,
      };

  factory GoogleGalleryUploadState.fromJson(Map<String, dynamic> json) {
    final Map<String, String> parsedFileIds = <String, String>{};
    final dynamic rawFileIds = json['fileIds'];
    if (rawFileIds is Map) {
      for (final dynamic entry in rawFileIds.entries) {
        parsedFileIds[entry.key.toString()] = entry.value.toString();
      }
    }
    return GoogleGalleryUploadState(
      gid: (json['gid'] as num).toInt(),
      status: json['status'] as String? ?? statusPending,
      totalFiles: (json['totalFiles'] as num?)?.toInt() ?? 0,
      uploadedFiles: (json['uploadedFiles'] as num?)?.toInt() ?? 0,
      rootFolderId: json['rootFolderId'] as String?,
      remoteFolderId: json['remoteFolderId'] as String?,
      uploadedFileNames: (json['uploadedFileNames'] as List?)?.map((e) => e.toString()).toList() ?? <String>[],
      directCloud: json['directCloud'] == true,
      fileIds: parsedFileIds,
      galleryFolderName: json['galleryFolderName'] as String?,
      error: json['error'] as String?,
      updatedAt: json['updatedAt'] as String? ?? DateTime.now().toIso8601String(),
    );
  }
}

/// 下载图片 → Google Drive 上传队列。
///
/// 画廊下载完成后由 [GalleryDownloadService] 调 [enqueueGallery] 自动入队；
/// 设置页可手动触发 [syncAllCompletedGalleries] / [retryFailed]。
/// 上传完成后保留本地文件（下载库、阅读与封面都依赖本地路径）。
class GoogleDriveUploadService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String _stateFileName = 'google_drive_upload_state.json';
  static const Duration _stepDelay = Duration(milliseconds: 80);

  late File _stateFile;

  final Map<int, GoogleGalleryUploadState> states = <int, GoogleGalleryUploadState>{};
  final List<int> _queue = <int>[];
  bool _running = false;

  /// 当前是否开启挂载盘直存（开关打开即可；不需要 Drive API 授权）。
  bool get isDirectCloudActive => googleDriveSetting.enableDirectCloudDownload.value;

  /// 该画廊是否走云端直存（已开始直存下载）。
  bool isCloudDirectGallery(int gid) => states[gid]?.directCloud == true;

  /// 与本地下载目录 `computeGalleryDownloadAbsolutePath` 完全一致的画廊目录名：
  /// 非法字符替换为空格、标题 85 字符截断，格式 `{gid} - {title}`。
  static String galleryFolderName(int gid, String title) {
    final String localTitle = DownloadPathResolver.computeLegacySanitizedGalleryTitle(title);
    return GoogleDriveApi.sanitizeFolderName('$gid - $localTitle');
  }

  Future<String> _resolveRootFolderId(GoogleDriveApi api) async {
    final String rootPath = GoogleDriveSetting.normalizeFolderPath(googleDriveSetting.folderName.value);
    String rootId = googleDriveSetting.remoteRootFolderId.value;
    if (rootId.isEmpty || googleDriveSetting.remoteRootFolderName.value != rootPath) {
      rootId = await api.resolveFolderPath(rootPath);
      await googleDriveSetting.saveRemoteRootFolder(rootPath, rootId);
    }
    return rootId;
  }

  /// 挂载盘画廊目录：`<mountRoot>/<folderName>/<gid - title>`。
  String mountedGalleryDirPath(int gid, String title) {
    final String folder = galleryFolderName(gid, title);
    return p.join(googleDriveSetting.mountRootPath.value, googleDriveSetting.folderName.value, folder);
  }

  /// 挂载盘图片文件绝对路径。
  String mountedImagePath(int gid, String title, String fileName) {
    return p.join(mountedGalleryDirPath(gid, title), fileName);
  }

  /// 云端直存：把单张图片字节直接写入本机已挂载的 G: 盘画廊目录，返回绝对路径。
  Future<String> writeMountedImage({
    required int gid,
    required String title,
    required String fileName,
    required List<int> bytes,
  }) async {
    final String dirPath = mountedGalleryDirPath(gid, title);
    final Directory dir = Directory(dirPath);
    await dir.create(recursive: true);
    final File file = File(p.join(dir.path, fileName));
    await file.writeAsBytes(bytes, flush: true);

    final GoogleGalleryUploadState state = states[gid] ??= GoogleGalleryUploadState(gid: gid);
    state.directCloud = true;
    state.galleryFolderName = galleryFolderName(gid, title);
    if (!state.uploadedFileNames.contains(fileName)) {
      state.uploadedFileNames.add(fileName);
    }
    state.uploadedFiles = state.uploadedFileNames.length;
    state.status = GoogleGalleryUploadState.statusUploading;
    state.error = null;
    state.updatedAt = DateTime.now().toIso8601String();
    await _persist();
    _refreshCounters();
    return file.path;
  }

  /// 云端直存：画廊全部图片写入挂载盘后更新状态计数。
  Future<void> markDirectGalleryUploaded(int gid, {required int totalFiles}) async {
    final GoogleGalleryUploadState? state = states[gid];
    if (state == null || !state.directCloud) {
      return;
    }
    state.totalFiles = totalFiles;
    state.uploadedFiles = totalFiles;
    state.status = GoogleGalleryUploadState.statusUploaded;
    state.error = null;
    state.updatedAt = DateTime.now().toIso8601String();
    await _persist();
    _refreshCounters();
  }

  /// 旧版直存状态没有保存画廊目录名或状态被重建时：按画廊 gid 还原挂载盘目录名。
  ///
  /// 这里是纯内存缓存。**禁止**探测挂载盘：`G:` 是 rclone WinFsp 网络盘，一次未命中的
  /// `existsSync()` / `listSync()` 要等 rclone 拉取远端目录（实测 20s+），而本方法在 UI
  /// isolate 上被搜索返回后的封面挂载、读图 build 同步调用，会直接把整个界面卡死。
  final Map<int, String> _galleryFolderByGidCache = <int, String>{};

  /// 把旧 `gdrive:<fileId>/<fileName>` 记录解析为挂载盘真实文件路径（纯内存计算，不碰文件系统）。
  ///
  /// 先按上传状态里的 fileId 精确匹配；旧画廊状态被重建/裁剪导致 fileId 对不上时，
  /// 用画廊 gid + 标题按下载写入同一规则还原挂载盘目录（`galleryFolderName(gid, title)`）
  /// 再拼文件名。找不到时返回 null，阅读侧走重试/占位，不再回退 Drive API 整文件下载。
  String? resolveMountedPathForCloudPath(String? storedPath, {int? gid}) {
    final ({String fileId, String fileName})? info = decodeGoogleDriveCloudPath(storedPath);
    if (info == null || info.fileName.isEmpty) {
      return null;
    }
    final String base = p.join(googleDriveSetting.mountRootPath.value, googleDriveSetting.folderName.value);
    for (final GoogleGalleryUploadState state in states.values) {
      if (gid != null && state.gid != gid) {
        continue;
      }

      /// 必须按 fileId 精确匹配：没有 fileId 记录的新状态或别的画廊不能误接旧路径。
      if (state.fileIds[info.fileName] != info.fileId) {
        continue;
      }
      final String? folder = _resolveLegacyGalleryFolderName(state);
      if (folder != null && folder.isNotEmpty) {
        return p.join(base, folder, info.fileName);
      }
    }

    if (gid != null) {
      final String? folder = _resolveGalleryFolderByGid(gid);
      if (folder != null && folder.isNotEmpty) {
        return p.join(base, folder, info.fileName);
      }
    }
    return null;
  }

  /// 把旧版本地下载记录（`download\<画廊目录>\<文件名>` 相对路径，或下载根目录下的绝对路径）
  /// 映射为挂载盘 Google Drive 上的同一相对路径。
  ///
  /// 旧记录没有 `gdrive:` 前缀，但文件已随上传/直存存在于挂载盘（目录结构一致：
  /// `download\<gallery>\<file>` ↔ `<mountRoot>/<folderName>/<gallery>/<file>`）。
  /// 云端直存模式下挂载盘才是权威存储，本地下载目录可能是指向离线 SMB 的符号链接。
  /// 纯字符串计算，**禁止**对挂载盘或本地目录做任何文件系统探测。
  /// 判断存储路径是否已经是挂载盘（如 `G:\`）下的绝对路径，是则返回规范化后的路径。
  ///
  /// 云端直存把图片写入 [GoogleDriveSetting.mountRootPath] 下的真实文件并直接把绝对路径存进
  /// DB（例：`G:\H盘/aliceemoce/jhentai/download\<gid - title>\0.webp`）。这类路径之前被
  /// 当成普通本地文件，绕过云端直读缓存、直接同步读 rclone WinFsp 盘，导致下载页/阅读页
  /// 封面整片加载不出来。这里只做纯字符串判断，不碰文件系统。
  String? resolveMountedDriveAbsolutePath(String? storedPath) {
    if (storedPath == null || storedPath.isEmpty || isGoogleDriveCloudPath(storedPath)) {
      return null;
    }
    final String rootRaw = googleDriveSetting.mountRootPath.value.trim();
    if (rootRaw.isEmpty) {
      return null;
    }
    final String normalized = p.windows.normalize(storedPath);
    final String root = p.windows.normalize(rootRaw);
    if (!p.windows.isAbsolute(normalized) || !p.windows.isAbsolute(root)) {
      return null;
    }
    if (p.windows.equals(root, normalized) || p.windows.isWithin(root, normalized)) {
      return normalized;
    }
    return null;
  }

  String? resolveMountedPathForLegacyLocalPath(String? storedPath, {String? downloadRootPath}) {
    if (storedPath == null || storedPath.isEmpty || isGoogleDriveCloudPath(storedPath)) {
      return null;
    }
    final String? mountedAbsolute = resolveMountedDriveAbsolutePath(storedPath);
    if (mountedAbsolute != null) {
      return mountedAbsolute;
    }
    final String normalized = storedPath.replaceAll('\\', '/');
    String? relative;
    if (RegExp(r'^[A-Za-z]:/').hasMatch(normalized) || normalized.startsWith('//')) {
      final String rawRoot = (downloadRootPath ?? downloadSetting.downloadPath.value).replaceAll('\\', '/');
      final String root = rawRoot.endsWith('/') ? rawRoot.substring(0, rawRoot.length - 1) : rawRoot;
      if (root.isNotEmpty && normalized.toLowerCase().startsWith('${root.toLowerCase()}/')) {
        relative = normalized.substring(root.length + 1);
      }
    } else if (normalized.toLowerCase().startsWith('download/')) {
      relative = normalized.substring('download/'.length);
    }
    if (relative == null) {
      return null;
    }
    final String trimmed = relative.replaceAll(RegExp(r'^/+'), '');
    if (trimmed.isEmpty || trimmed.contains('..') || trimmed.endsWith('/')) {
      return null;
    }
    final String base = p.join(googleDriveSetting.mountRootPath.value, googleDriveSetting.folderName.value);
    return p.joinAll(<String>[base, ...trimmed.split('/')]);
  }

  String? _resolveGalleryFolderByGid(int gid) {
    final String? cached = _galleryFolderByGidCache[gid];
    if (cached != null) {
      return cached;
    }
    GalleryDownloadedData? gallery;
    for (final GalleryDownloadedData item in galleryDownloadService.galleries) {
      if (item.gid == gid) {
        gallery = item;
        break;
      }
    }
    if (gallery == null) {
      return null;
    }
    final String folder = galleryFolderName(gid, gallery.title);
    _galleryFolderByGidCache[gid] = folder;
    return folder;
  }

  /// 旧版直存状态没有保存画廊目录名：用 DB 里的画廊标题按下载写入同一规则还原
  /// `<gid> - <legacy sanitized title>`（旧 API 上传与直存下载建目录都用这个规则）。
  String? _resolveLegacyGalleryFolderName(GoogleGalleryUploadState state) {
    final String? known = state.galleryFolderName;
    if (known != null && known.isNotEmpty) {
      return known;
    }
    final String? folder = _resolveGalleryFolderByGid(state.gid);
    if (folder == null) {
      return null;
    }
    state.galleryFolderName = folder;
    return folder;
  }

  /// 列出挂载盘画廊目录中已有的图片文件名（供 BT 中转导入核对页数）。
  Future<List<String>> listMountedGalleryFiles(int gid, String title) async {
    final Directory dir = Directory(mountedGalleryDirPath(gid, title));
    final List<String> result = <String>[];
    try {
      await for (final FileSystemEntity entity in dir.list(followLinks: false)) {
        if (entity is File) {
          result.add(p.basename(entity.path));
        }
      }
    } on FileSystemException {
      return <String>[];
    }
    return result;
  }

  /// 登记挂载盘画廊目录与已有图片文件名，后续阅读/续传直接按本地文件解析。
  Future<void> registerMountedGalleryFiles(int gid, String title, List<String> fileNames) async {
    final GoogleGalleryUploadState state = states[gid] ??= GoogleGalleryUploadState(gid: gid);
    state.directCloud = true;
    state.galleryFolderName = galleryFolderName(gid, title);
    state.uploadedFileNames = List<String>.from(fileNames);
    state.uploadedFiles = state.uploadedFileNames.length;
    state.error = null;
    state.updatedAt = DateTime.now().toIso8601String();
    await _persist();
    _refreshCounters();
  }

  RxInt uploadedGalleryCount = 0.obs;
  RxInt failedGalleryCount = 0.obs;
  RxInt pendingGalleryCount = 0.obs;
  RxInt queuedGalleryCount = 0.obs;
  RxBool uploading = false.obs;
  RxString currentGallery = ''.obs;
  RxnString lastError = RxnString();

  @override
  List<JHLifeCircleBean> get initDependencies => [
        pathService,
        log,
        googleDriveSetting,
        googleDriveAuthService,
        galleryDownloadService,
      ];

  @override
  Future<void> doInitBean() async {
    _stateFile = File(p.join(pathService.getVisibleDir().path, _stateFileName));
    await _loadStates();
    _refreshCounters();
  }

  @override
  Future<void> doAfterBeanReady() async {
    unawaited(_resumePendingAfterTasksLoaded());
  }

  Future<void> _loadStates() async {
    try {
      if (!await _stateFile.exists()) {
        return;
      }
      final String raw = await _stateFile.readAsString();
      if (raw.trim().isEmpty) {
        return;
      }
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return;
      }
      final dynamic galleries = decoded['galleries'];
      if (galleries is Map) {
        for (final dynamic entry in galleries.entries) {
          final dynamic value = entry.value;
          if (value is Map) {
            final GoogleGalleryUploadState state = GoogleGalleryUploadState.fromJson(Map<String, dynamic>.from(value));
            states[state.gid] = state;
          }
        }
      }
    } catch (e, s) {
      log.error('GoogleDriveUpload: load state file failed', e, s);
    }
  }

  static const Duration _persistMinInterval = Duration(milliseconds: 500);
  final List<Completer<void>> _persistWaiters = <Completer<void>>[];
  bool _persistDraining = false;
  DateTime _lastPersistAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 串行、合并、原子写入上传状态。
  ///
  /// 每上传一张图都会更新状态；下载执行器与 BT 导入有多个并发上传时，逐张写
  /// 近 1MB 的 JSON 会把磁盘打满并拖住同步写日志的 UI 线程。这里把 500ms 内的
  /// 多次变更合并成一次快照，既保留原子性又避免风暴。
  Future<void> _persist() {
    final Completer<void> completer = Completer<void>();
    _persistWaiters.add(completer);
    if (!_persistDraining) {
      _persistDraining = true;
      unawaited(_drainPersist());
    }
    return completer.future;
  }

  Future<void> _drainPersist() async {
    try {
      while (_persistWaiters.isNotEmpty) {
        final Duration wait = _persistMinInterval - DateTime.now().difference(_lastPersistAt);
        if (wait > Duration.zero) {
          await Future<void>.delayed(wait);
        }
        final List<Completer<void>> batch = List<Completer<void>>.from(_persistWaiters);
        _persistWaiters.clear();
        await _writeStateSnapshot();
        _lastPersistAt = DateTime.now();
        for (final Completer<void> completer in batch) {
          if (!completer.isCompleted) {
            completer.complete();
          }
        }
      }
    } finally {
      _persistDraining = false;
      if (_persistWaiters.isNotEmpty) {
        _persistDraining = true;
        unawaited(_drainPersist());
      }
    }
  }

  Future<void> _writeStateSnapshot() async {
    try {
      await _stateFile.parent.create(recursive: true);
      final String encoded = jsonEncode({
        'savedAt': DateTime.now().toIso8601String(),
        'galleries': states.map(
            (int gid, GoogleGalleryUploadState state) => MapEntry<String, dynamic>(gid.toString(), state.toJson())),
      });
      final File tmp = File('${_stateFile.path}.tmp');
      await tmp.writeAsString(encoded, flush: true);
      try {
        await tmp.rename(_stateFile.path);
      } on FileSystemException {
        await _stateFile.writeAsString(encoded, flush: true);
        try {
          await tmp.delete();
        } catch (_) {}
      }
    } catch (e, s) {
      log.error('GoogleDriveUpload: persist state file failed', e, s);
    }
  }

  void _refreshCounters() {
    uploadedGalleryCount.value = states.values.where((s) => s.status == GoogleGalleryUploadState.statusUploaded).length;
    failedGalleryCount.value = states.values.where((s) => s.status == GoogleGalleryUploadState.statusFailed).length;
    pendingGalleryCount.value = states.values
        .where((s) =>
            s.status == GoogleGalleryUploadState.statusPending || s.status == GoogleGalleryUploadState.statusUploading)
        .length;
    queuedGalleryCount.value = _queue.length;
  }

  /// 重启后续传：等待下载任务明细加载完，把上次未完成（pending/uploading）的画廊重新排队。
  Future<void> _resumePendingAfterTasksLoaded() async {
    final List<int> unfinished = states.values
        .where((s) =>
            s.status == GoogleGalleryUploadState.statusPending || s.status == GoogleGalleryUploadState.statusUploading)
        .map((s) => s.gid)
        .toList();
    if (unfinished.isEmpty) {
      return;
    }
    if (!googleDriveSetting.enableAutoUpload.value || !googleDriveAuthService.isAuthorized.value) {
      log.info(
          'GoogleDriveUpload: ${unfinished.length} unfinished upload(s) left for later (disabled or not authorized)');
      return;
    }

    for (int i = 0; i < 120; i++) {
      if (galleryDownloadService.galleryDownloadInfos.isNotEmpty) {
        break;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (galleryDownloadService.galleryDownloadInfos.isEmpty) {
      log.warning('GoogleDriveUpload: download tasks not loaded after 120s, skip auto resume');
      return;
    }

    for (final int gid in unfinished) {
      final GoogleGalleryUploadState state = states[gid]!;
      state.status = GoogleGalleryUploadState.statusPending;
      if (!_queue.contains(gid)) {
        _queue.add(gid);
      }
    }
    log.info('GoogleDriveUpload: resume ${unfinished.length} unfinished upload(s)');
    _refreshCounters();
    _persist();
    _kickWorker();
  }

  /// 画廊下载完成后自动入队（未开启自动上传或未登录 Google 时静默跳过）。
  Future<void> enqueueGallery(int gid) async {
    final GoogleGalleryUploadState? existing = states[gid];
    if (existing != null && existing.directCloud && existing.status != GoogleGalleryUploadState.statusFailed) {
      // 云端直存画廊：图片在下载时已逐张直传 Drive，这里只收口画廊状态。
      final GalleryDownloadedData? gallery = galleryDownloadService.galleries.firstWhereOrNull((g) => g.gid == gid);
      await markDirectGalleryUploaded(gid, totalFiles: gallery?.pageCount ?? existing.totalFiles);
      return;
    }
    if (!googleDriveSetting.enableAutoUpload.value) {
      return;
    }
    if (!googleDriveAuthService.isAuthorized.value) {
      log.info('GoogleDriveUpload: skip gid=$gid because Google account not authorized');
      return;
    }
    if (existing != null && existing.status == GoogleGalleryUploadState.statusFailed) {
      // 失败项允许重新入队
    } else if (existing != null) {
      return;
    }
    final GoogleGalleryUploadState state = existing ?? GoogleGalleryUploadState(gid: gid);
    state.status = GoogleGalleryUploadState.statusPending;
    state.error = null;
    state.updatedAt = DateTime.now().toIso8601String();
    states[gid] = state;
    if (!_queue.contains(gid)) {
      _queue.add(gid);
    }
    log.info('GoogleDriveUpload: enqueue gallery $gid');
    _refreshCounters();
    await _persist();
    _kickWorker();
  }

  /// 把所有已完成下载但尚未上传的画廊加入队列，返回新入队数量。
  Future<int> syncAllCompletedGalleries() async {
    if (!googleDriveAuthService.isAuthorized.value) {
      throw GoogleDriveApiException(401, '请先登录 Google 账号');
    }
    int added = 0;
    for (final GalleryDownloadedData gallery in List<GalleryDownloadedData>.from(galleryDownloadService.galleries)) {
      final GalleryDownloadInfo? info = galleryDownloadService.galleryDownloadInfos[gallery.gid];
      if (info == null || info.downloadProgress.downloadStatus != DownloadStatus.downloaded) {
        continue;
      }
      final GoogleGalleryUploadState? existing = states[gallery.gid];
      if (existing != null && existing.status == GoogleGalleryUploadState.statusUploaded) {
        continue;
      }
      if (existing != null &&
          (existing.status == GoogleGalleryUploadState.statusPending ||
              existing.status == GoogleGalleryUploadState.statusUploading)) {
        if (!_queue.contains(gallery.gid)) {
          _queue.add(gallery.gid);
        }
        continue;
      }
      final GoogleGalleryUploadState state = existing ?? GoogleGalleryUploadState(gid: gallery.gid);
      state.status = GoogleGalleryUploadState.statusPending;
      state.error = null;
      state.updatedAt = DateTime.now().toIso8601String();
      states[gallery.gid] = state;
      if (!_queue.contains(gallery.gid)) {
        _queue.add(gallery.gid);
      }
      added++;
    }
    log.info('GoogleDriveUpload: sync all completed galleries, added=$added, queue=${_queue.length}');
    _refreshCounters();
    await _persist();
    _kickWorker();
    return added;
  }

  /// 把失败项重新排队，返回数量。
  Future<int> retryFailed() async {
    if (!googleDriveAuthService.isAuthorized.value) {
      throw GoogleDriveApiException(401, '请先登录 Google 账号');
    }
    int count = 0;
    for (final GoogleGalleryUploadState state in states.values) {
      if (state.status != GoogleGalleryUploadState.statusFailed) {
        continue;
      }
      state.status = GoogleGalleryUploadState.statusPending;
      state.error = null;
      state.updatedAt = DateTime.now().toIso8601String();
      if (!_queue.contains(state.gid)) {
        _queue.add(state.gid);
      }
      count++;
    }
    if (count > 0) {
      _refreshCounters();
      await _persist();
      _kickWorker();
    }
    return count;
  }

  void _kickWorker() {
    if (_running || _queue.isEmpty) {
      return;
    }
    _running = true;
    unawaited(_workerLoop());
  }

  Future<void> _workerLoop() async {
    try {
      while (_queue.isNotEmpty) {
        final int gid = _queue.removeAt(0);
        await _uploadGallery(gid);
        if (_queue.isNotEmpty) {
          await Future<void>.delayed(_stepDelay);
        }
      }
    } finally {
      _running = false;
      _refreshCounters();
      if (_queue.isNotEmpty) {
        _kickWorker();
      }
    }
  }

  List<File> _collectDownloadedFiles(GalleryDownloadInfo info) {
    final List<File> files = <File>[];
    for (final GalleryImage? image in info.images) {
      if (image == null || image.path == null || image.downloadStatus != DownloadStatus.downloaded) {
        continue;
      }
      if (isGoogleDriveCloudPath(image.path)) {
        // 云端直存图片本地没有文件。
        continue;
      }
      try {
        final String absolutePath =
            GalleryDownloadService.computeImageDownloadAbsolutePathFromRelativePath(image.path!);
        final File file = File(absolutePath);
        if (file.existsSync()) {
          files.add(file);
        }
      } catch (e) {
        log.warning('GoogleDriveUpload: resolve image path failed: ${image.path}', e);
      }
    }
    return files;
  }

  Future<void> _uploadGallery(int gid) async {
    final GoogleGalleryUploadState state = states[gid] ??= GoogleGalleryUploadState(gid: gid);
    GalleryDownloadedData? gallery;
    for (final GalleryDownloadedData candidate in galleryDownloadService.galleries) {
      if (candidate.gid == gid) {
        gallery = candidate;
        break;
      }
    }
    final GalleryDownloadInfo? info = galleryDownloadService.galleryDownloadInfos[gid];
    if (gallery == null || info == null) {
      await _failAndPersist(state, '下载任务明细未加载或画廊不存在');
      return;
    }

    if (state.directCloud) {
      final int downloadedCount =
          info.images.where((GalleryImage? image) => image?.downloadStatus == DownloadStatus.downloaded).length;
      state.totalFiles = gallery.pageCount;
      state.uploadedFiles = downloadedCount;
      state.status = downloadedCount >= gallery.pageCount && gallery.pageCount > 0
          ? GoogleGalleryUploadState.statusUploaded
          : GoogleGalleryUploadState.statusUploading;
      state.error = null;
      state.updatedAt = DateTime.now().toIso8601String();
      await _persist();
      _refreshCounters();
      return;
    }

    final List<File> files = _collectDownloadedFiles(info);
    if (files.isEmpty) {
      await _failAndPersist(state, '没有可上传的已下载图片');
      return;
    }

    state
      ..totalFiles = files.length
      ..status = GoogleGalleryUploadState.statusUploading
      ..error = null
      ..updatedAt = DateTime.now().toIso8601String();
    uploading.value = true;
    currentGallery.value = '${gallery.gid} - ${gallery.title}';
    _refreshCounters();
    await _persist();

    try {
      final GoogleDriveApi api =
          GoogleDriveApi(dio: googleDriveAuthService.dio, tokenProvider: googleDriveAuthService.accessToken);
      final String rootId = await _resolveRootFolderId(api);

      // 云端根目录被改名/换掉后，旧的子目录记录失效，重新上传到新目录。
      if (state.rootFolderId != rootId) {
        state.rootFolderId = rootId;
        state.remoteFolderId = null;
        state.fileIds.clear();
        state.uploadedFileNames.clear();
        state.uploadedFiles = 0;
        await _persist();
      }

      if (state.remoteFolderId == null || state.remoteFolderId!.isEmpty) {
        final String folderName = galleryFolderName(gallery.gid, gallery.title);
        state.remoteFolderId = await api.findOrCreateFolder(name: folderName, parentId: rootId);
        await _persist();
      }

      for (final File file in files) {
        final String name = p.basename(file.path);
        if (state.uploadedFileNames.contains(name)) {
          continue;
        }
        await api.uploadFile(file: file, name: name, folderId: state.remoteFolderId!);
        state.uploadedFileNames.add(name);
        state.uploadedFiles = files.where((f) => state.uploadedFileNames.contains(p.basename(f.path))).length;
        state.updatedAt = DateTime.now().toIso8601String();
        await _persist();
      }

      state
        ..uploadedFiles = files.length
        ..status = GoogleGalleryUploadState.statusUploaded
        ..error = null
        ..updatedAt = DateTime.now().toIso8601String();
      log.info('GoogleDriveUpload: upload gallery $gid success (${files.length} files) -> ${state.remoteFolderId}');
    } catch (e, s) {
      _markFailed(state, e.toString());
      log.error('GoogleDriveUpload: upload gallery $gid failed', e, s);
    } finally {
      uploading.value = false;
      currentGallery.value = '';
      await _persist();
      _refreshCounters();
    }
  }

  Future<void> _failAndPersist(GoogleGalleryUploadState state, String error) async {
    _markFailed(state, error);
    await _persist();
    _refreshCounters();
  }

  void _markFailed(GoogleGalleryUploadState state, String error) {
    state
      ..status = GoogleGalleryUploadState.statusFailed
      ..error = error
      ..updatedAt = DateTime.now().toIso8601String();
    lastError.value = error;
    log.warning('GoogleDriveUpload: gallery ${state.gid} failed: $error');
  }
}
