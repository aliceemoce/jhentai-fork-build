import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';
import 'package:url_launcher/url_launcher_string.dart';

import '../../exception/eh_site_exception.dart';
import '../../mixin/scroll_to_top_logic_mixin.dart';
import '../../mixin/scroll_to_top_state_mixin.dart';
import '../../mixin/update_global_gallery_status_logic_mixin.dart';
import '../../model/gallery.dart';
import '../../model/gallery_count.dart';
import '../../network/eh_request.dart';
import '../../network/eh_request_meter.dart';
import '../../service/clash_bridge_service.dart';
import '../../routes/routes.dart';
import '../../setting/user_setting.dart';
import '../../setting/mirror_download_setting.dart';
import '../../setting/site_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../../utils/equivalent_artist_util.dart';
import '../../utils/gallery_card_download_menu_util.dart';
import '../../service/tag_translation_service.dart';
import '../../service/gallery_download_service.dart';
import '../../service/gallery_title_service.dart';
import '../../service/archive_download_service.dart';
import '../../service/log.dart';
import '../../utils/route_util.dart';
import '../../utils/snack_util.dart';
import '../../utils/toast_util.dart';
import '../../utils/uuid_util.dart';
import '../../utils/weak_tag_search_util.dart';
import '../../utils/gallery_cover_attach_util.dart';
import '../../utils/cover_preload_limiter.dart';
import '../../utils/home_feed_start_util.dart';
import '../../utils/single_parody_filter_util.dart';
import '../../utils/gallery_tag_backfill.dart';
import '../../widget/loading_state_indicator.dart';
import '../details/details_page_logic.dart';
import 'base_page_state.dart';

abstract class BasePageLogic extends GetxController with Scroll2TopLogicMixin, UpdateGlobalGalleryStatusLogicMixin {
  BasePageState get state;

  @override
  Scroll2TopStateMixin get scroll2TopState => state;

  final String appBarId = 'appBarId';
  final String bodyId = 'bodyId';
  final String refreshStateId = 'refreshStateId';
  final String loadingStateId = 'loadingStateId';

  bool get useSearchConfig;

  String get searchConfigKey => runtimeType.toString();

  bool get autoLoadForFirstTime => true;

  bool get autoLoadNeedLogin => false;

  /// Home index feed (dashboard): optional seek to N days ago instead of latest uploads.
  bool get usesHomeFeedStartOffset => false;

  DateTime _defaultSeekDate() {
    if (usesHomeFeedStartOffset && homeFeedExcludeRecentActive()) {
      return homeFeedStartDateLocal();
    }
    return DateTime.now();
  }

  DateTime? _homeFeedSeekForInitialPage() {
    if (usesHomeFeedStartOffset && homeFeedExcludeRecentActive()) {
      return homeFeedStartDateLocal();
    }
    return null;
  }

  /// Cancels in-flight exact-count pagination when incremented.
  int _exactCountTaskId = 0;

  static const int _exactCountMaxPages = 80;

  /// Pause between exact-count page fetches so list loadMore / refresh keep the pipe.
  static const Duration _exactCountPageGap = Duration(milliseconds: 450);

  /// Extra gap when gallery/archive downloads are active — exactCount must not fight image traffic.
  static const Duration _exactCountPageGapWhenDownloadActive = Duration(milliseconds: 900);

  void cancelExactCountTask() {
    _exactCountTaskId++;
  }

  /// Page gap when list/gdata/detail/image is active or recently hit (high-frequency stutter).
  static const Duration _exactCountPageGapWhenForegroundBusy = Duration(milliseconds: 1200);

  bool _downloadTrafficBusy() {
    try {
      if (galleryDownloadService.activeDownloadingCount > 0) {
        return true;
      }
      if (archiveDownloadService.activeDownloadingCount > 0) {
        return true;
      }
    } catch (_) {
      /// Beans may not be ready on early pages.
    }
    return false;
  }

  bool _foregroundNetworkBusy() {
    return EHRequestMeter.instance.hasForegroundInFlight;
  }

  bool _foregroundNetworkRecent() {
    return EHRequestMeter.instance.hasRecentForegroundWindow;
  }

  Duration _exactCountGapNow() {
    if (_downloadTrafficBusy()) {
      return _exactCountPageGapWhenDownloadActive;
    }
    if (_foregroundNetworkBusy() || _foregroundNetworkRecent()) {
      return _exactCountPageGapWhenForegroundBusy;
    }
    return _exactCountPageGap;
  }

