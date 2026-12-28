import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/mixin/scroll_to_top_page_mixin.dart';
import 'package:jhentai/src/pages/download/grid/gallery/gallery_grid_download_page_state.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_logic_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/basic/multi_select/multi_select_download_page_state_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_filter_bar.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_logic_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_mixin.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_page_state_mixin.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/gallery_title_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/utils/route_util.dart';

import '../../../../config/ui_config.dart';
import '../../../../model/gallery_image.dart';
import '../../../../service/gallery_download_service.dart';
import '../../../../service/bt_download_service.dart';
import '../../../../utils/speed_computer.dart';
import '../../../../widget/download_speed_summary_label.dart';
import '../../../../widget/gallery_cover_placeholder.dart';
import '../../download_base_page.dart';
import '../mixin/grid_download_page_logic_mixin.dart';
import '../mixin/grid_download_page_mixin.dart';
import 'gallery_grid_download_page_logic.dart';

class GalleryGridDownloadPage extends StatelessWidget with Scroll2TopPageMixin, MultiSelectDownloadPageMixin, GalleryDownloadPageMixin, GridBasePage {
  GalleryGridDownloadPage({Key? key}) : super(key: key);

  @override
  final DownloadPageGalleryType galleryType = DownloadPageGalleryType.download;
  @override
  final GalleryGridDownloadPageLogic logic = Get.put<GalleryGridDownloadPageLogic>(GalleryGridDownloadPageLogic(), permanent: true);
  @override
  final GalleryGridDownloadPageState state = Get.find<GalleryGridDownloadPageLogic>().state;

  @override
  GalleryDownloadPageLogicMixin get galleryDownloadPageLogic => logic;

  @override
  GalleryDownloadPageStateMixin get galleryDownloadPageState => state;

  @override
  MultiSelectDownloadPageLogicMixin get multiSelectDownloadPageLogic => logic;

  @override
  MultiSelectDownloadPageStateMixin get multiSelectDownloadPageState => state;

