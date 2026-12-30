import 'dart:async';
import 'dart:typed_data';

import 'package:animate_do/animate_do.dart';
import 'package:extended_image/extended_image.dart';

// ignore: implementation_imports
import 'package:extended_image_library/src/network/network_image_io.dart' as network_image_io;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/image_disk_cache_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/cookie_util.dart';
import 'dart:io' as io;

import 'dart:ui' as ui;

import '../service/gallery_download_service.dart';
import '../service/google_drive_upload_service.dart';
import '../utils/gallery_cover_attach_util.dart';
import '../utils/google_drive_cloud_path.dart';
import '../utils/read_image_cache_key.dart';

typedef LoadingProgressWidgetBuilder = Widget Function(double);
typedef FailedWidgetBuilder = Widget Function(ExtendedImageState state);
typedef DownloadingWidgetBuilder = Widget Function();
typedef PausedWidgetBuilder = Widget Function();
typedef LoadingWidgetBuilder = Widget Function();
typedef CompletedWidgetBuilder = Widget? Function(ExtendedImageState state);

class EHImage extends StatefulWidget {
  final GalleryImage galleryImage;
  final bool autoLayout;
  final double? containerHeight;
  final double? containerWidth;
  final Color? containerColor;
  final BoxFit fit;
  final bool enableSlideOutPage;
  final BorderRadius borderRadius;
  final Object? heroTag;
  final bool clearMemoryCacheWhenDispose;
  final List<BoxShadow>? shadows;
  final bool forceFadeIn;
  final int? maxBytes;

  /// Decode target size passed to the image provider. The reading page sets
  /// [cacheWidth] to the display width in physical pixels (NeeView's
  /// "limit source size" behaviour) so huge scans are not decoded at full
  /// resolution while scrolling.
  final int? cacheWidth;
  final int? cacheHeight;

  /// Skip the per-image fade-in animation so a page shows as soon as it is
  /// decoded (continuous reading should not wait for a fade).
  final bool disableFadeIn;

  final LoadingProgressWidgetBuilder? loadingProgressWidgetBuilder;
  final FailedWidgetBuilder? failedWidgetBuilder;
  final DownloadingWidgetBuilder? downloadingWidgetBuilder;
  final PausedWidgetBuilder? pausedWidgetBuilder;
  final LoadingWidgetBuilder? loadingWidgetBuilder;
  final CompletedWidgetBuilder? completedWidgetBuilder;
  final bool disableAnimation;

  /// If true, an animated image only plays its animation while it is visible in
  /// the viewport; otherwise it stays on its static first frame. This is meant
  /// for the main image of a reading page, where many off-screen images are kept
  /// alive by the scroll cache extent.
  final bool animateOnlyWhenVisible;

  /// F116: 阅读页图片启用 10GB LRU 本地磁盘缓存（read_image_cache）。
  /// 在线图片按稳定 key 落盘，退出阅读页/重启应用后直接命中本地文件，不再重新下载；
  /// 缩略图/列表封面不开启，避免把 10GB 缓存塞满小图。
  final bool enableReadDiskCache;

  /// Gallery this image belongs to, when known. Mirror image proxies are picked
  /// per target host; with the gid the proxy of the mirror that served this
  /// gallery's pages is preferred, so a thumbnail never ends up on a proxy that
  /// refuses its host (`proxy.moonchan.xyz` → `*.hath.network` = 403).
  final int? galleryGid;

  const EHImage({
    Key? key,
    required this.galleryImage,
    this.autoLayout = false,
    this.containerHeight,
    this.containerWidth,
    this.containerColor,
    this.fit = BoxFit.contain,
    this.enableSlideOutPage = false,
    this.borderRadius = BorderRadius.zero,
    this.heroTag,
    this.clearMemoryCacheWhenDispose = false,
    this.shadows,
    this.forceFadeIn = false,
    this.maxBytes,
    this.cacheWidth,
    this.cacheHeight,
    this.disableFadeIn = false,
    this.disableAnimation = false,
    this.animateOnlyWhenVisible = false,
    this.enableReadDiskCache = false,
    this.galleryGid,
    this.loadingProgressWidgetBuilder,
    this.failedWidgetBuilder,
    this.downloadingWidgetBuilder,
    this.pausedWidgetBuilder,
    this.loadingWidgetBuilder,
    this.completedWidgetBuilder,
  }) : super(key: key);

  const EHImage.autoLayout({
    Key? key,
    required this.galleryImage,
    this.autoLayout = true,
    this.containerHeight,
    this.containerWidth,
    this.containerColor,
    this.fit = BoxFit.contain,
    this.enableSlideOutPage = false,
    this.borderRadius = BorderRadius.zero,
    this.heroTag,
    this.clearMemoryCacheWhenDispose = false,
    this.shadows,
    this.forceFadeIn = false,
    this.maxBytes,
    this.cacheWidth,
    this.cacheHeight,
    this.disableFadeIn = false,
    this.disableAnimation = false,
    this.animateOnlyWhenVisible = false,
    this.enableReadDiskCache = false,
    this.galleryGid,
    this.loadingProgressWidgetBuilder,
    this.failedWidgetBuilder,
    this.downloadingWidgetBuilder,
    this.pausedWidgetBuilder,
    this.loadingWidgetBuilder,
    this.completedWidgetBuilder,
  }) : super(key: key);

