import 'package:flutter/material.dart';
import 'package:jhentai/src/pages/search/desktop_thumbnail/desktop_thumbnail_search_page_tab_logic.dart';
import 'package:jhentai/src/pages/search/mixin/new_search_argument.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

import '../../../mixin/scroll_to_top_state_mixin.dart';
import '../../../utils/uuid_util.dart';
import 'desktop_thumbnail_search_page_tab_view.dart';

class DesktopThumbnailSearchPageState with Scroll2TopStateMixin {
  final GlobalKey<ScaffoldState> quickSearchScaffoldKey = GlobalKey<ScaffoldState>();

  List<DesktopThumbnailSearchPageTabView> tabs = [];
  List<DesktopThumbnailSearchPageTabLogic> tabLogics = [];

  int currentTabIndex = 0;
  PageController pageController = PageController();
  Key tabViewKey = Key(newUUID());

  ScrollController tabController = ScrollController();

  @override
  ScrollController get scrollController => tabLogics[currentTabIndex].scroll2TopState.scrollController;

  DesktopThumbnailSearchPageState() {
    /// Open with an immediate empty-keyword search so the page shows a full-width
    /// thumbnail grid right away (not an empty suggestion pane).
    DesktopThumbnailSearchPageTabLogic newTabLogic = DesktopThumbnailSearchPageTabLogic(
      NewSearchArgument(keyword: '', keywordSearchBehaviour: preferenceSetting.searchBehaviour.value),
      true,
    );
    tabLogics.add(newTabLogic);
    tabs.add(DesktopThumbnailSearchPageTabView(key: ValueKey(newUUID()), logic: newTabLogic));
  }
}