  @override
  List<Widget> buildAppBarActions(BuildContext context) {
    return [
      DownloadSpeedSummaryLabel(onTap: logic.jumpToNextWithTraffic),
      GetBuilder<GalleryGridDownloadPageLogic>(
        global: false,
        init: logic,
        id: logic.editButtonId,
        builder: (_) => IconButton(
          icon: const Icon(Icons.sort),
          selectedIcon: const Icon(Icons.save),
          onPressed: logic.toggleEditMode,
          isSelected: state.inEditMode,
        ),
      ),
      PopupMenuButton(
        itemBuilder: (context) {
          return [
            PopupMenuItem(
              value: 0,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [const Icon(Icons.view_list), const SizedBox(width: 12), Text('switch2ListMode'.tr)],
              ),
            ),
            PopupMenuItem(
              value: 1,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [const Icon(Icons.done_all), const SizedBox(width: 12), Text('multiSelect'.tr)],
              ),
            ),
            PopupMenuItem(
              value: 2,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [const Icon(Icons.play_arrow), const SizedBox(width: 12), Text('resumeAllTasks'.tr)],
              ),
            ),
            PopupMenuItem(
              value: 3,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [const Icon(Icons.pause), const SizedBox(width: 12), Text('pauseAllTasks'.tr)],
              ),
            ),
            PopupMenuItem(
              value: 5,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [const Icon(Icons.swap_vert_circle_outlined), const SizedBox(width: 12), Text('btDownload'.tr)],
              ),
            ),
            PopupMenuItem(
              value: 4,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [const Icon(Icons.search), const SizedBox(width: 12), Text('search'.tr)],
              ),
            ),
          ];
        },
        onSelected: (value) {
          if (value == 0) {
            DownloadPageBodyTypeChangeNotification(bodyType: DownloadPageBodyType.list).dispatch(context);
          }
          if (value == 1) {
            if (state.inEditMode) {
              return;
            }
            logic.enterSelectMode();
          }
          if (value == 2) {
            logic.handleResumeAllTasks();
          }
          if (value == 3) {
            logic.handlePauseAllTasks();
          }
          if (value == 4) {
            toRoute(Routes.downloadSearch);
          }
          if (value == 5) {
            toRoute(Routes.btDownload);
          }
        },
      ),
    ];
  }

  @override
  Widget? buildGridBottomAppBar(BuildContext context) {
    return buildBottomAppBar();
  }

  @override
  Widget? buildTopHeader(BuildContext context) {
    if (state.isAtRoot || state.inEditMode) {
      return null;
    }
    final List<GalleryDownloadedData> allInGroup = state.galleryObjectsWithGroup(state.currentGroup);
    final Map<int, GalleryDownloadInfo> infos = logic.downloadService.galleryDownloadInfos;
    final GalleryDownloadStatusCounts counts = state.viewFilterController.computeStatusCounts(allInGroup, infos);
    final List<GalleryDownloadedData> filtered = state.viewFilterController.filterGalleries(allInGroup, infos);

    return GalleryDownloadFilterBar(
      controller: state.viewFilterController,
      counts: counts,
      filteredCount: filtered.length,
      pageKey: state.pageKeyForGroup(state.currentGroup),
      onChanged: () {
        if (state.scrollController.hasClients) {
          state.scrollController.jumpTo(0);
        }
        logic.update([logic.bodyId]);
      },
    );
  }

  @override
  int getLazyItemCount() {
    if (state.isAtRoot) {
      return state.allRootGroups.length;
    }
    return 1 + state.visibleGalleriesInCurrentGroup().length;
  }

  @override
  Widget buildLazyItem(BuildContext context, int index) {
    if (state.isAtRoot) {
      return groupBuilder(context, state.allRootGroups[index], state.inEditMode);
    }
    if (index == 0) {
      return ReturnWidget(
        onTap: () {
          state.inEditMode = false;
          logic.backGroup();
        },
      );
    }
    final GalleryDownloadedData gallery = state.visibleGalleriesInCurrentGroup()[index - 1];
    return GetBuilder<GridBasePageLogic>(
      global: false,
      init: logic,
      id: '${logic.galleryId}::${gallery.gid}',
      builder: (_) => galleryBuilder(context, gallery, state.inEditMode),
    );
  }

  @override
  GridGroup groupBuilder(BuildContext context, String groupName, bool inEditMode) {
    List<GalleryDownloadedData> galleries = state.galleryObjectsWithGroup(groupName);

    /// 组封面取「真的有封面」的前 4 本：默认组前几本常常是只排了队、
    /// 一张图都没下的画廊，直接按顺序取会四个格子全空。
    final List<GalleryDownloadedData> preview = <GalleryDownloadedData>[];
    final List<GalleryDownloadedData> withoutCover = <GalleryDownloadedData>[];
    for (final GalleryDownloadedData gallery in galleries) {
      final GalleryImage? image = logic.downloadService.galleryDownloadInfos[gallery.gid]?.coverImage;
      if (image != null && (image.path != null || galleryTitleService.remoteCoverFor(gallery.gid) != null)) {
        preview.add(gallery);
      } else {
        withoutCover.add(gallery);
      }
      if (preview.length >= GridGroup.maxWidgetCount) {
        break;
      }
    }
    if (preview.length < GridGroup.maxWidgetCount) {
      preview.addAll(withoutCover.take(GridGroup.maxWidgetCount - preview.length));
    }

    return GridGroup(
      groupName: groupName,
      contentSize: galleries.length,
      widgets: preview
          .map(
            (gallery) => GetBuilder<GalleryDownloadService>(
              id: '${logic.downloadService.galleryDownloadSuccessId}::${gallery.gid}',
              builder: (_) => GetBuilder<GalleryDownloadService>(
                id: '${logic.downloadService.downloadImageUrlId}::${gallery.gid}::0',
                builder: (_) {
                  GalleryImage? image = logic.downloadService.galleryDownloadInfos[gallery.gid]?.coverImage;
                  image ??= galleryTitleService.remoteCoverFor(gallery.gid);

                  if (image == null) {
                    return GalleryCoverPlaceholder(
                      gid: gallery.gid,
                      title: galleryTitleService.display(gallery.gid, gallery.title),
                      fontSize: 18,
                    );
                  }

                  Widget cover = buildGroupInnerImage(image, galleryGid: gallery.gid);

                  if (logic.downloadService.galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
                    return cover;
                  }

                  return ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        cover,
                        ColoredBox(color: UIConfig.downloadPageGridCoverBlurColor.withValues(alpha: 0.6)),
                        const Center(child: Icon(Icons.download, color: UIConfig.downloadPageGridCoverOverlayColor)),
                      ],
                    ),
                  );
                },
              ),
            ),
          )
          .toList(),
      onTap: inEditMode ? null : () => logic.enterGroup(groupName),
      onLongPress: inEditMode ? null : (_) => logic.handleLongPressGroup(groupName),
      onSecondTap: inEditMode ? null : (_) => logic.handleLongPressGroup(groupName),
    );
  }

  @override
  GridGallery galleryBuilder(BuildContext context, GalleryDownloadedData gallery, bool inEditMode) {
    return GridGallery(
      key: state.highlightedTrafficGid == gallery.gid
          ? state.galleryAnchorKeys.putIfAbsent(gallery.gid, () => GlobalKey())
          : ValueKey<int>(gallery.gid),
      title: gallery.title,
      highlighted: state.highlightedTrafficGid == gallery.gid,
      widget: GetBuilder<GalleryGridDownloadPageLogic>(
        id: '${logic.itemCardId}::${gallery.gid}',
        builder: (_) => GetBuilder<GalleryDownloadService>(
          id: '${logic.downloadService.galleryDownloadSuccessId}::${gallery.gid}',
          builder: (_) {
            if (logic.downloadService.galleryDownloadInfos[gallery.gid]?.downloadProgress.downloadStatus == DownloadStatus.downloaded) {
              if (state.selectedGids.contains(gallery.gid)) {
                return Stack(
                  children: [_buildCover(gallery), _buildSelectedIcon()],
                );
              } else {
                return _buildCover(gallery);
              }
            }

            GalleryDownloadProgress downloadProgress = logic.downloadService.galleryDownloadInfos[gallery.gid]!.downloadProgress;
            GalleryDownloadSpeedComputer speedComputer = logic.downloadService.galleryDownloadInfos[gallery.gid]!.speedComputer;

            return Stack(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _buildCover(gallery),
                      ColoredBox(color: UIConfig.downloadPageGridCoverBlurColor.withValues(alpha: 0.6)),
                    ],
                  ),
                ),
                _buildCircularProgressIndicator(gallery, downloadProgress),
                _buildDownloadProgress(gallery, downloadProgress),
                _buildActionButton(gallery, downloadProgress, speedComputer),
                if (state.selectedGids.contains(gallery.gid)) _buildSelectedIcon(),
              ],
            );
          },
        ),
      ),
      parseFromBot: false,
      isOriginal: gallery.downloadOriginalImage,
      gid: gallery.gid,
      superResolutionType: SuperResolutionType.gallery,
      onTapWidget: inEditMode ? null : () => logic.handleTapItem(gallery),
      onTapTitle: inEditMode ? null : () => logic.handleTapTitle(gallery),
      onLongPress: inEditMode ? null : (position) => logic.handleLongPressOrSecondaryTapItem(gallery, context, position: position),
      onSecondTap: inEditMode ? null : (position) => logic.handleLongPressOrSecondaryTapItem(gallery, context, position: position),
      onTertiaryTap: inEditMode ? null : () => logic.handleTapTitle(gallery),
    );
  }

  GetBuilder<GalleryDownloadService> _buildCover(GalleryDownloadedData gallery) {
    return GetBuilder<GalleryDownloadService>(
      id: '${logic.downloadService.downloadImageUrlId}::${gallery.gid}::0',
      builder: (_) {
        return Obx(() {
          galleryTitleService.observeRevision();
          GalleryImage? image = logic.downloadService.galleryDownloadInfos[gallery.gid]?.coverImage;
          image ??= galleryTitleService.remoteCoverFor(gallery.gid);

          if (image == null) {
            return GalleryCoverPlaceholder(gid: gallery.gid, title: galleryTitleService.display(gallery.gid, gallery.title));
          }

          return buildGalleryImage(image, galleryGid: gallery.gid);
        });
      },
    );
  }

  Widget _buildSelectedIcon() {
    return Center(
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: UIConfig.downloadPageGridViewSelectIconColor),
          color: UIConfig.downloadPageGridViewSelectIconBackGroundColor,
        ),
        child: const Icon(Icons.check, color: UIConfig.downloadPageGridViewSelectIconColor),
      ),
    );
  }

  Center _buildCircularProgressIndicator(GalleryDownloadedData gallery, GalleryDownloadProgress downloadProgress) {
    return Center(
      child: Obx(() {
        btDownloadService.progressRevision.value;
        return GetBuilder<GalleryDownloadService>(
          id: '${logic.downloadService.galleryDownloadProgressId}::${gallery.gid}',
          builder: (_) {
            final btTask = btDownloadService.taskOf(gallery.gid);
            final double value = btTask != null
                ? btTask.progress
                : (downloadProgress.totalCount == 0 ? 0 : downloadProgress.curCount / downloadProgress.totalCount);
            return ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: UIConfig.downloadPageGridViewCircularProgressSize,
                minHeight: UIConfig.downloadPageGridViewCircularProgressSize,
              ),
              child: CircularProgressIndicator(
                value: value,
                color: UIConfig.downloadPageGridProgressColor,
                backgroundColor: UIConfig.downloadPageGridProgressBackGroundColor,
              ),
            );
          },
        );
      }),
    );
  }

  Center _buildDownloadProgress(GalleryDownloadedData gallery, GalleryDownloadProgress downloadProgress) {
    return Center(
      child: Obx(() {
        btDownloadService.progressRevision.value;
        return GetBuilder<GalleryDownloadService>(
          id: '${logic.downloadService.galleryDownloadProgressId}::${gallery.gid}',
          builder: (_) {
            final btTask = btDownloadService.taskOf(gallery.gid);
            final String text = btTask != null
                ? '${SpeedComputer.formatBytes(btTask.completedBytes)} / ${SpeedComputer.formatBytes(btTask.totalBytes)}'
                : '${downloadProgress.curCount} / ${downloadProgress.totalCount}';
            return Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: UIConfig.downloadPageGridViewInfoTextSize, color: UIConfig.downloadPageGridTextColor),
            );
          },
        );
      }).marginOnly(top: 60),
    );
  }

  GestureDetector _buildActionButton(GalleryDownloadedData gallery, GalleryDownloadProgress downloadProgress, GalleryDownloadSpeedComputer speedComputer) {
    return GestureDetector(
      onTap: () {
        downloadProgress.downloadStatus == DownloadStatus.paused || downloadProgress.downloadStatus == DownloadStatus.downloadFailed
            ? logic.downloadService.resumeDownloadGallery(gallery)
            : logic.downloadService.pauseDownloadGallery(gallery);
      },
      child: Center(
        child: Obx(() {
          btDownloadService.progressRevision.value;
          return GetBuilder<GalleryDownloadService>(
            id: '${logic.downloadService.galleryDownloadProgressId}::${gallery.gid}',
            builder: (_) {
              if (downloadProgress.downloadStatus == DownloadStatus.downloading) {
                final btTask = btDownloadService.taskOf(gallery.gid);
                if (btTask != null) {
                  return Text(
                    SpeedComputer.formatBytesPerSecond(btTask.downloadSpeed),
                    style: const TextStyle(
                      fontSize: UIConfig.downloadPageGridViewSpeedTextSize,
                      color: UIConfig.downloadPageGridTextColor,
                    ),
                  );
                }
                return GetBuilder<GalleryDownloadService>(
                  id: '${logic.downloadService.galleryDownloadSpeedComputerId}::${gallery.gid}',
                  builder: (_) => Text(
                    speedComputer.speed,
                    style: const TextStyle(
                      fontSize: UIConfig.downloadPageGridViewSpeedTextSize,
                      color: UIConfig.downloadPageGridTextColor,
                    ),
                  ),
                );
              }
              return Icon(
                downloadProgress.downloadStatus == DownloadStatus.paused
                    ? Icons.play_arrow
                    : downloadProgress.downloadStatus == DownloadStatus.downloadFailed
                        ? Icons.refresh
                        : Icons.done,
                color: UIConfig.downloadPageGridTextColor,
              );
            },
          );
        }),
      ),
    );
  }
}