  @override
  State<EHImage> createState() => _EHImageState();
}

class _EHImageState extends State<EHImage> {
  // The gate is shared per-image across widget instances. A cached codec can
  // outlive the widget that created it (the image cache holds the completer),
  // so a per-widget gate would be left permanently paused when its widget is
  // disposed while the codec is parked on it, freezing the animation even
  // after the image scrolls back into view.
  late final EHImageAnimationGate _gate = EHImageAnimationGateRegistry.gateFor(_imageKey);

  String get _imageKey => widget.galleryImage.path ?? widget.galleryImage.url;

  /// 临时诊断：记录网络图从「开始加载」到「成功/失败」，用来确认在线阅读的图
  /// 到底有没有真正取到字节（而不是停在解析阶段）。
  String? _lastLoggedUrl;

  /// 云盘直读记录解析失败时的重试（例如刚登录时 rclone 挂载盘 `G:` 尚未就绪）。
  Timer? _cloudResolveRetryTimer;
  int _cloudResolveRetryCount = 0;

  /// 已成功显示（内存/磁盘缓存命中或挂载盘读到）的云盘路径，避免 G: 仍未挂载时后台每 2 秒空转解析。
  String? _cloudDisplayedPath;

  @override
  void initState() {
    super.initState();
    if (widget.animateOnlyWhenVisible && !widget.disableAnimation && _canBeAnimated) {
      _startVisibilityCheck();
    }
  }

