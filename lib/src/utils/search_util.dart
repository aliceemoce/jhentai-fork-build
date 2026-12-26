import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../model/jh_layout.dart';
import '../model/search_config.dart';
import '../pages/layout/desktop/desktop_layout_page_logic.dart';
import '../pages/search/desktop/desktop_search_page_logic.dart';
import '../pages/search/desktop_thumbnail/desktop_thumbnail_search_page_logic.dart';
import '../pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import '../pages/search/quick_search/quick_search_page.dart';
import '../routes/routes.dart';
import '../setting/preference_setting.dart';
import '../setting/style_setting.dart';
import '../widget/eh_search_config_dialog.dart';

Future<void> newSearch({String? keyword, SearchConfig? rewriteSearchConfig, bool forceNewRoute = false}) async {
  assert(keyword != null || rewriteSearchConfig != null);

  switch (styleSetting.actualLayout) {
    case LayoutMode.desktop:
      if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
        Get.put(DesktopThumbnailSearchPageLogic(), permanent: true);
      }

      /// Always switch tab (even if already on thumbnail search). Skipping when
      /// [isRouteAtTop] would leave a left-stack details page covering the grid,
      /// so tag clicks look like they do nothing.
      toRoute(Routes.desktopThumbnailSearch);

      DesktopThumbnailSearchPageLogic thumbnailSearchPageLogic = Get.find<DesktopThumbnailSearchPageLogic>();
      if (forceNewRoute) {
        thumbnailSearchPageLogic.addNewTab(keyword: keyword, rewriteSearchConfig: rewriteSearchConfig);
      } else {
        await thumbnailSearchPageLogic.currentTabLogic.state.searchConfigInitCompleter.future;
        if (rewriteSearchConfig != null) {
          thumbnailSearchPageLogic.currentTabLogic.state.searchConfig = rewriteSearchConfig;
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritAll) {
          thumbnailSearchPageLogic.currentTabLogic.state.searchConfig.keyword = keyword;
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritPartially) {
          thumbnailSearchPageLogic.currentTabLogic.state.searchConfig.keyword = keyword;
          thumbnailSearchPageLogic.currentTabLogic.state.searchConfig.tags?.clear();
          thumbnailSearchPageLogic.currentTabLogic.state.searchConfig.language = null;
          thumbnailSearchPageLogic.currentTabLogic.state.searchConfig.enableAllCategories();
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.none) {
          thumbnailSearchPageLogic.currentTabLogic.state.searchConfig = SearchConfig(keyword: keyword);
        }
        thumbnailSearchPageLogic.handleClearAndRefresh();
      }
      return;
    case LayoutMode.mobileV2:
    case LayoutMode.tabletV2:
      if (SearchPageMobileV2Logic.current == null) {
        toRoute(
          Routes.mobileV2Search,
          arguments: NewSearchArgument(
            keyword: keyword,
            keywordSearchBehaviour: preferenceSetting.searchBehaviour.value,
            rewriteSearchConfig: rewriteSearchConfig,
          ),
        );
        return;
      }

      if (SearchPageMobileV2Logic.current!.state.loadingState == LoadingState.loading) {
        return;
      }

      if (isRouteAtTop(Routes.mobileV2Search) && !forceNewRoute) {
        await SearchPageMobileV2Logic.current!.state.searchConfigInitCompleter.future;
        if (rewriteSearchConfig != null) {
          SearchPageMobileV2Logic.current!.state.searchConfig = rewriteSearchConfig;
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritAll) {
          SearchPageMobileV2Logic.current!.state.searchConfig.keyword = keyword;
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.inheritPartially) {
          SearchPageMobileV2Logic.current!.state.searchConfig.keyword = keyword;
          SearchPageMobileV2Logic.current!.state.searchConfig.tags?.clear();
          SearchPageMobileV2Logic.current!.state.searchConfig.language = null;
          SearchPageMobileV2Logic.current!.state.searchConfig.enableAllCategories();
        } else if (preferenceSetting.searchBehaviour.value == SearchBehaviour.none) {
          SearchPageMobileV2Logic.current!.state.searchConfig = SearchConfig(keyword: keyword);
        }
        SearchPageMobileV2Logic.current!.handleClearAndRefresh();
        return;
      }

      toRoute(
        Routes.mobileV2Search,
        arguments: NewSearchArgument(
          keyword: keyword,
          keywordSearchBehaviour: preferenceSetting.searchBehaviour.value,
          rewriteSearchConfig: rewriteSearchConfig,
        ),
        preventDuplicates: false,
      );
      return;
    default:
      return;
  }
}

