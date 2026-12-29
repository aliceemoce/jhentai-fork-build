import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';

import '../../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../../service/local_gallery_service.dart';
import 'grid_download_page_service_mixin.dart';
import 'grid_download_page_state_mixin.dart';

mixin GridBasePageLogic on GetxController implements Scroll2TopLogicMixin {
  final String bodyId = 'bodyId';
  final String galleryId = 'galleryId';
  final String editButtonId = 'editButtonId';

  GridBasePageState get gridBasePageState;

  GridBasePageServiceMixin get galleryService;

  void enterGroup(String group) {
    gridBasePageState.currentGroup = group;
    update([bodyId]);
  }

  void backGroup() {
    gridBasePageState.currentGroup = LocalGalleryService.rootPath;
    update([bodyId, editButtonId]);
  }

  void toggleEditMode() {
    if (!gridBasePageState.inEditMode) {
      toast('drag2sort'.tr);
    }
    gridBasePageState.inEditMode = !gridBasePageState.inEditMode;
    update([bodyId, editButtonId]);
  }

  Future<void> saveGalleryOrderAfterDrag(int beforeIndex, int afterIndex);

  Future<void> saveGroupOrderAfterDrag(int beforeIndex, int afterIndex);

  void handleResumeAllTasks();

  void handlePauseAllTasks();

  /// After [enterGroup], wait until group grid (not root) lists [gid].
  Future<bool> waitUntilGalleryInCurrentGroup(int gid) async {
    for (int i = 0; i < 40; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!gridBasePageState.isAtRoot && _gidInCurrentObjects(gid)) {
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    return false;
  }

  bool _gidInCurrentObjects(int gid) {
    for (final Object o in gridBasePageState.currentGalleryObjects) {
      if ((o as dynamic).gid == gid) {
        return true;
      }
    }
    return false;
  }

  int galleryGridCrossAxisCount(double viewportWidth) {
    final int? fixed = styleSetting.crossAxisCountInGridDownloadPageForGallery.value;
    if (fixed != null && fixed > 0) {
      return fixed;
    }
    const double horizontalPad = 28;
    const double spacing = 12;
    const double maxW = UIConfig.downloadPageGridViewCardWidth;
    final double inner = math.max(1, viewportWidth - horizontalPad);
    return math.max(1, ((inner + spacing) / (maxW + spacing)).floor());
  }

  double estimateGalleryRowExtent(double viewportWidth, int cols) {
    const double pad = 28;
    const double spacing = 12;
    final double cellW = (viewportWidth - pad - spacing * (cols - 1)) / cols;
    final double cellH = cellW / UIConfig.downloadPageGridViewCardAspectRatio;
    // title line under cover
    return cellH + spacing + 28;
  }

  bool _keyLayoutReady(GlobalKey key) {
    final BuildContext? ctx = key.currentContext;
    if (ctx == null) {
      return false;
    }
    final RenderObject? ro = ctx.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) {
      return false;
    }
    return ro.size.height > 8 && ro.size.width > 8;
  }

  Future<bool> _tryEnsureVisible(GlobalKey key, {required bool animate}) async {
    if (!_keyLayoutReady(key)) {
      return false;
    }
    final BuildContext ctx = key.currentContext!;
    await Scrollable.ensureVisible(
      ctx,
      alignment: 0.15,
      duration: animate ? const Duration(milliseconds: 360) : Duration.zero,
      curve: Curves.easeOut,
    );
    await WidgetsBinding.instance.endOfFrame;
    return _keyLayoutReady(key);
  }

  Future<bool> _animateToGalleryIndex(int index) async {
    final ScrollController scroll = gridBasePageState.galleryScrollController;
    if (!scroll.hasClients || index < 0) {
      return false;
    }
    final double vw = scroll.position.viewportDimension;
    final int cols = galleryGridCrossAxisCount(vw);
    final double rowH = estimateGalleryRowExtent(vw, cols);
    // +1 for return tile at index 0
    final int row = (index + 1) ~/ cols;
    final double target = (row * rowH).clamp(0.0, scroll.position.maxScrollExtent);
    await scroll.animateTo(target, duration: const Duration(milliseconds: 360), curve: Curves.easeOut);
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    return true;
  }

  /// Scroll group grid so [gid] card is on screen. Prefers GlobalKey; falls back to offset estimate.
  Future<bool> scrollGridToGalleryGid(int gid, GlobalKey key) async {
    for (int i = 0; i < 12; i++) {
      await WidgetsBinding.instance.endOfFrame;
      if (await _tryEnsureVisible(key, animate: i == 0)) {
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }

    final ScrollController scroll = gridBasePageState.galleryScrollController;
    final int index = gridBasePageState.currentGalleryObjects.indexWhere((o) => (o as dynamic).gid == gid);
    if (index < 0 || !scroll.hasClients) {
      return false;
    }

    final double max = scroll.position.maxScrollExtent;
    final double vw = scroll.position.viewportDimension;
    final int cols = galleryGridCrossAxisCount(vw);
    final double rowH = estimateGalleryRowExtent(vw, cols);
    final double estimated = ((index + 1) ~/ cols) * rowH;

    // Virtualized grid: cell must enter build range before GlobalKey attaches.
    for (final double scale in <double>[1.0, 0.8, 1.2, 0.6, 1.4, 0.5, 1.6]) {
      final double t = (estimated * scale).clamp(0.0, max);
      scroll.jumpTo(t);
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      if (await _tryEnsureVisible(key, animate: true)) {
        return true;
      }
    }

    final double step = math.max(80.0, vw * 0.45);
    for (double o = 0; o <= max + 1; o += step) {
      scroll.jumpTo(o.clamp(0.0, max));
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      if (_keyLayoutReady(key)) {
        await _tryEnsureVisible(key, animate: true);
        return true;
      }
    }
    return false;
  }
}