  @override
  void didUpdateWidget(covariant EHImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.galleryImage.path != widget.galleryImage.path) {
      _cloudResolveRetryCount = 0;
      _cloudDisplayedPath = null;
      _cloudResolveRetryTimer?.cancel();
      _cloudResolveRetryTimer = null;
    }
  }

  @override
  void dispose() {
    _cloudResolveRetryTimer?.cancel();
    super.dispose();
  }

  void _scheduleCloudResolveRetry() {
    if (_cloudResolveRetryTimer != null) {
      return;
    }
    _cloudResolveRetryTimer = Timer(const Duration(seconds: 2), () {
      _cloudResolveRetryTimer = null;
      _cloudResolveRetryCount++;
      if (mounted) {
        setState(() {});
      }
    });
  }

  /// Whether this image could be an animated webp/gif. Network images can't be
  /// told apart before decoding, so they are treated as potentially animated.
  bool get _canBeAnimated {
    final String? path = widget.galleryImage.path;
    if (path == null) {
      return true;
    }
    final String lowerPath = path.toLowerCase();
    return lowerPath.endsWith('.webp') || lowerPath.endsWith('.gif');
  }

  /// Re-checks visibility after every frame while frames are being produced.
  /// Off-screen animated images are paused (and frozen on their static frame),
  /// which stops the expensive multi-frame decoding of cached-out images.
  void _startVisibilityCheck() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final bool visible = _isVisible();
      _gate.setPaused(!visible);
      _startVisibilityCheck();
    });
  }

  bool _isVisible() {
    final RenderObject? renderObject = context.findRenderObject();
    if (renderObject == null || !renderObject.attached || renderObject is! RenderBox || !renderObject.hasSize) {
      return true;
    }
    final RenderAbstractViewport? viewport = RenderAbstractViewport.maybeOf(renderObject);
    if (viewport == null || viewport is! RenderBox) {
      return true;
    }
    final RenderBox viewportBox = viewport as RenderBox;
    final Rect boundsInViewport = MatrixUtils.transformRect(
      renderObject.getTransformTo(viewportBox),
      renderObject.paintBounds,
    );
    return boundsInViewport.overlaps(Offset.zero & viewportBox.size);
  }

  @override
  Widget build(BuildContext context) {
    final String? storedPath = widget.galleryImage.path;
    final bool isCloudDirect = isGoogleDriveCloudPath(storedPath);

    /// F125：云端直存模式下旧 `download\...` 记录的文件实际在挂载盘同一相对路径；
    /// 纯内存映射后与 `gdrive:` 一样走云端直读（否则会被本地存储门禁拦成云朵叉号占位符）。
    /// 仅对已下载图片映射，paused/downloading 仍走 buildFileImage 的加载态。
    final String? legacyCloudMountedPath = !isCloudDirect &&
            galleryDownloadService.isCloudDirectDownloadActive &&
            widget.galleryImage.downloadStatus == DownloadStatus.downloaded
        ? googleDriveUploadService.resolveMountedPathForLegacyLocalPath(storedPath)
        : null;
    /// 云端直存写入 DB 的是挂载盘绝对路径（G:\...），不是 gdrive: 前缀也不是旧 download\
    /// 相对路径；已下载图片必须同样走云端直读缓存，不能落回 buildFileImage 直接同步读挂载盘。
    final String? mountedDriveAbsolutePath = !isCloudDirect &&
            widget.galleryImage.downloadStatus == DownloadStatus.downloaded
        ? googleDriveUploadService.resolveMountedDriveAbsolutePath(storedPath)
        : null;
    final bool usesCloudDirectRead =
        isCloudDirect || legacyCloudMountedPath != null || mountedDriveAbsolutePath != null;
    final String? resolvedMountedPath = isCloudDirect
        ? googleDriveUploadService.resolveMountedPathForCloudPath(storedPath, gid: widget.galleryGid)
        : (legacyCloudMountedPath ?? mountedDriveAbsolutePath);
    if (usesCloudDirectRead && resolvedMountedPath != null) {
      _cloudResolveRetryCount = 0;
    }
    /// 不在这里探测挂载盘（`Directory(...).existsSync()`）：G: 是 rclone WinFsp 网络盘，
    /// build 里的同步探测会卡住 UI isolate；解析失败统一靠重试次数收口（10 次 × 2s）。
    final bool cloudAlreadyDisplayed = usesCloudDirectRead && _cloudDisplayedPath == storedPath;
    final bool cloudDirectWaiting =
        usesCloudDirectRead && !cloudAlreadyDisplayed && resolvedMountedPath == null && _cloudResolveRetryCount < 10;
    if (cloudDirectWaiting) {
      _scheduleCloudResolveRetry();
    }

    Widget child;
    if (advancedSetting.inNoImageMode.isTrue) {
      child = const SizedBox();
    } else if (usesCloudDirectRead) {
      child = _buildCloudDirectImage(context, storedPath!, resolvedMountedPath, cloudDirectWaiting);
    } else if (shouldLoadGalleryImageFromFile(widget.galleryImage)) {
      child = buildFileImage(context);
    } else {
      child = buildNetworkImage(context);
    }

    if (widget.heroTag != null && styleSetting.isInMobileLayout) {
      child = Hero(tag: widget.heroTag!, child: child);
    }

    if (widget.autoLayout) {
      return LayoutBuilder(
        builder: (_, constraints) => Container(
          height: constraints.maxHeight,
          width: constraints.maxWidth,
          decoration: BoxDecoration(color: widget.containerColor, borderRadius: widget.borderRadius),
          child: child,
        ),
      );
    }

    return Container(
      height: widget.containerHeight,
      width: widget.containerWidth,
      decoration: BoxDecoration(color: widget.containerColor, borderRadius: widget.borderRadius),
      child: child,
    );
  }

  Widget buildNetworkImage(BuildContext context) {
    final String rawUrl = _replaceEXUrl(widget.galleryImage.url);
    final bool useReadCache = widget.enableReadDiskCache;
    // F127: 阅读页不再只押注镜像单点代理。候选列表把原始直链放第一位，
    // 镜像代理作为失败回退；旧的已改写代理 URL 也会先反解回原始直链。
    final List<String> readCandidates = useReadCache
        ? mirrorDownloadService.imageDownloadCandidateUrls(
            widget.galleryGid ?? 0,
            rawUrl,
            allowProxy:
                mirrorDownloadSetting.enableMirrorBrowse.isTrue || mirrorDownloadSetting.enableMirrorDownload.isTrue,
          )
        : const <String>[];
    final String url = useReadCache && readCandidates.isNotEmpty ? readCandidates.first : _rewriteMirrorImageUrl(rawUrl);
    final bool useGate = widget.animateOnlyWhenVisible && !widget.disableAnimation;
    final Map<String, String>? headers = _networkImageHeaders(url);

    final ImageProvider provider;
    if (useReadCache) {
      final String cacheKey = computeReadImageCacheKey(url: rawUrl, gid: widget.galleryGid);
      provider = _ReadCacheImageProvider(
        debugUrl: url,
        cacheKey: cacheKey,
        gate: useGate ? _gate : null,
        printError: kDebugMode,
        loader: (StreamController<ImageChunkEvent>? chunkEvents) => _loadReadCacheBytes(
          cacheKey: cacheKey,
          url: url,
          candidateUrls: readCandidates,
          chunkEvents: chunkEvents,
        ),
      );
    } else {
      provider = useGate
          ? _GateExtendedNetworkImageProvider(url,
              cache: true, printError: kDebugMode, headers: headers, gate: _gate)
          : ExtendedNetworkImageProvider(url,
              cache: true, printError: kDebugMode, headers: headers);
    }

    return ExtendedImage(
      image: ExtendedResizeImage.resizeIfNeeded(
        provider: provider,
        maxBytes: widget.maxBytes,
        cacheWidth: widget.cacheWidth,
        cacheHeight: widget.cacheHeight,
      ),
      fit: widget.fit,
      height: widget.containerHeight,
      width: widget.containerWidth,
      enableLoadState: true,
      handleLoadingProgress: widget.loadingProgressWidgetBuilder != null,
      enableSlideOutPage: widget.enableSlideOutPage,
      clearMemoryCacheWhenDispose: widget.clearMemoryCacheWhenDispose,
      loadStateChanged: (ExtendedImageState state) {
        if (state.extendedImageLoadState == LoadState.failed) {
          log.error(
              'EHImage load failed, url=$url, origin=${widget.galleryImage.url}');
        } else if (state.extendedImageLoadState == LoadState.completed && _lastLoggedUrl != url) {
          _lastLoggedUrl = url;
          log.info('EHImage load completed, url=$url');
        }
        switch (state.extendedImageLoadState) {
          case LoadState.loading:
            return widget.loadingProgressWidgetBuilder != null
                ? widget.loadingProgressWidgetBuilder!.call(_computeLoadingProgress(state.loadingProgress, state.extendedImageInfo))
                : Center(child: UIConfig.loadingAnimation(context));
          case LoadState.failed:
            return widget.failedWidgetBuilder?.call(state) ??
                Center(
                  child: GestureDetector(child: const Icon(Icons.broken_image_outlined), onTap: state.reLoadImage),
                );
          case LoadState.completed:
            state.returnLoadStateChangedWidget = true;

            Widget child = widget.completedWidgetBuilder?.call(state) ?? _buildExtendedRawImage(state);

            if (widget.borderRadius != BorderRadius.zero) {
              child = ClipRRect(child: child, borderRadius: widget.borderRadius);
            }

            if (state.slidePageState != null) {
              child = ExtendedImageSlidePageHandler(child: child, extendedImageSlidePageState: state.slidePageState);
            }

            child = Center(
              child: Container(
                decoration: BoxDecoration(boxShadow: widget.shadows, borderRadius: widget.borderRadius),
                child: child,
              ),
            );

            if (widget.disableFadeIn) {
              return child;
            }
            return widget.forceFadeIn || !state.wasSynchronouslyLoaded ? child.fadeIn() : child;
        }
      },
    );
  }

  /// F116 云端直读图片：先查 10GB 本地阅读缓存 `read_image_cache`，命中直接渲染，
  /// 没命中再异步读取挂载盘 `G:` 文件并写回缓存。退出阅读页/重启后不再重新向 Drive 取图。
  Widget _buildCloudDirectImage(
    BuildContext context,
    String storedPath,
    String? resolvedMountedPath,
    bool waiting,
  ) {
    final String cacheKey = computeCloudReadImageCacheKey(storedPath);
    final String lowerPath = storedPath.toLowerCase();
    final bool animatedFile = lowerPath.endsWith('.webp') || lowerPath.endsWith('.gif');
    final bool useGate = widget.animateOnlyWhenVisible && !widget.disableAnimation && animatedFile;
    final ImageProvider provider = _ReadCacheImageProvider(
      debugUrl: storedPath,
      cacheKey: cacheKey,
      gate: useGate ? _gate : null,
      printError: kDebugMode,
      loader: (StreamController<ImageChunkEvent>? _) => _loadCloudDirectBytes(
        cacheKey: cacheKey,
        mountedPath: resolvedMountedPath,
      ),
    );

    return ExtendedImage(
      key: ValueKey<String>('cloud:$cacheKey:${resolvedMountedPath ?? 'pending'}:$_cloudResolveRetryCount'),
      image: ExtendedResizeImage.resizeIfNeeded(
        provider: provider,
        maxBytes: widget.maxBytes,
        cacheWidth: widget.cacheWidth,
        cacheHeight: widget.cacheHeight,
      ),
      fit: widget.fit,
      height: widget.containerHeight,
      width: widget.containerWidth,
      enableLoadState: true,
      enableSlideOutPage: widget.enableSlideOutPage,
      borderRadius: widget.borderRadius,
      shape: BoxShape.rectangle,
      clearMemoryCacheWhenDispose: widget.clearMemoryCacheWhenDispose,
      loadStateChanged: (ExtendedImageState state) {
        switch (state.extendedImageLoadState) {
          case LoadState.loading:
            return widget.loadingWidgetBuilder?.call() ?? Center(child: UIConfig.loadingAnimation(context));
          case LoadState.failed:
            if (waiting) {
              return widget.loadingWidgetBuilder?.call() ?? Center(child: UIConfig.loadingAnimation(context));
            }
            return widget.failedWidgetBuilder?.call(state) ??
                const Center(child: Icon(Icons.broken_image_outlined));
          case LoadState.completed:
            state.returnLoadStateChangedWidget = true;
            _cloudDisplayedPath = storedPath;

            Widget child = widget.completedWidgetBuilder?.call(state) ?? _buildExtendedRawImage(state);
            child = ClipRRect(child: child, borderRadius: widget.borderRadius);

            if (state.slidePageState != null) {
              child = ExtendedImageSlidePageHandler(child: child, extendedImageSlidePageState: state.slidePageState);
            }

            if (widget.disableFadeIn) {
              return Center(
                child: Container(
                  decoration: BoxDecoration(boxShadow: widget.shadows, borderRadius: widget.borderRadius),
                  child: child,
                ),
              );
            }

            return FadeIn(
              child: Center(
                child: Container(
                  decoration: BoxDecoration(boxShadow: widget.shadows, borderRadius: widget.borderRadius),
                  child: child,
                ),
              ),
            );
        }
      },
      filterQuality: FilterQuality.medium,
    );
  }

  Future<Uint8List?> _loadReadCacheBytes({
    required String cacheKey,
    required String url,
    List<String>? candidateUrls,
    StreamController<ImageChunkEvent>? chunkEvents,
  }) async {
    final Uint8List? cached = await imageDiskCacheService.get(cacheKey);
    if (cached != null && cached.isNotEmpty) {
      _logReadCacheHit(cacheKey);
      return cached;
    }
    final List<String> urls = <String>[
      url,
      ...?candidateUrls?.where((String candidate) => candidate != url),
    ];
    for (int i = 0; i < urls.length; i++) {
      final String candidate = urls[i];
      final Uri? uri = Uri.tryParse(candidate);
      if (uri == null) {
        continue;
      }
      final Uint8List? bytes = await _fetchImageBytes(
        uri,
        _networkImageHeaders(candidate),
        chunkEvents,
      );
      if (bytes != null && bytes.isNotEmpty) {
        if (i > 0) {
          log.info('Read image succeeded via fallback candidate ${i + 1}/${urls.length}, url=$candidate');
        }
        _logReadCacheSaved(cacheKey);
        unawaited(imageDiskCacheService.put(cacheKey, bytes));
        return bytes;
      }
    }
    return null;
  }

  Future<Uint8List?> _loadCloudDirectBytes({
    required String cacheKey,
    required String? mountedPath,
  }) async {
    final Uint8List? cached = await imageDiskCacheService.get(cacheKey);
    if (cached != null && cached.isNotEmpty) {
      _logReadCacheHit(cacheKey);
      return cached;
    }
    if (mountedPath == null || mountedPath.isEmpty) {
      return null;
    }
    try {
      final Uint8List bytes = await io.File(mountedPath).readAsBytes();
      if (bytes.isEmpty) {
        return null;
      }
      _logReadCacheSaved(cacheKey);
      unawaited(imageDiskCacheService.put(cacheKey, bytes));
      return bytes;
    } catch (e) {
      log.warning('Cloud direct read mounted image failed: path=$mountedPath, error=$e');
      return null;
    }
  }

  Future<Uint8List?> _fetchImageBytes(
    Uri uri,
    Map<String, String>? headers,
    StreamController<ImageChunkEvent>? chunkEvents,
  ) async {
    final io.HttpClient client = io.HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      Object? lastError;
      for (int attempt = 0; attempt < 3; attempt++) {
        try {
          final io.HttpClientRequest request = await client.getUrl(uri);
          if (headers != null) {
            for (final MapEntry<String, String> entry in headers.entries) {
              request.headers.add(entry.key, entry.value);
            }
          }
          final io.HttpClientResponse response = await request.close();
          if (response.statusCode != io.HttpStatus.ok) {
            await response.drain<List<int>>();
            lastError = 'HTTP ${response.statusCode}';
          } else {
            final int? expectedTotalBytes = response.contentLength > 0 ? response.contentLength : null;
            final BytesBuilder builder = BytesBuilder(copy: false);
            int received = 0;
            await for (final List<int> chunk in response) {
              builder.add(chunk);
              received += chunk.length;
              if (chunkEvents != null && !chunkEvents.isClosed) {
                try {
                  chunkEvents.add(ImageChunkEvent(
                    cumulativeBytesLoaded: received,
                    expectedTotalBytes: expectedTotalBytes,
                  ));
                } catch (_) {}
              }
            }
            final Uint8List bytes = builder.takeBytes();
            if (bytes.isNotEmpty) {
              return bytes;
            }
            lastError = 'empty response';
          }
        } catch (e) {
          lastError = e;
        }
        if (attempt < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      }
      if (kDebugMode) {
        log.debug('Read cache image fetch failed, url=$uri, error=$lastError');
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Widget buildFileImage(BuildContext context) {
    if (widget.galleryImage.downloadStatus == DownloadStatus.paused) {
      return widget.pausedWidgetBuilder?.call() ?? const Center(child: CircularProgressIndicator());
    }

    if (widget.galleryImage.downloadStatus == DownloadStatus.downloading) {
      return widget.downloadingWidgetBuilder?.call() ?? const Center(child: CircularProgressIndicator());
    }

    final String resolvedPath = _resolveLocalOrDownloadPath(widget.galleryImage.path!);
    // 本地下载根目录（可能是离线 SMB 符号链接）探测不可用时只显示占位，
    // 绝不构造 FileImageProvider 去碰网络盘——否则阅读滚动几张图就会阻塞 IO 线程池卡死窗口。
    // probeLocalDownloadStorage 每 15 秒复测，恢复后这里通过 Obx 自动重新加载真实图片。
    return Obx(() {
      if (!galleryDownloadService.isLocalStoragePathAvailable(resolvedPath)) {
        return Center(
          child: GestureDetector(
            onTap: () => galleryDownloadService.probeLocalDownloadStorage(force: true),
            child: const Tooltip(
              message: '本地下载目录暂不可用，点击重试',
              child: Icon(Icons.cloud_off_outlined, color: Colors.grey, size: 48),
            ),
          ),
        );
      }
      return _buildFileImageContent(context, resolvedPath);
    });
  }

  Widget _buildFileImageContent(BuildContext context, String resolvedPath) {
    final io.File file = io.File(resolvedPath);
    final String lowerPath = widget.galleryImage.path!.toLowerCase();
    final bool isAnimatedFile = lowerPath.endsWith('.webp') || lowerPath.endsWith('.gif');

    final ImageProvider provider;
    if (widget.disableAnimation && isAnimatedFile) {
      provider = _SingleFrameExtendedFileImageProvider(file);
    } else if (widget.animateOnlyWhenVisible && !widget.disableAnimation && isAnimatedFile) {
      provider = _GateExtendedFileImageProvider(file, _gate);
    } else {
      provider = ExtendedFileImageProvider(file);
    }

    return ExtendedImage(
      image: ExtendedResizeImage.resizeIfNeeded(
        provider: provider,
        maxBytes: widget.maxBytes,
        cacheWidth: widget.cacheWidth,
        cacheHeight: widget.cacheHeight,
      ),
      fit: widget.fit,
      height: widget.containerHeight,
      width: widget.containerWidth,
      enableLoadState: widget.loadingWidgetBuilder != null || widget.failedWidgetBuilder != null || widget.completedWidgetBuilder != null,
      enableSlideOutPage: widget.enableSlideOutPage,
      borderRadius: widget.borderRadius,
      shape: BoxShape.rectangle,
      clearMemoryCacheWhenDispose: widget.clearMemoryCacheWhenDispose,
      loadStateChanged: (ExtendedImageState state) {
        switch (state.extendedImageLoadState) {
          case LoadState.loading:
            return widget.loadingWidgetBuilder != null ? widget.loadingWidgetBuilder!.call() : Center(child: UIConfig.loadingAnimation(context));
          case LoadState.failed:
            return widget.failedWidgetBuilder?.call(state) ??
                Center(
                  child: GestureDetector(child: const Icon(Icons.broken_image_outlined), onTap: state.reLoadImage),
                );
          case LoadState.completed:
            state.returnLoadStateChangedWidget = true;

            Widget child = widget.completedWidgetBuilder?.call(state) ?? _buildExtendedRawImage(state);

            child = ClipRRect(child: child, borderRadius: widget.borderRadius);

            if (state.slidePageState != null) {
              child = ExtendedImageSlidePageHandler(child: child, extendedImageSlidePageState: state.slidePageState);
            }

            if (widget.disableFadeIn) {
              return Center(
                child: Container(
                  decoration: BoxDecoration(boxShadow: widget.shadows, borderRadius: widget.borderRadius),
                  child: child,
                ),
              );
            }

            return FadeIn(
              child: Center(
                child: Container(
                  decoration: BoxDecoration(boxShadow: widget.shadows, borderRadius: widget.borderRadius),
                  child: child,
                ),
              ),
            );
        }
      },
      filterQuality: FilterQuality.medium,
    );
  }

  double _computeLoadingProgress(ImageChunkEvent? loadingProgress, ImageInfo? extendedImageInfo) {
    if (loadingProgress == null) {
      return 0.01;
    }

    int cur = loadingProgress.cumulativeBytesLoaded;
    int? total = extendedImageInfo?.sizeBytes;
    int? compressed = loadingProgress.expectedTotalBytes;
    return cur / (compressed ?? total ?? cur * 100);
  }

  /// replace image host: exhentai.org -> ehgt.org
  String _replaceEXUrl(String url) {
    Uri rawUri = Uri.parse(url);
    String host = rawUri.host;
    if (host != 's.exhentai.org') {
      return url;
    }

    Uri newUri = rawUri.replace(host: 'ehgt.org');
    return newUri.toString();
  }

  /// 镜像浏览模式下，详情页封面、历史记录封面等仍可能带原站图片域名
  /// （`ehgt.org` / `*.exhentai.org` / `*.hath.network`），桌面直连会被阻断，
  /// 再落到失效代理就整页裂图。统一改写到已启用镜像里**放行该目标域**的图片反代。
  ///
  /// 选择逻辑全在 [MirrorDownloadService.resolveDisplayImageUrl]：
  /// 反代的白名单各不相同（`proxy.moonchan.xyz` 拒绝 `*.hath.network`），
  /// 这里不再固定偏好某一个代理域。
  String _rewriteMirrorImageUrl(String url) {
    return mirrorDownloadService.resolveDisplayImageUrl(
      url,
      gid: widget.galleryGid,
    );
  }

  /// EX 专属画廊的缩略图来自 `s.exhentai.org`（反代 URL 的 `proxy_host` 也是
  /// `s.exhentai.org`），ExHentai 要求登录 Cookie，不带会 403，表现为列表与
  /// 详情页所有 EX 缩略图裂图。只有月岛反代入口或原站 exhentai.org 才附带，
  /// 其它镜像域名不传 Cookie。
  Map<String, String>? _networkImageHeaders(String url) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) {
      return null;
    }
    final String host = uri.host.toLowerCase();
    final String? proxyHost = uri.queryParameters['proxy_host']?.toLowerCase();
    if (proxyHost != null) {
      if (!MirrorSiteConfig.knownReverseProxyHosts.contains(host)) {
        return null;
      }
      if (proxyHost != 'exhentai.org' && !proxyHost.endsWith('.exhentai.org')) {
        return null;
      }
    } else if (host != 'exhentai.org' && !host.endsWith('.exhentai.org')) {
      return null;
    }
    try {
      final String cookie = CookieUtil.parse2String(ehRequest.cookies);
      if (cookie.isEmpty) {
        return null;
      }
      return <String, String>{
        io.HttpHeaders.cookieHeader: cookie,
        // 反代/ExHentai 缩略图校验浏览器 UA 与 Referer；Dart 默认 UA 会被 403。
        io.HttpHeaders.userAgentHeader: MirrorDownloadService.browserUserAgent,
        io.HttpHeaders.refererHeader: 'https://exhentai.org/',
      };
    } catch (_) {
      return null;
    }
  }

  Widget _buildExtendedRawImage(ExtendedImageState state) {
    FittedSizes fittedSizes = applyBoxFit(
      widget.fit,
      Size(state.extendedImageInfo!.image.width.toDouble(), state.extendedImageInfo!.image.height.toDouble()),
      Size(widget.containerWidth ?? double.infinity, widget.containerHeight ?? double.infinity),
    );

    return ExtendedRawImage(
      image: state.extendedImageInfo?.image,
      height: fittedSizes.destination.height == 0 ? null : fittedSizes.destination.height,
      width: fittedSizes.destination.width == 0 ? null : fittedSizes.destination.width,
      scale: state.extendedImageInfo?.scale ?? 1.0,
      fit: widget.fit,
    );
  }
}

