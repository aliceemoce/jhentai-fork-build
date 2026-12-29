import 'package:flutter/material.dart';
import 'package:flutter_draggable_gridview/flutter_draggable_gridview.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_image.dart';
import 'package:jhentai/src/widget/gallery_title_text.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:jhentai/src/widget/download_storage_banner.dart';

import '../../../../mixin/scroll_to_top_logic_mixin.dart';
import '../../../../mixin/scroll_to_top_page_mixin.dart';
import '../../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../../routes/routes.dart';
import '../../../../setting/style_setting.dart';
import '../../../layout/mobile_v2/notification/tap_menu_button_notification.dart';
import '../../download_base_page.dart';
import 'grid_download_page_logic_mixin.dart';
import 'grid_download_page_service_mixin.dart';
import 'grid_download_page_state_mixin.dart';

mixin GridBasePage on StatelessWidget implements Scroll2TopPageMixin {
  DownloadPageGalleryType get galleryType;

  GridBasePageLogic get logic;

  GridBasePageState get state;

  @override
  Scroll2TopLogicMixin get scroll2TopLogic => logic;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: buildAppBar(context),
      body: buildBody(context),
      floatingActionButton: buildFloatingActionButton(),
      bottomNavigationBar: buildGridBottomAppBar(context),
    );
  }

  AppBar buildAppBar(BuildContext context) {
    return AppBar(
      centerTitle: true,
      leading: styleSetting.isInV2Layout
          ? IconButton(
              icon: isRouteAtTop(Routes.download) ? const Icon(Icons.arrow_back) : const FaIcon(FontAwesomeIcons.bars, size: 20),
              onPressed: () {
                if (isRouteAtTop(Routes.download)) {
                  backRoute(currentRoute: Routes.download);
                } else {
                  TapMenuButtonNotification().dispatch(context);
                }
              },
            )
          : null,
      titleSpacing: 0,
      title: DownloadPageSegmentControl(galleryType: galleryType),
      actions: buildAppBarActions(context),
    );
  }

  Widget buildBody(BuildContext context) {
    return GetBuilder<GridBasePageServiceMixin>(
      global: false,
      init: logic.galleryService,
      id: logic.galleryService.galleryCountChangedId,
      builder: (_) => GetBuilder<GridBasePageLogic>(
        global: false,
        init: logic,
        id: logic.bodyId,
        builder: (_) {
          final Widget? header = buildTopHeader(context);
          return Column(
            children: [
              if (header != null) header,
              const DownloadStorageBanner(compact: true),
              Expanded(
                child: NotificationListener<UserScrollNotification>(
                  onNotification: logic.onUserScroll,
                  child: EHWheelSpeedController(
                    controller: state.scrollController,
                    child: Obx(
                      () => state.inEditMode
                          ? DraggableGridViewBuilder(
                              key: PageStorageKey(state.currentGroup),
                              controller: state.scrollController,
                              padding: const EdgeInsets.only(left: 12, right: 16, bottom: 24),
                              children: getChildren(context),
                              dragFeedback: (List<DraggableGridItem> list, int index) {
                                return SizedBox(
                                  width: 150,
                                  height: 200,
                                  child: Center(child: DefaultTextStyle(style: DefaultTextStyle.of(context).style, child: list[index].child)),
                                );
                              },
                              dragPlaceHolder: (_, __) {
                                return PlaceHolderWidget(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: UIConfig.downloadPageGridViewCardDragBorderColor(context), width: 1.2),
                                    ),
                                  ),
                                );
                              },
                              dragCompletion: (_, int beforeIndex, int afterIndex) async {
                                if (state.isAtRoot) {
                                  await logic.saveGroupOrderAfterDrag(beforeIndex, afterIndex);
                                } else {
                                  await logic.saveGalleryOrderAfterDrag(beforeIndex - 1, afterIndex - 1);
                                }
                              },
                              gridDelegate: _buildGridDelegate(),
                            )
                          : GridView.builder(
                              key: PageStorageKey(state.currentGroup),
                              controller: state.scrollController,
                              padding: const EdgeInsets.only(left: 12, right: 16, bottom: 24),
                              cacheExtent: 500,
                              gridDelegate: _buildGridDelegate(),
                              itemCount: getLazyItemCount(),
                              itemBuilder: buildLazyItem,
                            ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  SliverGridDelegate _buildGridDelegate() {
    if (state.isAtRoot) {
      return styleSetting.crossAxisCountInGridDownloadPageForGroup.value == null
          ? const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: UIConfig.downloadPageGridViewCardWidth,
              mainAxisSpacing: 24,
              crossAxisSpacing: 12,
              childAspectRatio: UIConfig.downloadPageGridViewCardAspectRatio,
            )
          : SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: styleSetting.crossAxisCountInGridDownloadPageForGroup.value!,
              mainAxisSpacing: 24,
              crossAxisSpacing: 12,
              childAspectRatio: UIConfig.downloadPageGridViewCardAspectRatio,
            );
    }
    return styleSetting.crossAxisCountInGridDownloadPageForGallery.value == null
        ? const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: UIConfig.downloadPageGridViewCardWidth,
            mainAxisSpacing: 24,
            crossAxisSpacing: 12,
            childAspectRatio: UIConfig.downloadPageGridViewCardAspectRatio,
          )
        : SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: styleSetting.crossAxisCountInGridDownloadPageForGallery.value!,
            mainAxisSpacing: 24,
            crossAxisSpacing: 12,
            childAspectRatio: UIConfig.downloadPageGridViewCardAspectRatio,
          );
  }

  Widget? buildTopHeader(BuildContext context) {
    return null;
  }

  int getLazyItemCount() {
    if (state.isAtRoot) {
      return state.allRootGroups.length;
    }
    return 1 + state.currentGalleryObjects.length;
  }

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
    final dynamic gallery = state.currentGalleryObjects[index - 1];
    return GetBuilder<GridBasePageLogic>(
      global: false,
      init: logic,
      id: '${logic.galleryId}::${gallery.gid}',
      builder: (_) => galleryBuilder(context, gallery, state.inEditMode),
    );
  }

  List<Widget> buildAppBarActions(BuildContext context) {
    return [];
  }

  Widget? buildGridBottomAppBar(BuildContext context) {
    return null;
  }

  List<DraggableGridItem> getChildren(BuildContext context) {
    if (state.isAtRoot) {
      return state.allRootGroups
          .map((groupName) => DraggableGridItem(
                child: groupBuilder(context, groupName, state.inEditMode),
                isDraggable: state.inEditMode,
              ))
          .toList();
    }

    DraggableGridItem returnWidget = DraggableGridItem(
      child: ReturnWidget(
        onTap: () {
          state.inEditMode = false;
          logic.backGroup();
        },
      ),
    );

    List<DraggableGridItem> galleryWidgets = state.currentGalleryObjects
        .map(
          (gallery) => DraggableGridItem(
            child: GetBuilder<GridBasePageLogic>(
              global: false,
              init: logic,
              id: '${logic.galleryId}::${gallery.gid}',
              builder: (_) => galleryBuilder(context, gallery, state.inEditMode),
            ),
            isDraggable: state.inEditMode,
          ),
        )
        .toList();

    return [returnWidget, ...galleryWidgets];
  }

  GridGroup groupBuilder(BuildContext context, String groupName, bool inEditMode);

  GridGallery galleryBuilder(BuildContext context, covariant Object gallery, bool inEditMode);

  Widget buildGroupInnerImage(GalleryImage image, {int? galleryGid}) {
    return EHImage.autoLayout(
      galleryImage: image,
      galleryGid: galleryGid,
      fit: BoxFit.cover,
      borderRadius: BorderRadius.circular(8),
      maxBytes: 2 * 1024 * 1024,
    );
  }

  Widget buildGalleryImage(GalleryImage image, {int? galleryGid}) {
    return EHImage.autoLayout(
      galleryImage: image,
      galleryGid: galleryGid,
      fit: BoxFit.cover,
      forceFadeIn: true,
      borderRadius: BorderRadius.circular(12),
      maxBytes: 2 * 1024 * 1024,
      failedWidgetBuilder: (state) => const Center(child: Icon(Icons.broken_image_outlined)),
    );
  }
}

class ReturnWidget extends StatelessWidget {
  final VoidCallback onTap;

  const ReturnWidget({Key? key, required this.onTap}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: const Icon(Icons.keyboard_return),
    );
  }
}

class GridGallery extends StatelessWidget {
  final String title;
  final Widget widget;
  final bool parseFromBot;
  final bool isOriginal;
  final int? gid;
  final SuperResolutionType? superResolutionType;
  final VoidCallback? onTapWidget;
  final VoidCallback? onTapTitle;
  final void Function(Offset globalPosition)? onLongPress;
  final void Function(Offset globalPosition)? onSecondTap;
  final VoidCallback? onTertiaryTap;
  final bool highlighted;

  const GridGallery({
    Key? key,
    required this.title,
    required this.widget,
    required this.parseFromBot,
    required this.isOriginal,
    this.gid,
    this.superResolutionType,
    this.onTapWidget,
    this.onTapTitle,
    this.onLongPress,
    this.onSecondTap,
    this.onTertiaryTap,
    this.highlighted = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final Widget column = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTapWidget,
      onLongPressStart: onLongPress == null ? null : (details) => onLongPress!(details.globalPosition),
      onSecondaryTapDown: onSecondTap == null ? null : (details) => onSecondTap!(details.globalPosition),
      onTertiaryTapDown: (_) => onTertiaryTap?.call(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Expanded(
            child: Stack(
              children: [widget, buildChips(context)],
            ),
          ),
          GestureDetector(
            onTap: onTapTitle,
            child: Center(
              child: GalleryTitleText(
                gid: gid,
                title: title,
                breakWord: true,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
    if (!highlighted) {
      return column;
    }
    // Fixed high-contrast mark (not theme secondary): must stay readable in screenshots.
    const Color accent = Color(0xFFFFD600);
    const Color border = Color(0xFFD50000);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border, width: 5),
        boxShadow: const [
          BoxShadow(color: Color(0x99D50000), blurRadius: 14, spreadRadius: 2, offset: Offset.zero),
        ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          column,
          Positioned(
            top: 4,
            left: 4,
            right: 4,
            child: Material(
              color: accent,
              elevation: 6,
              borderRadius: BorderRadius.circular(6),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  '正在传 · 已定位',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.black, fontWeight: FontWeight.w900, fontSize: 14),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Positioned buildChips(BuildContext context) {
    return Positioned(
      bottom: 4,
      right: 4,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (parseFromBot)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              margin: const EdgeInsets.only(right: 4),
              decoration: BoxDecoration(
                color: UIConfig.backGroundColor(context),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: UIConfig.onBackGroundColor(context)),
              ),
              child: const Icon(Icons.smart_toy_outlined, size: UIConfig.downloadPageBotIconSize),
            ),
          if (gid != null && superResolutionType != null)
            GetBuilder<SuperResolutionService>(
              id: '${SuperResolutionService.superResolutionId}::$gid',
              builder: (_) {
                SuperResolutionInfo? superResolutionInfo = superResolutionService.get(gid!, superResolutionType!);
                return superResolutionInfo == null
                    ? const SizedBox()
                    : Container(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        margin: const EdgeInsets.only(right: 4),
                        decoration: BoxDecoration(
                          color: UIConfig.backGroundColor(context),
                          borderRadius: superResolutionInfo.status == SuperResolutionStatus.success ? null : BorderRadius.circular(4),
                          border: Border.all(color: UIConfig.onBackGroundColor(context)),
                          shape: superResolutionInfo.status == SuperResolutionStatus.success ? BoxShape.circle : BoxShape.rectangle,
                        ),
                        child: Text(
                          superResolutionInfo.status == SuperResolutionStatus.paused
                              ? 'AI'
                              : superResolutionInfo.status == SuperResolutionStatus.success
                                  ? 'AI'
                                  : 'AI(${superResolutionInfo.imageStatuses.fold<int>(0, (previousValue, element) => previousValue + (element == SuperResolutionStatus.success ? 1 : 0))}/${superResolutionInfo.imageStatuses.length})',
                          style: TextStyle(
                            fontSize: 9,
                            color: UIConfig.onBackGroundColor(context),
                            decoration: superResolutionInfo.status == SuperResolutionStatus.paused ? TextDecoration.lineThrough : null,
                          ),
                        ),
                      );
              },
            ),
          if (isOriginal)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                color: UIConfig.backGroundColor(context),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: UIConfig.onBackGroundColor(context)),
              ),
              child: Text('original'.tr, style: TextStyle(fontSize: 9, color: UIConfig.onBackGroundColor(context))),
            ),
        ],
      ),
    );
  }
}

class GridGroup extends StatelessWidget {
  static const int maxWidgetCount = 4;

  final String groupName;
  final int? contentSize;
  final List<Widget> widgets;
  final VoidCallback? onTap;
  final IconData? emptyIcon;
  final void Function(Offset globalPosition)? onLongPress;
  final void Function(Offset globalPosition)? onSecondTap;

  const GridGroup({
    Key? key,
    required this.groupName,
    required this.contentSize,
    required this.widgets,
    this.onTap,
    this.emptyIcon,
    this.onLongPress,
    this.onSecondTap,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onSecondaryTapDown: onSecondTap == null ? null : (details) => onSecondTap!(details.globalPosition),
      onLongPressStart: onLongPress == null ? null : (details) => onLongPress!(details.globalPosition),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(color: UIConfig.downloadPageGridViewGroupBackGroundColor(context), borderRadius: BorderRadius.circular(8)),
              padding: const EdgeInsets.all(UIConfig.downloadPageGridViewGroupPadding),
              child: widgets.isEmpty
                  ? Center(child: Icon(emptyIcon ?? Icons.folder, size: 32))
                  : Column(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Expanded(child: _buildInnerImage(0)),
                              Expanded(child: _buildInnerImage(1).marginOnly(left: UIConfig.downloadPageGridViewGroupPadding)),
                            ],
                          ),
                        ),
                        const SizedBox(height: UIConfig.downloadPageGridViewGroupPadding),
                        Expanded(
                          child: Row(
                            children: [
                              Expanded(child: _buildInnerImage(2)),
                              Expanded(child: _buildInnerImage(3).marginOnly(left: UIConfig.downloadPageGridViewGroupPadding)),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          Text('$groupName${contentSize == null ? '' : '(' + contentSize.toString() + ')'}', maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }

  Widget _buildInnerImage(int index) {
    if (widgets.length <= index) {
      return const SizedBox();
    }
    return widgets[index];
  }
}
