import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/pages/details/details_page.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop_thumbnail/desktop_thumbnail_search_page_tab_state.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/utils/shared_search_filter_util.dart';

import '../../../model/gallery.dart';
import '../../../model/search_config.dart';
import '../../../pages/details/details_page_logic.dart';
import '../../../setting/preference_setting.dart';
import '../../base/base_page_logic.dart';
import '../mixin/search_page_logic_mixin.dart';
import '../mixin/search_page_state_mixin.dart';

class DesktopThumbnailSearchPageTabLogic extends BasePageLogic with SearchPageLogicMixin {
  final NewSearchArgument newSearchArgument;
  final bool loadImmediately;

  @override
  final DesktopThumbnailSearchPageTabState state = DesktopThumbnailSearchPageTabState();

  /// Same key as desktop detailed search so filters / defaults stay in sync.
  @override
  String get searchConfigKey => SearchPageLogicMixin.searchPageConfigKey;

  DesktopThumbnailSearchPageTabLogic(this.newSearchArgument, this.loadImmediately);

  @override
  Future<void> onReady() async {
    await state.searchConfigInitCompleter.future;

    /// Inherit live desktop detailed-search filters as a base when available,
    /// then always apply newSearchArgument so tag/uploader keywords are not dropped.
    if (Get.isRegistered<DesktopSearchPageLogic>()) {
      final desk = Get.find<DesktopSearchPageLogic>();
      if (desk.state.tabLogics.isNotEmpty) {
        state.searchConfig = desk.currentTabLogic.state.searchConfig.copyWith();
      }
    }

    String? keyword = newSearchArgument.keyword;
    SearchBehaviour searchBehaviour = newSearchArgument.keywordSearchBehaviour ?? preferenceSetting.searchBehaviour.value;
    SearchConfig? rewriteSearchConfig = newSearchArgument.rewriteSearchConfig;

    if (rewriteSearchConfig != null) {
      state.searchConfig = rewriteSearchConfig.copyWith();
    } else if (searchBehaviour == SearchBehaviour.inheritAll) {
      state.searchConfig.keyword = keyword;
    } else if (searchBehaviour == SearchBehaviour.inheritPartially) {
      state.searchConfig.keyword = keyword;
      state.searchConfig.language = null;
      state.searchConfig.enableAllCategories();
    } else if (searchBehaviour == SearchBehaviour.none) {
      state.searchConfig = SearchConfig(keyword: keyword);
    }

    if (loadImmediately) {
      state.bodyType = SearchPageBodyType.galleries;
      state.hasSearched = true;
      handleClearAndRefresh();
    } else {
      /// Empty new tab: show history/suggestions — do not leave an empty gallery body that never loads.
      state.bodyType = SearchPageBodyType.suggestionAndHistory;
      state.hasSearched = false;
      update([bodyId, suggestionBodyId, galleryBodyId]);
    }
  }

  @override
  Future<void> saveSearchConfig(SearchConfig searchConfig) async {
    /// Same path as detailed search: write shared funnel + broadcast to stats/tabs.
    await persistAndBroadcastSharedSearchFilter(searchConfig);
  }

  /// Stay fullWidth: push details onto the left navigator covering the whole content area.
  /// Inject argument into DetailsPage — left anonymous Get.to skips onGenerateRoute args.
  @override
  void handleTapGalleryCard(Gallery gallery) async {
    state.searchFieldFocusNode.unfocus();
    final argument = DetailsPageArgument(
      galleryUrl: gallery.galleryUrl,
      gallery: gallery,
      onlineGalleryListProvider: () => state.galleries,
    );
    Get.to(
      () => DetailsPage(argument: argument).withEscOrFifthButton2BackLeftRoute(),
      id: left,
      preventDuplicates: false,
      transition: Transition.fadeIn,
      duration: const Duration(milliseconds: 150),
    );
  }
}