/// Local gallery covers may store absolute paths (extra scan roots). Download images use relative paths under visible dir.
String _resolveLocalOrDownloadPath(String storedPath) {
  return resolveGalleryImageAbsolutePath(storedPath);
}

/// A live switch shared between an animated image's codec and its visibility
/// checker. When [paused] is true, the codec stops decoding new frames, so the
/// animation freezes on the current frame until it is resumed.
class EHImageAnimationGate {
  bool _paused = false;
  Completer<void>? _resumeCompleter;

  bool get paused => _paused;

  void setPaused(bool value) {
    if (_paused == value) {
      return;
    }
    _paused = value;
    if (!value) {
      _resumeCompleter?.complete();
      _resumeCompleter = null;
    }
  }

  /// Completes once the gate is no longer paused.
  Future<void> whenResumed() {
    if (!_paused) {
      return Future.value();
    }
    return (_resumeCompleter ??= Completer<void>()).future;
  }
}

/// Maps a stable image key (local path or network url) to its shared animation
/// gate. A codec can outlive the EHImage widget that created it, so every
/// widget for the same cached image must control the same gate; otherwise a
/// gate whose widget was disposed stays paused forever and freezes the cached
/// animation.
///
/// Values are [WeakReference]s so a gate lives exactly as long as something
/// still uses it (a codec or a widget holds it strongly) and is collected once
/// nothing does. Stale entries are pruned periodically to keep the map bounded.
class EHImageAnimationGateRegistry {
  static final Map<String, WeakReference<EHImageAnimationGate>> _gates = {};
  static int _newEntriesSincePrune = 0;

