import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/eh_raw_tag.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_engagement_stats.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/search_history.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/stats_search/stats_search_page_state.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/gallery_stats_rank_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/gallery_card_download_menu_util.dart';
import 'package:jhentai/src/utils/language_search_guard.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/shared_search_filter_util.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:throttling/throttling.dart';

class StatsSearchPageLogic extends GetxController {
  static const String bodyId = 'bodyId';
  static const String headerId = 'headerId';
  static const String searchFieldId = 'searchFieldId';
  static const String suggestionBodyId = 'suggestionBodyId';

  final StatsSearchPageState state = StatsSearchPageState();
  final Debouncing suggestDebouncing =
      Debouncing(duration: const Duration(milliseconds: 300));

  /// 当前这次搜索的序号，用来丢弃被取消的上一轮回写。
  int _runSeq = 0;

  @override
  void onInit() {
    super.onInit();
    _loadSharedSearchFilter();
    _loadHistoryTranslationSetting();
  }

  Future<void> _loadSharedSearchFilter() async {
    final SearchConfig? persisted = await readSharedSearchFilter();
    if (persisted == null) {
      return;
    }
    state.searchConfig.applySharedFiltersFrom(persisted);
    updateSafely([headerId, searchFieldId]);
  }

  Future<void> _loadHistoryTranslationSetting() async {
    String? configString = await localConfigService.read(
        configKey: ConfigEnum.enableSearchHistoryTranslation);
    if (configString != null) {
      state.enableSearchHistoryTranslation = configString == 'true';
    }
    if (!state.enableSearchHistoryTranslationCompleter.isCompleted) {
      state.enableSearchHistoryTranslationCompleter.complete();
    }
  }

  void handleChangeMetric(StatsRankMetric metric) {
    if (state.metric == metric) {
      return;
    }
    state.metric = metric;

    /// 收藏次数 / 评分次数都在同一份详情缓存里：已经有排好的结果就本地重排，
    /// 不再把整轮搜索重跑一遍。只有还在跑的那一轮需要按新指标重来（缓存命中时很快）。
    if (state.bodyType == StatsSearchBodyType.ranked &&
        state.rankedGallerys.isNotEmpty) {
      if (state.loadingState == LoadingState.loading) {
        updateSafely([headerId]);
        handleSearch();
        return;
      }
      state.rankedGallerys =
          sortRankedByMetric(state.rankedGallerys, metric);
      updateSafely([headerId, bodyId]);
      return;
    }
    updateSafely([headerId]);
  }

  void handleChangeTimePreset(StatsRankTimePreset preset) {
    state.timePreset = preset;
    updateSafely([headerId]);
  }

  void handleSetCustomRange(DateTime? after, DateTime? before) {
    state.customPublishedAfter = after;
    state.customPublishedBefore = before;
    state.timePreset = StatsRankTimePreset.custom;
    updateSafely([headerId]);
  }

