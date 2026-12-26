import 'dart:async';

import 'package:args/args.dart';
import 'package:clipboard/clipboard.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery_image_page_url.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/gallery_image/gallery_image_page_logic.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2.dart';
import 'package:jhentai/src/pages/layout/tablet_v2/tablet_layout_page_v2.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/session_lifecycle_service.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:window_manager/window_manager.dart';

import '../mixin/window_widget_mixin.dart';
import '../mixin/login_required_logic_mixin.dart';
import '../model/jh_layout.dart';
import '../routes/routes.dart';
import '../setting/advanced_setting.dart';
import '../utils/route_util.dart';
import '../utils/screen_size_util.dart';
import '../utils/snack_util.dart';

const int left = 1;
const int right = 2;
const int fullScreen = 3;
const int leftV2 = 4;
const int rightV2 = 5;

Routing leftRouting = Routing();
Routing rightRouting = Routing();

/// 启动参数（上游用于深链与命令行入口）：main 写入，HomePage 读取。
List<String> launchArguments = [];

/// Core widget to decide which layout to be applied
class HomePage extends StatefulWidget {
  const HomePage({Key? key}) : super(key: key);

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with LoginRequiredMixin, WindowListener, WindowWidgetMixin, WidgetsBindingObserver {
  StreamSubscription? _intentDataStreamSubscription;
  String? _lastDetectedText;

  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    initToast(context);
    _initSharingIntent();
    _handleUrlInClipBoard();
    _initLaunchArguments();

    _listener = AppLifecycleListener(onResume: _handleUrlInClipBoard);
    WidgetsBinding.instance.addObserver(this);
  }

  /// 窗口尺寸或方向变化后重新选布局（上游行为）。
  @override
  void didChangeMetrics() {
    relayout();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
    _intentDataStreamSubscription?.cancel();
    _listener.dispose();
  }

  @override
  void onWindowClose() {
    sessionLifecycleService.recordExit('graceful_user_close').then((_) => windowManager.destroy());
  }

  // 不在窗口获得焦点时扫描全库比对磁盘：切窗口不是「用户删除」这个动作，
  // 外接盘掉线时这一下就会把整库记录当手动删除清掉。外部删除由下载目录
  // 监视器的真实 delete 事件处理（GalleryDownloadService._startDownloadDirectoryWatcher）。

  @override
  Widget build(BuildContext context) {
    return buildWindow(
      child: LayoutBuilder(
        builder: (_, __) => Obx(
          () {
            if (styleSetting.layout.value == LayoutMode.mobileV2 || styleSetting.layout.value == LayoutMode.mobile) {
              styleSetting.actualLayout = LayoutMode.mobileV2;
              return MobileLayoutPageV2();
            }

            /// Device width is under 600, degrade to mobileV2 layout.
            if (fullScreenWidth < 600) {
              styleSetting.actualLayout = LayoutMode.mobileV2;
              untilRoute2BlankPage();
              return MobileLayoutPageV2();
            }

            if (styleSetting.layout.value == LayoutMode.tabletV2 || styleSetting.layout.value == LayoutMode.tablet) {
              styleSetting.actualLayout = LayoutMode.tabletV2;
              return TabletLayoutPageV2();
            }

            styleSetting.actualLayout = LayoutMode.desktop;
            return DesktopLayoutPage();
          },
        ),
      ),
    );
  }

  /// Listen to share or open urls/text coming from outside the app while the app is in the memory or is closed
  void _initSharingIntent() {
    if (!GetPlatform.isAndroid) {
      return;
    }

    ReceiveSharingIntent.instance.getInitialMedia().then(
      (List<SharedMediaFile> files) {
        if (files.isEmpty) {
          return;
        }

        SharedMediaFile file = files.first;
        if (file.type != SharedMediaType.url && file.type != SharedMediaType.text) {
          return;
        }

        GalleryUrl? galleryUrl = GalleryUrl.tryParse(file.path);
        if (galleryUrl != null) {
          toRoute(
            Routes.details,
            arguments: DetailsPageArgument(galleryUrl: galleryUrl),
            offAllBefore: false,
            preventDuplicates: false,
          );
          return;
        }

        GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(file.path);
        if (galleryImagePageUrl != null) {
          toRoute(
            Routes.imagePage,
            arguments: GalleryImagePageArgument(galleryImagePageUrl: galleryImagePageUrl),
            offAllBefore: false,
          );
          return;
        }

        toast('Invalid jump link', isShort: false);
      },
    ).whenComplete(() {
      ReceiveSharingIntent.instance.reset();
    });

    _intentDataStreamSubscription = ReceiveSharingIntent.instance.getMediaStream().listen(
      (List<SharedMediaFile> files) {
        if (files.isEmpty) {
          return;
        }

        SharedMediaFile file = files.first;
        if (file.type != SharedMediaType.url && file.type != SharedMediaType.text) {
          return;
        }

        GalleryUrl? galleryUrl = GalleryUrl.tryParse(file.path);
        if (galleryUrl != null) {
          untilRoute(currentRoute: Routes.details, predicate: (route) => route.settings.name != Routes.read);
          toRoute(
            Routes.details,
            arguments: DetailsPageArgument(galleryUrl: galleryUrl),
            offAllBefore: false,
            preventDuplicates: false,
          );
          return;
        }

        GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(file.path);
        if (galleryImagePageUrl != null) {
          untilRoute(currentRoute: Routes.details, predicate: (route) => route.settings.name != Routes.read);
          toRoute(
            Routes.imagePage,
            arguments: GalleryImagePageArgument(galleryImagePageUrl: galleryImagePageUrl),
            offAllBefore: false,
          );
          return;
        }
      },
      onError: (e) {
        log.error('ReceiveSharingIntent Error!', e);
        log.uploadError(e);
      },
    );
  }