  /// Yield while the visible list is fetching, or while foreground outbound is in flight.
  /// Download activity only stretches page gaps ([_exactCountGapNow]), does not block forever.
  Future<void> _waitWhileListBusy(int taskId) async {
    while (true) {
      if (taskId != _exactCountTaskId) {
        return;
      }
      final bool listBusy =
          state.loadingState == LoadingState.loading || state.refreshState == LoadingState.loading;
      final bool netBusy = _foregroundNetworkBusy();
      if (!listBusy && !netBusy) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  /// Apply site-reported total; optionally start background exact resolve.
  /// [seedPageCount]/[seedNextGid]: first list page already fetched — continue from there, do not re-pull page 1.
  void _setTotalCountFromPage(
    GalleryCount? reported, {
    required bool triggerResolve,
    int? seedPageCount,
    String? seedNextGid,
  }) {
    if (!triggerResolve) {
      final GalleryCount? current = state.totalCount;
      if (current != null &&
          (current.type == GalleryCountType.accurate ||
              current.type == GalleryCountType.atLeast ||
              current.type == GalleryCountType.counting)) {
        return;
      }
      if (reported != null) {
        state.totalCount = reported;
      }
      return;
    }

    cancelExactCountTask();
    state.totalCount = reported;
    unawaited(_resolveExactTotalCountIfNeeded(
      reported,
      seedPageCount: seedPageCount,
      seedNextGid: seedNextGid,
    ));
  }

  Future<void> _resolveExactTotalCountIfNeeded(
    GalleryCount? reported, {
    int? seedPageCount,
    String? seedNextGid,
  }) async {
    if (reported == null || !reported.needsExactResolve(state.searchConfig)) {
      return;
    }

    final int taskId = ++_exactCountTaskId;
    SearchConfig configSnapshot = state.searchConfig.copyWith();

    if (configSnapshot.computeFullKeywords().trim().isEmpty) {
      /// Cannot paginate without a query — still do not show rounded site totals as exact.
      state.totalCount = _siteCountFallbackAfterFailedResolve(reported);
      updateSafely();
      return;
    }

    state.totalCount = const GalleryCount(type: GalleryCountType.counting);
    updateSafely();

    /// Wait for the triggering list fetch to finish before background paging.
    await _waitWhileListBusy(taskId);
    if (taskId != _exactCountTaskId) {
      return;
    }

    int sum = seedPageCount ?? 0;
    String? nextGid = seedNextGid;
    int pages = seedPageCount != null ? 1 : 0;
    bool hitCap = false;

    if (seedPageCount != null && seedNextGid == null) {
      state.totalCount = GalleryCount(type: GalleryCountType.accurate, count: sum.toString());
      updateSafely();
      log.info('$runtimeType exact total count: $sum (pages=1, seeded single page)');
      return;
    }

    try {
      while (pages < _exactCountMaxPages) {
        if (taskId != _exactCountTaskId) {
          return;
        }

        await _waitWhileListBusy(taskId);
        if (taskId != _exactCountTaskId) {
          return;
        }

        if (pages > (seedPageCount != null ? 1 : 0)) {
          await Future<void>.delayed(_exactCountGapNow());
          if (taskId != _exactCountTaskId) {
            return;
          }
          await _waitWhileListBusy(taskId);
          if (taskId != _exactCountTaskId) {
            return;
          }
        }

        final GalleryPageInfo page = await ehRequest.requestGalleryPage(
          nextGid: nextGid,
          searchConfig: configSnapshot,
          parser: EHSpiderParser.galleryPage2GalleryPageInfo,
          meterCategory: 'exactCount',
        );
        sum += page.galleries.length;
        pages++;
        nextGid = page.nextGid;
        if (nextGid == null) {
          break;
        }
      }

      if (taskId != _exactCountTaskId) {
        return;
      }
      if (nextGid != null) {
        hitCap = true;
      }

      state.totalCount = GalleryCount(
        type: hitCap ? GalleryCountType.atLeast : GalleryCountType.accurate,
        count: sum.toString(),
      );
      updateSafely();
      log.info('$runtimeType exact total count: $sum (pages=$pages, hitCap=$hitCap, seeded=${seedPageCount != null})');
    } catch (e, s) {
      if (taskId != _exactCountTaskId) {
        return;
      }
      log.error('resolveExactTotalCount failed', e, s);
      /// Never fall back to site rounded "N results" as accurate (e.g. 53,000).
      state.totalCount = _siteCountFallbackAfterFailedResolve(reported);
      updateSafely();
    }
  }

  /// Failed exact resolve: show N+ when site number looks rounded; else keep reported.
  GalleryCount _siteCountFallbackAfterFailedResolve(GalleryCount reported) {
    final String? raw = reported.count;
    if (raw == null) {
      return reported;
    }
    final String digits = raw.replaceAll(',', '').replaceAll('+', '');
    final int? n = int.tryParse(digits);
    if (n == null) {
      return reported;
    }
    if (reported.isAbout ||
        raw.endsWith('+') ||
        GalleryCount.looksLikeSiteRoundedTotal(raw) ||
        reported.type == GalleryCountType.hundreds ||
        reported.type == GalleryCountType.thousands) {
      return GalleryCount(type: GalleryCountType.atLeast, count: n.toString());
    }
    return reported;
  }

  @override
  Future<void> onInit() async {
    super.onInit();

    if (useSearchConfig) {
      localConfigService.read(configKey: ConfigEnum.searchConfig, subConfigKey: searchConfigKey).then((searchConfigString) {
        if (searchConfigString != null) {
          Map<String, dynamic> map = jsonDecode(searchConfigString);
          state.searchConfig = SearchConfig.fromJson(map);
        }
      }).whenComplete(() {
        state.searchConfigInitCompleter.complete();
      });
    } else {
      state.searchConfigInitCompleter.complete();
    }

    if (autoLoadForFirstTime) {
      if (autoLoadNeedLogin && !userSetting.hasLoggedIn()) {
        state.loadingState = LoadingState.noData;
        updateSafely([bodyId]);
        Get.engine.addPostFrameCallback((_) => toast('needLoginToOperate'.tr));
        return;
      }

      loadMore();
    }
  }

  /// pull-down
  Future<void> handlePullDown() async {
    if (state.prevGid == null) {
      return handleRefresh();
    }

    return loadBefore();
  }

  /// not clear current data before refresh
  /// [updateId] is for subclass to override
  Future<void> handleRefresh({String? updateId}) async {
    if (state.refreshState == LoadingState.loading) {
      return;
    }

    state.refreshState = LoadingState.loading;
    updateSafely([refreshStateId]);

    late GalleryPageInfo galleryPage;
    int banRetries = 0;
    while (true) {
      try {
        galleryPage = await getGalleryPage(seek: _homeFeedSeekForInitialPage());
        break;
      } on EHSiteException catch (e) {
        // 站点按出口 IP 的 ban：换 IP 后重试原请求，而不是只弹「获取画廊数据失败」。
        // 握手失败 / 403 / 超时是 DioException，不会走到这里，不当作 IP 不可用。
        if (banRetries < 15 && await switchNodeOnSiteIpBan(e, tag: 'refreshGallery')) {
          banRetries++;
          continue;
        }
        log.error('refreshGalleryFailed'.tr, e.message);
        // 镜像是直连出口，和代理池/IP 轮换无关；非 Windows 平台没有代理池。
        // 统一由 failureDiagnosisSuffix 决定是否附带原站节点诊断。
        final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.message);
        snack(
          'refreshGalleryFailed'.tr,
          '${e.message}$clashDiag',
          isShort: clashDiag.isEmpty,
          onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
        );
        state.refreshState = LoadingState.error;
        updateSafely([refreshStateId]);
        return;
      } on DioException catch (e) {
        log.error('refreshGalleryFailed'.tr, e.errorMsg);
        final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.errorMsg ?? '');
        snack('refreshGalleryFailed'.tr, '${e.errorMsg ?? ''}$clashDiag', isShort: clashDiag.isEmpty);
        state.refreshState = LoadingState.error;
        updateSafely([refreshStateId]);
        return;
      } catch (e) {
        log.error('refreshGalleryFailed'.tr, e.toString());
        snack('refreshGalleryFailed'.tr, e.toString(), isShort: true);
        state.refreshState = LoadingState.error;
        updateSafely([refreshStateId]);
        return;
      }
    }

    List<Gallery> galleries = await postHandleNewGalleries(galleryPage.galleries, cleanDuplicate: false);

    state.galleries = galleries;
    _setTotalCountFromPage(
      galleryPage.totalCount,
      triggerResolve: true,
      seedPageCount: galleryPage.galleries.length,
      seedNextGid: galleryPage.nextGid,
    );
    state.prevGid = galleryPage.prevGid;
    state.nextGid = galleryPage.nextGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;
    state.galleryCollectionKey = Key(newUUID());

    final DateTime? homeSeek = _homeFeedSeekForInitialPage();
    if (homeSeek != null) {
      state.seek = homeSeek;
    }

    state.refreshState = LoadingState.idle;

    if (state.nextGid == null && state.weakNextGid == null && state.prevGid == null && state.weakPrevGid == null && state.galleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null && state.weakNextGid == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }

    if (updateId != null) {
      updateSafely([updateId]);
    } else {
      updateSafely();
    }
  }