  static EHImageAnimationGate gateFor(String key) {
    final gate = _gates[key]?.target;
    if (gate != null) {
      return gate;
    }
    final newGate = EHImageAnimationGate();
    _gates[key] = WeakReference(newGate);
    if (++_newEntriesSincePrune >= 256) {
      _newEntriesSincePrune = 0;
      _gates.removeWhere((_, weak) => weak.target == null);
    }
    return newGate;
  }

  /// Called when the reading page is torn down. Unpauses every gate first so a
  /// codec parked on it is not stuck forever, then forgets them all. Cached
  /// codecs that outlive the page keep their (now unpaused) gate, so re-entering
  /// the gallery can't freeze; those images simply animate without off-screen
  /// pausing until they are evicted and reloaded.
  static void clear() {
    for (final WeakReference<EHImageAnimationGate> weak in _gates.values) {
      weak.target?.setPaused(false);
    }
    _gates.clear();
    _newEntriesSincePrune = 0;
  }
}

class _SingleFrameCodec implements ui.Codec {
  final ui.Codec _inner;

  _SingleFrameCodec(this._inner);

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() => _inner.getNextFrame();

  @override
  void dispose() => _inner.dispose();
}

class _SingleFrameExtendedFileImageProvider extends ExtendedFileImageProvider {
  const _SingleFrameExtendedFileImageProvider(super.file);

