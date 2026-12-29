import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/mixin/scroll_to_top_logic_mixin.dart';
import 'package:jhentai/src/mixin/update_global_gallery_status_logic_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/archive/archive_download_page_state_mixin.dart';
import 'package:jhentai/src/service/archive_download_service.dart';

import '../../../../database/database.dart';
import '../../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../../utils/toast_util.dart';
import '../../mixin/archive/archive_download_page_logic_mixin.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_logic_mixin.dart';
import '../mixin/grid_download_page_logic_mixin.dart';
import '../mixin/grid_download_page_service_mixin.dart';
import '../mixin/grid_download_page_state_mixin.dart';
import 'archive_grid_download_page_state.dart';

class ArchiveGridDownloadPageLogic extends GetxController
    with
        Scroll2TopLogicMixin,
        MultiSelectDownloadPageLogicMixin<ArchiveDownloadedData>,
        ArchiveDownloadPageLogicMixin,
        GridBasePageLogic,
        UpdateGlobalGalleryStatusLogicMixin {
  final ArchiveGridDownloadPageState state = ArchiveGridDownloadPageState();

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  GridBasePageState get gridBasePageState => state;

  @override
  ArchiveDownloadPageStateMixin get archiveDownloadPageState => state;

  @override
  GridBasePageServiceMixin get galleryService => archiveDownloadService;

  void handleTapTitle(ArchiveDownloadedData archive) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectItem(archive.gid);
    } else {
      goToDetailPage(archive);
    }
  }

  /// Grid secondary/long-press: open details directly (fork Y-080).
  /// Left tap still goes to read via [handleTapItem]. List pages keep bottom sheet.
  @override
  void handleLongPressOrSecondaryTapItem(ArchiveDownloadedData item, BuildContext context, {Offset? position}) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectItem(item.gid);
    } else {
      goToDetailPage(item);
    }
  }

  @override
  Future<void> handleRemoveItem(ArchiveDownloadedData archive) async {
    bool confirmed = await confirmDestructiveAction(title: 'delete'.tr + '?');
    if (!confirmed) {
      return;
    }
    await archiveDownloadService.deleteArchive(archive.gid, isManual: true).then((_) => super.handleRemoveItem(archive));
    updateGlobalGalleryStatus();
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
    List<ArchiveDownloadedData> archives = state.currentGalleryObjects.cast();

    /// default order is 0, we must assign current order to the archive first
    for (int i = 0; i < archives.length; i++) {
      ArchiveDownloadedData archive = archives[i];
      ArchiveDownloadInfo archiveDownloadInfo = archiveDownloadService.archiveDownloadInfos[archive.gid]!;
      archiveDownloadInfo.sortOrder = i;
    }

    int head = min(beforeIndex, afterIndex);
    int tail = max(beforeIndex, afterIndex);

    for (int index = head; index <= tail; index++) {
      ArchiveDownloadInfo archiveDownloadInfo = archiveDownloadService.archiveDownloadInfos[archives[index].gid]!;

      if (index == beforeIndex) {
        archiveDownloadInfo.sortOrder = afterIndex;
      } else if (beforeIndex < afterIndex) {
        archiveDownloadInfo.sortOrder = index - 1;
      } else {
        archiveDownloadInfo.sortOrder = index + 1;
      }
    }

    await archiveDownloadService.batchUpdateArchiveInDatabase(archives);
  }

  @override
  Future<void> saveGroupOrderAfterDrag(int beforeIndex, int afterIndex) {
    return archiveDownloadService.updateGroupOrder(beforeIndex, afterIndex);
  }

  @override
  Future<void> changeParseSource(int gid, ArchiveParseSource parseSource) async {
    await super.changeParseSource(gid, parseSource);
    updateSafely(['${super.galleryId}::$gid']);
  }

  int _trafficJumpIndex = -1;

  /// Cycle to next archive with traffic; enter group, scroll, highlight.
  Future<void> jumpToNextWithTraffic() async {
    final List<int> gids = archiveDownloadService.gidsWithTraffic;
    if (gids.isEmpty) {
      return;
    }

    _trafficJumpIndex = (_trafficJumpIndex + 1) % gids.length;
    final int gid = gids[_trafficJumpIndex];
    final ArchiveDownloadInfo? info = archiveDownloadService.archiveDownloadInfos[gid];
    if (info == null) {
      return;
    }
    final String group = info.group;

    enterGroup(group);
    if (!await waitUntilGalleryInCurrentGroup(gid)) {
      return;
    }

    final int? prev = state.highlightedTrafficGid;
    state.highlightedTrafficGid = gid;
    update([bodyId]);
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;

    final GlobalKey key = state.galleryAnchorKeys.putIfAbsent(gid, () => GlobalKey());
    await scrollGridToGalleryGid(gid, key);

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
