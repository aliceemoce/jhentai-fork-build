import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_context_menu.dart';

/// Shared card right-click / long-press download menu (search, thumbnail, stats).
/// One primary action per status only.
class GalleryCardDownloadMenuUtil {
  static DownloadStatus? statusOf(Gallery gallery) {
    return galleryDownloadService.galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus;
  }

  static String statusName(Gallery gallery) => statusOf(gallery)?.name ?? 'none';

  static List<String> menuActions(Gallery gallery) {
    final DownloadStatus? status = statusOf(gallery);
    if (status == null || status == DownloadStatus.none) {
      return <String>['download'];
    }
    if (status == DownloadStatus.downloading || status == DownloadStatus.switching) {
      return <String>['pauseDownload'];
    }
    if (status == DownloadStatus.paused || status == DownloadStatus.downloadFailed) {
      return <String>['resume'];
    }
    if (status == DownloadStatus.downloaded) {
      return <String>['openGallery'];
    }
    return <String>['download'];
  }

  static void showSheet({
    required BuildContext context,
    required Gallery gallery,
    required void Function(Gallery gallery) onOpenGallery,
    VoidCallback? onStatusChanged,
    Offset? position,
  }) {
    final List<EHContextMenuAction> actions = <EHContextMenuAction>[];

    for (final String key in menuActions(gallery)) {
      switch (key) {
        case 'download':
          actions.add(
            EHContextMenuAction(
              text: 'download'.tr,
              icon: const Icon(Icons.download, size: 18),
              onTap: () => download(gallery, onStatusChanged: onStatusChanged),
            ),
          );
          break;
        case 'pauseDownload':
          actions.add(
            EHContextMenuAction(
              text: 'pauseDownload'.tr,
              icon: const Icon(Icons.pause, size: 18),
              onTap: () => pause(gallery, onStatusChanged: onStatusChanged),
            ),
          );
          break;
        case 'resume':
          actions.add(
            EHContextMenuAction(
              text: 'resume'.tr,
              icon: const Icon(Icons.play_arrow, size: 18),
              onTap: () => resume(gallery, onStatusChanged: onStatusChanged),
            ),
          );
          break;
        case 'openGallery':
          actions.add(
            EHContextMenuAction(
              text: 'openGallery'.tr,
              icon: const Icon(Icons.open_in_new, size: 18),
              isDefault: true,
              onTap: () => onOpenGallery(gallery),
            ),
          );
          break;
      }
    }

    /// Reuse the upstream unified context menu: showMenu next to the cursor on
    /// desktop, CupertinoActionSheet on mobile. Calling showCupertinoModalPopup
    /// directly here rendered a full-width iOS action sheet on desktop.
    showEHContextMenu(context, position: position, actions: actions);
  }

  static Future<void> download(Gallery gallery, {VoidCallback? onStatusChanged}) async {
    if (galleryDownloadService.containGallery(gallery.gid)) {
      toast('hasDownloaded'.tr, isCenter: false);
      return;
    }

    final String group =
        downloadSetting.defaultGalleryGroup.value ?? galleryDownloadService.allGroups.firstOrNull ?? 'default'.tr;
    final bool downloadOriginalImage = downloadSetting.downloadOriginalImageByDefault.value;

    final GalleryDownloadedData data = GalleryDownloadedData(
      gid: gallery.gid,
      token: gallery.token,
      title: gallery.title,
      category: gallery.category,
      pageCount: gallery.pageCount ?? 0,
      galleryUrl: gallery.galleryUrl.url,
      uploader: gallery.uploader,
      publishTime: gallery.publishTime,
      downloadStatusIndex: DownloadStatus.downloading.index,
      downloadOriginalImage: downloadOriginalImage,
      sortOrder: 0,
      groupName: group,
      insertTime: DateTime.now().toString(),
      priority: GalleryDownloadService.defaultDownloadGalleryPriority,
      tags: tagMap2TagString(gallery.tags),
      tagRefreshTime: DateTime.now().toString(),
    );

    await galleryDownloadService.downloadGallery(
      data,
      onFavoriteSynced: (event) {
        if (event.gid != gallery.gid) {
          return;
        }
        gallery.favoriteTagIndex = event.isFavorite ? event.favIndex : null;
        gallery.favoriteTagName = event.isFavorite ? event.favoriteTagName : null;
        onStatusChanged?.call();
      },
    );
    onStatusChanged?.call();
    toast('${'beginToDownload'.tr}： ${gallery.gid}', isCenter: false);
  }

  static Future<void> pause(Gallery gallery, {VoidCallback? onStatusChanged}) async {
    final GalleryDownloadedData? data =
        galleryDownloadService.galleries.singleWhereOrNull((g) => g.gid == gallery.gid);
    if (data == null) {
      return;
    }
    await galleryDownloadService.pauseDownloadGallery(data);
    onStatusChanged?.call();
    toast('${'pause'.tr}： ${gallery.gid}', isCenter: false);
  }

  static Future<void> resume(Gallery gallery, {VoidCallback? onStatusChanged}) async {
    final GalleryDownloadedData? data =
        galleryDownloadService.galleries.singleWhereOrNull((g) => g.gid == gallery.gid);
    if (data == null) {
      return;
    }
    await galleryDownloadService.resumeDownloadGallery(data);
    onStatusChanged?.call();
    toast('${'resume'.tr}： ${gallery.gid}', isCenter: false);
  }

  static Future<Map<String, dynamic>> applyAction({
    required BuildContext context,
    required Gallery gallery,
    required String action,
    required void Function(Gallery gallery) onOpenGallery,
    VoidCallback? onStatusChanged,
  }) async {
    final List<String> allowed = menuActions(gallery);
    if (!allowed.contains(action)) {
      return <String, dynamic>{
        'ok': false,
        'error': 'action_not_allowed',
        'action': action,
        'status': statusName(gallery),
        'menuActions': allowed,
      };
    }

    switch (action) {
      case 'download':
        await download(gallery, onStatusChanged: onStatusChanged);
        break;
      case 'pauseDownload':
        await pause(gallery, onStatusChanged: onStatusChanged);
        break;
      case 'resume':
        await resume(gallery, onStatusChanged: onStatusChanged);
        break;
      case 'openGallery':
        onOpenGallery(gallery);
        break;
      default:
        return <String, dynamic>{'ok': false, 'error': 'unknown_action', 'action': action};
    }

    return <String, dynamic>{
      'ok': true,
      'action': action,
      'status': statusName(gallery),
      'menuActions': menuActions(gallery),
      'inQueue': galleryDownloadService.containGallery(gallery.gid),
    };
  }
}