/// Opens quick-search on the current page without shrinking full-width search tabs.
Future<void> openQuickSearchPage({bool preferOverlay = false}) async {
  if (!preferOverlay && tryOpenQuickSearchEndDrawer()) {
    return;
  }

  if (styleSetting.actualLayout == LayoutMode.desktop &&
      Get.isRegistered<DesktopLayoutPageLogic>()) {
    final layoutState = Get.find<DesktopLayoutPageLogic>().state;
    final tab = layoutState.icons[layoutState.selectedTabIndex];
    final rightColumnHidden =
        tab.fullWidth && !layoutState.forceShowRightColumn;
    if (rightColumnHidden) {
      await showQuickSearchOverlayDialog();
      return;
    }

    if (isRouteAtTop(Routes.quickSearch)) {
      return;
    }
    await toRoute(Routes.quickSearch);
    return;
  }

  if (styleSetting.isInV2Layout) {
    await showQuickSearchOverlayDialog();
    return;
  }

  if (isRouteAtTop(Routes.quickSearch)) {
    return;
  }
  await toRoute(Routes.quickSearch);
}

bool tryOpenQuickSearchEndDrawer() {
  if (Get.isRegistered<DesktopThumbnailSearchPageLogic>() &&
      isRouteAtTop(Routes.desktopThumbnailSearch)) {
    final GlobalKey<ScaffoldState> key =
        Get.find<DesktopThumbnailSearchPageLogic>().state.quickSearchScaffoldKey;
    final ScaffoldState? scaffoldState = key.currentState;
    if (scaffoldState != null && scaffoldState.hasEndDrawer) {
      scaffoldState.openEndDrawer();
      return true;
    }
  }

  if (SearchPageMobileV2Logic.current != null &&
      isRouteAtTop(Routes.mobileV2Search)) {
    final GlobalKey<ScaffoldState> key =
        SearchPageMobileV2Logic.current!.state.quickSearchScaffoldKey;
    final ScaffoldState? scaffoldState = key.currentState;
    if (scaffoldState != null && scaffoldState.hasEndDrawer) {
      scaffoldState.openEndDrawer();
      return true;
    }
  }

  return false;
}

Future<void> showQuickSearchOverlayDialog() async {
  await Get.dialog<void>(
    Dialog(
      alignment: Alignment.centerRight,
      insetPadding: const EdgeInsets.only(right: 16, top: 24, bottom: 24),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 360,
        height: 640,
        child: QuickSearchPage(automaticallyImplyLeading: true),
      ),
    ),
    barrierDismissible: true,
  );
}

Future<void> closeQuickSearchOverlayIfOpen() async {
  for (final GlobalKey<ScaffoldState> key in [
    if (Get.isRegistered<DesktopThumbnailSearchPageLogic>())
      Get.find<DesktopThumbnailSearchPageLogic>().state.quickSearchScaffoldKey,
    if (SearchPageMobileV2Logic.current != null)
      SearchPageMobileV2Logic.current!.state.quickSearchScaffoldKey,
  ]) {
    final ScaffoldState? scaffoldState = key.currentState;
    if (scaffoldState != null && scaffoldState.isEndDrawerOpen) {
      scaffoldState.closeEndDrawer();
      return;
    }
  }
  if (Get.isDialogOpen ?? false) {
    Get.back<void>();
  }
}

Future<void> handleAddQuickSearch() async {
  SearchConfig? originalConfig;
  if (styleSetting.actualLayout == LayoutMode.desktop) {
    if (Get.isRegistered<DesktopThumbnailSearchPageLogic>() && isRouteAtTop(Routes.desktopThumbnailSearch)) {
      originalConfig = Get.find<DesktopThumbnailSearchPageLogic>().currentTabLogic.state.searchConfig;
    } else if (Get.isRegistered<DesktopSearchPageLogic>()) {
      originalConfig = Get.find<DesktopSearchPageLogic>().currentTabLogic.state.searchConfig;
    }
  }
  if (styleSetting.isInV2Layout) {
    originalConfig = SearchPageMobileV2Logic.current?.state.searchConfig;
  }

  Map<String, dynamic>? result = await Get.dialog(
    EHSearchConfigDialog(quickSearchName: originalConfig?.computeFullKeywords(), searchConfig: originalConfig, type: EHSearchConfigDialogType.add),
  );

  if (result == null) {
    return;
  }

  String quickSearchName = result['quickSearchName'];
  SearchConfig searchConfig = result['searchConfig'];
  quickSearchService.addQuickSearch(quickSearchName, searchConfig);
}
