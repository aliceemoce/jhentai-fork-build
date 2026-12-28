import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:executor/executor.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/key_combo.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/pages/read/layout/base/base_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_list/horizontal_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/vertical_list/vertical_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page_state.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page_logic.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/service/image_disk_cache_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/volume_service.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:retry/retry.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:throttling/throttling.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../model/detail_page_info.dart';
import '../../model/gallery_image.dart';
import '../../model/gallery_url.dart';
import '../../model/read_page_info.dart';
import '../../network/eh_request.dart';
import '../../utils/read_image_cache_key.dart';
import '../../routes/routes.dart';
import '../../service/history_service.dart';
import '../../service/local_config_service.dart';
import '../../service/log.dart';
import '../../service/mirror_download_service.dart';
import '../../service/gallery_download/gallery_images_retainer.dart';
import '../../service/read_progress_service.dart';
import '../../setting/keyboard_shortcut_setting.dart';
import '../../setting/mirror_download_setting.dart';
import '../../setting/preference_setting.dart';
import '../../setting/read_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../../utils/route_util.dart';
import '../../utils/toast_util.dart';
import '../../widget/auto_mode_interval_dialog.dart';
import '../../widget/eh_image.dart';
import '../../widget/loading_state_indicator.dart';
import '../home_page.dart';
import '../setting/keyboard_shortcuts/setting_keyboard_shortcuts_page.dart';
import '../setting/read/setting_read_page.dart';
import '../setting/read/tap_zone/setting_tap_zone_page.dart';

class ReadPageLogic extends GetxController with WidgetsBindingObserver, GalleryImagesRetainer {
  final String pageId = 'pageId';
  final String layoutId = 'layoutId';
  final String onlineImageId = 'onlineImageId';
  final String parseImageHrefsStateId = 'parseImageHrefsStateId';
  final String parseImageUrlStateId = 'parseImageUrlStateId';
  final String autoModeId = 'autoModeId';
  final String batteryId = 'batteryId';
  final String currentTimeId = 'currentTimeId';
  final String topMenuId = 'topMenuId';
  final String bottomMenuId = 'bottomMenuId';
  final String rightBottomInfoId = 'rightBottomInfoId';
  final String pageNoId = 'pageNoId';
  final String thumbnailNoId = 'thumbnailsId';
  final String sliderId = 'sliderId';
  final String tapZoneId = 'tapZoneId';
  final String guideOverlayId = 'guideOverlayId';
  final String switchGalleryHintId = 'switchGalleryHintId';

  ReadPageState state;

  /// [readPageInfo] is null if read page is opened by route, see [ReadPage]
  ReadPageLogic({ReadPageInfo? readPageInfo}) : state = ReadPageState(readPageInfo ?? Get.arguments);

  /// Replace the gallery in read page, set by [ReadPage]
  void Function(ReadPageInfo readPageInfo)? switchGalleryHandler;

  /// This read page is being replaced by the one of another gallery, see [switchGalleryHandler]
  bool isSwitchingGallery = false;

  bool _isLoadingAdjacentGallery = false;

  Timer? _switchGalleryHintTimer;
  DateTime? _lastTurnPageBeyondBoundaryTime;

  /// Drag distance beyond the first or last page in the gesture going on
  double _dragOverscroll = 0;

  BaseLayoutLogic get layoutLogic => effectiveReadDirection == ReadDirection.top2bottomList
      ? Get.find<VerticalListLayoutLogic>()
      : isInListReadDirection
          ? Get.find<HorizontalListLayoutLogic>()
          : isInDoubleColumnReadDirection
              ? Get.find<HorizontalDoubleColumnLayoutLogic>()
              : Get.find<HorizontalPageLayoutLogic>();

  late Timer refreshCurrentTimeAndBatteryLevelTimer;
  late Timer flushReadProgressTimer;

  late Worker toggleTurnPageByVolumeKeyLister;
  late Worker toggleCurrentImmersiveModeLister;
  late Worker toggleDeviceOrientationLister;
  late Worker readDirectionLister;
  late Worker imageSpaceLister;
  late Worker displayFirstPageAloneListener;
  late Worker enableCustomBrightnessListener;
  late Worker customBrightnessListener;
  late Worker preloadListener;
  late Worker enableBottomMenuListener;
  late Worker orientationSpecificReadDirectionLister;
  late Worker portraitReadDirectionLister;
  late Worker landscapeReadDirectionLister;
  late Worker portraitImageRegionWidthRatioLister;
  late Worker landscapeImageRegionWidthRatioLister;
  late Worker portraitDisplayFirstPageAloneListener;
  late Worker landscapeDisplayFirstPageAloneListener;
  late Worker autoDetectWebtoonListener;
  late Worker tapZoneConfigListener;

  /// Tracks the last known portrait state for orientation-specific read direction
  bool? _lastIsPortrait;

  /// limit the rate of parsing to decrease the lagging of build
  final EHExecutor executor = EHExecutor(
    concurrency: 100,
    rate: const Rate(10, Duration(milliseconds: 1000)),
  );
  final Throttling _thr = Throttling(duration: const Duration(milliseconds: 200));

  final int normalPriority = 10000;

  bool inited = false;
  Completer<void> delayInitCompleter = Completer<void>();

  /// Desktop: catch reader shortcuts globally through [HardwareKeyboard], like
  /// NeeView. Focus can be moved to menu buttons and IME may eat keys, so the
  /// Focus listener alone is not reliable. Escape stays on the Focus listener
  /// so dialogs/drawers get it first.
  bool _onHardwareKey(KeyEvent event) {
    /// KeyRepeatEvent：按住翻页/滚动键时系统的重复按键（NeeView 同样响应长按）。
    /// 仅翻页与滚动类动作允许重复，G、切换菜单等一次性动作仍只认 KeyDownEvent。
    final bool isRepeat = event is KeyRepeatEvent;
    if (event is! KeyDownEvent && !isRepeat) {
      return false;
    }
    final int modifiers = KeyCombo.currentModifiers();

    /// G / Ctrl+G: open in-app gallery details of the book being read.
    if (event.logicalKey == LogicalKeyboardKey.keyG && (modifiers == 0 || modifiers == KeyCombo.ctrlMask)) {
      if (isRepeat) {
        return true;
      }
      log.info(modifiers == KeyCombo.ctrlMask ? 'read hotkey Ctrl+G (HardwareKeyboard)' : 'read hotkey G (HardwareKeyboard)');
      handleG();
      return true;
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      return false;
    }

    return _dispatchReadCombo(event.logicalKey, modifiers, 'HardwareKeyboard', isRepeat: isRepeat);
  }

