import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/search/desktop_thumbnail/desktop_thumbnail_search_page_tab_logic.dart';
import 'package:jhentai/src/pages/search/desktop_thumbnail/desktop_thumbnail_search_page_tab_state.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_gallery_collection.dart';

import '../../../config/ui_config.dart';
import '../../base/base_page.dart';
import '../mixin/search_page_mixin.dart';
import '../mixin/search_page_state_mixin.dart';

class DesktopThumbnailSearchPageTabView extends BasePage<DesktopThumbnailSearchPageTabLogic, DesktopThumbnailSearchPageTabState>
    with SearchPageMixin<DesktopThumbnailSearchPageTabLogic, DesktopThumbnailSearchPageTabState> {
  const DesktopThumbnailSearchPageTabView({Key? key, required this.logic}) : super(key: key, showJumpButton: true, showScroll2TopButton: true);

  @override
  final DesktopThumbnailSearchPageTabLogic logic;

  @override
  DesktopThumbnailSearchPageTabState get state => logic.state;

  @override
  AppBar? buildAppBar(BuildContext context) => null;

  @override
  Widget buildBody(BuildContext context) {
    return Column(
      children: [
        buildHeader(context),
        if (state.bodyType == SearchPageBodyType.suggestionAndHistory)
          GetBuilder<DesktopThumbnailSearchPageTabLogic>(
            global: false,
            init: logic,
            id: logic.suggestionBodyId,
            builder: (_) => state.inputGalleryUrl == null && state.inputGalleryImagePageUrl == null
                ? Expanded(child: buildSuggestionAndHistoryBody(context))
                : buildOpenGalleryArea(),
          )
        else
          Expanded(
            child: GetBuilder<DesktopThumbnailSearchPageTabLogic>(
              global: false,
              init: logic,
              id: logic.galleryBodyId,
              builder: (_) => super.buildBody(context),
            ),
          ),
      ],
    );
  }

  Widget buildHeader(BuildContext context) {
    return Container(
      height: UIConfig.desktopSearchBarHeight,
      margin: const EdgeInsets.only(left: 2, right: 2),
      child: Row(
        children: [
          Expanded(child: buildSearchField().marginOnly(left: 8)),
          ...buildActionButtons(),
        ],
      ),
    );
  }

  @override
  Widget buildGalleryCollection(BuildContext context) {
    return EHGalleryCollection(
      key: state.galleryCollectionKey,
      context: context,
      galleries: state.galleries,
      listMode: ListMode.waterfallFlowBig,
      loadingState: state.loadingState,
      handleTapCard: logic.handleTapGalleryCard,
      handleLongPressCard: (gallery, position) => logic.handleLongPressCard(context, gallery, position: position),
      handleSecondaryTapCard: (gallery, position) => logic.handleSecondaryTapCard(context, gallery, position: position),
      handleLoadMore: logic.loadMore,
    );
  }
}
