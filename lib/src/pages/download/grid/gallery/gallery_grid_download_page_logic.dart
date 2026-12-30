import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/mixin/scroll_to_top_logic_mixin.dart';
import 'package:jhentai/src/mixin/scroll_to_top_state_mixin.dart';
import 'package:jhentai/src/mixin/update_global_gallery_status_logic_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_logic_mixin.dart';

import '../../../../database/database.dart';
import '../../../../service/gallery_download_service.dart';
import '../../../../service/log.dart';
import '../../../../utils/toast_util.dart';
import '../../../../widget/eh_alert_dialog.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_state_mixin.dart';
import '../../mixin/gallery/gallery_download_page_logic_mixin.dart';
import '../mixin/grid_download_page_logic_mixin.dart';
import '../mixin/grid_download_page_service_mixin.dart';
import '../mixin/grid_download_page_state_mixin.dart';
import 'gallery_grid_download_page_state.dart';

class GalleryGridDownloadPageLogic extends GetxController
    with
        Scroll2TopLogicMixin,
        MultiSelectDownloadPageLogicMixin<GalleryDownloadedData>,
        GalleryDownloadPageLogicMixin,
        GridBasePageLogic,
        UpdateGlobalGalleryStatusLogicMixin {
  GalleryGridDownloadPageState state = GalleryGridDownloadPageState();

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  GridBasePageState get gridBasePageState => state;

  @override
  MultiSelectDownloadPageStateMixin get multiSelectDownloadPageState => state;

  @override
  GridBasePageServiceMixin get galleryService => downloadService;

  @override
  Future<void> onInit() async {
    super.onInit();
    // 打开下载页不再自动比对磁盘：页面打开不是「用户删除」这个动作。
    // 磁盘同步只在用户显式点击「同步磁盘上已移除的下载」时执行。
  }

  void handleTapTitle(GalleryDownloadedData gallery) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectItem(gallery.gid);
    } else {
      goToDetailPage(gallery);
    }
  }

  /// Grid secondary/long-press: delegate to GalleryDownloadPageLogicMixin default
  /// path which shows the full bottom sheet (includes deleteTask/deleteTaskAndImages).
  /// Left tap (handleTapItem) still goes to read. Multi-select short-circuit remains.
  @override
  void handleLongPressOrSecondaryTapItem(GalleryDownloadedData item, BuildContext context, {Offset? position}) {
    super.handleLongPressOrSecondaryTapItem(item, context, position: position);
  }

  @override
  void handleRemoveItem(GalleryDownloadedData gallery, bool deleteImages, BuildContext context) async {
    bool isUpdatingDependent = downloadService.isUpdatingDependent(gallery.gid);

    if (isUpdatingDependent) {
      bool? result = await showDialog(
        context: context,
        builder: (_) => EHDialog(
          title: 'delete'.tr + '?',
          content: 'deleteUpdatingDependentHint'.tr,
        ),
      );
      if (result == null || !result) {
        return;
      }
    }

    try {
      await downloadService.deleteGallery(gallery, deleteImages: deleteImages, isManual: true);
      super.handleRemoveItem(gallery, deleteImages, context);
    } catch (e, stack) {
      log.error('Delete downloaded gallery failed, gid=${gallery.gid}', e, stack);
    }
  }

  @override
  void toggleEditMode() {
    if (!gridBasePageState.inEditMode) {
      exitSelectMode();
      toast('drag2sort'.tr);
    }
    gridBasePageState.inEditMode = !gridBasePageState.inEditMode;
    update([bodyId, editButtonId]);
  }

  @override
  void selectAllItem() {
    multiSelectDownloadPageState.selectedGids.clear();
    multiSelectDownloadPageState.selectedGids.addAll(state.currentGalleryObjects.map((archive) => archive.gid));
    updateSafely(multiSelectDownloadPageState.selectedGids.map((gid) => '$itemCardId::$gid').toList());
  }

  @override
  Future<void> saveGalleryOrderAfterDrag(int beforeIndex, int afterIndex) async {
    List<GalleryDownloadedData> galleries = state.currentGalleryObjects.cast();

    /// default order is 0, we must assign current order to the archive first
    for (int i = 0; i < galleries.length; i++) {
      GalleryDownloadedData gallery = galleries[i];
      GalleryDownloadInfo galleryDownloadInfo = downloadService.galleryDownloadInfos[gallery.gid]!;
      galleryDownloadInfo.sortOrder = i;
    }

    int head = min(beforeIndex, afterIndex);
    int tail = max(beforeIndex, afterIndex);

    for (int index = head; index <= tail; index++) {
      GalleryDownloadInfo galleryDownloadInfo = downloadService.galleryDownloadInfos[galleries[index].gid]!;

      if (index == beforeIndex) {
        galleryDownloadInfo.sortOrder = afterIndex;
      } else if (beforeIndex < afterIndex) {
        galleryDownloadInfo.sortOrder = index - 1;
      } else {
        galleryDownloadInfo.sortOrder = index + 1;
      }
    }

    await downloadService.updateGalleryOrder(galleries);
  }

  @override
  Future<void> saveGroupOrderAfterDrag(int beforeIndex, int afterIndex) async {
    return downloadService.updateGroupOrder(beforeIndex, afterIndex);
  }

  int _trafficJumpIndex = -1;

  /// Cycle to next gallery with traffic; enter group, scroll, highlight.
  Future<void> jumpToNextWithTraffic() async {
    final List<int> gids = downloadService.gidsWithTraffic;
    if (gids.isEmpty) {
      return;
    }

    _trafficJumpIndex = (_trafficJumpIndex + 1) % gids.length;
    final int gid = gids[_trafficJumpIndex];
    final GalleryDownloadInfo? info = downloadService.galleryDownloadInfos[gid];
    if (info == null) {
      return;
    }
    final String group = info.group;

    enterGroup(group);
    if (!await waitUntilGalleryInCurrentGroup(gid)) {
      return;
    }

    state.viewFilterController.ensureGidVisibleInFilterAndPage(
      gid: gid,
      sourceGalleries: state.galleryObjectsWithGroup(group),
      infos: downloadService.galleryDownloadInfos,
      pageKey: state.pageKeyForGroup(group),
    );

    final int? prev = state.highlightedTrafficGid;
    state.highlightedTrafficGid = gid;
    // One body rebuild so cards built while scrolling already carry highlight.
    update([bodyId]);
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;

    final GlobalKey key = state.galleryAnchorKeys.putIfAbsent(gid, () => GlobalKey());
    await scrollGridToGalleryGid(gid, key);

    // Never update bodyId here — remounting the grid jumps scroll back to top.
    updateSafely([
      if (prev != null) '$itemCardId::$prev',
      '$itemCardId::$gid',
      if (prev != null) '$galleryId::$prev',
      '$galleryId::$gid',
    ]);
    Future<void>.delayed(const Duration(seconds: 10), () {
      if (state.highlightedTrafficGid == gid) {
        state.highlightedTrafficGid = null;
        updateSafely(['$itemCardId::$gid', '$galleryId::$gid']);
      }
    });
  }
}