  /// 处理启动参数，例如 `jhentai.exe -g "https://e-hentai.org/g/1234567/abcdef1234/"`，
  /// 让外部程序（浏览器、快捷方式）能直接打开某本画廊（仅桌面）。
  void _initLaunchArguments() {
    if (!GetPlatform.isDesktop || launchArguments.isEmpty) {
      return;
    }

    log.info('Launch arguments: $launchArguments');

    /// 等第一帧之后再跳，保证 navigator 已经就绪。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      String? url = _parseGalleryUrlArgument();
      if (url == null) {
        return;
      }

      GalleryUrl? galleryUrl = GalleryUrl.tryParse(url);
      if (galleryUrl != null) {
        if (!galleryUrl.isEH && !userSetting.hasLoggedIn()) {
          showLoginToast();
          return;
        }
        toRoute(
          Routes.details,
          arguments: DetailsPageArgument(galleryUrl: galleryUrl),
          offAllBefore: false,
          preventDuplicates: false,
        );
        return;
      }

      GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(url);
      if (galleryImagePageUrl != null) {
        toRoute(
          Routes.imagePage,
          arguments: GalleryImagePageArgument(galleryImagePageUrl: galleryImagePageUrl),
          offAllBefore: false,
        );
        return;
      }

      toast('Invalid jump link', isShort: false);
    });
  }

  /// 从启动参数里取 `-g` / `--gallery` 后面的地址；没有或格式不对就返回 null。
  String? _parseGalleryUrlArgument() {
    ArgParser parser = ArgParser()..addOption('gallery', abbr: 'g');
    String? url;
    try {
      url = parser.parse(launchArguments)['gallery'];
    } on ArgParserException catch (e) {
      /// debug 模式下 Flutter 会往参数里注入引擎自己的开关（如
      /// `--enable-dart-profiling`），ArgParser 会直接拒绝，这里退化成手扫。
      log.warning('Failed to parse launch arguments, fallback to manual scan', e);
      for (int i = 0; i < launchArguments.length; i++) {
        String arg = launchArguments[i];
        if ((arg == '-g' || arg == '--gallery') && i + 1 < launchArguments.length) {
          url = launchArguments[i + 1];
          break;
        }
        if (arg.startsWith('--gallery=')) {
          url = arg.substring('--gallery='.length);
          break;
        }
      }
    }

    if (url == null || url.trim().isEmpty) {
      return null;
    }
    return url.trim();
  }

  /// a gallery url exists in clipboard, show dialog to check whether enter detail page
  void _handleUrlInClipBoard() async {
    if (advancedSetting.enableCheckClipboard.isFalse) {
      return;
    }

    String rawText = await FlutterClipboard.paste();
    GalleryUrl? galleryUrl = GalleryUrl.tryParse(rawText);
    GalleryImagePageUrl? galleryImagePageUrl = GalleryImagePageUrl.tryParse(rawText);

    if (galleryUrl == null && galleryImagePageUrl == null) {
      return;
    }

    /// show snack only once
    if (rawText == _lastDetectedText) {
      return;
    }

    _lastDetectedText = rawText;
    if (galleryUrl != null) {
      snack(
        'galleryUrlDetected'.tr,
        '${'galleryUrlDetectedHint'.tr}: ${galleryUrl.url}',
        onPressed: () {
          if (!galleryUrl.isEH && !userSetting.hasLoggedIn()) {
            showLoginToast();
            return;
          }
          toRoute(
            Routes.details,
            arguments: DetailsPageArgument(galleryUrl: galleryUrl),
            offAllBefore: false,
            preventDuplicates: false,
          );
        },
        isShort: true,
      );
    } else if (galleryImagePageUrl != null) {
      snack(
        'galleryUrlDetected'.tr,
        '${'galleryUrlDetectedHint'.tr}: ${galleryImagePageUrl.url}',
        onPressed: () {
          if (!galleryImagePageUrl.isEH && !userSetting.hasLoggedIn()) {
            showLoginToast();
            return;
          }
          toRoute(
            Routes.imagePage,
            arguments: GalleryImagePageArgument(galleryImagePageUrl: galleryImagePageUrl),
            offAllBefore: false,
          );
        },
        isShort: true,
      );
    }
  }
}