  /// 按住可连续执行的动作：翻页/滚动。其余动作（返回、菜单、整页跳转、切书、全屏）
  /// 长按不重复，避免按住时连续触发出问题。
  static bool _isRepeatableReadAction(ReadAction action) {
    return action == ReadAction.toNext ||
        action == ReadAction.toPrev ||
        action == ReadAction.toLeft ||
        action == ReadAction.toRight ||
        action == ReadAction.scrollDown ||
        action == ReadAction.scrollUp;
  }

  bool _dispatchReadCombo(LogicalKeyboardKey logicalKey, int modifiers, String source, {bool isRepeat = false}) {
    final KeyCombo combo = KeyCombo(logicalKey, modifiers);
    final ReadAction? action = keyboardShortcutSetting.resolveActionForKeyCombo(combo);
    final bool allowed = _isReaderShortcutContextAllowed();
    if (action == null || !allowed) {
      return false;
    }
    if (isRepeat && !_isRepeatableReadAction(action)) {
      return true;
    }
    final VoidCallback? callback = buildReadActionCallbacks()[action];
    if (callback == null) {
      return false;
    }

    if (!isRepeat) {
      log.info('read shortcut $combo -> ${action.name} ($source)');
    }

    /// Pull focus back from menu buttons so their own Space/Enter activation
    /// does not fire on the same key event.
    if (!state.focusNode.hasPrimaryFocus) {
      state.focusNode.requestFocus();
    }
    callback();
    return true;
  }

  /// Windows only: Shift+Space is consumed by the system IME/TSF before
  /// Flutter receives it. The runner's low-level keyboard hook forwards it
  /// here while a reader page is active.
  static const MethodChannel _nativeKeyChannel = MethodChannel('jhentai/native_key');
  static ReadPageLogic? _activeNativeKeyLogic;
  static bool _nativeKeyHandlerRegistered = false;

