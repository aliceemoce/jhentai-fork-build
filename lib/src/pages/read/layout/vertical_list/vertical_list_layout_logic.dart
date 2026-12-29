import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/pages/read/layout/vertical_list/vertical_list_layout_state.dart';
import 'package:jhentai/src/utils/gallery_cover_attach_util.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../../../setting/read_setting.dart';
import '../../../../utils/neeview_reading_util.dart';
import '../../../../utils/read_image_probe.dart';
import '../../../../utils/screen_size_util.dart';
import '../base/base_layout_logic.dart';
import '../base/list_layout_logic_mixin.dart';

class VerticalListLayoutLogic extends BaseLayoutLogic with ListLayoutLogicMixin {
  final String verticalLayoutId = 'verticalLayoutId';

  VerticalListLayoutState state = VerticalListLayoutState();

  @override
  ScrollOffsetController get scrollOffsetController => state.scrollOffsetController;

  late Worker imageRegionWidthRatioListener;
  late Worker portraitImageRegionWidthRatioListener;
  late Worker landscapeImageRegionWidthRatioListener;

  /// Generation counter for the background page-size probe; bumped on close
  /// and on width-ratio changes so stale probe loops stop touching state.
  int _pageSizeProbeGeneration = 0;
  bool _pageSizeProbeRebuildScheduled = false;

  /// Keyboard scroll accumulator: same semantics as the wheel controller, so
  /// holding a turn/scroll key (auto-repeat) keeps adding steps on top of the
  /// still-pending target instead of restarting each 200ms animation from the
  /// mid-animation pixel (which dropped the tail of every press).
  double? _pendingScrollTarget;
  bool _scrollAnimationActive = false;
  int _scrollAnimationToken = 0;
  DateTime? _lastScrollKeyAt;

  @override
  void onInit() {
    super.onInit();

    /// record reading progress and sync thumbnails list index
    state.itemPositionsListener.itemPositions.addListener(_readProgressListener);
  }

  void _onImageRegionWidthRatioChanged(int value) {
    readPageLogic.clearImageContainerSized();
    updateSafely([verticalLayoutId]);
    _startPageSizeProbe();
  }

  @override
  void onReady() {
    super.onReady();

    imageRegionWidthRatioListener = ever(readSetting.imageRegionWidthRatio, _onImageRegionWidthRatioChanged);
    portraitImageRegionWidthRatioListener = ever(readSetting.portraitImageRegionWidthRatio, _onImageRegionWidthRatioChanged);
    landscapeImageRegionWidthRatioListener = ever(readSetting.landscapeImageRegionWidthRatio, _onImageRegionWidthRatioChanged);

    _startPageSizeProbe();
  }

  @override
  void onClose() {
    super.onClose();

    _pageSizeProbeGeneration++;
    imageRegionWidthRatioListener.dispose();
    portraitImageRegionWidthRatioListener.dispose();
    landscapeImageRegionWidthRatioListener.dispose();
  }