  /// clear current data first, then refresh
  Future<void> handleClearAndRefresh() async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    cancelExactCountTask();
    CoverPreloadLimiter.instance.clear();

    state.loadingState = LoadingState.loading;

    state.galleries.clear();
    state.prevGid = null;
    state.nextGid = null;
    state.weakPrevGid = null;
    state.weakNextGid = null;
    state.seek = _defaultSeekDate();
    state.totalCount = null;
    state.favoriteSortOrder = null;

    jump2Top();

    updateSafely();

    return loadMore(checkLoadingState: false);
  }

  /// pull-down to load page before(after jumping to a certain page), after load, we must restore [state.downloadState]
  /// to [prevState] in case of [prevState] is [noMore]
  Future<void> loadBefore() async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    LoadingState prevState = state.loadingState;
    state.loadingState = LoadingState.loading;

    late GalleryPageInfo galleryPage;
    int banRetries = 0;
    while (true) {
      try {
        galleryPage = await getGalleryPage(prevGid: state.prevGid, isLoadBefore: true);
        break;
      } on EHSiteException catch (e) {
        if (banRetries < 15 && await switchNodeOnSiteIpBan(e, tag: 'loadBefore')) {
          banRetries++;
          continue;
        }
        log.error('getGalleriesFailed'.tr, e.message);
        final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.message);
        snack(
          'getGalleriesFailed'.tr,
          '${e.message}$clashDiag',
          isShort: clashDiag.isEmpty,
          onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
        );
        state.loadingState = prevState;
        updateSafely([loadingStateId]);
        return;
      } on DioException catch (e) {
        log.error('getGalleriesFailed'.tr, e.errorMsg);
        final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.errorMsg ?? '');
        snack('getGalleriesFailed'.tr, '${e.errorMsg ?? ''}$clashDiag', isShort: clashDiag.isEmpty);
        state.loadingState = prevState;
        updateSafely([loadingStateId]);
        return;
      } catch (e) {
        log.error('getGalleriesFailed'.tr, e.toString());
        snack('getGalleriesFailed'.tr, e.toString(), isShort: true);
        state.loadingState = prevState;
        updateSafely([loadingStateId]);
        return;
      }
    }

    List<Gallery> galleries = await postHandleNewGalleries(galleryPage.galleries);

    state.galleries.insertAll(0, galleries);
    _setTotalCountFromPage(galleryPage.totalCount, triggerResolve: false);
    state.prevGid = galleryPage.prevGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;

    state.loadingState = prevState;

    updateSafely();
  }

  /// has scrolled to bottom, so need to load more data.
  Future<void> loadMore({bool checkLoadingState = true}) async {
    if (checkLoadingState && state.loadingState == LoadingState.loading) {
      return;
    }

    final bool isFirstPageLoad = state.nextGid == null && state.weakNextGid == null;

    state.loadingState = LoadingState.loading;
    updateSafely([loadingStateId]);

    late GalleryPageInfo galleryPage;
    int banRetries = 0;
    while (true) {
      try {
        galleryPage = await getGalleryPage(
          nextGid: state.nextGid,
          isLoadMore: true,
          seek: isFirstPageLoad ? _homeFeedSeekForInitialPage() : null,
        );
        break;
      } on EHSiteException catch (e) {
        if (banRetries < 15 && await switchNodeOnSiteIpBan(e, tag: 'loadMore')) {
          banRetries++;
          continue;
        }
        log.error('getGalleriesFailed'.tr, e.message);
        final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.message);
        snack(
          'getGalleriesFailed'.tr,
          '${e.message}$clashDiag',
          isShort: clashDiag.isEmpty,
          onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
        );
        state.loadingState = LoadingState.error;
        updateSafely([loadingStateId]);
        return;
      } on DioException catch (e) {
        log.error('getGalleriesFailed'.tr, e.errorMsg);
        final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.errorMsg ?? '');
        snack('getGalleriesFailed'.tr, '${e.errorMsg ?? ''}$clashDiag', isShort: clashDiag.isEmpty);
        state.loadingState = LoadingState.error;
        updateSafely([loadingStateId]);
        return;
      } catch (e) {
        log.error('getGalleriesFailed'.tr, e.toString());
        snack('getGalleriesFailed'.tr, e.toString(), isShort: true);
        state.loadingState = LoadingState.error;
        updateSafely([loadingStateId]);
        return;
      }
    }

    List<Gallery> galleries = await postHandleNewGalleries(galleryPage.galleries);

    if (isFirstPageLoad) {
      log.info(
        '$runtimeType first page raw=${galleryPage.galleries.length} afterFilter=${galleries.length} total=${galleryPage.totalCount?.count} next=${galleryPage.nextGid}',
      );
    }

    state.galleries.addAll(galleries);
    _setTotalCountFromPage(
      galleryPage.totalCount,
      triggerResolve: isFirstPageLoad,
      seedPageCount: isFirstPageLoad ? galleryPage.galleries.length : null,
      seedNextGid: isFirstPageLoad ? galleryPage.nextGid : null,
    );
    state.nextGid = galleryPage.nextGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;

    if (isFirstPageLoad) {
      final DateTime? homeSeek = _homeFeedSeekForInitialPage();
      if (homeSeek != null) {
        state.seek = homeSeek;
      }
    }

    if (state.nextGid == null && state.weakNextGid == null && state.prevGid == null && state.weakPrevGid == null && state.galleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null && state.weakNextGid == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }

    updateSafely();
  }

  Future<void> jumpPage(DateTime dateTime) async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }

    log.info('Jump page to $dateTime');

    cancelExactCountTask();
    CoverPreloadLimiter.instance.clear();

    state.galleries.clear();
    state.loadingState = LoadingState.loading;
    state.weakPrevGid = null;
    state.weakNextGid = null;
    state.totalCount = null;
    updateSafely();

    state.scrollController.jumpTo(0);

    late GalleryPageInfo galleryPage;
    int banRetries = 0;
    while (true) {
      try {
        galleryPage = await getGalleryPage(seek: dateTime);
        break;
      } on EHSiteException catch (e) {
        if (banRetries < 15 && await switchNodeOnSiteIpBan(e, tag: 'jumpPage')) {
          banRetries++;
          continue;
        }
        log.error('getGalleriesFailed'.tr, e.message);
        final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.message);
        snack(
          'getGalleriesFailed'.tr,
          '${e.message}$clashDiag',
          isShort: clashDiag.isEmpty,
          onPressed: e.referLink == null ? null : () => launchUrlString(e.referLink!, mode: LaunchMode.externalApplication),
        );
        state.loadingState = LoadingState.error;
        updateSafely([loadingStateId]);
        return;
      } on DioException catch (e) {
        log.error('getGalleriesFailed'.tr, e.errorMsg);
        final String clashDiag = await clashBridgeService.failureDiagnosisSuffix(e.errorMsg ?? '');
        snack('getGalleriesFailed'.tr, '${e.errorMsg ?? ''}$clashDiag', isShort: clashDiag.isEmpty);
        state.loadingState = LoadingState.error;
        updateSafely([loadingStateId]);
        return;
      } catch (e) {
        log.error('getGalleriesFailed'.tr, e.toString());
        snack('getGalleriesFailed'.tr, e.toString(), isShort: true);
        updateSafely([loadingStateId]);
        return;
      }
    }

    List<Gallery> galleries = await postHandleNewGalleries(galleryPage.galleries);

    state.galleries = galleries;
    _setTotalCountFromPage(
      galleryPage.totalCount,
      triggerResolve: true,
      seedPageCount: galleryPage.galleries.length,
      seedNextGid: galleryPage.nextGid,
    );
    state.prevGid = galleryPage.prevGid;
    state.nextGid = galleryPage.nextGid;
    state.favoriteSortOrder = galleryPage.favoriteSortOrder;
    state.galleryCollectionKey = Key(newUUID());

    state.seek = dateTime;

    if (state.nextGid == null && state.weakNextGid == null && state.prevGid == null && state.weakPrevGid == null && state.galleries.isEmpty) {
      state.loadingState = LoadingState.noData;
    } else if (state.nextGid == null && state.weakNextGid == null) {
      state.loadingState = LoadingState.noMore;
    } else {
      state.loadingState = LoadingState.idle;
    }

    updateSafely();
  }

  Future<void> handleTapJumpButton() async {
    DateTime? dateTime = await showDatePicker(
      context: Get.context!,
      initialDate: state.seek,
      currentDate: DateTime.now(),
      firstDate: DateTime(2007),
      lastDate: DateTime.now(),
      initialEntryMode: DatePickerEntryMode.calendarOnly,
    );

    if (dateTime != null) {
      jumpPage(dateTime);
    }
  }

  Future<void> handleTapFilterButton([EHSearchConfigDialogType searchConfigDialogType = EHSearchConfigDialogType.filter]) async {
    await state.searchConfigInitCompleter.future;

    Map<String, dynamic>? result = await Get.dialog(
      EHSearchConfigDialog(searchConfig: state.searchConfig, type: searchConfigDialogType),
    );

    if (result == null) {
      return;
    }

    SearchConfig searchConfig = result['searchConfig'];
    state.searchConfig = searchConfig;

    /// No need to save at search page
    if (useSearchConfig) {
      await saveSearchConfig(searchConfig);
    }

    handleClearAndRefresh();
  }

  void handleTapGalleryCard(Gallery gallery) async {
    openGalleryDetails(gallery, onlineGalleryListProvider: () => state.galleries);
  }

  /// Opens details while remembering the live source list so online reading can
  /// continue to the previous/next gallery when turning past the first/last page.
  void openGalleryDetails(Gallery gallery, {List<Gallery> Function()? onlineGalleryListProvider}) {
    toRoute(
      Routes.details,
      arguments: DetailsPageArgument(
        galleryUrl: gallery.galleryUrl,
        gallery: gallery,
        onlineGalleryListProvider: onlineGalleryListProvider,
      ),
    );
  }

  /// Card right-click / long-press menu action keys (for UI + remote).
  List<String> cardDownloadMenuActions(Gallery gallery) => GalleryCardDownloadMenuUtil.menuActions(gallery);

  String cardDownloadStatusName(Gallery gallery) => GalleryCardDownloadMenuUtil.statusName(gallery);

  void handleLongPressCard(BuildContext context, Gallery gallery, {Offset? position}) {
    GalleryCardDownloadMenuUtil.showSheet(
      context: context,
      gallery: gallery,
      onOpenGallery: handleTapGalleryCard,
      onStatusChanged: updateGlobalGalleryStatus,
      position: position,
    );
  }

  void handleSecondaryTapCard(BuildContext context, Gallery gallery, {Offset? position}) {
    handleLongPressCard(context, gallery, position: position);
  }

  void downloadGalleryFromCard(Gallery gallery) {
    GalleryCardDownloadMenuUtil.download(gallery, onStatusChanged: updateGlobalGalleryStatus);
  }

  void pauseGalleryFromCard(Gallery gallery) {
    GalleryCardDownloadMenuUtil.pause(gallery, onStatusChanged: updateGlobalGalleryStatus);
  }

  void resumeGalleryFromCard(Gallery gallery) {
    GalleryCardDownloadMenuUtil.resume(gallery, onStatusChanged: updateGlobalGalleryStatus);
  }

  /// Apply a card menu action by key (remote / automation).
  Future<Map<String, dynamic>> applyCardDownloadAction(
    BuildContext context,
    Gallery gallery,
    String action,
  ) {
    return GalleryCardDownloadMenuUtil.applyAction(
      context: context,
      gallery: gallery,
      action: action,
      onOpenGallery: handleTapGalleryCard,
      onStatusChanged: updateGlobalGalleryStatus,
    );
  }

  Future<GalleryPageInfo> getGalleryPage({
    String? prevGid,
    String? nextGid,
    DateTime? seek,
    bool isLoadMore = false,
    bool isLoadBefore = false,
  }) async {
    log.info('$runtimeType get data, prevGid:$prevGid, nextGid:$nextGid, seek:$seek, loadMore:$isLoadMore, loadBefore:$isLoadBefore');

    await state.searchConfigInitCompleter.future;

    final String fullKw = state.searchConfig.computeFullKeywords();
    if (searchConfigHasExactTagToken(state.searchConfig)) {
      log.info('$runtimeType getGalleryPage exactTag full=$fullKw params=${state.searchConfig.toQueryParameters()}');
    }

    if (!searchConfigNeedsWeakDualChannel(state.searchConfig)) {
      state.weakPrevGid = null;
      state.weakNextGid = null;
      return ehRequest.requestGalleryPage(
        prevGid: prevGid,
        nextGid: nextGid,
        seek: seek,
        searchConfig: state.searchConfig,
        parser: EHSpiderParser.galleryPage2GalleryPageInfo,
      );
    }

    final SearchConfig strongConfig = state.searchConfig;
    final SearchConfig weakConfig = buildWeakChannelSearchConfig(strongConfig);

    /// First page: clear+refresh always calls loadMore with null cursors (isLoadMore=true).
    final bool initialPage = !isLoadBefore &&
        (!isLoadMore || (nextGid == null && state.weakNextGid == null));

    /// First page / seek / refresh: both channels from the same start.
    if (initialPage) {
      state.weakPrevGid = null;
      state.weakNextGid = null;
      GalleryPageInfo strongPage;
      GalleryPageInfo weakPage;
      try {
        final List<GalleryPageInfo> pages = await Future.wait<GalleryPageInfo>([
          ehRequest.requestGalleryPage(
            seek: seek,
            searchConfig: strongConfig,
            parser: EHSpiderParser.galleryPage2GalleryPageInfo,
          ),
          ehRequest.requestGalleryPage(
            seek: seek,
            searchConfig: weakConfig,
            parser: EHSpiderParser.galleryPage2GalleryPageInfo,
          ),
        ]);
        strongPage = pages[0];
        weakPage = pages[1];
      } catch (e, s) {
        /// Prefer strong channel if weak fails (do not wipe normal results).
        log.error('Weak dual-channel first page failed, fallback strong-only', e, s);
        strongPage = await ehRequest.requestGalleryPage(
          seek: seek,
          searchConfig: strongConfig,
          parser: EHSpiderParser.galleryPage2GalleryPageInfo,
        );
        weakPage = GalleryPageInfo(galleries: const []);
      }
      state.weakPrevGid = weakPage.prevGid;
      state.weakNextGid = weakPage.nextGid;
      return GalleryPageInfo(
        galleries: mergeStrongPreferredGalleries(strongPage.galleries, weakPage.galleries),
        totalCount: strongPage.totalCount,
        favoriteSortOrder: strongPage.favoriteSortOrder ?? weakPage.favoriteSortOrder,
        prevGid: strongPage.prevGid,
        nextGid: strongPage.nextGid,
        minDate: strongPage.minDate ?? weakPage.minDate,
        maxDate: strongPage.maxDate ?? weakPage.maxDate,
      );
    }

    final bool fetchStrong = isLoadMore ? nextGid != null : prevGid != null;
    final bool fetchWeak = isLoadMore ? state.weakNextGid != null : state.weakPrevGid != null;

    final Future<GalleryPageInfo> strongFuture = fetchStrong
        ? ehRequest.requestGalleryPage(
            prevGid: isLoadBefore ? prevGid : null,
            nextGid: isLoadMore ? nextGid : null,
            seek: seek,
            searchConfig: strongConfig,
            parser: EHSpiderParser.galleryPage2GalleryPageInfo,
          )
        : Future.value(GalleryPageInfo(galleries: const []));

    final String? weakCursor = isLoadMore ? state.weakNextGid : state.weakPrevGid;
    final Future<GalleryPageInfo> weakFuture = fetchWeak
        ? ehRequest.requestGalleryPage(
            prevGid: isLoadBefore ? weakCursor : null,
            nextGid: isLoadMore ? weakCursor : null,
            seek: seek,
            searchConfig: weakConfig,
            parser: EHSpiderParser.galleryPage2GalleryPageInfo,
          )
        : Future.value(GalleryPageInfo(galleries: const []));

    final List<GalleryPageInfo> pages = await Future.wait<GalleryPageInfo>([strongFuture, weakFuture]);
    final GalleryPageInfo strongPage = pages[0];
    final GalleryPageInfo weakPage = pages[1];

    if (isLoadMore) {
      if (fetchWeak) {
        state.weakNextGid = weakPage.nextGid;
      }
      return GalleryPageInfo(
        galleries: mergeStrongPreferredGalleries(strongPage.galleries, weakPage.galleries),
        totalCount: strongPage.totalCount ?? weakPage.totalCount,
        favoriteSortOrder: strongPage.favoriteSortOrder ?? weakPage.favoriteSortOrder,
        prevGid: strongPage.prevGid,
        nextGid: fetchStrong ? strongPage.nextGid : null,
        minDate: strongPage.minDate ?? weakPage.minDate,
        maxDate: strongPage.maxDate ?? weakPage.maxDate,
      );
    }

    /// isLoadBefore
    if (fetchWeak) {
      state.weakPrevGid = weakPage.prevGid;
    }
    return GalleryPageInfo(
      galleries: mergeStrongPreferredGalleries(strongPage.galleries, weakPage.galleries),
      totalCount: strongPage.totalCount ?? weakPage.totalCount,
      favoriteSortOrder: strongPage.favoriteSortOrder ?? weakPage.favoriteSortOrder,
      prevGid: fetchStrong ? strongPage.prevGid : null,
      nextGid: strongPage.nextGid,
      minDate: strongPage.minDate ?? weakPage.minDate,
      maxDate: strongPage.maxDate ?? weakPage.maxDate,
    );
  }

  Future<void> saveSearchConfig(SearchConfig searchConfig) async {
    await localConfigService.write(
      configKey: ConfigEnum.searchConfig,
      subConfigKey: searchConfigKey,
      value: jsonEncode(searchConfig),
    );
  }

  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async {
    if (cleanDuplicate) {
      _cleanDuplicateGallery(galleries);
    }

    /// 扩展列表（`inline_set=dm_e`）已直接返回 tags 与 uploader；仅当镜像回退到
    /// 缩略图排版或响应缺标签时，才走下面的详情页/补齐兜底，不能整段跳过过滤
    /// （那等于本地屏蔽规则和「仅单原作」在镜像模式下全部失效）：
    /// - 不依赖标签的规则（gid / 标题，含「已删下载记录」、手动删除）当场过滤，屏蔽项不在首屏闪出；
    /// - 依赖标签 / 上传者的规则与「仅单原作」用镜像详情页 `#taglist` / `#gdn` 补全后判定，
    ///   详情页慢，放后台，完成后只把命中的画廊从已显示列表移除；取不到标签一律放行。
    final bool untaggedMirrorList = mirrorDownloadSetting.enableMirrorBrowse.isTrue &&
        galleries.isNotEmpty &&
        galleries.every((Gallery gallery) => gallery.tags.isEmpty);
    if (untaggedMirrorList) {
      final List<Gallery> locallyFiltered = await _filterByBlockingRules(galleries, enableSingleParody: false);
      attachDownloadedCoversIfAvailable(locallyFiltered);
      rememberGalleryCovers(locallyFiltered);
      galleryTitleService.requestBackfill(locallyFiltered);
      _filterMirrorListByDetailPagesInBackground(locallyFiltered);
      return locallyFiltered;
    }

    // 正常情况下扩展列表已带标签，这里只给少量仍缺标签的条目做兜底补齐。
    await backfillMissingGalleryTags(galleries);
    await _translateGalleryTagsIfNeeded(galleries);

    List<Gallery> filteredGallerys = await _filterByBlockingRules(galleries);

    if (usesHomeFeedStartOffset) {
      final List<Gallery> beforeCutoff = filterGalleriesBeforeHomeFeedCutoff(filteredGallerys);
      if (beforeCutoff.isEmpty && filteredGallerys.isNotEmpty) {
        /// 镜像站忽略 seek 参数（带 query 会直接退回 SPA 壳），只能返回最新上传。
        /// 严格按截止线过滤会把首屏整页丢空，这里回退原始列表，保证首页有画廊可看。
        log.info(
          '$runtimeType homeFeed cutoff filtered all ${filteredGallerys.length} galleries, fallback to raw list (mirror ignores seek)',
        );
      } else {
        filteredGallerys = beforeCutoff;
      }
    }

    attachDownloadedCoversIfAvailable(filteredGallerys);

    rememberGalleryCovers(filteredGallerys);
    galleryTitleService.requestBackfill(filteredGallerys);

    if (preferenceSetting.preloadGalleryCover.isTrue) {
      CoverPreloadLimiter.instance.enqueueUrls(filteredGallerys.map((g) => g.cover.url));
    }

    return filteredGallerys;
  }

  /// 镜像列表响应缺标签时的后台兜底过滤：用镜像详情页 `#taglist` / `#gdn` 补齐 tags 与
  /// uploader，再执行本地屏蔽规则（tag / uploader / 站点 Hidden 同步组）与
  /// 「仅单原作」判定，只把命中的画廊从已显示列表移除，不阻塞首屏；不调用原站 gdata。
  /// 只在确实存在依赖标签的规则或开了「仅单原作」时才抓详情页；取不到标签一律保留。
  void _filterMirrorListByDetailPagesInBackground(List<Gallery> galleries) {
    if (galleries.isEmpty) {
      return;
    }
    final List<Gallery> submitted = List<Gallery>.of(galleries);
    unawaited(Future<void>(() async {
      try {
        final bool enableSingleParody = preferenceSetting.onlySingleParody.value;
        final bool hasDetailDependentRules = await _hasDetailDependentGalleryRules();
        if (!enableSingleParody && !hasDetailDependentRules) {
          return;
        }
        log.info(
          'mirrorListDetailFilter start size=${submitted.length} '
          'tagOrUploaderRules=$hasDetailDependentRules singleParody=$enableSingleParody',
        );
        final int filled = await backfillMissingGalleryTagsByDetailPages(submitted);
        await _translateGalleryTagsIfNeeded(submitted);
        final List<Gallery> keptByRules = await applyGalleryRulesAndSingleParody(
          submitted,
          enableSingleParody: false,
          skipSiteHiddenSyncGroups: state.searchConfig.disableFilterForTags,
          disableFilterForLanguage: state.searchConfig.disableFilterForLanguage,
          skipTagTranslate: true,
        );
        final bool stillSingleParody = preferenceSetting.onlySingleParody.value;
        final List<Gallery> kept = stillSingleParody ? filterMirrorSingleParodyByTags(keptByRules) : keptByRules;
        final Set<int> droppedGids = singleParodyRemovedGids(submitted, kept);
        if (droppedGids.isEmpty) {
          log.info('mirrorListDetailFilter done: nothing to remove (size=${submitted.length} backfilled=$filled)');
          return;
        }
        final int removed = removeGalleriesFromBackgroundLists(droppedGids);
        log.info(
          'mirrorListDetailFilter done: removed=$removed droppedGids=${droppedGids.join(",")} '
          'backfilled=$filled kept=${kept.length}',
        );
        if (removed > 0) {
          updateSafely(backgroundFilterUpdateIds);
        }
      } catch (e, s) {
        log.error('mirrorListDetailFilter failed', e, s);
      }
    }));
  }

  /// 本地屏蔽规则里是否存在必须拿到标签 / 上传者才能判定的画廊规则。
  /// 账号语言过滤（Excluded Languages）同样依赖详情标签：镜像列表缺标签时即使没有
  /// 标签屏蔽规则，也要补抓详情页后再判语言。
  Future<bool> _hasDetailDependentGalleryRules() async {
    if (!state.searchConfig.disableFilterForLanguage && SiteSetting.excludedLanguageMasks.isNotEmpty) {
      return true;
    }
    return hasGalleryDetailDependentBlockRules(skipSiteHiddenSyncGroups: state.searchConfig.disableFilterForTags);
  }

  /// 后台移除多原作后需要刷新的 GetBuilder id。列表页的列表体是按 id 订阅的
  /// （BasePage 用 [bodyId]），无 id 的 update() 不会通知带 id 的 GetBuilder。
  List<Object> get backgroundFilterUpdateIds => <Object>[bodyId];

  /// 接收「仅单原作」后台过滤结果的已显示列表。默认只有 state.galleries；
  /// 仪表盘（桌面布局）的排行榜/热门列表由子类覆写追加。
  List<List<Gallery>> get backgroundFilterGalleryLists => <List<Gallery>>[state.galleries];

  int removeGalleriesFromBackgroundLists(Set<int> gids) {
    int removed = 0;
    for (final List<Gallery> list in backgroundFilterGalleryLists) {
      final int before = list.length;
      list.removeWhere((Gallery gallery) => gids.contains(gallery.galleryUrl.gid));
      removed += before - list.length;
    }
    return removed;
  }

  /// 列表解析出来的封面 URL 立刻落进 `gallery_titles/gallery_covers` 缓存：
  /// 这样「排队但一张图都没下」的画廊在下载页也能显示站点给的真封面，
  /// 而不是等它下完第一张图才有图（用户原话：搜索界面能看到图，下载界面没道理看不到）。
  void rememberGalleryCovers(List<Gallery> galleries) {
    for (final Gallery gallery in galleries) {
      final String? url = gallery.cover.url;
      if (url != null && url.isNotEmpty) {
        galleryTitleService.rememberCover(gallery.galleryUrl.gid, url);
      }
    }
  }
  void _cleanDuplicateGallery(List<Gallery> newGallerys) {
    newGallerys.removeWhere((newGallery) => state.galleries.firstWhereOrNull((e) => e.galleryUrl == newGallery.galleryUrl) != null);
  }

  Future<List<Gallery>> _filterByBlockingRules(List<Gallery> newGallerys, {bool? enableSingleParody}) async {
    if (newGallerys.isEmpty) {
      return newGallerys;
    }

    final List<Gallery> filtered = await applySearchFilters(
      newGallerys,
      enableSingleParody: enableSingleParody ?? preferenceSetting.onlySingleParody.value,
      disableFilterForLanguage: state.searchConfig.disableFilterForLanguage,
      disableFilterForUploader: state.searchConfig.disableFilterForUploader,
      // 漏斗「禁用标签过滤」开：跳过网站 Hidden 同步组（避免双重过滤）；本机自建规则仍生效
      disableFilterForTags: state.searchConfig.disableFilterForTags,
      // postHandleNewGalleries 已翻译过，避免同一批标签翻两遍拖卡
      skipTagTranslate: true,
    );

    /// 等效作者标签搜索关键词是「框」写法 `[名字]`：站点会把方括号当分隔符，
    /// 结果里混有标题不带框的（只按标签/普通文字命中的）画廊，这里按标题本地过滤。
    return filterGalleriesByEquivalentArtistBracket(filtered, state.searchConfig.keyword, (Gallery gallery) => gallery.title);
  }

  Future<void> _translateGalleryTagsIfNeeded(List<Gallery> galleries) async {
    await Future.wait(galleries.map((gallery) {
      return tagTranslationService.translateTagsIfNeeded(gallery.tags);
    }).toList());
  }
}
