import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/tab_bar_icon.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';

import '../service/jh_service.dart';
import '../utils/locale_util.dart';
import '../utils/single_parody_filter_util.dart';
import '../service/log.dart';

PreferenceSetting preferenceSetting = PreferenceSetting();

class PreferenceSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  Rx<Locale> locale = computeDefaultLocale(PlatformDispatcher.instance.locale).obs;
  RxBool enableTagZHTranslation = false.obs;
  RxBool enableTagZHSearchOrderOptimization = false.obs;
  Rx<TabBarIconNameEnum> defaultTab = TabBarIconNameEnum.thumbnailSearch.obs;
  RxBool simpleDashboardMode = false.obs;
  /// Home index feed: skip recent uploads; first page seeks to [homeFeedStartDaysAgo] days ago.
  RxBool homeFeedExcludeRecent = true.obs;
  /// How many days before today the home feed starts (1–90). Default 7.
  RxInt homeFeedStartDaysAgo = 7.obs;
  RxBool hideBottomBar = false.obs;
  Rx<Scroll2TopButtonModeEnum> hideScroll2TopButton = Scroll2TopButtonModeEnum.scrollDown.obs;
  RxBool preloadGalleryCover = false.obs;
  RxBool enableSwipeBackGesture = true.obs;
  RxBool enableLeftMenuDrawerGesture = true.obs;
  RxBool enableQuickSearchDrawerGesture = true.obs;
  RxInt drawerGestureEdgeWidth = 100.obs;
  RxBool showAllGalleryTitles = false.obs;

  /// Gallery titles are shown in Japanese by default (E-Hentai's `title_jpn`),
  /// falling back to the original English title. Toggle to show English first;
  /// both titles are kept and the secondary one is shown on the details page.
  RxBool preferJapaneseTitle = true.obs;
  RxBool showGalleryTagVoteStatus = false.obs;
  RxBool showComments = true.obs;
  RxBool showAllComments = false.obs;
  RxBool enableDefaultFavorite = true.obs;
  RxBool enableDefaultTagSet = true.obs;
  RxBool launchInFullScreen = false.obs;
  Rx<SearchBehaviour> searchBehaviour = SearchBehaviour.inheritAll.obs;
  RxBool showR18GImageDirectly = false.obs;
  RxBool showUtcTime = false.obs;
  RxBool showDawnInfo = false.obs;
  RxBool showHVInfo = false.obs;
  RxBool useBuiltInBlockedUsers = true.obs;
  /// Same tag: also fetch site weak-tag channel and merge into one list (default on).
  RxBool includeWeakTagSearch = true.obs;
  /// Client-side: drop multi-parody only; keep parody count 0 or 1 (default off).

  Rx<DownloadPageGalleryType> defaultDownloadTab = DownloadPageGalleryType.download.obs;
  RxBool confirmDestructiveActions = false.obs;
  RxBool onlySingleParody = false.obs;
  /// Stats search parallel list page fetches.
  RxInt statsListConcurrency = 8.obs;
  /// Stats search parallel detail count fetches.
  RxInt statsDetailConcurrency = 16.obs;
  /// How many Jump/Seek fan-out seeds when collecting list pages.
  /// Kept for config migrate only — Seek fan-out is disabled (list follows nextGid like default search).
  RxInt statsSeekFanOut = 0.obs;
  
  @override
  ConfigEnum get configEnum => ConfigEnum.preferenceSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    if ((map['locale'] != null)) {
      locale.value = localeCode2Locale(map['locale']);
    }
    showR18GImageDirectly.value = map['showR18GImageDirectly'] ?? showR18GImageDirectly.value;
    enableSwipeBackGesture.value = map['enableSwipeBackGesture'] ?? enableSwipeBackGesture.value;
    enableTagZHTranslation.value = map['enableTagZHTranslation'] ?? enableTagZHTranslation.value;
    enableTagZHSearchOrderOptimization.value = map['enableTagZHSearchOrderOptimization'] ?? enableTagZHSearchOrderOptimization.value;
    final loadedTab = TabBarIconNameEnum.values[map['defaultTab'] ?? TabBarIconNameEnum.thumbnailSearch.index];
    /// Former defaults (home / detailed search) open thumbnail search instead.
    defaultTab.value = (loadedTab == TabBarIconNameEnum.home || loadedTab == TabBarIconNameEnum.search)
        ? TabBarIconNameEnum.thumbnailSearch
        : loadedTab;
    preloadGalleryCover.value = map['preloadGalleryCover'] ?? preloadGalleryCover.value;
    enableLeftMenuDrawerGesture.value = map['enableLeftMenuDrawerGesture'] ?? enableLeftMenuDrawerGesture.value;
    enableQuickSearchDrawerGesture.value = map['enableQuickSearchDrawerGesture'] ?? enableQuickSearchDrawerGesture.value;
    drawerGestureEdgeWidth.value = map['drawerGestureEdgeWidth'] ?? drawerGestureEdgeWidth.value;
    simpleDashboardMode.value = map['simpleDashboardMode'] ?? simpleDashboardMode.value;
    homeFeedExcludeRecent.value = map['homeFeedExcludeRecent'] ?? homeFeedExcludeRecent.value;
    homeFeedStartDaysAgo.value = _clampInt(map['homeFeedStartDaysAgo'] ?? homeFeedStartDaysAgo.value, 1, 90);
    hideBottomBar.value = map['hideBottomBar'] ?? hideBottomBar.value;
    hideScroll2TopButton.value = Scroll2TopButtonModeEnum.values[map['hideScroll2TopButton'] ?? Scroll2TopButtonModeEnum.scrollDown.index];
    showAllGalleryTitles.value = map['showAllGalleryTitles'] ?? showAllGalleryTitles.value;
    preferJapaneseTitle.value = map['preferJapaneseTitle'] ?? preferJapaneseTitle.value;
    showGalleryTagVoteStatus.value = map['showGalleryTagVoteStatus'] ?? showGalleryTagVoteStatus.value;
    showComments.value = map['showComments'] ?? showComments.value;
    showAllComments.value = map['showAllComments'] ?? showAllComments.value;
    searchBehaviour.value = SearchBehaviour.values[map['tagSearchConfig'] ?? SearchBehaviour.inheritAll.index];
    /// 用户要求：收藏默认直接收藏到 0 号收藏夹，不再每次弹窗让用户选。
    /// 旧配置里 enableDefaultFavorite=false 是一次性迁移前写入的，迁移为 true 并落盘；
    /// 迁移完成后用户在设置页手动关闭仍会生效。
    if (map['defaultFavoriteZeroMigration'] == true) {
      enableDefaultFavorite.value = map['enableDefaultFavorite'] ?? enableDefaultFavorite.value;
    } else {
      enableDefaultFavorite.value = true;
      _favoriteDefaultMigrationNeeded = true;
    }
    enableDefaultTagSet.value = map['enableDefaultTagSet'] ?? enableDefaultTagSet.value;
    launchInFullScreen.value = map['launchInFullScreen'] ?? launchInFullScreen.value;
    showUtcTime.value = map['showUtcTime'] ?? showUtcTime.value;
    showDawnInfo.value = map['showDawnInfo'] ?? showDawnInfo.value;
    showHVInfo.value = map['showHVInfo'] ?? showHVInfo.value;
    useBuiltInBlockedUsers.value = map['useBuiltInBlockedUsers'] ?? useBuiltInBlockedUsers.value;
    includeWeakTagSearch.value = map['includeWeakTagSearch'] ?? includeWeakTagSearch.value;
    defaultDownloadTab.value = DownloadPageGalleryType.values[map['defaultDownloadTab'] ?? DownloadPageGalleryType.download.index];
    confirmDestructiveActions.value = map['confirmDestructiveActions'] ?? confirmDestructiveActions.value;
    onlySingleParody.value = map['onlySingleParody'] ?? onlySingleParody.value;
    statsListConcurrency.value = _clampInt(map['statsListConcurrency'] ?? statsListConcurrency.value, 1, 32);
    statsDetailConcurrency.value = _clampInt(map['statsDetailConcurrency'] ?? statsDetailConcurrency.value, 1, 64);
    statsSeekFanOut.value = 0;
    // Seek fan-out disabled: list follows nextGid like default search.
  }

  int _clampInt(dynamic raw, int min, int max) {
    final int v = raw is int ? raw : int.tryParse('$raw') ?? min;
    if (v < min) {
      return min;
    }
    if (v > max) {
      return max;
    }
    return v;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'locale': locale.value.toString(),
      'showR18GImageDirectly': showR18GImageDirectly.value,
      'enableTagZHTranslation': enableTagZHTranslation.value,
      'enableTagZHSearchOrderOptimization': enableTagZHSearchOrderOptimization.value,
      'defaultTab': defaultTab.value.index,
      'preloadGalleryCover': preloadGalleryCover.value,
      'enableSwipeBackGesture': enableSwipeBackGesture.value,
      'enableLeftMenuDrawerGesture': enableLeftMenuDrawerGesture.value,
      'enableQuickSearchDrawerGesture': enableQuickSearchDrawerGesture.value,
      'drawerGestureEdgeWidth': drawerGestureEdgeWidth.value,
      'simpleDashboardMode': simpleDashboardMode.value,
      'homeFeedExcludeRecent': homeFeedExcludeRecent.value,
      'homeFeedStartDaysAgo': homeFeedStartDaysAgo.value,
      'hideBottomBar': hideBottomBar.value,
      'hideScroll2TopButton': hideScroll2TopButton.value.index,
      'showAllGalleryTitles': showAllGalleryTitles.value,
      'preferJapaneseTitle': preferJapaneseTitle.value,
      'showGalleryTagVoteStatus': showGalleryTagVoteStatus.value,
      'showComments': showComments.value,
      'showAllComments': showAllComments.value,
      'tagSearchConfig': searchBehaviour.value.index,
      'enableDefaultFavorite': enableDefaultFavorite.value,
      'defaultFavoriteZeroMigration': true,
      'enableDefaultTagSet': enableDefaultTagSet.value,
      'launchInFullScreen': launchInFullScreen.value,
      'showUtcTime': showUtcTime.value,
      'showDawnInfo': showDawnInfo.value,
      'showHVInfo': showHVInfo.value,
      'useBuiltInBlockedUsers': useBuiltInBlockedUsers.value,
      'includeWeakTagSearch': includeWeakTagSearch.value,
      'defaultDownloadTab': defaultDownloadTab.value.index,
      'confirmDestructiveActions': confirmDestructiveActions.value,
      'onlySingleParody': onlySingleParody.value,
      'statsListConcurrency': statsListConcurrency.value,
      'statsDetailConcurrency': statsDetailConcurrency.value,
      'statsSeekFanOut': statsSeekFanOut.value,
    });
  }

  bool _favoriteDefaultMigrationNeeded = false;

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {
    if (_favoriteDefaultMigrationNeeded) {
      _favoriteDefaultMigrationNeeded = false;
      unawaited(saveBeanConfig());
    }
  }

  Future<void> saveLanguage(Locale locale) async {
    log.debug('saveLanguage:$locale');
    this.locale.value = locale;
    await saveBeanConfig();
    Get.updateLocale(locale);
  }

  Future<void> saveDefaultTab(TabBarIconNameEnum defaultTab) async {
    log.debug('saveDefaultTab:$defaultTab');
    this.defaultTab.value = defaultTab;
    await saveBeanConfig();
  }

  Future<void> saveEnableTagZHTranslation(bool enableTagZHTranslation) async {
    log.debug('saveEnableTagZHTranslation:$enableTagZHTranslation');
    this.enableTagZHTranslation.value = enableTagZHTranslation;
    await saveBeanConfig();
  }

  Future<void> saveEnableTagZHSearchOrderOptimization(bool enableTagZHSearchOrderOptimization) async {
    log.debug('saveEnableTagZHSearchOrderOptimization:$enableTagZHSearchOrderOptimization');
    this.enableTagZHSearchOrderOptimization.value = enableTagZHSearchOrderOptimization;
    await saveBeanConfig();
  }

  Future<void> saveSimpleDashboardMode(bool simpleDashboardMode) async {
    log.debug('saveSimpleDashboardMode:$simpleDashboardMode');
    this.simpleDashboardMode.value = simpleDashboardMode;
    await saveBeanConfig();
  }

  Future<void> saveHomeFeedExcludeRecent(bool homeFeedExcludeRecent) async {
    log.debug('saveHomeFeedExcludeRecent:$homeFeedExcludeRecent');
    this.homeFeedExcludeRecent.value = homeFeedExcludeRecent;
    await saveBeanConfig();
  }

  Future<void> saveHomeFeedStartDaysAgo(int homeFeedStartDaysAgo) async {
    this.homeFeedStartDaysAgo.value = _clampInt(homeFeedStartDaysAgo, 1, 90);
    log.debug('saveHomeFeedStartDaysAgo:${this.homeFeedStartDaysAgo.value}');
    await saveBeanConfig();
  }

  Future<void> saveHideBottomBar(bool hideBottomBar) async {
    log.debug('saveHideBottomBar:$hideBottomBar');
    this.hideBottomBar.value = hideBottomBar;
    await saveBeanConfig();
  }

  Future<void> savePreloadGalleryCover(bool preloadGalleryCover) async {
    log.debug('savePreloadGalleryCover:$preloadGalleryCover');
    this.preloadGalleryCover.value = preloadGalleryCover;
    await saveBeanConfig();
  }

  Future<void> saveEnableSwipeBackGesture(bool enableSwipeBackGesture) async {
    log.debug('saveEnableSwipeBackGesture:$enableSwipeBackGesture');
    this.enableSwipeBackGesture.value = enableSwipeBackGesture;
    await saveBeanConfig();
  }

  Future<void> saveEnableLeftMenuDrawerGesture(bool enableLeftMenuDrawerGesture) async {
    log.debug('saveEnableLeftMenuDrawerGesture:$enableLeftMenuDrawerGesture');
    this.enableLeftMenuDrawerGesture.value = enableLeftMenuDrawerGesture;
    await saveBeanConfig();
  }

  Future<void> saveEnableQuickSearchDrawerGesture(bool enableQuickSearchDrawerGesture) async {
    log.debug('saveEnableQuickSearchDrawerGesture:$enableQuickSearchDrawerGesture');
    this.enableQuickSearchDrawerGesture.value = enableQuickSearchDrawerGesture;
    await saveBeanConfig();
  }

  Future<void> saveDrawerGestureEdgeWidth(int drawerGestureEdgeWidth) async {
    log.debug('saveDrawerGestureEdgeWidth:$drawerGestureEdgeWidth');
    this.drawerGestureEdgeWidth.value = drawerGestureEdgeWidth;
    await saveBeanConfig();
  }

  Future<void> saveHideScroll2TopButton(Scroll2TopButtonModeEnum hideScroll2TopButton) async {
    log.debug('saveHideScroll2TopButton:$hideScroll2TopButton');
    this.hideScroll2TopButton.value = hideScroll2TopButton;
    await saveBeanConfig();
  }

  Future<void> saveShowAllGalleryTitles(bool showAllGalleryTitles) async {
    log.debug('saveShowAllGalleryTitles:$showAllGalleryTitles');
    this.showAllGalleryTitles.value = showAllGalleryTitles;
    await saveBeanConfig();
  }

  Future<void> savePreferJapaneseTitle(bool preferJapaneseTitle) async {
    log.debug('savePreferJapaneseTitle:$preferJapaneseTitle');
    this.preferJapaneseTitle.value = preferJapaneseTitle;
    await saveBeanConfig();
  }

  Future<void> saveShowGalleryTagVoteStatus(bool showGalleryTagVoteStatus) async {
    log.debug('saveShowGalleryTagVoteStatus:$showGalleryTagVoteStatus');
    this.showGalleryTagVoteStatus.value = showGalleryTagVoteStatus;
    await saveBeanConfig();
  }

  Future<void> saveShowComments(bool showComments) async {
    log.debug('saveShowComments:$showComments');
    this.showComments.value = showComments;
    await saveBeanConfig();
  }

  Future<void> saveShowAllComments(bool showAllComments) async {
    log.debug('saveShowAllComments:$showAllComments');
    this.showAllComments.value = showAllComments;
    await saveBeanConfig();
  }

  Future<void> saveEnableDefaultFavorite(bool enableDefaultFavorite) async {
    log.debug('saveEnableDefaultFavorite:$enableDefaultFavorite');
    this.enableDefaultFavorite.value = enableDefaultFavorite;
    await saveBeanConfig();
  }

  Future<void> saveEnableDefaultTagSet(bool enableDefaultTagSet) async {
    log.debug('saveEnableDefaultTagSet:$enableDefaultTagSet');
    this.enableDefaultTagSet.value = enableDefaultTagSet;
    await saveBeanConfig();
  }

  Future<void> saveLaunchInFullScreen(bool launchInFullScreen) async {
    log.debug('saveLaunchInFullScreen:$launchInFullScreen');
    this.launchInFullScreen.value = launchInFullScreen;
    await saveBeanConfig();
  }

  Future<void> saveTagSearchConfig(SearchBehaviour tagSearchConfig) async {
    log.debug('saveTagSearchConfig:$tagSearchConfig');
    this.searchBehaviour.value = tagSearchConfig;
    await saveBeanConfig();
  }

  Future<void> saveShowR18GImageDirectly(bool showR18GImageDirectly) async {
    log.debug('saveShowR18GImageDirectly:$showR18GImageDirectly');
    this.showR18GImageDirectly.value = showR18GImageDirectly;
    await saveBeanConfig();
  }

  Future<void> saveShowUtcTime(bool showUtcTime) async {
    log.debug('saveShowUtcTime:$showUtcTime');
    this.showUtcTime.value = showUtcTime;
    await saveBeanConfig();
  }
  
  Future<void> saveShowDawnInfo(bool showDawnInfo) async {
    log.debug('saveShowDawnInfo:$showDawnInfo');
    this.showDawnInfo.value = showDawnInfo;
    await saveBeanConfig();
  }
  
  Future<void> saveShowHVInfo(bool showHVInfo) async {
    log.debug('saveShowHVInfo:$showHVInfo');
    this.showHVInfo.value = showHVInfo;
    await saveBeanConfig();
  }
  
  Future<void> saveUseBuiltInBlockedUsers(bool useBuiltInBlockedUsers) async {
    log.debug('saveUseBuiltInBlockedUsers:$useBuiltInBlockedUsers');
    this.useBuiltInBlockedUsers.value = useBuiltInBlockedUsers;
    await saveBeanConfig();
  }

  Future<void> saveIncludeWeakTagSearch(bool includeWeakTagSearch) async {
    log.debug('saveIncludeWeakTagSearch:$includeWeakTagSearch');
    this.includeWeakTagSearch.value = includeWeakTagSearch;
    await saveBeanConfig();
  }


  Future<void> saveDefaultDownloadTab(DownloadPageGalleryType defaultDownloadTab) async {
    log.debug('saveDefaultDownloadTab:$defaultDownloadTab');
    this.defaultDownloadTab.value = defaultDownloadTab;
    await saveBeanConfig();
  }

  Future<void> saveConfirmDestructiveActions(bool confirmDestructiveActions) async {
    log.debug('saveConfirmDestructiveActions:$confirmDestructiveActions');
    this.confirmDestructiveActions.value = confirmDestructiveActions;
    await saveBeanConfig();
  }

  Future<void> saveOnlySingleParody(bool onlySingleParody) async {
    log.debug('saveOnlySingleParody:$onlySingleParody');
    this.onlySingleParody.value = onlySingleParody;
    clearSingleParodyGdataCache();
    await saveBeanConfig();
  }

  Future<void> saveStatsListConcurrency(int value) async {
    statsListConcurrency.value = _clampInt(value, 1, 32);
    log.debug('saveStatsListConcurrency:${statsListConcurrency.value}');
    await saveBeanConfig();
  }

  Future<void> saveStatsDetailConcurrency(int value) async {
    statsDetailConcurrency.value = _clampInt(value, 1, 64);
    log.debug('saveStatsDetailConcurrency:${statsDetailConcurrency.value}');
    await saveBeanConfig();
  }

  Future<void> saveStatsSeekFanOut(int value) async {
    // Always 0 — overlapping Seek jumps are not allowed (each list page must be distinct books).
    statsSeekFanOut.value = 0;
    log.debug('saveStatsSeekFanOut:0 (fan-out disabled)');
    await saveBeanConfig();
  }
}

enum Scroll2TopButtonModeEnum { scrollUp, scrollDown, never, always }

enum SearchBehaviour { inheritAll, inheritPartially, none }