  static void _ensureNativeKeyHandler() {
    if (_nativeKeyHandlerRegistered) {
      return;
    }
    _nativeKeyHandlerRegistered = true;
    _nativeKeyChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'shiftSpace') {
        _activeNativeKeyLogic?._onNativeShiftSpace();
      }
      return null;
    });
  }

  Future<void> _setNativeReaderActive(bool active) async {
    try {
      await _nativeKeyChannel.invokeMethod<void>('setReaderActive', active);
    } catch (_) {}
  }

  void _onNativeShiftSpace() {
    _dispatchReadCombo(LogicalKeyboardKey.space, KeyCombo.shiftMask, 'native hook');
  }

  /// Global shortcuts must not fire while a dialog / drawer / another route
  /// owns focus. A null primary focus (focus lost) still allows the global
  /// fallback, which is the whole point of dispatching through HardwareKeyboard.
  bool _isReaderShortcutContextAllowed() {
    final FocusNode? primary = FocusManager.instance.primaryFocus;
    if (primary == null || identical(primary, state.focusNode)) {
      return true;
    }
    FocusNode? node = primary.parent;
    while (node != null) {
      if (identical(node, state.focusNode)) {
        return true;
      }
      node = node.parent;
    }
    return false;
  }

  /// Set by [ReadPage] so shortcuts can toggle full screen through window mixin.
  VoidCallback? onToggleFullScreen;

  /// Action -> callback table consumed by both the Focus listener (mobile) and
  /// the global HardwareKeyboard dispatcher (desktop).
  Map<ReadAction, VoidCallback> buildReadActionCallbacks() {
    return {
      ReadAction.toNext: toNext,
      ReadAction.toPrev: toPrev,
      ReadAction.toLeft: toLeft,
      ReadAction.toRight: toRight,
      ReadAction.back: backRoute,
      ReadAction.toggleMenu: toggleMenu,
      ReadAction.toggleFirstPageAlone: handleM,
      ReadAction.toggleFullScreen: () => onToggleFullScreen?.call(),
      ReadAction.scrollDown: () => layoutLogic.scrollDown(),
      ReadAction.scrollUp: () => layoutLogic.scrollUp(),
      ReadAction.nextBook: () => jumpToAdjacentGallery(true),
      ReadAction.prevBook: () => jumpToAdjacentGallery(false),
      ReadAction.toFirstPage: () => layoutLogic.jump2ImageIndex(0),
      ReadAction.toLastPage: () => layoutLogic.jump2ImageIndex(max(0, state.readPageInfo.pageCount - 1)),
    };
  }

  @override
  void onReady() {
    super.onReady();

    /// Retain the gallery's image list for the lifetime of the read page.
    /// The caller (goToReadPage) already ensured [ensureImagesLoaded] so the
    /// list is resident when [ReadPageState] was constructed; this retain
    /// keeps it resident even if the download completes mid-read (eviction
    /// is deferred to our onClose). Online / archive / local modes have no
    /// service-side list to retain — skip.
    if (state.readPageInfo.mode == ReadMode.downloaded && state.readPageInfo.gid != null) {
      retainGalleryImages(state.readPageInfo.gid!);
    }

    _recordReadingHistory();

    WidgetsBinding.instance.addObserver(this);

    if (GetPlatform.isDesktop) {
      HardwareKeyboard.instance.addHandler(_onHardwareKey);
      if (Platform.isWindows) {
        _activeNativeKeyLogic = this;
        _ensureNativeKeyHandler();
        unawaited(_setNativeReaderActive(true));
      }
    }
    Timer(const Duration(milliseconds: 120), () {
      if (inited && !delayInitCompleter.isCompleted) {
        delayInitCompleter.complete();
      }
    });

    /// Turn page by volume keys. The reason for not use [KeyboardListener]: https://github.com/flutter/flutter/issues/71144
    listen2VolumeKeys();

    applyCurrentImmersiveMode();

    updateDeviceOrientation();

    /// Listen to turn page by volume key change
    toggleTurnPageByVolumeKeyLister = ever(readSetting.enablePageTurnByVolumeKeys, (_) => listen2VolumeKeys());

    /// Listen to immersive mode change
    toggleCurrentImmersiveModeLister = ever(readSetting.enableImmersiveMode, (_) => applyCurrentImmersiveMode());

    /// Listen to device orientation change
    toggleDeviceOrientationLister = ever(readSetting.deviceDirection, (_) => updateDeviceOrientation());

    /// Listen to read direction change
    readDirectionLister = ever(readSetting.readDirection, (_) => onEffectiveSettingChanged());

    imageSpaceLister = ever(readSetting.imageSpace, (_) {
      updateSafely([layoutId]);
    });

    displayFirstPageAloneListener = ever(readSetting.displayFirstPageAlone, (_) => _syncDisplayFirstPageAloneToState());
    portraitDisplayFirstPageAloneListener = ever(readSetting.portraitDisplayFirstPageAlone, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && isPortrait) {
        _syncDisplayFirstPageAloneToState();
      }
    });
    landscapeDisplayFirstPageAloneListener = ever(readSetting.landscapeDisplayFirstPageAlone, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && !isPortrait) {
        _syncDisplayFirstPageAloneToState();
      }
    });

    /// Listen to orientation-specific settings changes for rebuild
    orientationSpecificReadDirectionLister = ever(readSetting.enableOrientationSpecificReadDirection, (_) => onEffectiveSettingChanged());
    portraitReadDirectionLister = ever(readSetting.portraitReadDirection, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && isPortrait) {
        onEffectiveSettingChanged();
      }
    });
    landscapeReadDirectionLister = ever(readSetting.landscapeReadDirection, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && !isPortrait) {
        onEffectiveSettingChanged();
      }
    });
    autoDetectWebtoonListener = ever(readSetting.autoDetectWebtoon, (_) => onEffectiveSettingChanged());
    portraitImageRegionWidthRatioLister = ever(readSetting.portraitImageRegionWidthRatio, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && isPortrait) {
        updateSafely([layoutId]);
      }
    });
    landscapeImageRegionWidthRatioLister = ever(readSetting.landscapeImageRegionWidthRatio, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue && !isPortrait) {
        updateSafely([layoutId]);
      }
    });

    if (!GetPlatform.isDesktop) {
      state.battery.batteryLevel.then((value) => state.batteryLevel = value);
    }

    /// refresh current time and battery level info
    refreshCurrentTimeAndBatteryLevelTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) {
        if (!GetPlatform.isDesktop) {
          state.battery.batteryLevel.then((value) {
            state.batteryLevel = value;
            update([batteryId]);
          });
        }
        update([currentTimeId]);
      },
    );

    flushReadProgressTimer = Timer.periodic(const Duration(seconds: 5), (_) => _flushReadProgress());

    if (readSetting.keepScreenAwakeWhenReading.isTrue) {
      WakelockPlus.enable();
    }

    if (GetPlatform.isMobile && readSetting.enableCustomReadBrightness.isTrue) {
      applyCurrentBrightness();
    }
    enableCustomBrightnessListener = ever(readSetting.enableCustomReadBrightness, (_) {
      if (GetPlatform.isMobile && readSetting.enableCustomReadBrightness.isTrue) {
        applyCurrentBrightness();
      } else {
        resetBrightness();
      }
    });
    customBrightnessListener = ever(readSetting.customBrightness, (_) {
      applyCurrentBrightness();
    });

    enableBottomMenuListener = ever(readSetting.enableBottomMenu, (_) {
      updateSafely([topMenuId]);
    });

    preloadListener = everAll(
      [readSetting.preloadPageCountLocal, readSetting.preloadPageCount, readSetting.preloadDistanceLocal, readSetting.preloadDistance],
      (_) => updateSafely([layoutId]),
    );

    _syncDisplayFirstPageAloneToState();

    tapZoneConfigListener = ever(readSetting.tapZoneConfigJson, (_) => updateSafely([tapZoneId]));

    _maybeShowTapZoneGuide();
    inited = true;
    if (!delayInitCompleter.isCompleted) {
      delayInitCompleter.complete();
    }
  }

  Future<void> _maybeShowTapZoneGuide() async {
    String? shown = await localConfigService.read(configKey: ConfigEnum.tapZoneGuideShown);
    if (shown != null) {
      return;
    }
    state.showTapZoneGuide = true;
    updateSafely([guideOverlayId]);
  }

  void dismissTapZoneGuide() {
    state.showTapZoneGuide = false;
    update([guideOverlayId]);
    localConfigService.write(configKey: ConfigEnum.tapZoneGuideShown, value: 'true');
  }

  @override
  void onClose() {
    super.onClose();

    if (GetPlatform.isDesktop) {
      HardwareKeyboard.instance.removeHandler(_onHardwareKey);
      if (Platform.isWindows && identical(_activeNativeKeyLogic, this)) {
        _activeNativeKeyLogic = null;
        unawaited(_setNativeReaderActive(false));
      }
    }
    WidgetsBinding.instance.removeObserver(this);

    state.focusNode.dispose();
    refreshCurrentTimeAndBatteryLevelTimer.cancel();
    toggleTurnPageByVolumeKeyLister.dispose();
    toggleCurrentImmersiveModeLister.dispose();
    readDirectionLister.dispose();
    imageSpaceLister.dispose();
    flushReadProgressTimer.cancel();
    displayFirstPageAloneListener.dispose();
    enableCustomBrightnessListener.dispose();
    customBrightnessListener.dispose();
    preloadListener.dispose();
    enableBottomMenuListener.dispose();
    orientationSpecificReadDirectionLister.dispose();
    portraitReadDirectionLister.dispose();
    landscapeReadDirectionLister.dispose();
    portraitImageRegionWidthRatioLister.dispose();
    landscapeImageRegionWidthRatioLister.dispose();
    portraitDisplayFirstPageAloneListener.dispose();
    landscapeDisplayFirstPageAloneListener.dispose();
    autoDetectWebtoonListener.dispose();
    tapZoneConfigListener.dispose();
    _switchGalleryHintTimer?.cancel();

    restoreVolumeListener();

    _flushReadProgress();

    /// keep them when switching to another gallery, otherwise system bars, screen orientation and brightness would flicker
    if (!isSwitchingGallery) {
      restoreImmersiveMode();

      restoreDeviceOrientation();

      if (readSetting.enableCustomReadBrightness.isTrue) {
        resetBrightness();
      }

      WakelockPlus.disable();
    }

    /// Gallery image retain released by [GalleryImagesRetainer.onClose]
    /// (super.onClose below). If the gallery is fully downloaded and no
    /// other consumer holds a retain, the list is evicted there.

    Get.delete<VerticalListLayoutLogic>(force: true);
    Get.delete<HorizontalListLayoutLogic>(force: true);
    Get.delete<HorizontalPageLayoutLogic>(force: true);
    Get.delete<HorizontalDoubleColumnLayoutLogic>(force: true);

    executor.close();

    /// Unpause + forget every animation gate this page created so a codec
    /// parked on a gate is not frozen forever after the page is torn down.
    EHImageAnimationGateRegistry.clear();
  }

  void beginToParseImageHref(int index) {
    if (state.parseImageHrefsStates[index] == LoadingState.loading) {
      return;
    }

    state.parseImageHrefsStates[index] = LoadingState.loading;
    updateSafely(['$parseImageHrefsStateId::$index']);

    /// limit the rate of parsing to decrease the lagging of build
    executor.scheduleTask(normalPriority, () => parseImageHref(index));
  }

  Future<void> parseImageHref(int index) async {
    log.trace('Begin to load Thumbnail $index with page size: ${state.thumbnailsCountPerPage}');

    int requestPageIndex = index ~/ state.thumbnailsCountPerPage;

    DetailPageInfo detailPageInfo;
    try {
      detailPageInfo = await retry(
        () => ehRequest.requestDetailPage(
          galleryUrl: state.readPageInfo.galleryUrl!,
          thumbnailsPageIndex: requestPageIndex,
          parser: EHSpiderParser.detailPage2RangeAndThumbnails,
        ),
        maxAttempts: 3,
        retryIf: (e) => e is DioException,
        onRetry: (e) => log.error('Get thumbnails error!', (e as DioException).errorMsg),
      );
    } on DioException catch (_) {
      state.parseImageHrefErrorMsg = 'parsePageFailed'.tr;
      state.parseImageHrefsStates[index] = LoadingState.error;
      update(['$parseImageHrefsStateId::$index']);
      return;
    } on EHSiteException catch (e) {
      state.parseImageHrefErrorMsg = e.message;
      state.parseImageHrefsStates[index] = LoadingState.error;
      update(['$parseImageHrefsStateId::$index']);
      return;
    }

    state.parseImageHrefsStates[index] = LoadingState.idle;

    /// some gallery's [thumbnailsCountPerPage] is not equal to default setting, we need to compute and update it.
    /// For example, default setting is 40, but some galleries' thumbnails has only high quality thumbnails, which results in 20.
    bool thumbnailsCountPerPageChanged = state.thumbnailsCountPerPage != detailPageInfo.thumbnailsCountPerPage;
    state.thumbnailsCountPerPage = detailPageInfo.thumbnailsCountPerPage;

    for (int i = detailPageInfo.imageNoFrom; i <= detailPageInfo.imageNoTo; i++) {
      state.thumbnails[i] = detailPageInfo.thumbnails[i - detailPageInfo.imageNoFrom];
    }

    /// If we changed profile setting in EH site and have cached in JHenTai, we need to remove the cache to get the latest page info before re-parsing
    if (state.thumbnails[index] == null) {
      log.download(
        'Parse image hrefs error, thumbnails count per page is not equal to default setting, parse again. Thumbnails count per page: ${detailPageInfo.thumbnailsCountPerPage}, changed: $thumbnailsCountPerPageChanged',
      );
      await ehRequest.removeCacheByGalleryUrlAndPage(state.readPageInfo.galleryUrl!, requestPageIndex);
      return beginToParseImageHref(index);
    }

    updateSafely(['$onlineImageId::$index']);
  }

  void beginToParseImageUrl(int index, bool reParse, {String? reloadKey}) {
    if (state.parseImageUrlStates[index] == LoadingState.loading) {
      return;
    }

    state.parseImageUrlStates[index] = LoadingState.loading;
    updateSafely(['$parseImageUrlStateId::$index']);

    executor.scheduleTask(normalPriority, () => parseImageUrl(index, reParse, reloadKey));
  }

  Future<void> parseImageUrl(int index, bool reParse, String? reloadKey) async {
    GalleryImage image;
    try {
      image = await retry(
        () => requestImage(index, reParse, reloadKey),
        maxAttempts: 3,
        retryIf: (e) => e is DioException,
        onRetry: (e) => log.error('Parse gallery image failed, index: ${index.toString()}', (e as DioException).errorMsg),
      );
    } on DioException catch (_) {
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = 'parseURLFailed'.tr;
      updateSafely(['$parseImageUrlStateId::$index']);
      return;
    } on EHParseException catch (e) {
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = e.message.tr;
      updateSafely(['$parseImageUrlStateId::$index']);
      return;
    } on EHSiteException catch (e) {
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = e.message.tr;
      updateSafely(['$parseImageUrlStateId::$index']);
      return;
    } catch (e, s) {
      /// 兜底：任何未预期异常都必须落到 error 态并留痕，否则这一页会永远显示
      /// 「解析URL中」——用户看到的就是无限转圈，日志里却什么都没有。
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = 'parseURLFailed'.tr;
      updateSafely(['$parseImageUrlStateId::$index']);
      log.error('Parse gallery image failed unexpectedly, index: ${index.toString()}', e, s);
      return;
    }

    /// 镜像浏览模式下，图页给的仍是 `*.hath.network` 直链；阅读页的图片组件
    /// （[EHImage] → ExtendedNetworkImageProvider）不走 `EHRequest`，拿到的直链等于回到
    /// 原站级出口，节点被 ban 时就是无限转圈。与下载链路口径一致：在**解析阶段**就把地址
    /// 改写成镜像自己的图片代理（`proxy.<镜像域>/…?proxy_host=…`），后续显示与下载同源。
    final int? gid = state.readPageInfo.gid;
    if (mirrorDownloadSetting.enableMirrorBrowse.isTrue && gid != null) {
      final String rawUrl = image.url;
      try {
        image.url = mirrorDownloadService.rewriteToMirrorImageUrlForReading(gid, rawUrl);
      } catch (e, s) {
        /// 改写失败绝不能把这一页卡死在「解析URL中」：解析本身已经成功，
        /// 退回原始直链让图片组件自己去试，同时留下可查证据。
        image.url = rawUrl;
        log.error('Rewrite read image url to mirror failed, fallback to raw url', e, s);
      }
      if (image.url != rawUrl) {
        log.info('Read image url rewritten to mirror proxy, page=${index + 1}, url=${image.url}');
      } else {
        log.info('Read image url kept as is, page=${index + 1}, url=${rawUrl}');
      }
    }

    state.images[index] = image;
    state.parseImageUrlStates[index] = LoadingState.success;
    updateSafely(['$onlineImageId::$index']);
  }

  Future<GalleryImage> requestImage(int index, bool reParse, String? reloadKey) {
    return ehRequest.requestImagePage(
      state.thumbnails[index]!.replacedMPVHref(index + 1),
      reloadKey: reloadKey,
      parser: EHSpiderParser.imagePage2GalleryImage,
      useCacheIfAvailable: !reParse,
    );
  }

  Future<void> reloadImage(int index) async {
    String? reloadKey;
    if (state.images[index] != null) {
      reloadKey = state.images[index]!.reloadKey;
      final String oldUrl = state.images[index]!.url;
      clearDiskCachedImage(oldUrl);
      unawaited(imageDiskCacheService.remove(
        computeReadImageCacheKey(url: oldUrl, gid: state.readPageInfo.gid),
      ));
    }
    state.images[index] = null;
    beginToParseImageUrl(index, true, reloadKey: reloadKey);
    updateSafely(['$onlineImageId::$index']);
  }

  void listen2VolumeKeys() {
    if (readSetting.enablePageTurnByVolumeKeys.isFalse) {
      volumeService.cancelListen();
      return;
    }

    volumeService.listen((VolumeEventType type) {
      if (type == VolumeEventType.volumeUp) {
        layoutLogic.toPrev();
      } else if (type == VolumeEventType.volumeDown) {
        layoutLogic.toNext();
      }
    });
  }

  void restoreVolumeListener() {
    volumeService.cancelListen();
  }

  /// If [immersiveMode], switch to [SystemUiMode.immersiveSticky], otherwise reset to [SystemUiMode.edgeToEdge]
  void applyCurrentImmersiveMode() {
    if (GetPlatform.isWindows) {
      clearImageContainerSized();
      updateSafely([pageId]);
    }

    if (readSetting.enableImmersiveMode.isTrue) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void restoreImmersiveMode() {
    if (GetPlatform.isMobile) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void applyCurrentBrightness() {
    if (GetPlatform.isMobile && readSetting.enableCustomReadBrightness.isTrue) {
      ScreenBrightness().setScreenBrightness(readSetting.customBrightness.value.toDouble() / 100);
    }
  }

  void resetBrightness() {
    if (GetPlatform.isMobile) {
      ScreenBrightness().resetScreenBrightness();
    }
  }

  void updateDeviceOrientation() {
    if (!GetPlatform.isMobile) {
      return;
    }

    if (readSetting.deviceDirection.value == DeviceDirection.followSystem) {
      restoreDeviceOrientation();
    }
    if (readSetting.deviceDirection.value == DeviceDirection.landscape) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
    if (readSetting.deviceDirection.value == DeviceDirection.portrait) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
    }
  }

  void restoreDeviceOrientation() {
    if (!GetPlatform.isMobile) {
      return;
    }

    SystemChrome.setPreferredOrientations([]);
  }

  @override
  void didChangeMetrics() {
    if (!GetPlatform.isMobile) {
      return;
    }

    if (readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return;
    }

    if (readSetting.deviceDirection.value != DeviceDirection.followSystem) {
      return;
    }

    final Size size = WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;
    final bool isPortrait = size.height >= size.width;

    if (_lastIsPortrait == null) {
      _lastIsPortrait = isPortrait;
      return;
    }

    if (_lastIsPortrait == isPortrait) {
      return;
    }

    _lastIsPortrait = isPortrait;

    final ReadDirection targetDirection = isPortrait ? readSetting.portraitReadDirection.value : readSetting.landscapeReadDirection.value;
    final String directionName = targetDirection.name.tr;
    final String orientationKey = isPortrait ? 'portrait' : 'landscape';
    toast('${'autoSwitchedReadDirection'.tr}: $directionName (${orientationKey.tr})');

    onEffectiveSettingChanged();
  }

  void onEffectiveSettingChanged() {
    clearImageContainerSized();
    state.readPageInfo.initialIndex = state.readPageInfo.currentImageIndex;
    _syncDisplayFirstPageAloneToState();
    updateSafely([layoutId]);
  }

  void _syncDisplayFirstPageAloneToState() {
    final bool effective = effectiveDisplayFirstPageAlone;
    if (state.displayFirstPageAlone != effective) {
      state.displayFirstPageAlone = effective;
      layoutLogic.toggleDisplayFirstPageAlone();
      updateSafely([topMenuId, bottomMenuId]);
    }
  }

  bool get isPortrait {
    if (readSetting.deviceDirection.value == DeviceDirection.portrait) {
      return true;
    }
    if (readSetting.deviceDirection.value == DeviceDirection.landscape) {
      return false;
    }
    final Size size = WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;
    return size.height >= size.width;
  }

  ReadDirection get effectiveReadDirection {
    if (readSetting.autoDetectWebtoon.isTrue && state.readPageInfo.readDirection != null) {
      return state.readPageInfo.readDirection!;
    }
    if (readSetting.enableOrientationSpecificReadDirection.isFalse || !GetPlatform.isMobile) {
      return readSetting.readDirection.value;
    }
    if (isPortrait) {
      return readSetting.portraitReadDirection.value;
    }
    return readSetting.landscapeReadDirection.value;
  }

  void saveReadDirection(ReadDirection value) {
    state.readPageInfo.readDirection = null;
    if (readSetting.enableOrientationSpecificReadDirection.isTrue && GetPlatform.isMobile) {
      if (isPortrait) {
        readSetting.savePortraitReadDirection(value);
      } else {
        readSetting.saveLandscapeReadDirection(value);
      }
    } else {
      readSetting.saveReadDirection(value);
    }
  }

  int get effectiveImageRegionWidthRatio {
    if (!GetPlatform.isMobile || readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return readSetting.imageRegionWidthRatio.value;
    }
    return isPortrait ? readSetting.portraitImageRegionWidthRatio.value : readSetting.landscapeImageRegionWidthRatio.value;
  }

  bool get effectiveDisplayFirstPageAlone {
    if (!GetPlatform.isMobile || readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return readSetting.displayFirstPageAlone.value;
    }
    return isPortrait ? readSetting.portraitDisplayFirstPageAlone.value : readSetting.landscapeDisplayFirstPageAlone.value;
  }

  bool get isInListReadDirection => ReadSetting.isListDirection(effectiveReadDirection);

  bool get isInDoubleColumnReadDirection => ReadSetting.isDoubleColumnDirection(effectiveReadDirection);

  bool get isInSinglePageReadDirection => ReadSetting.isSinglePageDirection(effectiveReadDirection);

  bool get isInFitWidthReadDirection => ReadSetting.isFitWidthDirection(effectiveReadDirection);

  bool get isInRight2LeftDirection => ReadSetting.isRight2LeftDirection(effectiveReadDirection);

  void toggleMenu() {
    state.isMenuOpen = !state.isMenuOpen;
    update([topMenuId, bottomMenuId, rightBottomInfoId]);
  }

  Future<void> toggleAutoMode() async {
    if (state.autoMode) {
      return closeAutoMode();
    }

    bool? begin = await Get.dialog(const AutoModeIntervalDialog());
    if (begin == null || !begin) {
      return;
    }

    enterAutoMode();
  }

  void enterAutoMode() {
    state.autoMode = true;
    update([autoModeId]);
    layoutLogic.enterAutoMode();
  }

  void closeAutoMode() {
    state.autoMode = false;
    update([autoModeId]);
    layoutLogic.closeAutoMode();
  }

  void handleTapZone(int index) {
    if (!inited) {
      return;
    }

    if (state.isScrolling) {
      return;
    }

    switch (readSetting.tapZoneConfig.actions[index]) {
      case TapZoneAction.none:
        break;
      case TapZoneAction.toggleMenu:
        toggleMenu();
      case TapZoneAction.prevPage:
        toPrev();
      case TapZoneAction.nextPage:
        toNext();
      case TapZoneAction.flipLeft:
        toLeft();
      case TapZoneAction.flipRight:
        toRight();
    }
  }

  /// click right arrow key
  void toLeft() {
    layoutLogic.toLeft();
  }

  /// click right arrow key
  void toRight() {
    layoutLogic.toRight();
  }

  /// to prev image or screen
  void toPrev() {
    layoutLogic.toPrev();
  }

  /// to next image or screen
  void toNext() {
    layoutLogic.toNext();
  }

  void handleM() {
    toggleDisplayFirstPageAlone();
  }

  /// Open in-app gallery details for the book currently being read (hotkey G).
  void handleG() {
    final ReadPageInfo info = state.readPageInfo;
    GalleryUrl? galleryUrl;

    final String? url = info.galleryUrl;
    if (url != null && url.isNotEmpty) {
      galleryUrl = GalleryUrl.tryParse(url);
      if (galleryUrl == null && info.gid != null && info.token != null && info.token!.length == 10) {
        galleryUrl = GalleryUrl(
          isEH: url.contains('e-hentai'),
          gid: info.gid!,
          token: info.token!,
        );
      }
    } else if (info.gid != null && info.token != null && info.token!.length == 10) {
      galleryUrl = GalleryUrl(
        isEH: true,
        gid: info.gid!,
        token: info.token!,
      );
    }

    if (galleryUrl == null) {
      toast('failed'.tr);
      log.info('handleG: no galleryUrl/gid/token for mode=${info.mode}');
      return;
    }

    final GalleryUrl target = galleryUrl;
    log.info('handleG: leave read then open details fullscreen gid=${target.gid}');
    toast('openGallery'.tr, isCenter: false);
    backRoute();
    Future<void>.delayed(Duration.zero, () {
      if (Get.isRegistered<DesktopLayoutPageLogic>()) {
        Get.find<DesktopLayoutPageLogic>().revealRightColumnForDetails();
      }
      toRoute(
        Routes.details,
        arguments: DetailsPageArgument(
          galleryUrl: target,
          onlineGalleryListProvider: info.mode == ReadMode.online ? info.onlineGalleryListProvider : null,
        ),
        preventDuplicates: false,
        id: fullScreen,
      );
    });
  }

  void jump2ImageIndex(int pageIndex) {
    layoutLogic.jump2ImageIndex(pageIndex);
  }

  void handleSlide(double pageNo) {
    state.readPageInfo.currentImageIndex = (pageNo - 1).toInt();
    update([sliderId, pageNoId]);
  }

  void handleSlideEnd(double pageNo) {
    jump2ImageIndex((pageNo - 1).toInt());
  }

  /// Sync thumbnails after user scrolling to image whose index is [targetImageIndex]
  void syncThumbnails(int targetImageIndex) {
    if (readSetting.showThumbnails.isFalse) {
      return;
    }

    int? firstThumbnailIndex = getCurrentVisibleThumbnails().firstOrNull?.index;
    int? lastThumbnailIndex = getCurrentVisibleThumbnails().lastOrNull?.index;
    if (firstThumbnailIndex == null) {
      return;
    }

    /// No more thumbnails, do not scroll more
    if (lastThumbnailIndex == state.readPageInfo.pageCount - 1 && targetImageIndex > firstThumbnailIndex) {
      return;
    }

    /// If a new scroll starts before previous scroll end, the previous scroll will be cancelled. So if user keeps scrolling
    /// the list, the scroll of the thumbnail list will be delayed until the user stops scrolling. We use Throttling to avoid.
    _thr.throttle(() {
      scrollThumbnailsToIndex(targetImageIndex);
    });
  }

  void scrollThumbnailsToIndex(int index) {
    if (!isClosed) {
      state.thumbnailsScrollController.scrollTo(
        index: max(0, index - 2),
        duration: const Duration(milliseconds: 200),
      );
    }
  }

  void handleTapSuperResolutionButton() {
    state.useSuperResolution = !state.useSuperResolution;
    log.info('toggle super resolution mode: ${state.useSuperResolution}');
    updateSafely([topMenuId]);
    layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
  }

  String getSuperResolutionProgress() {
    int gid = state.readPageInfo.gid!;
    SuperResolutionType type = state.readPageInfo.mode == ReadMode.downloaded ? SuperResolutionType.gallery : SuperResolutionType.archive;
    SuperResolutionInfo? superResolutionInfo = superResolutionService.get(gid, type);

    if (superResolutionInfo == null) {
      return '';
    }

    return '(${superResolutionInfo.imageStatuses.where((status) => status == SuperResolutionStatus.success).length}/${superResolutionInfo.imageStatuses.length})';
  }

  void toggleDisplayFirstPageAlone() {
    log.info('toggleDisplayFirstPageAlone->${!state.displayFirstPageAlone}');
    state.displayFirstPageAlone = !state.displayFirstPageAlone;

    layoutLogic.toggleDisplayFirstPageAlone();
    updateSafely([topMenuId, bottomMenuId]);
  }

  List<ItemPosition> getCurrentVisibleThumbnails() {
    return filterAndSortItems(state.thumbnailPositionsListener.itemPositions.value);
  }

  /// for some reason like slow loading of some image, [ItemPositions] may be not in index order, and even some of
  /// them are not in viewport
  List<ItemPosition> filterAndSortItems(Iterable<ItemPosition> positions) {
    positions = positions.where((item) => !(item.itemTrailingEdge < 0 || item.itemLeadingEdge > 1)).toList();
    (positions as List<ItemPosition>).sort((a, b) => a.index - b.index);
    return positions;
  }

  bool get canSwitchGallery =>
      readSetting.enableAutoSwitchGallery.isTrue && state.readPageInfo.adjacentGalleryFinder != null && switchGalleryHandler != null;

  /// User tries to turn to the page before the first one or after the last one, e.g. by tapping, keys or mouse wheel.
  ///
  /// The first try only shows which gallery is the previous or next one, and trying again switches to it, so that users won't leave
  /// current gallery by accident.
  ///
  /// Online galleries opened from a list (home/search/favorite/...) have no
  /// download list, so turning past the boundary directly opens the adjacent
  /// gallery in that source list. [fromDrag] keeps overscroll drag safe.
  void handleTurnPageBeyondBoundary(bool next, {bool fromDrag = false}) {
    if (!canSwitchGallery || _isLoadingAdjacentGallery || isSwitchingGallery) {
      return;
    }

    final AdjacentGallery? adjacent = state.readPageInfo.adjacentGalleryFinder!.call(next);

    if (state.readPageInfo.mode == ReadMode.online && !fromDrag) {
      _lastTurnPageBeyondBoundaryTime = DateTime.now();
      if (adjacent != null) {
        _switchGallery(adjacent);
      } else {
        state.switchGalleryHint = SwitchGalleryHint(next: next, gallery: null);
        updateSafely([switchGalleryHintId]);
        _hideSwitchGalleryHintLater();
      }
      return;
    }

    /// Mouse wheel and long pressed keys trigger this continuously, only a try after a pause is regarded as a confirmation
    DateTime now = DateTime.now();
    bool isNewTry = _lastTurnPageBeyondBoundaryTime == null || now.difference(_lastTurnPageBeyondBoundaryTime!) > const Duration(milliseconds: 400);
    _lastTurnPageBeyondBoundaryTime = now;

    SwitchGalleryHint? hint = state.switchGalleryHint;
    if (hint != null && hint.next == next) {
      if (isNewTry && hint.gallery != null) {
        _switchGallery(hint.gallery!);
      } else {
        _hideSwitchGalleryHintLater();
      }
      return;
    }

    state.switchGalleryHint = SwitchGalleryHint(next: next, gallery: adjacent);
    updateSafely([switchGalleryHintId]);
    _hideSwitchGalleryHintLater();
  }

  /// Dragging beyond the first or last page works the same as [handleTurnPageBeyondBoundary]
  void handleScrollNotification(ScrollNotification notification) {
    if (!canSwitchGallery) {
      return;
    }

    /// ignore scrollables in the other axis, e.g. the one of a single image in fit width mode
    Axis axis = effectiveReadDirection == ReadDirection.top2bottomList ? Axis.vertical : Axis.horizontal;
    if (notification.metrics.axis != axis) {
      return;
    }

    if (notification is ScrollStartNotification) {
      _dragOverscroll = 0;
    } else if (notification is OverscrollNotification && notification.dragDetails != null) {
      _dragOverscroll += notification.overscroll;
    } else if (notification is ScrollEndNotification) {
      double dragOverscroll = _dragOverscroll;
      _dragOverscroll = 0;
      if (dragOverscroll.abs() >= 40) {
        handleTurnPageBeyondBoundary(dragOverscroll > 0, fromDrag: true);
      }
    }
  }

  void hideSwitchGalleryHint() {
    _switchGalleryHintTimer?.cancel();
    if (state.switchGalleryHint != null) {
      state.switchGalleryHint = null;
      updateSafely([switchGalleryHintId]);
    }
  }

  void _hideSwitchGalleryHintLater() {
    _switchGalleryHintTimer?.cancel();
    _switchGalleryHintTimer = Timer(const Duration(seconds: 4), hideSwitchGalleryHint);
  }

  Future<void> _switchGallery(AdjacentGallery gallery) async {
    _isLoadingAdjacentGallery = true;

    ReadPageInfo? readPageInfo;
    try {
      readPageInfo = await gallery.loadReadPageInfo();
    } catch (e, s) {
      log.error('Load adjacent gallery failed: ${gallery.title}', e, s);
    }

    _isLoadingAdjacentGallery = false;

    /// read page is closed while loading
    if (isClosed) {
      return;
    }

    if (readPageInfo == null || readPageInfo.pageCount <= 0) {
      hideSwitchGalleryHint();
      toast('switchGalleryFailed'.tr);
      return;
    }

    log.info('Switch gallery in read page: ${state.readPageInfo.galleryTitle} -> ${readPageInfo.galleryTitle}');

    if (state.autoMode) {
      closeAutoMode();
    }
    isSwitchingGallery = true;
    switchGalleryHandler!.call(readPageInfo);
  }

  /// NeeView `NextValidBook` / `PrevValidBook` (Down / Up): jump straight to
  /// the next/previous readable gallery in the download order without waiting
  /// for the boundary double-press hint, and regardless of
  /// `enableAutoSwitchGallery` since this is an explicit user action.
  ///
  /// Adjacent finders of downloaded / local galleries already skip missing or
  /// image-less candidates (see read_page_info_util.dart).
  Future<void> jumpToAdjacentGallery(bool next) async {
    final AdjacentGalleryFinder? finder = state.readPageInfo.adjacentGalleryFinder;
    if (finder == null || switchGalleryHandler == null) {
      log.info('jumpToAdjacentGallery ignored: no adjacent gallery finder for mode=${state.readPageInfo.mode}');
      toast('switchGalleryFailed'.tr);
      return;
    }
    if (_isLoadingAdjacentGallery || isSwitchingGallery) {
      return;
    }

    _isLoadingAdjacentGallery = true;
    ReadPageInfo? readPageInfo;
    try {
      final AdjacentGallery? adjacent = finder(next);
      if (adjacent != null) {
        readPageInfo = await adjacent.loadReadPageInfo();
      }
    } catch (e, s) {
      log.error('Jump to adjacent gallery failed (next=$next)', e, s);
    }
    _isLoadingAdjacentGallery = false;

    /// read page is closed while loading
    if (isClosed) {
      return;
    }

    if (readPageInfo == null || readPageInfo.pageCount <= 0) {
      hideSwitchGalleryHint();
      log.info('No readable adjacent gallery (next=$next)');
      toast('switchGalleryFailed'.tr);
      return;
    }

    log.info('Jump gallery in read page (next=$next): ${state.readPageInfo.galleryTitle} -> ${readPageInfo.galleryTitle}');

    if (state.autoMode) {
      closeAutoMode();
    }
    isSwitchingGallery = true;
    switchGalleryHandler!.call(readPageInfo);
  }

  void recordReadProgress(int index) {
    /// left the first or last page
    if (state.switchGalleryHint != null && index != state.readPageInfo.currentImageIndex) {
      hideSwitchGalleryHint();
    }

    state.readPageInfo.currentImageIndex = index;
    update([sliderId, pageNoId, thumbnailNoId]);
  }

  Future<void> _flushReadProgress() async {
    readProgressService.updateReadProgress(
      state.readPageInfo.readProgressRecordStorageKey,
      state.readPageInfo.currentImageIndex,
    );
    _recordReadingHistory();
  }

  /// Keep reading history in sync with real reading: the reader can be opened
  /// straight from the downloads / archive lists without visiting the details
  /// page, and a gallery re-read later must move to the front of history.
  /// [HistoryService.recordReading] throttles repeated flushes per gallery.
  void _recordReadingHistory() {
    final ReadPageInfo info = state.readPageInfo;
    final int? gid = info.gid;
    if (gid == null || gid <= 0) {
      return;
    }
    unawaited(historyService.recordReading(
      gid: gid,
      galleryUrl: info.galleryUrl,
      title: info.galleryTitle,
      pageCount: info.pageCount,
      token: info.token,
    ));
  }

  void clearImageContainerSized() {
    state.imageContainerSizes = List.generate(state.readPageInfo.pageCount, (_) => null);
  }

  Future<void> openReadSetting(BuildContext context) async {
    if (styleSetting.isInDesktopLayout || styleSetting.isInTabletLayout) {
      await _showReadSettingDrawer(context);
    } else {
      await _pushReadSettingPage();
    }
  }

  Future<void> _pushReadSettingPage() async {
    restoreImmersiveMode();
    toRoute(Routes.settingRead, id: fullScreen)?.then((_) {
      applyCurrentImmersiveMode();
      state.focusNode.requestFocus();
    });
  }

  /// The drawer covers only part of read page, so keep immersive mode. Otherwise system bars show up during its animation,
  /// and the drawer and read page jitter because the safe area changes. Toggling immersive mode inside it still applies at once.
  Future<void> _showReadSettingDrawer(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.4),
      builder: (_) {
        double width = MediaQuery.of(context).size.width * 0.55;
        if (width < 360) {
          width = 360;
        }
        if (width > 600) {
          width = 600;
        }
        return Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: width,
            child: Material(
              elevation: 16,
              child: Navigator(
                key: const Key('readPageLogic'),
                initialRoute: '/',
                onGenerateRoute: (settings) {
                  final bool useCupertino = preferenceSetting.enableSwipeBackGesture.isTrue;
                  if (settings.name == '/') {
                    return _buildDrawerRoute(
                      builder: (_) => SettingReadPage(),
                      settings: settings,
                      useCupertino: useCupertino,
                    );
                  }
                  if (settings.name == '/keyboard_shortcuts') {
                    return _buildDrawerRoute(
                      builder: (_) => const SettingKeyboardShortcutsPage(),
                      settings: settings,
                      useCupertino: useCupertino,
                    );
                  }
                  if (settings.name == '/tap_zone_style') {
                    return _buildDrawerRoute(
                      builder: (_) => const SettingTapZonePage(),
                      settings: settings,
                      useCupertino: useCupertino,
                    );
                  }
                  return null;
                },
              ),
            ),
          ),
        );
      },
    );

    state.focusNode.requestFocus();
  }

  Route _buildDrawerRoute({
    required Widget Function(BuildContext) builder,
    required RouteSettings settings,
    required bool useCupertino,
  }) {
    if (useCupertino) {
      return PageRouteBuilder(
        pageBuilder: (context, __, ___) => builder(context),
        transitionsBuilder: (_, animation, __, child) => SlideTransition(
          position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero).animate(CurvedAnimation(parent: animation, curve: Curves.easeInOut)),
          child: child,
        ),
        settings: settings,
      );
    }
    return PageRouteBuilder(
      pageBuilder: (context, __, ___) => builder(context),
      transitionsBuilder: (_, animation, __, child) => FadeTransition(opacity: animation, child: child),
      settings: settings,
    );
  }
}
