import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/google_drive_api.dart';
import 'package:jhentai/src/service/google_drive_auth_service.dart';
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

  /// 是否走「云端直存」下载：图片字节直接写入 Drive，本地不落盘图片文件。
  bool directCloud;

  /// 云端直存文件名 → Drive 文件 id（`<serialNo>.<ext>` → fileId）。
  Map<String, String> fileIds;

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
  final Map<int, Future<String>> _galleryFolderFutures = <int, Future<String>>{};
  bool _running = false;

  /// 当前是否开启云端直存（开关打开且已授权 Google）。
  bool get isDirectCloudActive =>
      googleDriveSetting.enableDirectCloudDownload.value && googleDriveAuthService.isAuthorized.value;

  /// 该画廊是否走云端直存（已开始直存下载）。
  bool isCloudDirectGallery(int gid) => states[gid]?.directCloud == true;

  GoogleDriveApi _newApi() =>
      GoogleDriveApi(dio: googleDriveAuthService.dio, tokenProvider: googleDriveAuthService.accessToken);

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

  /// 云端直存：确保 `<目标路径>/<gid - title>` 文件夹存在（并发调用共享同一个 Future）。
  Future<String> ensureGalleryFolder(int gid, String title) {
    return _galleryFolderFutures.putIfAbsent(gid, () async {
      try {
        final GoogleDriveApi api = _newApi();
        final String rootId = await _resolveRootFolderId(api);
        final GoogleGalleryUploadState state = states[gid] ??= GoogleGalleryUploadState(gid: gid);
        if (state.rootFolderId != rootId) {
          state.rootFolderId = rootId;
          state.remoteFolderId = null;
          state.fileIds.clear();
          state.uploadedFileNames.clear();
          state.uploadedFiles = 0;
        }
        state.directCloud = true;
        state.status = GoogleGalleryUploadState.statusUploading;
        if (state.remoteFolderId == null || state.remoteFolderId!.isEmpty) {
          final String folderName = galleryFolderName(gid, title);
          state.remoteFolderId = await api.findOrCreateFolder(name: folderName, parentId: rootId);
          state.updatedAt = DateTime.now().toIso8601String();
          await _persist();
          _refreshCounters();
          log.info(
              'GoogleDriveDirect: gallery $gid folder ready -> ${state.remoteFolderId} (parent=${googleDriveSetting.folderName.value})');
        }
        return state.remoteFolderId!;
      } finally {
        _galleryFolderFutures.remove(gid);
      }
    });
  }

  /// 该画廊云端文件夹里已知已上传的文件 id（用于断点续传 / BT 导入失败恢复时避免重复上传）。
  String? knownDirectFileId(int gid, String fileName) {
    final String? id = states[gid]?.fileIds[fileName];
    return (id == null || id.isEmpty) ? null : id;
  }

  /// 云端直存：把单张图片字节直接上传到画廊云端文件夹，返回 Drive 文件 id。
  Future<String> uploadImageBytes({
    required int gid,
    required String title,
    required String fileName,
    required List<int> bytes,
    CancelToken? cancelToken,
  }) async {
    final String folderId = await ensureGalleryFolder(gid, title);
    final GoogleGalleryUploadState state = states[gid]!;
    final String? knownId = state.fileIds[fileName];
    if (knownId != null && knownId.isNotEmpty) {
      // 同一画廊重启续传/重试时该文件已经传过，复用已有 fileId，不重复占用 Drive 空间。
      state.directCloud = true;
      if (!state.uploadedFileNames.contains(fileName)) {
        state.uploadedFileNames.add(fileName);
      }
      state.uploadedFiles = state.uploadedFileNames.length;
      state.updatedAt = DateTime.now().toIso8601String();
      await _persist();
      _refreshCounters();
      return knownId;
    }
    final GoogleDriveApi api = _newApi();
    final String fileId = await api.uploadBytes(
      bytes: bytes,
      name: fileName,
      folderId: folderId,
      mimeType: GoogleDriveApi.mimeTypeForFileName(fileName),
      cancelToken: cancelToken,
    );
    state.directCloud = true;
    state.fileIds[fileName] = fileId;
    if (!state.uploadedFileNames.contains(fileName)) {
      state.uploadedFileNames.add(fileName);
    }
    state.uploadedFiles = state.uploadedFileNames.length;
    state.updatedAt = DateTime.now().toIso8601String();
    await _persist();
    _refreshCounters();
    return fileId;
  }

  /// 云端直存：画廊全部图片下载并直传完成后更新状态计数。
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

  /// 云端直存：阅读/封面按需下载 Drive 图片字节。
  Future<Uint8List> downloadImageBytes(String fileId, {CancelToken? cancelToken}) {
    return _newApi().downloadBytes(fileId, cancelToken: cancelToken);
  }

  /// F88：列出画廊云端文件夹里的文件（用于导入 GitHub Actions 中转上传的图片）。
  Future<Map<String, String>> listDirectGalleryFiles(int gid, String title) async {
    final GoogleDriveApi api = _newApi();
    final String rootId = await _resolveRootFolderId(api);
    final String folderName = galleryFolderName(gid, title);
    final String? folderId = await api.findFolder(folderName, parentId: rootId);
    if (folderId == null || folderId.isEmpty) {
      return <String, String>{};
    }
    final List<GoogleDriveFileSummary> files = await api.listFilesInFolder(folderId);
    final Map<String, String> result = <String, String>{};
    for (final GoogleDriveFileSummary file in files) {
      if (file.mimeType == 'application/vnd.google-apps.folder') {
        continue;
      }
      result[file.name] = file.id;
    }
    return result;
  }

  /// F88：登记云端中转已上传到画廊文件夹的图片 fileId，后续阅读/续传直接复用。
  Future<void> registerDirectGalleryFiles(int gid, String title, Map<String, String> fileIds) async {
    await ensureGalleryFolder(gid, title);
    final GoogleGalleryUploadState state = states[gid]!;
    state.directCloud = true;
    state.fileIds.addAll(fileIds);
    state.uploadedFileNames = fileIds.keys.toList();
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