  /// Pre-reads page dimensions from image headers so every list item has its
  /// final height before it scrolls into view. Without this the placeholder
  /// (half a screen) is replaced by the real height as each image decodes and
  /// the continuous scroll strip jumps while reading.
  void _startPageSizeProbe() {
    final int generation = ++_pageSizeProbeGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isClosed || generation != _pageSizeProbeGeneration) {
        return;
      }
      _runPageSizeProbe(generation);
    });
  }

  Future<void> _runPageSizeProbe(int generation) async {
    // The display region is assigned during the first layout pass.
    for (int attempt = 0; attempt < 20; attempt++) {
      if (isClosed || generation != _pageSizeProbeGeneration) {
        return;
      }
      if (!readPageState.displayRegionSize.isEmpty) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (isClosed || generation != _pageSizeProbeGeneration) {
      return;
    }

    final int count = readPageState.readPageInfo.pageCount;
    if (count <= 0) {
      return;
    }
    final int anchor = readPageState.readPageInfo.currentImageIndex.clamp(0, count - 1);
    final List<int> order = computePageProbeOrder(count, anchor);

    int next = 0;
    Future<void> lane() async {
      while (next < order.length) {
        if (isClosed || generation != _pageSizeProbeGeneration) {
          return;
        }
        final int index = order[next++];
        try {
          await _probePageContainerSize(index, generation);
        } catch (_) {
          // A broken/unreadable page simply keeps the placeholder size.
        }
        if (isClosed || generation != _pageSizeProbeGeneration) {
          return;
        }
      }
    }

    await Future.wait<void>(<Future<void>>[lane(), lane()]);
  }

  Future<void> _probePageContainerSize(int index, int generation) async {
    if (readPageState.imageContainerSizes[index] != null) {
      return;
    }
    final List<GalleryImage?> images = readPageState.images;
    if (index >= images.length) {
      return;
    }
    final GalleryImage? image = images[index];
    if (image == null) {
      return;
    }

    Size? intrinsicSize;
    if ((image.width ?? 0) > 0 && (image.height ?? 0) > 0) {
      intrinsicSize = Size(image.width!, image.height!);
    } else if (image.path != null && image.path!.isNotEmpty) {
      final String resolvedPath = resolveGalleryImageAbsolutePath(
        image.path!,
        gid: readPageState.readPageInfo.gid,
      );
      intrinsicSize = await ReadImageProbe.sizeOfFile(resolvedPath);
    }
    if (intrinsicSize == null || isClosed || generation != _pageSizeProbeGeneration) {
      return;
    }
    if (readPageState.imageContainerSizes[index] != null) {
      return;
    }
    final FittedSizes fittedSizes = getImageFittedSize(intrinsicSize);
    if (fittedSizes.destination.width <= 0 || fittedSizes.destination.height <= 0) {
      return;
    }
    readPageState.imageContainerSizes[index] = fittedSizes.destination;
    _schedulePageSizeProbeRebuild();
  }

  void _schedulePageSizeProbeRebuild() {
    if (_pageSizeProbeRebuildScheduled) {
      return;
    }
    _pageSizeProbeRebuildScheduled = true;
    Future<void>.delayed(const Duration(milliseconds: 34), () {
      _pageSizeProbeRebuildScheduled = false;
      if (isClosed) {
        return;
      }
      updateSafely([verticalLayoutId]);
    });
  }

  @override
  void toLeft() {
    toPrev();
  }

  @override
  void toRight() {
    toNext();
  }

  /// to prev image or screen
  @override
  void toPrev() {
    if (isAtBoundary(false)) {
      return readPageLogic.handleTurnPageBeyondBoundary(false);
    }

    switch (readSetting.turnPageMode.value) {
      case TurnPageMode.image:
        return _toPrevImage();
      case TurnPageMode.screen:
        return _toPrevScreen();
      case TurnPageMode.adaptive:
        List<ItemPosition> positions = getCurrentVisibleItems();
        if (positions.length > 1) {
          return _toPrevImage();
        }
        return _toPrevScreen();
    }
  }

  /// to next image or screen
  @override
  void toNext() {
    if (isAtBoundary(true)) {
      return readPageLogic.handleTurnPageBeyondBoundary(true);
    }

    switch (readSetting.turnPageMode.value) {
      case TurnPageMode.image:
        return _toNextImage();
      case TurnPageMode.screen:
        return _toNextScreen();
      case TurnPageMode.adaptive:
        List<ItemPosition> positions = getCurrentVisibleItems();
        if (positions.length > 1) {
          return _toNextImage();
        }
        return _toNextScreen();
    }
  }

  /// NeeView `NextScrollPage` (Space): scroll down 0.5 viewport; when the list
  /// is already at the bottom, fall back to [toNext] like MoveToNextFrame.
  @override
  void scrollDown() => _scrollScreenByNeeView(true);

  /// NeeView `PrevScrollPage` (Shift+Space): scroll up 0.5 viewport; when the
  /// list is already at the top, fall back to [toPrev].
  @override
  void scrollUp() => _scrollScreenByNeeView(false);

  void _scrollScreenByNeeView(bool next) {
    try {
      ScrollPosition position = state.scrollOffsetController.position;
      final double base = _resolvePendingScrollBase(position) ?? position.pixels;
      final double remaining = next
          ? max(0.0, position.maxScrollExtent - base)
          : max(0.0, base - position.minScrollExtent);
      final double viewport = position.viewportDimension;
      final double? computed = computeNeeViewScrollStep(
        remaining: remaining,
        viewport: viewport,
      );
      if (computed == null) {
        /// NeeView EndMargin: remaining distance below 10px counts as the end.
        _resetAccumulatedScroll();
        next ? toNext() : toPrev();
        return;
      }
      _animateAccumulatedScroll(position, next ? computed : -computed);
    } catch (_) {
      /// list is not attached
      _resetAccumulatedScroll();
      next ? toNext() : toPrev();
    }
  }

  double? _resolvePendingScrollBase(ScrollPosition position) {
    final bool activeRecently = _scrollAnimationActive &&
        _lastScrollKeyAt != null &&
        DateTime.now().difference(_lastScrollKeyAt!) < const Duration(milliseconds: 230);
    if (!activeRecently || _pendingScrollTarget == null) {
      return null;
    }
    final double minValue = position.minScrollExtent.isFinite ? position.minScrollExtent : double.negativeInfinity;
    final double maxValue = position.maxScrollExtent.isFinite ? position.maxScrollExtent : double.infinity;
    return _pendingScrollTarget!.clamp(minValue, maxValue).toDouble();
  }

  /// Scroll by [delta] on top of the still-pending target (NeeView
  /// `SetPoint(point + delta, 0.2s)`), so rapid presses / key auto-repeat
  /// accumulate instead of dropping the unfinished part of the last animation.
  void _animateAccumulatedScroll(ScrollPosition position, double delta) {
    final double current = position.pixels;
    final double base = _resolvePendingScrollBase(position) ?? current;
    final double target = computeAccumulatedWheelTarget(
      base: base,
      delta: delta,
      minExtent: position.minScrollExtent,
      maxExtent: position.maxScrollExtent,
    );
    _pendingScrollTarget = target;
    _lastScrollKeyAt = DateTime.now();
    final double relative = target - current;
    final int token = ++_scrollAnimationToken;
    if (relative.abs() < 0.01) {
      _scrollAnimationActive = false;
      return;
    }
    _scrollAnimationActive = true;
    state.scrollOffsetController
        .animateScroll(
          offset: relative,
          duration: readSetting.enablePageTurnAnime.isFalse ? const Duration(milliseconds: 1) : const Duration(milliseconds: 200),
        )
        .whenComplete(() {
      if (token == _scrollAnimationToken) {
        _scrollAnimationActive = false;
        _pendingScrollTarget = null;
      }
    });
  }

  void _resetAccumulatedScroll() {
    _scrollAnimationToken++;
    _scrollAnimationActive = false;
    _pendingScrollTarget = null;
    _lastScrollKeyAt = null;
  }

  void _scrollScreenByStep(double delta) {
    try {
      _animateAccumulatedScroll(state.scrollOffsetController.position, delta);
    } catch (_) {
      /// list is not attached yet: keep the old direct animation behaviour
      state.scrollOffsetController.animateScroll(
        offset: delta,
        duration: readSetting.enablePageTurnAnime.isFalse ? const Duration(milliseconds: 1) : const Duration(milliseconds: 200),
      );
    }
  }

  /// jump to a certain image
  @override
  void jump2ImageIndex(int imageIndex) {
    /// Method [jumpTo] leads to redrawing, so wo use scrollTo
    state.itemScrollController.scrollTo(index: imageIndex, duration: const Duration(milliseconds: 1));
    super.jump2ImageIndex(imageIndex);
  }

  /// scroll to a certain image
  @override
  void scroll2ImageIndex(int imageIndex, [Duration? duration]) {
    state.itemScrollController.scrollTo(
      index: imageIndex,
      duration: duration ?? const Duration(milliseconds: 200),
    );
    super.scroll2ImageIndex(imageIndex, duration);
  }

  /// scroll or jump until one image in viewport currently reach top
  void _toPrevImage() {
    ItemPosition? firstPosition = getCurrentVisibleItems().firstOrNull;
    if (firstPosition == null) {
      return;
    }

    int targetIndex = firstPosition.itemLeadingEdge < 0 ? firstPosition.index : firstPosition.index - 1;
    toImageIndex(max(targetIndex, 0));
  }

  /// scroll or jump until last image in viewport currently reach top
  void _toNextImage() {
    ItemPosition? lastPosition = getCurrentVisibleItems().lastOrNull;
    if (lastPosition == null) {
      return;
    }

    int targetIndex = (lastPosition.itemLeadingEdge > 0 && lastPosition.itemTrailingEdge > 1) ? lastPosition.index : lastPosition.index + 1;
    toImageIndex(min(targetIndex, readPageState.readPageInfo.pageCount - 1));
  }

  void _toPrevScreen() {
    _scrollScreenByStep(-_getVisibleHeight());
  }

  void _toNextScreen() {
    _scrollScreenByStep(_getVisibleHeight());
  }

  @override
  void enterAutoMode() {
    if (readSetting.autoModeStyle.value == AutoModeStyle.scroll) {
      _enterAutoModeByScroll();
    } else {
      _enterAutoModeByTurnPage();
    }
  }

  void _enterAutoModeByScroll() {
    int restPageCount = readPageState.readPageInfo.pageCount - readPageState.readPageInfo.currentImageIndex - 1;
    double totalTime = restPageCount * readSetting.autoModeInterval.value;

    readPageLogic.toggleMenu();

    state.scrollOffsetController
        .scrollToEnd(
          duration: Duration(milliseconds: (totalTime * 1000).toInt()),
        )
        .then((_) => readPageLogic.closeAutoMode());
  }

  void _enterAutoModeByTurnPage() {
    readPageLogic.toggleMenu();

    autoModeTimer = Timer.periodic(
      Duration(milliseconds: (readSetting.autoModeInterval.value * 1000).toInt()),
      (_) {
        /// changed read direction
        if (readPageLogic.effectiveReadDirection != ReadDirection.top2bottomList) {
          Get.engine.addPostFrameCallback((_) {
            readPageLogic.closeAutoMode();
          });
          autoModeTimer?.cancel();
          return;
        }

        /// stop when at bottom
        ItemPosition? lastPosition = getCurrentVisibleItems().lastOrNull;

        if (lastPosition == null) {
          Get.engine.addPostFrameCallback((_) {
            readPageLogic.closeAutoMode();
          });
          autoModeTimer?.cancel();
          return;
        }

        /// sometimes itemTrailingEdge is not equal to 1.0
        if (lastPosition.index == readPageState.readPageInfo.pageCount - 1 && lastPosition.itemTrailingEdge <= 1.2) {
          Get.engine.addPostFrameCallback((_) {
            readPageLogic.closeAutoMode();
          });
          autoModeTimer?.cancel();
          return;
        }

        toNext();
      },
    );
  }

  @override
  List<ItemPosition> getCurrentVisibleItems() {
    return readPageLogic.filterAndSortItems(state.itemPositionsListener.itemPositions.value);
  }

  void _readProgressListener() {
    int? firstImageIndex = getCurrentVisibleItems().firstOrNull?.index;

    if (firstImageIndex == null) {
      return;
    }

    readPageLogic.recordReadProgress(firstImageIndex);
    readPageLogic.syncThumbnails(firstImageIndex);
  }

  double _getVisibleHeight() {
    return screenHeight - Get.mediaQuery.padding.bottom - (readSetting.enableImmersiveMode.isTrue ? 0 : Get.mediaQuery.padding.top);
  }

  /// Compute image container size when we haven't parsed image's size
  @override
  Size getPlaceHolderSize(int imageIndex) {
    if (readPageState.imageContainerSizes[imageIndex] != null) {
      return readPageState.imageContainerSizes[imageIndex]!;
    }
    return Size(readPageState.displayRegionSize.width * readPageLogic.effectiveImageRegionWidthRatio / 100, readPageState.displayRegionSize.height / 2);
  }

  /// Compute image container size
  @override
  FittedSizes getImageFittedSize(Size imageSize) {
    return applyBoxFit(
      BoxFit.contain,
      Size(imageSize.width, imageSize.height),
      Size(readPageState.displayRegionSize.width * readPageLogic.effectiveImageRegionWidthRatio / 100, double.infinity),
    );
  }
}