  @override
  Future<ui.Codec> instantiateImageCodec(Uint8List data, ImageDecoderCallback decode) async {
    final ui.Codec codec = await super.instantiateImageCodec(data, decode);
    if (codec.frameCount > 1) {
      return _SingleFrameCodec(codec);
    }
    return codec;
  }
}

/// Wraps a multi-frame codec so that [getNextFrame] blocks while the gate is
/// paused. The first frame is always delivered, so a paused image still shows
/// its static first frame. Pausing between [getNextFrame] calls doesn't advance
/// the repetition budget, so the animation resumes exactly where it left off.
class _PausableCodec implements ui.Codec {
  _PausableCodec(this._inner, this._gate);

  final ui.Codec _inner;
  final EHImageAnimationGate _gate;
  bool _firstFrameDelivered = false;
  bool _disposed = false;

  /// Never completes. Returned once the codec has been disposed so the image
  /// completer's decode loop just stays parked instead of throwing on a
  /// disposed native codec (which would surface in the debug console).
  static final Future<ui.FrameInfo> _neverCompletes = Completer<ui.FrameInfo>().future;

  @override
  int get frameCount => _inner.frameCount;

  @override
  int get repetitionCount => _inner.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    if (_disposed) {
      return _neverCompletes;
    }
    if (!_firstFrameDelivered) {
      _firstFrameDelivered = true;
      return _inner.getNextFrame();
    }
    if (_gate.paused) {
      await _gate.whenResumed();
    }
    if (_disposed) {
      return _neverCompletes;
    }
    return _inner.getNextFrame();
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _inner.dispose();
  }
}

