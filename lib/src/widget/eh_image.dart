import 'dart:async';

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
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/cookie_util.dart';
import 'dart:io' as io;

import 'dart:ui' as ui;

import '../service/gallery_download/cloud_image_load_scheduler.dart';
import '../service/gallery_download/download_path_resolver.dart';
import '../service/gallery_download_service.dart';
import '../service/google_drive_upload_service.dart';
import '../service/image_disk_cache_service.dart';
import '../utils/gallery_cover_attach_util.dart';
import '../utils/google_drive_cloud_path.dart';
import 'icon_text_button.dart';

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

  /// Page index of this image inside the current reader (cloud-direct images
  /// only). Passed to the cloud download scheduler so pages near the viewport
  /// are fetched before off-screen prefetch; null outside the reader.
  final int? cloudImageIndex;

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
    this.disableAnimation = false,
    this.animateOnlyWhenVisible = false,
    this.cloudImageIndex,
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
    this.disableAnimation = false,
    this.animateOnlyWhenVisible = false,
    this.cloudImageIndex,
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

  @override
  void initState() {
    super.initState();
    if (widget.animateOnlyWhenVisible && !widget.disableAnimation && _canBeAnimated) {
      _startVisibilityCheck();
    }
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
    final bool isCloudDirect = isGoogleDriveCloudPath(widget.galleryImage.path);
    Widget child = advancedSetting.inNoImageMode.isTrue
        ? const SizedBox()
        : isCloudDirect
            ? buildGoogleDriveImage(context)
            : shouldLoadGalleryImageFromFile(widget.galleryImage)
                ? buildFileImage(context)
                : buildNetworkImage(context);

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
    final String url = _rewriteMirrorImageUrl(_replaceEXUrl(widget.galleryImage.url));
    final bool useGate = widget.animateOnlyWhenVisible && !widget.disableAnimation;
    final Map<String, String>? headers = _networkImageHeaders(url);

    return ExtendedImage(
      image: ExtendedResizeImage.resizeIfNeeded(
        provider: useGate
            ? _GateExtendedNetworkImageProvider(url,
                cache: true, printError: kDebugMode, headers: headers, gate: _gate)
            : ExtendedNetworkImageProvider(url,
                cache: true, printError: kDebugMode, headers: headers),
        maxBytes: widget.maxBytes,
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

            return widget.forceFadeIn || !state.wasSynchronouslyLoaded ? child.fadeIn() : child;
        }
      },
    );
  }

  /// 云端直存图片：按 Drive 文件 id 取字节，内存缓存 + 10GB LRU 本地磁盘缓存（read_image_cache）。
  Widget buildGoogleDriveImage(BuildContext context) {
    final ({String fileId, String fileName})? info = decodeGoogleDriveCloudPath(widget.galleryImage.path);
    if (info == null) {
      return const Center(child: Icon(Icons.broken_image_outlined));
    }
    return _GoogleDriveCloudImage(
      fileId: info.fileId,
      fileName: info.fileName,
      index: widget.cloudImageIndex,
      fit: widget.fit,
      width: widget.containerWidth,
      height: widget.containerHeight,
      borderRadius: widget.borderRadius,
      maxBytes: widget.maxBytes,
      clearMemoryCacheWhenDispose: widget.clearMemoryCacheWhenDispose,
      loadingWidgetBuilder: widget.loadingWidgetBuilder,
      failedWidgetBuilder: widget.failedWidgetBuilder,
      completedWidgetBuilder: widget.completedWidgetBuilder,
    );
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
      image: ExtendedResizeImage.resizeIfNeeded(provider: provider, maxBytes: widget.maxBytes),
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

/// 云端直存图片缓存：内存最多保留少量图片字节，并落盘到 10GB LRU 本地缓存（read_image_cache），
/// 正常阅读/重看时命中本地磁盘，不再向 Google Drive 重复下载。
/// 网络下载经 [CloudImageLoadScheduler] 限并发并按当前阅读页距离排序，避免离屏预取同时发出
/// 二十多个请求抢光带宽，导致当前页之外的图片一直停在加载中。
class GoogleDriveImageMemoryCache {
  static const int _maxEntries = 8;
  static final Map<String, Uint8List> _bytes = <String, Uint8List>{};
  static final List<String> _order = <String>[];
  static final Map<String, Future<Uint8List>> _inFlight = <String, Future<Uint8List>>{};
  static final CloudImageLoadScheduler _scheduler = CloudImageLoadScheduler.instance;

  static void _remember(String fileId, Uint8List bytes) {
    _bytes[fileId] = bytes;
    _order.remove(fileId);
    _order.add(fileId);
    while (_order.length > _maxEntries) {
      final String evicted = _order.removeAt(0);
      _bytes.remove(evicted);
    }
  }

  static Future<Uint8List> load(String fileId, {int? cloudImageIndex}) {
    final Uint8List? cached = _bytes[fileId];
    if (cached != null) {
      _touch(fileId);
      return Future<Uint8List>.value(cached);
    }
    final Future<Uint8List>? inFlight = _inFlight[fileId];
    if (inFlight != null) {
      _scheduler.updatePendingIndex(fileId, cloudImageIndex);
      return inFlight;
    }
    final Future<Uint8List> future = _loadFromDiskOrDrive(fileId, cloudImageIndex);
    _inFlight[fileId] = future;
    return future;
  }

  /// 同一个 cloud fileId 再次被请求时（如缩略图条先于正文构建），把已知页码同步给
  /// 调度器以提升优先级；已在内存/磁盘/运行中的任务不受影响。
  static void noteIndex(String fileId, int? cloudImageIndex) {
    if (cloudImageIndex == null) {
      return;
    }
    _scheduler.updatePendingIndex(fileId, cloudImageIndex);
  }

  static Future<Uint8List> _loadFromDiskOrDrive(String fileId, int? cloudImageIndex) async {
    try {
      final Uint8List? diskBytes = await imageDiskCacheService.get(fileId);
      if (diskBytes != null && diskBytes.isNotEmpty) {
        _remember(fileId, diskBytes);
        return diskBytes;
      }
      final Stopwatch stopwatch = Stopwatch()..start();
      try {
        final Uint8List bytes = await _scheduler.schedule(
          key: fileId,
          index: cloudImageIndex,
          action: () => googleDriveUploadService.downloadImageBytes(fileId),
        );
        stopwatch.stop();
        _remember(fileId, bytes);
        await imageDiskCacheService.put(fileId, bytes);
        log.info('Cloud image downloaded: fileId=$fileId, bytes=${bytes.length}, cost=${stopwatch.elapsedMilliseconds}ms, index=$cloudImageIndex');
        return bytes;
      } catch (e) {
        stopwatch.stop();
        if (e is! CloudImageLoadCancelledException) {
          log.warning('Cloud image download failed: fileId=$fileId, cost=${stopwatch.elapsedMilliseconds}ms, index=$cloudImageIndex, error=$e');
        }
        rethrow;
      }
    } finally {
      _inFlight.remove(fileId);
    }
  }

  static void _touch(String fileId) {
    _order.remove(fileId);
    _order.add(fileId);
  }

  static Future<void> evict(String fileId) async {
    _bytes.remove(fileId);
    _order.remove(fileId);
    _inFlight.remove(fileId);
    await imageDiskCacheService.remove(fileId);
  }

  static void clear() {
    _bytes.clear();
    _order.clear();
    _inFlight.clear();
  }
}

class _GoogleDriveCloudImage extends StatefulWidget {
  const _GoogleDriveCloudImage({
    required this.fileId,
    required this.fileName,
    this.index,
    required this.fit,
    this.width,
    this.height,
    required this.borderRadius,
    this.maxBytes,
    this.clearMemoryCacheWhenDispose = false,
    this.loadingWidgetBuilder,
    this.failedWidgetBuilder,
    this.completedWidgetBuilder,
  });

  final String fileId;
  final String fileName;
  final int? index;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius borderRadius;
  final int? maxBytes;
  final bool clearMemoryCacheWhenDispose;
  final LoadingWidgetBuilder? loadingWidgetBuilder;
  final FailedWidgetBuilder? failedWidgetBuilder;
  final CompletedWidgetBuilder? completedWidgetBuilder;

  @override
  State<_GoogleDriveCloudImage> createState() => _GoogleDriveCloudImageState();
}

class _GoogleDriveCloudImageState extends State<_GoogleDriveCloudImage> {
  late Future<Uint8List> _future;

  @override
  void initState() {
    super.initState();
    _future = GoogleDriveImageMemoryCache.load(widget.fileId, cloudImageIndex: widget.index);
  }

  @override
  void didUpdateWidget(covariant _GoogleDriveCloudImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fileId != widget.fileId) {
      _future = GoogleDriveImageMemoryCache.load(widget.fileId, cloudImageIndex: widget.index);
    } else {
      GoogleDriveImageMemoryCache.noteIndex(widget.fileId, widget.index);
    }
  }

  Future<void> _retry() async {
    await GoogleDriveImageMemoryCache.evict(widget.fileId);
    if (!mounted) {
      return;
    }
    final Future<Uint8List> next = GoogleDriveImageMemoryCache.load(widget.fileId, cloudImageIndex: widget.index);
    setState(() {
      _future = next;
    });
  }

  Widget _buildLoading(BuildContext context) {
    return widget.loadingWidgetBuilder?.call() ?? Center(child: UIConfig.loadingAnimation(context));
  }

  Widget _buildDownloadFailed() {
    return Center(
      child: IconTextButton(
        icon: const Icon(Icons.broken_image_outlined),
        text: Text('error'.tr),
        onPressed: _retry,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (BuildContext context, AsyncSnapshot<Uint8List> snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return _buildLoading(context);
        }
        if (snapshot.hasError || snapshot.data == null) {
          return _buildDownloadFailed();
        }
        final Uint8List bytes = snapshot.data!;
        final bool enableLoadState =
            widget.loadingWidgetBuilder != null || widget.failedWidgetBuilder != null || widget.completedWidgetBuilder != null;
        return ExtendedImage(
          image: ExtendedResizeImage.resizeIfNeeded(
            provider: MemoryImage(bytes),
            maxBytes: widget.maxBytes,
          ),
          fit: widget.fit,
          width: widget.width,
          height: widget.height,
          borderRadius: widget.borderRadius,
          filterQuality: FilterQuality.medium,
          enableLoadState: enableLoadState,
          clearMemoryCacheWhenDispose: widget.clearMemoryCacheWhenDispose,
          loadStateChanged: !enableLoadState
              ? null
              : (ExtendedImageState state) {
                  switch (state.extendedImageLoadState) {
                    case LoadState.loading:
                      return _buildLoading(context);
                    case LoadState.failed:
                      return widget.failedWidgetBuilder?.call(state) ??
                          Center(
                            child: GestureDetector(
                              onTap: _retry,
                              child: const Icon(Icons.broken_image_outlined),
                            ),
                          );
                    case LoadState.completed:
                      state.returnLoadStateChangedWidget = true;
                      Widget child = widget.completedWidgetBuilder?.call(state) ?? _buildRawImage(state);
                      if (widget.borderRadius != BorderRadius.zero) {
                        child = ClipRRect(child: child, borderRadius: widget.borderRadius);
                      }
                      return Center(
                        child: Container(
                          decoration: BoxDecoration(borderRadius: widget.borderRadius),
                          child: child,
                        ),
                      );
                  }
                },
        );
      },
    );
  }

  Widget _buildRawImage(ExtendedImageState state) {
    final ui.Image? image = state.extendedImageInfo?.image;
    if (image == null) {
      return const SizedBox.shrink();
    }
    final FittedSizes fittedSizes = applyBoxFit(
      widget.fit,
      Size(image.width.toDouble(), image.height.toDouble()),
      Size(widget.width ?? double.infinity, widget.height ?? double.infinity),
    );
    return ExtendedRawImage(
      image: image,
      height: fittedSizes.destination.height == 0 ? null : fittedSizes.destination.height,
      width: fittedSizes.destination.width == 0 ? null : fittedSizes.destination.width,
      scale: state.extendedImageInfo?.scale ?? 1.0,
      fit: widget.fit,
    );
  }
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
