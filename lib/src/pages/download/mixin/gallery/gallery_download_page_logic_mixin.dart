import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/mixin/scroll_to_top_logic_mixin.dart';
import 'package:jhentai/src/mixin/update_global_gallery_status_logic_mixin.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';

import '../../../../database/database.dart';
import '../../../../model/gallery_url.dart';
import '../../../../model/read_page_info.dart';
import '../../../details/details_page_logic.dart';
import '../../../../routes/routes.dart';
import '../../../../service/gallery_download_service.dart';
import '../../../../service/read_progress_service.dart';
import '../../../../setting/read_setting.dart';
import '../../../../utils/convert_util.dart';
import '../../../../utils/process_util.dart';
import '../../../../utils/read_page_info_util.dart';
import '../../../../utils/route_util.dart';
import '../../../../utils/toast_util.dart';
import '../../../../widget/eh_alert_dialog.dart';
import '../../../../widget/eh_context_menu.dart';
import '../../../../widget/eh_download_dialog.dart';
import '../basic/multi_select/multi_select_download_page_logic_mixin.dart';

mixin GalleryDownloadPageLogicMixin on GetxController
    implements Scroll2TopLogicMixin, MultiSelectDownloadPageLogicMixin<GalleryDownloadedData>, UpdateGlobalGalleryStatusLogicMixin {
  final String bodyId = 'bodyId';

  final GalleryDownloadService downloadService = galleryDownloadService;

  Future<void> syncRemovedFromDisk() async {
    int count = await downloadService.pruneGalleriesRemovedFromDisk();
    if (count > 0) {
      updateSafely([bodyId]);
    }
  }

  Future<void> handleChangeGroup(GalleryDownloadedData gallery) async {
    String oldGroup = downloadService.galleryDownloadInfos[gallery.gid]!.group;

    ({String group, bool downloadOriginalImage})? result = await Get.dialog(
      EHDownloadDialog(
        title: 'changeGroup'.tr,
        currentGroup: oldGroup,
        candidates: downloadService.allGroups,
      ),
    );

    if (result == null) {
      return;
    }

    String newGroup = result.group;
    if (newGroup == oldGroup) {
      return;
    }

    await downloadService.updateGroup(gallery, newGroup);

    update([bodyId]);
  }

  Future<void> handleLongPressGroup(String oldGroup) async {
    if (downloadService.galleryDownloadInfos.values.every((g) => g.group != oldGroup)) {
      return handleDeleteGroup(oldGroup);
    }
    return handleRenameGroup(oldGroup);
  }

  Future<void> handleRenameGroup(String oldGroup) async {
    ({String group, bool downloadOriginalImage})? result = await Get.dialog(
      EHDownloadDialog(
        title: 'renameGroup'.tr,
        currentGroup: oldGroup,
        candidates: downloadService.allGroups,
      ),
    );

    if (result == null) {
      return;
    }

    String newGroup = result.group;
    if (newGroup == oldGroup) {
      return;
    }

    return doRenameGroup(oldGroup, newGroup);
  }

  Future<void> doRenameGroup(String oldGroup, String newGroup) async {
    await downloadService.renameGroup(oldGroup, newGroup);
    update([bodyId]);
  }

  Future<void> handleDeleteGroup(String oldGroup) async {
    bool? success = await Get.dialog(EHDialog(title: 'deleteGroup'.tr + '?'));
    if (success == null || !success) {
      return;
    }

    await downloadService.deleteGroup(oldGroup);

    update([bodyId]);
  }

  @override
  void handleTapItem(GalleryDownloadedData item) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectItem(item.gid);
    } else {
      goToReadPage(item);
    }
  }

  @override
  void handleLongPressOrSecondaryTapItem(GalleryDownloadedData item, BuildContext context, {Offset? position}) {
    if (multiSelectDownloadPageState.inMultiSelectMode) {
      toggleSelectItem(item.gid);
    } else {
      showBottomSheet(item, context, position: position);
    }
  }

  void handleResumeAllTasks() {
    downloadService.resumeAllDownloadGallery();
  }

  void handlePauseAllTasks() {
    downloadService.pauseAllDownloadGallery();
  }

  void handleRemoveItem(GalleryDownloadedData gallery, bool deleteImages, BuildContext context) async {
    downloadService.update([downloadService.galleryCountChangedId]);
  }

  void handleAssignPriority(GalleryDownloadedData gallery, int priority) {
    downloadService.assignPriority(gallery, priority);
    updateSafely([bodyId]);
  }

  void handleReDownloadItem(GalleryDownloadedData gallery) {
    downloadService.reDownloadGallery(gallery);
  }

  void goToDetailPage(GalleryDownloadedData gallery) {
    final GalleryUrl? parsed = GalleryUrl.tryParse(gallery.galleryUrl);
    final GalleryUrl galleryUrl = parsed ??
        GalleryUrl(
          isEH: gallery.galleryUrl.contains('e-hentai'),
          gid: gallery.gid,
          token: gallery.token,
        );

    toRoute(
      Routes.details,
      arguments: DetailsPageArgument(galleryUrl: galleryUrl),
      preventDuplicates: false,
    );
  }

  Future<void> goToReadPage(GalleryDownloadedData gallery) async {
    final GalleryDownloadInfo? downloadInfo = downloadService.galleryDownloadInfos[gallery.gid];
    final bool canReadDownloaded = downloadInfo?.downloadProgress.downloadStatus == DownloadStatus.downloaded &&
        downloadService.downloadStorageError.value.isEmpty;

    /// 未下完或下载盘离线时回退在线阅读，避免打开本地阅读页后整本空白/卡住。
    if (!canReadDownloaded) {
      int readIndexRecord = await readProgressService.getReadProgress(gallery.gid);
      toRoute(
        Routes.read,
        arguments: ReadPageInfo(
          mode: ReadMode.online,
          gid: gallery.gid,
          token: gallery.token,
          galleryTitle: gallery.title,
          galleryUrl: gallery.galleryUrl,
          initialIndex: readIndexRecord,
          readProgressRecordStorageKey: gallery.gid.toString(),
          pageCount: gallery.pageCount,
          useSuperResolution: false,
          readDirection: isWebtoonGalleryFromTagString(gallery.tags) ? ReadDirection.top2bottomList : null,
        ),
      );
      return;
    }

    /// Completed galleries load their image rows on demand; the reader reads
    /// them synchronously. 第三方阅读器是否可用也依赖这批图片路径。
    await downloadService.ensureGalleryImagesLoaded(gallery.gid);

    /// 云端直存画廊的图片在 Google Drive，本地目录不存在；下载盘离线时本地目录也打不开。
    /// 第三方阅读器只接受本地目录，这两种情况必须回退到内置阅读页。
    if (isThirdPartyViewerUsableForDownloadedGallery(gallery)) {
      openThirdPartyViewer(downloadService.computeGalleryDownloadAbsolutePath(gallery.title, gallery.gid));
      return;
    }

    int readIndexRecord = await readProgressService.getReadProgress(gallery.gid);

    /// page_count 在库里可能是 0（旧数据/元数据重建留下的），此时阅读页的
    /// Slider 会因 min(1) > max(0) 断言红屏。用实际图片数兜底。
    final int downloadedImageCount = downloadService.galleryDownloadInfos[gallery.gid]?.images.length ?? 0;
    final int effectivePageCount = gallery.pageCount > 0 ? gallery.pageCount : downloadedImageCount;

    toRoute(
      Routes.read,
      arguments: ReadPageInfo(
        mode: ReadMode.downloaded,
        gid: gallery.gid,
        token: gallery.token,
        galleryTitle: gallery.title,
        galleryUrl: gallery.galleryUrl,
        initialIndex: readIndexRecord,
        readProgressRecordStorageKey: gallery.gid.toString(),
        pageCount: effectivePageCount,
        useSuperResolution: superResolutionService.get(gallery.gid, SuperResolutionType.gallery) != null,
        readDirection: isWebtoonGalleryFromTagString(gallery.tags) ? ReadDirection.top2bottomList : null,
        adjacentGalleryFinder: (bool next) => findAdjacentDownloadedGallery(gallery.gid, next),
      ),
    );
  }

  void showBottomSheet(GalleryDownloadedData gallery, BuildContext context, {Offset? position}) {
    /// Follow upstream: one shared context menu (showMenu on desktop, action sheet on mobile).
    /// Calling showCupertinoModalPopup directly here rendered a full-width iOS action sheet on desktop.
    showEHContextMenu(
      context,
      position: position,
      actions: <EHContextMenuAction>[
        EHContextMenuAction(
          text: 'openGallery'.tr,
          onTap: () => goToDetailPage(gallery),
        ),
        if (superResolutionSetting.modelDirectoryPath.value != null &&
            downloadService.galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloaded &&
            (superResolutionService.get(gallery.gid, SuperResolutionType.gallery) == null ||
                superResolutionService.get(gallery.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.paused))
          EHContextMenuAction(
            text: 'superResolution'.tr,
            onTap: () async {
              if (superResolutionService.get(gallery.gid, SuperResolutionType.gallery) == null && gallery.downloadOriginalImage) {
                bool? result = await Get.dialog(EHDialog(title: 'attention'.tr + '!', content: 'superResolveOriginalImageHint'.tr));
                if (result != true) {
                  return;
                }
              }

              superResolutionService.superResolve(gallery.gid, SuperResolutionType.gallery);
            },
          ),
        if (superResolutionService.get(gallery.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.running)
          EHContextMenuAction(
            text: 'stopSuperResolution'.tr,
            onTap: () => superResolutionService.pauseSuperResolve(gallery.gid, SuperResolutionType.gallery).then((_) => toast("success".tr)),
          ),
        if (superResolutionService.get(gallery.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.paused ||
            superResolutionService.get(gallery.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.success)
          EHContextMenuAction(
            text: 'deleteSuperResolvedImage'.tr,
            onTap: () => superResolutionService.deleteSuperResolve(gallery.gid, SuperResolutionType.gallery).then((_) => toast("success".tr)),
          ),
        EHContextMenuAction(
          text: 'changeGroup'.tr,
          onTap: () => handleChangeGroup(gallery),
        ),
        EHContextMenuAction(
          text: 'changePriority'.tr,
          onTap: () => showPrioritySheet(gallery, context, position: position),
        ),
        EHContextMenuAction(
          text: 'reDownload'.tr,
          onTap: () => handleReDownloadItem(gallery),
        ),
        EHContextMenuAction(
          text: 'deleteTask'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => handleRemoveItem(gallery, false, context),
        ),
        EHContextMenuAction(
          text: 'deleteTaskAndImages'.tr,
          color: UIConfig.alertColor(context),
          onTap: () => handleRemoveItem(gallery, true, context),
        ),
      ],
    );
  }

  void showPrioritySheet(GalleryDownloadedData gallery, BuildContext context, {Offset? position}) {
    showEHContextMenu(
      context,
      position: position,
      actions: <EHContextMenuAction>[
        EHContextMenuAction(
          text: '${'priority'.tr} : 1 (${'highest'.tr})',
          isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == 1,
          onTap: () => handleAssignPriority(gallery, 1),
        ),
        ...[2, 3]
            .map((i) => EHContextMenuAction(
                  text: '${'priority'.tr} : $i',
                  isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == i,
                  onTap: () => handleAssignPriority(gallery, i),
                ))
            .toList(),
        EHContextMenuAction(
          text: '${'priority'.tr} : 4 (${'default'.tr})',
          isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == 4,
          onTap: () => handleAssignPriority(gallery, 4),
        ),
        EHContextMenuAction(
          text: '${'priority'.tr} : 5',
          isDefault: downloadService.galleryDownloadInfos[gallery.gid]?.priority == 5,
          onTap: () => handleAssignPriority(gallery, 5),
        ),
      ],
    );
  }

  Future<void> handleMultiResumeTasks() async {
    for (int gid in multiSelectDownloadPageState.selectedGids) {
      downloadService.resumeDownloadGalleryByGid(gid);
    }

    exitSelectMode();
  }

  Future<void> handleMultiPauseTasks() async {
    for (int gid in multiSelectDownloadPageState.selectedGids) {
      downloadService.pauseDownloadGalleryByGid(gid);
    }

    exitSelectMode();
  }

  Future<void> handleMultiReDownloadItems() async {
    bool? result = await Get.dialog(
      EHDialog(title: 'reDownload'.tr, content: 'multiReDownloadHint'.tr),
    );

    if (result == true) {
      for (int gid in multiSelectDownloadPageState.selectedGids) {
        downloadService.reDownloadGalleryByGid(gid);
      }

      exitSelectMode();
    }
  }

  Future<void> handleMultiChangeGroup() async {
    ({String group, bool downloadOriginalImage})? result = await Get.dialog(
      EHDownloadDialog(
        title: 'changeGroup'.tr,
        candidates: downloadService.allGroups,
      ),
    );

    if (result == null) {
      return;
    }

    String newGroup = result.group;

    for (int gid in multiSelectDownloadPageState.selectedGids) {
      await downloadService.updateGroupByGid(gid, newGroup);
    }

    multiSelectDownloadPageState.inMultiSelectMode = false;
    multiSelectDownloadPageState.selectedGids.clear();
    updateSafely([bottomAppbarId, bodyId]);
  }

  Future<void> handleMultiDelete() async {
    bool isUpdatingDependent = multiSelectDownloadPageState.selectedGids.any(downloadService.isUpdatingDependent);

    bool? result = await Get.dialog(
      EHDialog(
        title: 'delete'.tr,
        content: 'multiDeleteHint'.tr + (isUpdatingDependent ? '\n\n' + 'deleteUpdatingDependentHint'.tr : ''),
      ),
    );

    if (result == true) {
      List<Future> futures = [];

      for (int gid in multiSelectDownloadPageState.selectedGids) {
        futures.add(downloadService.deleteGalleryByGid(gid, isManual: true));
      }

      exitSelectMode();
      await Future.wait(futures);
      updateGlobalGalleryStatus();
    }
  }
}
