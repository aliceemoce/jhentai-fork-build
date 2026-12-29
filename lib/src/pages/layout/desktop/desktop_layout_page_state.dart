import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/pages/history/history_page.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page.dart';
import 'package:jhentai/src/pages/popular/popular_page.dart';
import 'package:jhentai/src/pages/mirror/mirror_download_page.dart';
import 'package:jhentai/src/pages/setting/download/daily_auto_download/daily_auto_download_page.dart';
import 'package:jhentai/src/pages/setting/setting_page.dart';
import 'package:jhentai/src/pages/watched/watched_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

import '../../../mixin/double_tap_to_refresh_state_mixin.dart';
import '../../../model/tab_bar_icon.dart';
import '../../favorite/favorite_page.dart';
import '../../favorite/favorite_page_logic.dart';
import '../../history/history_page_logic.dart';
import '../../popular/popular_page_logic.dart';
import '../../ranklist/ranklist_page.dart';
import '../../ranklist/ranklist_page_logic.dart';
import '../../search/desktop/desktop_search_page.dart';
import '../../search/desktop/desktop_search_page_logic.dart';
import '../../search/desktop_thumbnail/desktop_thumbnail_search_page.dart';
import '../../search/desktop_thumbnail/desktop_thumbnail_search_page_logic.dart';
import '../../stats_search/stats_search_page.dart';
import '../../stats_search/stats_search_page_logic.dart';
import '../../watched/watched_page_logic.dart';

class DesktopLayoutPageState with DoubleTapToRefreshStateMixin {
  late final List<TabBarIcon> icons;

  int selectedTabIndex = 0;

  /// When true, fullWidth tabs still show the right navigator (for gallery details).
  bool forceShowRightColumn = false;

  /// selectedTabIndex in [shouldRender] icons
  int get selectedTabOrder => icons.where((icon) => icon.shouldRender).toList().indexWhere((icon) => icon.name == icons[selectedTabIndex].name);
  int? hoveringTabIndex;

  final ScrollController leftTabBarScrollController = ScrollController();

  DesktopLayoutPageState() {
    icons = [
      TabBarIcon(
        name: TabBarIconNameEnum.home,
        routeName: Routes.gallery,
        selectedIcon: const Icon(Icons.home),
        unselectedIcon: const Icon(Icons.home_outlined),
        page: () => const GalleryPage(),
        scrollController: () => Get.find<GalleryPageLogic>().state.scrollController,
        shouldRender: false,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.search,
        routeName: Routes.desktopSearch,
        selectedIcon: const Icon(Icons.search, shadows: [Shadow(blurRadius: 2)]),
        unselectedIcon: const Icon(Icons.search),
        page: () => const DesktopSearchPage(),
        scrollController: () =>
            Get.find<DesktopSearchPageLogic>().state.tabLogics[Get.find<DesktopSearchPageLogic>().state.currentTabIndex].state.scrollController,
        shouldRender: false,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.thumbnailSearch,
        routeName: Routes.desktopThumbnailSearch,
        selectedIcon: const Icon(Icons.grid_view, shadows: [Shadow(blurRadius: 2)]),
        unselectedIcon: const Icon(Icons.grid_view_outlined),
        page: () => const DesktopThumbnailSearchPage(),
        scrollController: () {
          if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
            Get.put(DesktopThumbnailSearchPageLogic(), permanent: true);
          }
          final logic = Get.find<DesktopThumbnailSearchPageLogic>();
          return logic.state.tabLogics[logic.state.currentTabIndex].state.scrollController;
        },
        shouldRender: true,
        fullWidth: true,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.popular,
        routeName: Routes.popular,
        selectedIcon: const Icon(Icons.whatshot),
        unselectedIcon: const Icon(Icons.whatshot_outlined),
        page: () => const PopularPage(),
        scrollController: () => Get.find<PopularPageLogic>().state.scrollController,
        shouldRender: false,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.ranklist,
        routeName: Routes.ranklist,
        selectedIcon: const Icon(Icons.bar_chart_rounded, shadows: [Shadow(blurRadius: 2)]),
        unselectedIcon: const Icon(Icons.bar_chart_outlined),
        page: () => const RanklistPage(),
        scrollController: () => Get.find<RanklistPageLogic>().state.scrollController,
        shouldRender: false,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.favorite,
        routeName: Routes.favorite,
        selectedIcon: const Icon(Icons.favorite),
        unselectedIcon: const Icon(Icons.favorite_outline),
        page: () => const FavoritePage(),
        scrollController: () => Get.find<FavoritePageLogic>().state.scrollController,
        shouldRender: false,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.watched,
        routeName: Routes.watched,
        selectedIcon: const Icon(Icons.visibility),
        unselectedIcon: const Icon(Icons.visibility_outlined),
        page: () => const WatchedPage(),
        scrollController: () => Get.find<WatchedPageLogic>().state.scrollController,
        shouldRender: false,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.history,
        routeName: Routes.history,
        selectedIcon: const Icon(Icons.history, shadows: [Shadow(blurRadius: 2)]),
        unselectedIcon: const Icon(Icons.history_outlined),
        page: () => HistoryPage(),
        scrollController: () => Get.find<HistoryPageLogic>().state.scrollController,
        shouldRender: false,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.download,
        routeName: Routes.download,
        selectedIcon: const Icon(Icons.download),
        unselectedIcon: const Icon(Icons.download_outlined),
        page: () => const DownloadPage(),
        shouldRender: false,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.autoDownload,
        routeName: Routes.autoDownload,
        selectedIcon: const Icon(Icons.downloading),
        unselectedIcon: const Icon(Icons.downloading),
        page: () => const DailyAutoDownloadPage(),
        shouldRender: false,
        fullWidth: true,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.mirrorDownload,
        routeName: Routes.mirrorDownload,
        selectedIcon: const Icon(Icons.cloud_download),
        unselectedIcon: const Icon(Icons.cloud_download_outlined),
        page: () => const MirrorDownloadPage(),
        shouldRender: false,
        fullWidth: true,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.statsSearch,
        routeName: Routes.statsSearch,
        selectedIcon: const Icon(Icons.leaderboard),
        unselectedIcon: const Icon(Icons.leaderboard_outlined),
        page: () => const StatsSearchPage(showTitle: true),
        scrollController: () {
          if (!Get.isRegistered<StatsSearchPageLogic>()) {
            Get.put(StatsSearchPageLogic(), permanent: true);
          }
          return Get.find<StatsSearchPageLogic>().state.scrollController;
        },
        shouldRender: true,
      ),
      TabBarIcon(
        name: TabBarIconNameEnum.setting,
        routeName: Routes.setting,
        selectedIcon: const Icon(Icons.settings),
        unselectedIcon: const Icon(Icons.settings_outlined),
        page: () => const SettingPage(),
        shouldRender: true,
      ),
    ];

    /// Startup default: thumbnail search (falls back if preference points elsewhere).
    final preferred = preferenceSetting.defaultTab.value;
    final preferredIndex = icons.firstIndexWhereOrNull((icon) => icon.name == preferred);
    final thumbnailIndex = icons.firstIndexWhereOrNull((icon) => icon.name == TabBarIconNameEnum.thumbnailSearch) ?? 0;
    if (preferred == TabBarIconNameEnum.thumbnailSearch || preferred == TabBarIconNameEnum.search || preferred == TabBarIconNameEnum.home) {
      selectedTabIndex = thumbnailIndex;
    } else {
      selectedTabIndex = preferredIndex ?? thumbnailIndex;
    }
    icons[selectedTabIndex].shouldRender = true;
  }
}