class _GateExtendedFileImageProvider extends ExtendedFileImageProvider {
  // ignore: prefer_const_constructors_in_immutables
  _GateExtendedFileImageProvider(super.file, this.gate);

  final EHImageAnimationGate gate;

  @override
  Future<ui.Codec> instantiateImageCodec(Uint8List data, ImageDecoderCallback decode) async {
    final ui.Codec codec = await super.instantiateImageCodec(data, decode);
    return codec.frameCount > 1 ? _PausableCodec(codec, gate) : codec;
  }
}

class _GateExtendedNetworkImageProvider extends network_image_io.ExtendedNetworkImageProvider {
  _GateExtendedNetworkImageProvider(super.url,
      {super.cache, super.printError, super.headers, required this.gate});

  final EHImageAnimationGate gate;

  @override
  Future<ui.Codec> instantiateImageCodec(Uint8List data, ImageDecoderCallback decode) async {
    final ui.Codec codec = await super.instantiateImageCodec(data, decode);
    return codec.frameCount > 1 ? _PausableCodec(codec, gate) : codec;
  }
}

final Set<String> _loggedReadCacheHits = <String>{};
final Set<String> _loggedReadCacheSaves = <String>{};

void _logReadCacheHit(String cacheKey) {
  if (_loggedReadCacheHits.contains(cacheKey) || _loggedReadCacheHits.length >= 2000) {
    return;
  }
  _loggedReadCacheHits.add(cacheKey);
  log.info('Read image cache hit, key=$cacheKey');
}

