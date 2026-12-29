import 'package:animate_do/animate_do.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_engagement_stats.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/search_history.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/notification/tap_menu_button_notification.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_mixin.dart';
import 'package:jhentai/src/pages/stats_search/stats_search_page_logic.dart';
import 'package:jhentai/src/pages/stats_search/stats_search_page_state.dart';
import 'package:jhentai/src/widget/eh_gallery_collection.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_tag.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

class StatsSearchPage extends StatelessWidget {
  final bool showMenuButton;
  final bool showTitle;

  const StatsSearchPage({
    Key? key,
    this.showMenuButton = false,
    this.showTitle = false,
  }) : super(key: key);

  StatsSearchPageLogic get logic => Get.put(StatsSearchPageLogic(), permanent: true);

  StatsSearchPageState get state => logic.state;

  @override
  Widget build(BuildContext context) {
    return GetBuilder<StatsSearchPageLogic>(
      init: logic,
      builder: (_) => Scaffold(
        backgroundColor: UIConfig.backGroundColor(context),
        appBar: AppBar(
          leading: showMenuButton
              ? IconButton(
                  icon: const Icon(Icons.menu),
                  onPressed: () => TapMenuButtonNotification().dispatch(context),
                )
              : null,
          title: showTitle || styleSetting.isInDesktopLayout ? Text('statsSearch'.tr) : null,
          centerTitle: true,
          actions: [
            IconButton(
              icon: const Icon(Icons.filter_alt_outlined, size: 26),
              tooltip: 'filter'.tr,
              onPressed: logic.handleTapFilterButton,
            ),
            IconButton(
              icon: const Icon(Icons.calendar_month_outlined, size: 26),
              tooltip: 'jumpPageTo'.tr,
              onPressed: logic.handleTapJumpSeek,
            ),
            IconButton(
              icon: const Icon(Icons.tune, size: 26),
              tooltip: 'statsConcurrencySettings'.tr,
              onPressed: logic.handleTapConcurrencySettings,
            ),
            IconButton(
              icon: const Icon(Icons.more_vert, size: 26),
              tooltip: 'quickSearch'.tr,
              onPressed: logic.handleTapQuickSearchButton,
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(48),
            child: GetBuilder<StatsSearchPageLogic>(
              id: StatsSearchPageLogic.headerId,
              builder: (_) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SegmentedButton<StatsRankMetric>(
                  segments: [
                    ButtonSegment(
                      value: StatsRankMetric.favoriteCount,
                      label: Text('favoriteCount'.tr),
                      icon: const Icon(Icons.favorite, size: 16),
                    ),
                    ButtonSegment(
                      value: StatsRankMetric.ratingCount,
                      label: Text('ratingCount'.tr),
                      icon: const Icon(Icons.star, size: 16),
                    ),
                  ],
                  selected: {state.metric},
                  onSelectionChanged: (set) => logic.handleChangeMetric(set.first),
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ),
            ),
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              _buildSearchBar(context),
              _buildTimeAndProgress(context),
              Expanded(child: _buildBody(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBar(BuildContext context) {
    return GetBuilder<StatsSearchPageLogic>(
      id: StatsSearchPageLogic.searchFieldId,
      builder: (_) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: SizedBox(
          height: styleSetting.isInDesktopLayout ? UIConfig.desktopSearchBarHeight : UIConfig.mobileV2SearchBarHeight,
          child: TextField(
            focusNode: state.searchFieldFocusNode,
            textInputAction: TextInputAction.search,
            controller: TextEditingController.fromValue(
              TextEditingValue(
                text: state.searchConfig.keyword ?? '',
                selection: TextSelection.fromPosition(TextPosition(offset: state.searchConfig.keyword?.length ?? 0)),
              ),
            ),
            style: const TextStyle(fontSize: 15),
            textAlignVertical: TextAlignVertical.center,
            decoration: InputDecoration(
              isDense: true,
              hintText: 'search'.tr,
              contentPadding: EdgeInsets.zero,
              labelStyle: const TextStyle(fontSize: 15),
              floatingLabelStyle: const TextStyle(fontSize: 10),
              labelText: state.searchConfig.tags?.isEmpty ?? true
                  ? null
                  : state.searchConfig.computeTagKeywords(withTranslation: false, separator: ' / '),
              prefixIcon: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  child: const Icon(Icons.search),
                  onTap: logic.handleSearch,
                ),
              ),
              prefixIconConstraints: BoxConstraints(
                minHeight: styleSetting.isInDesktopLayout ? UIConfig.desktopSearchBarHeight : UIConfig.mobileV2SearchBarHeight,
                minWidth: styleSetting.isInDesktopLayout ? 32 : 52,
              ),
              suffixIcon: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  child: const Icon(Icons.cancel),
                  onTap: logic.handleTapClearButton,
                ),
              ),
              suffixIconConstraints: BoxConstraints(
                minHeight: styleSetting.isInDesktopLayout ? UIConfig.desktopSearchBarHeight : UIConfig.mobileV2SearchBarHeight,
                minWidth: styleSetting.isInDesktopLayout ? 24 : 40,
              ),
              border: const OutlineInputBorder(),
            ),
            onTap: () {
              if (state.bodyType == StatsSearchBodyType.ranked) {
                logic.showSuggestionAndHistory();
              }
            },
            onChanged: logic.onInputChanged,
            onSubmitted: (_) => logic.handleSearch(),
          ),
        ),
      ),
    );
  }

  Widget _buildTimeAndProgress(BuildContext context) {
    return GetBuilder<StatsSearchPageLogic>(
      id: StatsSearchPageLogic.headerId,
      builder: (_) {
        bool loading = state.loadingState == LoadingState.loading;
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (StatsRankTimePreset preset in [
                      StatsRankTimePreset.unlimited,
                      StatsRankTimePreset.yesterday,
                      StatsRankTimePreset.last7Days,
                      StatsRankTimePreset.last30Days,
                      StatsRankTimePreset.last365Days,
                      StatsRankTimePreset.custom,
                    ])
                      ChoiceChip(
                        label: Text(preset.name.tr),
                        selected: state.timePreset == preset,
                        onSelected: loading
                            ? null
                            : (_) async {
                                if (preset == StatsRankTimePreset.custom) {
                                  DateTimeRange? range = await showDateRangePicker(
                                    context: context,
                                    firstDate: DateTime(2007),
                                    lastDate: DateTime.now().add(const Duration(days: 1)),
                                    initialDateRange: state.customPublishedAfter != null && state.customPublishedBefore != null
                                        ? DateTimeRange(start: state.customPublishedAfter!, end: state.customPublishedBefore!)
                                        : null,
                                  );
                                  if (range != null) {
                                    logic.handleSetCustomRange(range.start, range.end.add(const Duration(days: 1)));
                                  }
                                } else {
                                  logic.handleChangeTimePreset(preset);
                                }
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                _buildStatus(context),
                if (state.seek != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${'jumpPageTo'.tr}: ${state.seek!.toIso8601String().substring(0, 10)}',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.primary),
                        ),
                      ),
                      TextButton(onPressed: logic.handleClearSeek, child: Text('cancel'.tr)),
                    ],
                  ),
                ],
                const SizedBox(height: 6),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: loading ? null : logic.handleSearch,
                      icon: const Icon(Icons.search, size: 18),
                      label: Text('statsSearchStart'.tr),
                    ),
                    const SizedBox(width: 8),
                    if (loading)
                      OutlinedButton(
                        onPressed: logic.handleCancel,
                        child: Text('cancel'.tr),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _searchingText() {
    final String keyword = state.searchConfig.computeFullKeywords().trim();
    if (keyword.isEmpty) {
      return 'statsRankSearchingPlain'.tr;
    }
    final String shown = keyword.length > 24 ? '${keyword.substring(0, 24)}…' : keyword;
    return 'statsRankSearching'.trParams({'keyword': shown});
  }

  /// 排行页的状态：用平常话说清在搜什么、进度到哪，不再摆术语或干巴巴的说明文字。
  Widget _buildStatus(BuildContext context) {
    if (state.bodyType != StatsSearchBodyType.ranked) {
      return const SizedBox.shrink();
    }
    final bool loading = state.loadingState == LoadingState.loading;
    final int found = state.rankedGallerys.length;
    final String metric = state.metric == StatsRankMetric.favoriteCount ? 'favoriteCount'.tr : 'ratingCount'.tr;
    final TextStyle style = TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurface);

    if (loading) {
      final String text = found == 0
          ? _searchingText()
          : 'statsRankCounting'.trParams({'found': '$found', 'counted': '${state.counted}', 'metric': metric});
      final double? value = found > 0 ? (state.counted / found).clamp(0.0, 1.0).toDouble() : null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: style),
          const SizedBox(height: 6),
          ClipRRect(borderRadius: BorderRadius.circular(3), child: LinearProgressIndicator(value: value, minHeight: 6)),
        ],
      );
    }

    if (state.coverage == StatsSearchCoverage.completed && found > 0) {
      String text = 'statsRankSorted'.trParams({'total': '$found', 'metric': metric});
      if (state.failed > 0) {
        text += 'statsRankNoCount'.trParams({'failed': '${state.failed}'});
      }
      return Text(text, style: style);
    }
    if (state.coverage == StatsSearchCoverage.cancelledIncomplete) {
      return Text('statsRankStopped'.trParams({'counted': '${state.counted}'}), style: style);
    }
    return const SizedBox.shrink();
  }