  Future<void> handleTapJumpSeek() async {
    DateTime? dateTime = await showDatePicker(
      context: Get.context!,
      initialDate: state.seek ?? DateTime.now(),
      firstDate: DateTime(2007),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (dateTime == null) {
      return;
    }
    state.seek = dateTime;
    updateSafely([headerId]);
  }

  void handleClearSeek() {
    state.seek = null;
    updateSafely([headerId]);
  }

  Future<void> handleTapFilterButton() async {
    Map<String, dynamic>? result = await Get.dialog(
      EHSearchConfigDialog(
          searchConfig: state.searchConfig,
          type: EHSearchConfigDialogType.filter),
    );
    if (result == null) {
      return;
    }
    state.searchConfig = result['searchConfig'] as SearchConfig;
    await persistAndBroadcastSharedSearchFilter(state.searchConfig);
    updateSafely([headerId, searchFieldId]);
  }

  Future<void> handleTapConcurrencySettings() async {
    await Get.dialog(
      AlertDialog(
        title: Text('statsConcurrencySettings'.tr),
        content: SizedBox(
          width: 360,
          child: Obx(() {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _concurrencySlider(
                  label: 'statsListConcurrency'.tr,
                  value:
                      preferenceSetting.statsListConcurrency.value.toDouble(),
                  min: 1,
                  max: 32,
                  divisions: 31,
                  onChanged: (v) =>
                      preferenceSetting.saveStatsListConcurrency(v.round()),
                ),
                _concurrencySlider(
                  label: 'statsDetailConcurrency'.tr,
                  value:
                      preferenceSetting.statsDetailConcurrency.value.toDouble(),
                  min: 1,
                  max: 64,
                  divisions: 63,
                  onChanged: (v) =>
                      preferenceSetting.saveStatsDetailConcurrency(v.round()),
                ),
              ],
            );
          }),
        ),
        actions: [
          TextButton(onPressed: backRoute, child: Text('OK'.tr)),
        ],
      ),
    );
  }

  Widget _concurrencySlider({
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$label: ${value.round()}'),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          label: '${value.round()}',
          onChanged: onChanged,
        ),
      ],
    );
  }

  Future<void> handleTapQuickSearchButton() async {
    List<MapEntry<String, SearchConfig>> entries =
        quickSearchService.quickSearchConfigs.entries.toList();
    if (entries.isEmpty) {
      toast('noData'.tr);
      return;
    }

    MapEntry<String, SearchConfig>? selected =
        await Get.dialog<MapEntry<String, SearchConfig>>(
      SimpleDialog(
        title: Text('quickSearch'.tr),
        children: [
          SizedBox(
            width: 360,
            height: 360,
            child: ListView.builder(
              itemCount: entries.length,
              itemBuilder: (_, index) {
                MapEntry<String, SearchConfig> entry = entries[index];
                return ListTile(
                  title: Text(entry.key),
                  subtitle: Text(
                    entry.value.computeFullKeywords(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Get.back(result: entry),
                );
              },
            ),
          ),
        ],
      ),
    );
    if (selected == null) {
      return;
    }
    state.searchConfig = selected.value.copyWith();
    state.hideSearchHistory = false;
    state.bodyType = StatsSearchBodyType.suggestionAndHistory;
    updateSafely([headerId, searchFieldId, suggestionBodyId, bodyId]);
  }

  Future<void> onInputChanged(String text) async {
    state.searchConfig.keyword = text;
    waitAndSearchTags();
  }

  Future<void> waitAndSearchTags() async {
    if (state.searchConfig.keyword?.trim().isEmpty ?? true) {
      state.suggestions = [];
      updateSafely([suggestionBodyId]);
      return;
    }
    suggestDebouncing.debounce(searchTags);
  }

  Future<void> searchTags() async {
    String keyword = state.searchConfig.keyword ?? '';
    if (keyword.isEmpty) {
      return;
    }

    log.info('stats search tag suggest for $keyword');

    if (tagTranslationService.isReady) {
      state.suggestions =
          await tagTranslationService.searchTags(keyword, limit: 100);
    } else {
      String lastPart = keyword.split(' ').last;
      try {
        List<EHRawTag> tags = await ehRequest.requestTagSuggestion(
            lastPart, EHSpiderParser.tagSuggestion2TagList);
        state.suggestions = tags
            .map((t) => (
                  searchText: keyword,
                  matchStart: keyword.length - lastPart.length,
                  matchEnd: keyword.length,
                  tagData: TagData(namespace: t.namespace, key: t.key),
                  operator: null,
                  score: 0.0,
                  namespaceMatch: t.namespace.contains(lastPart)
                      ? (
                          start: t.namespace.indexOf(lastPart),
                          end: t.namespace.indexOf(lastPart) + lastPart.length
                        )
                      : null,
                  translatedNamespaceMatch: null,
                  keyMatch: t.key.contains(lastPart)
                      ? (
                          start: t.key.indexOf(lastPart),
                          end: t.key.indexOf(lastPart) + lastPart.length
                        )
                      : null,
                  tagNameMatch: null,
                ))
            .toList();
      } on DioException catch (e) {
        log.error('Request tag suggestion failed', e);
        state.suggestions = [];
      }
    }

    if (state.bodyType == StatsSearchBodyType.suggestionAndHistory) {
      updateSafely([suggestionBodyId]);
    }

    if (state.suggestions.isNotEmpty && !state.hideSearchHistory) {
      state.hideSearchHistory = true;
      updateSafely([suggestionBodyId]);
    }
  }

  void showSuggestionAndHistory() {
    state.hideSearchHistory = false;
    state.bodyType = StatsSearchBodyType.suggestionAndHistory;
    updateSafely([bodyId, suggestionBodyId, searchFieldId]);
  }

  void handleTapHistory(SearchHistory history) {
    if (state.inDeleteSearchHistoryMode) {
      handleDeleteSearchHistory(history);
      return;
    }
    state.searchConfig.keyword = '${history.rawKeyword} ';
    state.hideSearchHistory = false;
    state.bodyType = StatsSearchBodyType.suggestionAndHistory;
    updateSafely([searchFieldId, suggestionBodyId, bodyId]);
    waitAndSearchTags();
  }

  void handleLongPressHistory(SearchHistory history) {
    state.searchConfig.keyword =
        '${(state.searchConfig.keyword ?? '').trimLeft()} ${history.rawKeyword}';
    updateSafely([searchFieldId]);
  }

  void handleTapSuggestion(TagAutoCompletionMatch match) {
    if (LanguageSearchGuard.isLanguageNamespace(match.tagData.namespace) ||
        LanguageSearchGuard.isLanguageNamespace(
            match.tagData.translatedNamespace)) {
      snack('statsSearchLanguageTagBanned'.tr,
          'statsSearchLanguageTagBannedHint'.tr,
          isShort: true);
      return;
    }
    state.searchConfig.keyword =
        '${state.searchConfig.keyword?.substring(0, match.matchStart) ?? ''}${match.operator ?? ''}${match.tagData.namespace}:"${match.tagData.key}\$" ';
    state.searchFieldFocusNode.requestFocus();
    updateSafely([searchFieldId, suggestionBodyId]);
  }

  Future<void> handleTapClearButton() async {
    if (isEmptyOrNull(state.searchConfig.keyword)) {
      state.searchConfig.tags?.clear();
    } else {
      state.searchConfig.keyword = '';
    }
    state.suggestions = [];
    updateSafely([searchFieldId, suggestionBodyId, headerId]);
  }

  void toggleDeleteSearchHistoryMode() {
    state.inDeleteSearchHistoryMode = !state.inDeleteSearchHistoryMode;
    updateSafely([suggestionBodyId]);
    if (state.inDeleteSearchHistoryMode) {
      toast('tapChip2Delete'.tr);
    }
  }

  Future<void> handleClearAllSearchHistories() async {
    bool? result = await Get.dialog(EHDialog(title: 'deleteAll'.tr + '?'));
    if (result == true) {
      await searchHistoryService.clearHistory();
      updateSafely([suggestionBodyId]);
    }
  }

  Future<void> handleDeleteSearchHistory(SearchHistory history) async {
    await searchHistoryService.deleteHistory(history);
    if (searchHistoryService.histories.isEmpty) {
      state.inDeleteSearchHistoryMode = false;
    }
    updateSafely([suggestionBodyId]);
  }

  void toggleHideSearchHistory() {
    state.hideSearchHistory = !state.hideSearchHistory;
    updateSafely([suggestionBodyId]);
  }

  Future<void> toggleEnableSearchHistoryTranslation() async {
    await state.enableSearchHistoryTranslationCompleter.future;
    state.enableSearchHistoryTranslation =
        !state.enableSearchHistoryTranslation;
    await localConfigService.write(
      configKey: ConfigEnum.enableSearchHistoryTranslation,
      value: state.enableSearchHistoryTranslation.toString(),
    );
    updateSafely([suggestionBodyId]);
  }

  void writeHistory() {
    String searchPhrase = state.searchConfig.computeFullKeywords();
    if (searchPhrase.isEmpty) {
      return;
    }
    searchHistoryService.writeHistory(searchPhrase);
  }

  Future<void> handleSearch() async {
    state.searchFieldFocusNode.unfocus();

    // Never search by language namespace / field (禁止搜索语言相关的标签).
    state.searchConfig.language = null;

    final String keywords = state.searchConfig.computeFullKeywords().trim();
    final bool hasFilters =
        (state.searchConfig.tags?.isNotEmpty ?? false) || keywords.isNotEmpty;
    if (!hasFilters) {
      snack('statsSearchNeedKeyword'.tr, 'statsSearchIdleHint'.tr,
          isShort: true);
      return;
    }
    if (LanguageSearchGuard.searchConfigUsesLanguageTag(state.searchConfig)) {
      snack('statsSearchLanguageTagBanned'.tr,
          'statsSearchLanguageTagBannedHint'.tr,
          isShort: true);
      return;
    }

    writeHistory();

    /// 每次搜索一个序号：被取消的上一轮不许再往回写状态，
    /// 否则上一轮的结果会混进这一轮的列表（看起来像「在搜别的东西」）。
    final int runSeq = ++_runSeq;

    state.cancelToken?.cancel();
    state.cancelToken = CancelToken();
    state.rankedGallerys = [];
    state.counted = 0;
    state.failed = 0;
    state.progress = null;
    state.coverage = StatsSearchCoverage.running;
    state.error = null;
    state.loadingState = LoadingState.loading;
    state.bodyType = StatsSearchBodyType.ranked;
    updateSafely([bodyId, headerId, suggestionBodyId]);

    ({DateTime? after, DateTime? before}) range = _resolveTimeRange();

    try {
      List<RankedGallery> ranked = await GalleryStatsRankService.to.rank(
        scope: StatsRankScope.currentSearch,
        metric: state.metric,
        searchConfig: state.searchConfig,
        timePresetKey: state.timePreset.name,
        seek: state.seek,
        publishedAfter: range.after,
        publishedBefore: range.before,
        cancelToken: state.cancelToken,
        onProgress: (progress) {
          if (runSeq != _runSeq) {
            return;
          }
          state.progress = progress;
          state.counted = progress.counted;
          state.failed = progress.failed;
          state.coverage = StatsSearchCoverage.running;
          updateSafely([headerId]);
        },
        onPartialCandidates: null,
        onPartialRanked: (partial) {
          if (runSeq != _runSeq) {
            return;
          }
          /// 列表按站点搜索顺序整块铺开（可能还没取到次数），名次要等最后统一排一次。
          /// 这里只换列表内容，不另算「已取次数」——那个数字来自 onProgress。
          state.rankedGallerys = partial;
          state.bodyType = StatsSearchBodyType.ranked;
          updateSafely([bodyId, headerId]);
        },
      );
      if (runSeq != _runSeq) {
        return;
      }
      state.rankedGallerys = ranked;
      state.counted = ranked.length;
      state.loadingState =
          ranked.isEmpty ? LoadingState.noData : LoadingState.noMore;
      state.coverage = StatsSearchCoverage.completed;
    } on DioException catch (e) {
      if (runSeq != _runSeq) {
        return;
      }
      if (CancelToken.isCancel(e)) {
        _markCancelledIncomplete();
        updateSafely([bodyId, headerId]);
        return;
      }
      log.error('statsRankFailed'.tr, e.errorMsg);
      state.error = e.errorMsg ?? e.toString();
      state.loadingState = LoadingState.error;
      state.progress = null;
      snack('statsRankFailed'.tr, state.error ?? '');
    } catch (e, s) {
      log.error('statsRankFailed'.tr, e, s);
      state.error = e.toString();
      state.loadingState = LoadingState.error;
      state.progress = null;
      snack('statsRankFailed'.tr, state.error ?? '');
    }

    updateSafely([bodyId, headerId]);
  }

  void _markCancelledIncomplete() {
    state.coverage = StatsSearchCoverage.cancelledIncomplete;
    state.loadingState =
        state.rankedGallerys.isEmpty ? LoadingState.idle : LoadingState.noMore;
    /// 保留最后一次进度快照：取消后仍能看出已经取了多少次。
  }

  void handleCancel() {
    state.cancelToken?.cancel('cancelled');
    if (state.loadingState == LoadingState.loading) {
      _markCancelledIncomplete();
      updateSafely([bodyId, headerId]);
    }
  }

  void handleTapGallery(RankedGallery ranked) {
    openGalleryDetails(ranked.gallery);
  }

  void openGalleryDetails(Gallery gallery) {
    toRoute(
      Routes.details,
      arguments: DetailsPageArgument(
        galleryUrl: gallery.galleryUrl,
        gallery: gallery,
        onlineGalleryListProvider: () => state.rankedGallerys.map((RankedGallery ranked) => ranked.gallery).toList(),
      ),
      preventDuplicates: false,
    );
  }

  void handleLongPressCard(BuildContext context, Gallery gallery, {Offset? position}) {
    GalleryCardDownloadMenuUtil.showSheet(
      context: context,
      gallery: gallery,
      onOpenGallery: openGalleryDetails,
      onStatusChanged: () => updateSafely([bodyId]),
      position: position,
    );
  }

  void handleSecondaryTapCard(BuildContext context, Gallery gallery, {Offset? position}) {
    handleLongPressCard(context, gallery, position: position);
  }

  ({DateTime? after, DateTime? before}) _resolveTimeRange() {
    DateTime now = DateTime.now();
    switch (state.timePreset) {
      case StatsRankTimePreset.unlimited:
        return (after: null, before: null);
      case StatsRankTimePreset.yesterday:
        DateTime start = DateTime(now.year, now.month, now.day)
            .subtract(const Duration(days: 1));
        DateTime end = DateTime(now.year, now.month, now.day);
        return (after: start, before: end);
      case StatsRankTimePreset.last7Days:
        return (after: now.subtract(const Duration(days: 7)), before: null);
      case StatsRankTimePreset.last30Days:
        return (after: now.subtract(const Duration(days: 30)), before: null);
      case StatsRankTimePreset.last365Days:
        return (after: now.subtract(const Duration(days: 365)), before: null);
      case StatsRankTimePreset.custom:
        return (
          after: state.customPublishedAfter,
          before: state.customPublishedBefore
        );
    }
  }

  @override
  void onClose() {
    state.cancelToken?.cancel();
    suggestDebouncing.close();
    state.scrollController.dispose();
    state.searchFieldFocusNode.dispose();
    super.onClose();
  }
}