void _logReadCacheSaved(String cacheKey) {
  if (_loggedReadCacheSaves.contains(cacheKey) || _loggedReadCacheSaves.length >= 2000) {
    return;
  }
  _loggedReadCacheSaves.add(cacheKey);
  log.info('Read image cache saved, key=$cacheKey');
}

typedef ReadCacheImageBytesLoader = Future<Uint8List?> Function(StreamController<ImageChunkEvent>? chunkEvents);

/// F116 阅读图片 provider：所有字节读取（先本地 10GB `read_image_cache`，未命中再下载/读挂载盘）
/// 走同一个 loader；相等性按稳定 [cacheKey]，退出阅读页/重启后同图即命中内存或磁盘缓存。
class _ReadCacheImageProvider extends ImageProvider<_ReadCacheImageProvider> {
  _ReadCacheImageProvider({
    required this.debugUrl,
    required this.cacheKey,
    required this.loader,
    this.gate,
    this.printError = false,
  });

  final String debugUrl;
  final String cacheKey;
  final ReadCacheImageBytesLoader loader;
  final EHImageAnimationGate? gate;
  final bool printError;

  @override
  Future<_ReadCacheImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_ReadCacheImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(_ReadCacheImageProvider key, ImageDecoderCallback decode) {
    final StreamController<ImageChunkEvent> chunkEvents = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, chunkEvents, decode),
      scale: 1.0,
      chunkEvents: chunkEvents.stream,
      debugLabel: key.debugUrl,
    );
  }

  Future<ui.Codec> _loadAsync(
    _ReadCacheImageProvider key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) async {
    try {
      final Uint8List? bytes = await key.loader(chunkEvents);
      if (bytes == null || bytes.isEmpty) {
        return Future<ui.Codec>.error(StateError('Failed to load $debugUrl.'));
      }
      final ui.ImmutableBuffer buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final ui.Codec codec = await decode(buffer);
      if (gate != null && codec.frameCount > 1) {
        return _PausableCodec(codec, gate!);
      }
      return codec;
    } catch (e) {
      if (printError) {
        log.debug('Read cache image load failed, url=$debugUrl, error=$e');
      }
      rethrow;
    } finally {
      await chunkEvents.close();
    }
  }

  @override
  bool operator ==(Object other) {
    return other is _ReadCacheImageProvider && other.cacheKey == cacheKey;
  }

  @override
  int get hashCode => cacheKey.hashCode;
}