  Widget _buildBody(BuildContext context) {
    return GetBuilder<StatsSearchPageLogic>(
      id: StatsSearchPageLogic.bodyId,
      builder: (_) {
        if (state.bodyType == StatsSearchBodyType.suggestionAndHistory) {
          return _buildSuggestionAndHistoryBody(context);
        }

        if (state.loadingState == LoadingState.loading && state.rankedGallerys.isEmpty) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                UIConfig.loadingAnimation(context),
                const SizedBox(height: 12),
                Text(_searchingText()),
              ],
            ),
          );
        }

        if (state.rankedGallerys.isEmpty) {
          return Center(
            child: LoadingStateIndicator(
              loadingState: state.loadingState == LoadingState.idle ? LoadingState.idle : state.loadingState,
              errorTapCallback: logic.handleSearch,
              noDataTapCallback: logic.handleSearch,
              idleWidgetBuilder: () => Text('statsSearchIdleHint'.tr, textAlign: TextAlign.center),
              errorWidgetBuilder: () => Text(state.error ?? 'statsRankFailed'.tr, textAlign: TextAlign.center),
            ),
          );
        }

        return EHWheelSpeedController(
          controller: state.scrollController,
          child: CustomScrollView(
            controller: state.scrollController,
            slivers: [
              /// 画廊格子照旧（列表/瀑布流跟随样式设置），名次和收藏/评分次数做成格子上的角标。
              EHGalleryCollection(
                key: const PageStorageKey('statsRankedBody'),
                context: context,
                galleries: state.rankedGallerys.map((RankedGallery r) => r.gallery).toList(),
                listMode: ListMode.waterfallFlowBig,
                loadingState: state.loadingState,
                handleTapCard: (gallery) {
                  final RankedGallery? ranked =
                      state.rankedGallerys.firstWhereOrNull((RankedGallery r) => r.gallery.gid == gallery.gid);
                  if (ranked != null) {
                    logic.handleTapGallery(ranked);
                  } else {
                    logic.openGalleryDetails(gallery);
                  }
                },
                handleLongPressCard: (gallery, position) =>
                    logic.handleLongPressCard(context, gallery, position: position),
                handleSecondaryTapCard: (gallery, position) =>
                    logic.handleSecondaryTapCard(context, gallery, position: position),
                wrapCard: (index, card) => _wrapRankedCard(context, index, card),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 格子上叠两枚角标：左上名次，左下收藏/评分次数。格子本身仍是标准卡片。
  Widget _wrapRankedCard(BuildContext context, int index, Widget card) {
    if (index < 0 || index >= state.rankedGallerys.length) {
      return card;
    }
    final RankedGallery ranked = state.rankedGallerys[index];
    final Color primary = UIConfig.primaryColor(context);
    return Stack(
      children: [
        card,
        /// 名次要等全部取完、统一排完一次才有；取数阶段的格子不挂名次。
        if (ranked.rank > 0)
        Positioned(
          top: 6,
          left: 6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: primary,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '#${ranked.rank}',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white),
            ),
          ),
        ),
        if (ranked.stats != null)
        Positioned(
          left: 6,
          bottom: 6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.favorite, size: 12, color: Colors.white),
                const SizedBox(width: 2),
                Text('${ranked.stats!.favoriteCount}',
                    style: const TextStyle(fontSize: 11, color: Colors.white)),
                const SizedBox(width: 8),
                const Icon(Icons.star, size: 12, color: Colors.white),
                const SizedBox(width: 2),
                Text('${ranked.stats!.ratingCount}',
                    style: const TextStyle(fontSize: 11, color: Colors.white)),
              ],
            ),
          ),
        ),
      ],
    );
  }
  Widget _buildSuggestionAndHistoryBody(BuildContext context) {
    return GetBuilder<StatsSearchPageLogic>(
      id: StatsSearchPageLogic.suggestionBodyId,
      builder: (_) => EHWheelSpeedController(
        controller: state.scrollController,
        child: CustomScrollView(
          key: const PageStorageKey('statsSuggestionBody'),
          controller: state.scrollController,
          scrollBehavior: UIConfig.scrollBehaviourWithScrollBarWithMouse,
          slivers: [
            if (searchHistoryService.histories.isNotEmpty) _buildSearchHistory(),
            if (searchHistoryService.histories.isNotEmpty) _buildHistoryButtons(context),
            _buildSuggestions(context),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchHistory() {
    return SliverPadding(
      padding: const EdgeInsets.only(left: 16, right: 16, top: 16),
      sliver: SliverToBoxAdapter(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: UIConfig.searchPageAnimationDuration),
          switchInCurve: Curves.easeIn,
          switchOutCurve: Curves.easeOut,
          transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: SizeTransition(sizeFactor: animation, child: child)),
          child: state.hideSearchHistory ? const SizedBox() : _buildHistoryChips(),
        ),
      ),
    );
  }

  Widget _buildHistoryChips() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Obx(() {
            final List<Widget> chips = [];
            if (preferenceSetting.onlySingleParody.isTrue) {
              chips.add(_buildSingleParodyChip());
            }
            chips.addAll(searchHistoryService.histories.map(_buildHistoryChip));
            return Wrap(
              spacing: 8,
              runSpacing: 7,
              children: chips,
            );
          }),
        ),
      ],
    );
  }

  Widget _buildSingleParodyChip() {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () async {
          await preferenceSetting.saveOnlySingleParody(false);
          logic.handleSearch();
        },
        child: EHTag(
          tag: GalleryTag(
            tagData: TagData(
              namespace: 'parody',
              key: 'singleParodyChip'.tr,
              tagName: 'singleParodyChip'.tr,
            ),
          ),
          addNameSpaceColor: true,
        ),
      ),
    );
  }

  Widget _buildHistoryChip(SearchHistory history) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => logic.handleTapHistory(history),
        onLongPress: state.inDeleteSearchHistoryMode ? null : () => logic.handleLongPressHistory(history),
        child: EHTag(
          tag: GalleryTag(
            tagData: TagData(
              namespace: '',
              key: state.enableSearchHistoryTranslation ? history.translatedKeyword ?? history.rawKeyword : history.rawKeyword,
            ),
          ),
          inDeleteMode: state.inDeleteSearchHistoryMode,
        ),
      ),
    );
  }

  Widget _buildHistoryButtons(BuildContext context) {
    return SliverToBoxAdapter(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: UIConfig.searchPageAnimationDuration),
            child: state.hideSearchHistory || !tagTranslationService.isReady
                ? null
                : IconButton(
                    onPressed: logic.toggleEnableSearchHistoryTranslation,
                    icon: Icon(Icons.translate, size: 20, color: UIConfig.primaryColor(context)),
                  ),
          ),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: UIConfig.searchPageAnimationDuration),
            child: GestureDetector(
              onLongPress: state.hideSearchHistory ? null : logic.handleClearAllSearchHistories,
              child: IconButton(
                key: ValueKey(state.hideSearchHistory),
                onPressed: state.hideSearchHistory ? logic.toggleHideSearchHistory : logic.toggleDeleteSearchHistoryMode,
                icon: state.hideSearchHistory
                    ? const Icon(Icons.visibility, size: 20)
                    : state.inDeleteSearchHistoryMode
                        ? const Icon(Icons.close, size: 20)
                        : Icon(Icons.delete, size: 20, color: UIConfig.alertColor(context)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuggestions(BuildContext context) {
    return SliverPadding(
      padding: const EdgeInsets.only(top: 16, bottom: 400),
      sliver: SliverList.builder(
        itemBuilder: (context, index) => FadeIn(
          duration: const Duration(milliseconds: 400),
          child: ListTile(
            title: highlightRawTag(
              context,
              state.suggestions[index],
              TextStyle(fontSize: UIConfig.searchPageSuggestionTitleTextSize, color: UIConfig.searchPageSuggestionTitleColor(context)),
              const TextStyle(fontSize: UIConfig.searchPageSuggestionTitleTextSize, color: UIConfig.searchPageSuggestionHighlightColor),
            ),
            subtitle: state.suggestions[index].tagData.tagName == null
                ? null
                : highlightTranslatedTag(
                    context,
                    state.suggestions[index],
                    TextStyle(fontSize: UIConfig.searchPageSuggestionSubTitleTextSize, color: UIConfig.searchPageSuggestionSubTitleColor(context)),
                    const TextStyle(fontSize: UIConfig.searchPageSuggestionSubTitleTextSize, color: UIConfig.searchPageSuggestionHighlightColor),
                  ),
            leading: Icon(Icons.search, color: UIConfig.searchPageSuggestionTitleColor(context)),
            dense: true,
            minLeadingWidth: 20,
            visualDensity: const VisualDensity(vertical: -1),
            onTap: () => logic.handleTapSuggestion(state.suggestions[index]),
          ),
        ),
        itemCount: state.suggestions.length,
      ),
    );
  }
}
