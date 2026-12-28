import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../../../../setting/read_setting.dart';
import '../../../../utils/read_image_probe.dart';
import '../../../../utils/screen_size_util.dart';
import '../base/base_layout_logic.dart';
import '../base/list_layout_logic_mixin.dart';
import 'horizontal_list_layout_state.dart';

class HorizontalListLayoutLogic extends BaseLayoutLogic with ListLayoutLogicMixin {
  HorizontalListLayoutState state = HorizontalListLayoutState();

  @override
  ScrollOffsetController get scrollOffsetController => state.scrollOffsetController;

  /// 同竖向列表：连续翻页/长按重复按键在未完成的动画目标上累加，避免每次从
  /// 当前（动画中）位置重新起 200ms 动画导致丢位移、手感发涩。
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

  @override
  void toLeft() {
    if (readPageLogic.isInRight2LeftDirection) {
      toNext();
    } else {
      toPrev();
    }
  }

  @override
  void toRight() {
    if (readPageLogic.isInRight2LeftDirection) {
      toPrev();
    } else {
      toNext();
    }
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

  /// jump to a certain image
  @override
  void jump2ImageIndex(int imageIndex) {
    super.jump2ImageIndex(imageIndex);

    /// Method [jumpTo] leads to redrawing, so wo use scrollTo
    state.itemScrollController.scrollTo(index: imageIndex, duration: const Duration(milliseconds: 1));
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
    ItemPosition? firstPosition = getCurrentVisibleItems().firstOrNull;
    if (firstPosition == null) {
      return;
    }

    toImageIndex(min(firstPosition.index + 1, readPageState.readPageInfo.pageCount - 1));
  }

  void _toPrevScreen() => _scrollScreenByStep(-fullScreenWidth);

  void _toNextScreen() => _scrollScreenByStep(fullScreenWidth);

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

  void _scrollScreenByStep(double delta) {
    const Duration duration = Duration(milliseconds: 200);
    try {
      final ScrollPosition position = state.scrollOffsetController.position;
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
            duration: readSetting.enablePageTurnAnime.isFalse ? const Duration(milliseconds: 1) : duration,
          )
          .whenComplete(() {
        if (token == _scrollAnimationToken) {
          _scrollAnimationActive = false;
          _pendingScrollTarget = null;
        }
      });
    } catch (_) {
      state.scrollOffsetController.animateScroll(
        offset: delta,
        duration: readSetting.enablePageTurnAnime.isFalse ? const Duration(milliseconds: 1) : duration,
      );
    }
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
        /// changed read setting
        if (readPageLogic.effectiveReadDirection != ReadDirection.left2rightList && readPageLogic.effectiveReadDirection != ReadDirection.right2leftList) {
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

  @override
  Size getPlaceHolderSize(int imageIndex) {
    if (readPageState.imageContainerSizes[imageIndex] != null) {
      return readPageState.imageContainerSizes[imageIndex]!;
    }
    return Size((fullScreenWidth - readSetting.imageSpace.value) / 2, double.infinity);
  }

  @override
  FittedSizes getImageFittedSize(Size imageSize) {
    return applyBoxFit(
      BoxFit.contain,
      Size(imageSize.width, imageSize.height),
      Size(double.infinity, readPageState.displayRegionSize.height),
    );
  }
}
