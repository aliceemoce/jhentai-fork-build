import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_logic_mixin.dart';
import 'package:jhentai/src/setting/performance_setting.dart';

import '../../../../database/database.dart';
import '../../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../../mixin/update_global_gallery_status_logic_mixin.dart';
import '../../../../service/gallery_download_service.dart';
import '../../../../service/local_config_service.dart';
import '../../../../service/log.dart';
import '../../../../widget/eh_alert_dialog.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_logic_mixin.dart';
import '../../mixin/basic/multi_select/multi_select_download_page_state_mixin.dart';
import 'gallery_list_download_page_state.dart';

class GalleryListDownloadPageLogic extends GetxController
    with Scroll2TopLogicMixin, MultiSelectDownloadPageLogicMixin<GalleryDownloadedData>, GalleryDownloadPageLogicMixin, UpdateGlobalGalleryStatusLogicMixin {
  GalleryListDownloadPageState state = GalleryListDownloadPageState();

  @override
  MultiSelectDownloadPageStateMixin get multiSelectDownloadPageState => state;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  late Worker maxGalleryNum4AnimationListener;

  int _trafficJumpIndex = -1;

  @override
  Future<void> onInit() async {
    super.onInit();

    // Remote jump may run before config read finishes; never block on an open completer.
    state.displayGroups = {'default'.tr};
    if (!state.displayGroupsCompleter.isCompleted) {
      state.displayGroupsCompleter.complete();
    }

    String? displayGroupsString = await localConfigService.read(configKey: ConfigEnum.displayGalleryGroups);
    if (displayGroupsString != null) {
      state.displayGroups = Set.from(jsonDecode(displayGroupsString));
      updateSafely([bodyId]);
    }

    maxGalleryNum4AnimationListener = ever(performanceSetting.maxGalleryNum4Animation, (_) => updateSafely([bodyId]));

    // 打开下载页不再自动比对磁盘：页面打开不是「用户删除」这个动作。
    // 磁盘同步只在用户显式点击「同步磁盘上已移除的下载」时执行。
  }

  @override
  void onClose() {
    super.onClose();

    maxGalleryNum4AnimationListener.dispose();
  }

  Future<void> toggleDisplayGroups(String groupName) async {
    await state.displayGroupsCompleter.future;

    if (state.displayGroups.contains(groupName)) {
      state.displayGroups.remove(groupName);
    } else {
      state.displayGroups.add(groupName);
    }

    await localConfigService.write(configKey: ConfigEnum.displayGalleryGroups, value: jsonEncode(state.displayGroups.toList()));
    state.groupedListController.toggleGroup(groupName);
  }

  Future<void> ensureDisplayGroup(String groupName) async {
    await state.displayGroupsCompleter.future;
    if (state.displayGroups.contains(groupName)) {
      return;
    }
    state.displayGroups.add(groupName);
    await localConfigService.write(
      configKey: ConfigEnum.displayGalleryGroups,
      value: jsonEncode(state.displayGroups.toList()),
    );
    updateSafely([bodyId]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await WidgetsBinding.instance.endOfFrame;
  }

  @override
  Future<void> doRenameGroup(String oldGroup, String newGroup) async {
    await state.displayGroupsCompleter.future;

    state.displayGroups.remove(oldGroup);
    return super.doRenameGroup(oldGroup, newGroup);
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

    state.groupedListController.removeElement(gallery).then((_) async {
      state.selectedGids.remove(gallery.gid);
      try {
        await downloadService.deleteGallery(gallery, deleteImages: deleteImages, isManual: true);
      } catch (e, stack) {
        log.error('Delete downloaded gallery failed, gid=${gallery.gid}', e, stack);
      }
      updateGlobalGalleryStatus();
    });
  }

  @override
  Future<void> selectAllItem() async {
    await state.displayGroupsCompleter.future;

    List<GalleryDownloadedData> galleries = [];
    for (String group in state.displayGroups) {
      galleries.addAll(downloadService.galleriesWithGroup(group));
    }

    multiSelectDownloadPageState.selectedGids.addAll(galleries.map((gallery) => gallery.gid));
    updateSafely(multiSelectDownloadPageState.selectedGids.map((gid) => '$itemCardId::$gid').toList());
  }

  /// Cycle to next gallery that currently has download traffic; scroll + highlight.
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

    await state.displayGroupsCompleter.future;
    if (!state.displayGroups.contains(group)) {
      state.displayGroups.add(group);
      await localConfigService.write(configKey: ConfigEnum.displayGalleryGroups, value: jsonEncode(state.displayGroups.toList()));
      updateSafely([bodyId]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
    }

    if (!state.groupedListController.isAttached) {
      return;
    }

    state.viewFilterController.ensureGidVisibleInFilterAndPage(
      gid: gid,
      sourceGalleries: downloadService.galleries,
      infos: downloadService.galleryDownloadInfos,
      pageKey: 'list',
    );

    final int? prev = state.highlightedTrafficGid;
    state.highlightedTrafficGid = gid;
    updateSafely([
      bodyId,
      if (prev != null) '$itemCardId::$prev',
      '$itemCardId::$gid',
    ]);
    await WidgetsBinding.instance.endOfFrame;

    await state.groupedListController.ensureVisible(
      gid.toString(),
      groupHeaderExtent: UIConfig.groupListHeight + 10,
      elementExtent: UIConfig.downloadPageCardHeight + 10,
    );

    Future<void>.delayed(const Duration(seconds: 8), () {
      if (state.highlightedTrafficGid == gid) {
        state.highlightedTrafficGid = null;
        updateSafely([bodyId, '$itemCardId::$gid']);
      }
    });
  }
}