import 'dart:async';
import 'dart:convert';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_engagement_stats.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_engagement_stats_store.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/stats_search_list_store.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/single_parody_filter_util.dart';
import 'package:jhentai/src/utils/single_parody_rules.dart';

class StatsConcurrencyProbe {
  final int configuredListConcurrency;
  final int configuredDetailConcurrency;
  final int configuredSeekFanOut;
  final int maxListInFlight;
  final int maxDetailInFlight;
  final int listPagesFetched;
  final int detailsFetched;
  final int candidateCount;
  final bool listTrulyConcurrent;
  final bool detailTrulyConcurrent;

  const StatsConcurrencyProbe({
    required this.configuredListConcurrency,
    required this.configuredDetailConcurrency,
    required this.configuredSeekFanOut,
    required this.maxListInFlight,
    required this.maxDetailInFlight,
    required this.listPagesFetched,
    required this.detailsFetched,
    required this.candidateCount,
    required this.listTrulyConcurrent,
    required this.detailTrulyConcurrent,
  });

  Map<String, dynamic> toJson() => {
        'configuredListConcurrency': configuredListConcurrency,
        'configuredDetailConcurrency': configuredDetailConcurrency,
        'configuredSeekFanOut': configuredSeekFanOut,
        'maxListInFlight': maxListInFlight,
        'maxDetailInFlight': maxDetailInFlight,
        'listPagesFetched': listPagesFetched,
        'detailsFetched': detailsFetched,
        'candidateCount': candidateCount,
        'listTrulyConcurrent': listTrulyConcurrent,
        'detailTrulyConcurrent': detailTrulyConcurrent,
      };
}

/// 列表缓存的稳定时间窗键。
///
/// 相对时间预设（近 7/30/365 天）如果按 `DateTime.now()` 算出来的完整时刻入键，
/// 每次点排行都是新键，缓存永远不命中；这里只记预设名。自定义区间才记具体边界。
String statsRankListWindowKey({
  required String? timePresetKey,
  DateTime? publishedAfter,
  DateTime? publishedBefore,
}) {
  switch (timePresetKey) {
    case 'yesterday':
    case 'last7Days':
    case 'last30Days':
    case 'last365Days':
      return 'preset:$timePresetKey';
  }
  if (publishedAfter != null || publishedBefore != null) {
    return 'range:${publishedAfter?.toIso8601String() ?? ''}~${publishedBefore?.toIso8601String() ?? ''}';
  }
  return 'all';
}

/// 查询列表缓存键：查询条件 + 稳定的时间窗口标识（不含相对时间的具体时刻）。
String statsRankListCacheKey({
  required SearchConfig config,
  String? timePresetKey,
  DateTime? publishedAfter,
  DateTime? publishedBefore,
  DateTime? seek,
}) {
  return jsonEncode(<String, dynamic>{
    'q': config.computeFullKeywords().trim(),
    'lang': config.language,
    'sfl': config.disableFilterForLanguage,
    'sfu': config.disableFilterForUploader,
    'sft': config.disableFilterForTags,
    'seek': seek?.toIso8601String(),
    'window': statsRankListWindowKey(
      timePresetKey: timePresetKey,
      publishedAfter: publishedAfter,
      publishedBefore: publishedBefore,
    ),
  });
}

/// 旧版列表缓存键允许迁移的窗口（无时间窗 / 相对预设）；自定义区间不能乱套。
bool statsRankWindowAllowsLegacy(String windowKey) => windowKey == 'all' || windowKey.startsWith('preset:');

/// 翻到这一页后是否该停：翻页前就认识书，且这一页站点返回的原始 gid 全部认识。
/// 站点按上传时间倒序，整页都认识说明后面更旧的页也都在手上，无需再翻。
bool statsRankShouldStopAtKnownPage({
  required bool hadKnownGids,
  required int rawCount,
  required int newInPage,
}) {
  return hadKnownGids && rawCount > 0 && newInPage == 0;
}

/// 次数搜索需要剔除的 gid：本地屏蔽规则命中（blockedGids）与「仅单原作」多原作（multiParodyGids）。
/// 结果列表、进度计数与缓存写入都按这一个并集口径排除。
Set<int> statsRankExcludedGids({
  required Set<int> blockedGids,
  required Set<int> multiParodyGids,
}) {
  return <int>{...blockedGids, ...multiParodyGids};
}

class GalleryStatsRankService extends GetxService {
  StatsConcurrencyProbe? lastProbe;
  bool rankRunning = false;

  static GalleryStatsRankService get to {
    if (!Get.isRegistered<GalleryStatsRankService>()) {
      Get.put(GalleryStatsRankService(), permanent: true);
    }
    return Get.find<GalleryStatsRankService>();
  }

  int get _detailConcurrency => preferenceSetting.statsDetailConcurrency.value;

  /// 详情页取次数失败重试次数：一次失败就不再算进排行是「静默丢书」的根因。
  static const int _maxDetailAttempts = 3;

  void _publishProbe({
    required int maxListInFlight,
    required int maxDetailInFlight,
    required int listPagesFetched,
    required int detailsFetched,
    required int candidateCount,
  }) {
    lastProbe = StatsConcurrencyProbe(
      configuredListConcurrency: 1,
      configuredDetailConcurrency: _detailConcurrency,
      configuredSeekFanOut: 0,
      maxListInFlight: maxListInFlight,
      maxDetailInFlight: maxDetailInFlight,
      listPagesFetched: listPagesFetched,
      detailsFetched: detailsFetched,
      candidateCount: candidateCount,
      listTrulyConcurrent: maxListInFlight > 1,
      detailTrulyConcurrent: maxDetailInFlight > 1,
    );
  }

  /// [seek] aligns with Jump/Seek on normal search pages.
  Future<List<RankedGallery>> rank({
    required StatsRankScope scope,
    required StatsRankMetric metric,
    int? maxPages,
    int? maxCandidates,
    List<Gallery>? currentPageGallerys,
    SearchConfig? searchConfig,
    String? timePresetKey,
    DateTime? seek,
    DateTime? publishedAfter,
    DateTime? publishedBefore,
    void Function(StatsRankProgress progress)? onProgress,
    void Function(List<RankedGallery> partial)? onPartialRanked,
    void Function(List<Gallery> candidates)? onPartialCandidates,
    CancelToken? cancelToken,
  }) async {
    rankRunning = true;
    int maxListInFlight = 0;
    int maxDetailInFlight = 0;
    int listPagesFetched = 0;
    int detailsFetched = 0;

    /// 结果列表：翻到一页就把这一页整页放进来（格子立刻能画），次数后台补齐。
    final List<Gallery> candidates = [];
    int scannedPages = 0;
    /// 次数搜索每一本都要抓一次详情页取次数，标签也顺带解析出来：
    /// 「仅单原作」用它当权威判定，不依赖被 IP 封禁的 gdata。
    final Set<int> multiParodyGids = <int>{};
    /// 命中本地屏蔽规则（含账号 Hidden 同步下来的 `site_hidden_sync/*` 标签规则）的 gid：
    /// 结果、进度与缓存都要剔除。扩展列表（`inline_set=dm_e`）已直接带 tags/uploader，
    /// 列表阶段即可判定并剔除；只有旧缓存或回退排版缺标签时，等详情页返回 tags/uploader 后再判定。
    final Set<int> blockedGids = <int>{};
    final bool singleParodyOn = preferenceSetting.onlySingleParody.value;
    final SearchConfig resolvedConfig = _resolveSearchConfig(scope: scope, searchConfig: searchConfig);
    final bool skipSiteHiddenTagRules = resolvedConfig.disableFilterForTags;
    final bool disableFilterForLanguage = resolvedConfig.disableFilterForLanguage;
    final bool disableFilterForUploader = resolvedConfig.disableFilterForUploader;
    final ({bool tag, bool uploader}) detailRuleNeeds = await galleryDetailDependentRuleNeeds(
      skipSiteHiddenSyncGroups: skipSiteHiddenTagRules,
    );
    Set<int> excludedGids() => statsRankExcludedGids(blockedGids: blockedGids, multiParodyGids: multiParodyGids);
    final Map<int, GalleryEngagementStats> statsByGid = {};
    int detailInFlight = 0;
    int failedCount = 0;
    int lastTickMs = 0;
    int lastPartialMs = 0;
    bool collectDone = false;
    /// 每页取次数的后台任务，翻页不等它们。
    final List<Future<void>> pendingCounts = <Future<void>>[];
    final int detailLimit = _detailConcurrency.clamp(1, 64);
    final Queue<Completer<void>> slotWaiters = Queue<Completer<void>>();
    int slotActive = 0;

    /// 详情页取数的全局闸门：整条流水线的在飞数不超过 detailLimit。
    Future<void> withDetailSlot(Future<void> Function() task) async {
      if (slotActive >= detailLimit) {
        final Completer<void> waiter = Completer<void>();
        slotWaiters.add(waiter);
        await waiter.future;
      }
      slotActive++;
      try {
        await task();
      } finally {
        slotActive--;
        if (slotWaiters.isNotEmpty) {
          slotWaiters.removeFirst().complete();
        }
      }
    }

    /// 单一口径：counted 就是列表长度，没有分母，也没有「搜到多少本」这种更大的数字。
    void emitProgress({bool force = false}) {
      if (onProgress == null) {
        return;
      }
      if (!force) {
        final int now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastTickMs < 250) {
          return;
        }
        lastTickMs = now;
      }
      onProgress(StatsRankProgress(
        counted: _countedOf(statsByGid.keys, excludedGids()),
        scannedPages: scannedPages,
        detailInFlight: detailInFlight,
        failed: failedCount,
        phase: collectDone ? 'fetch' : 'collect',
      ));
    }

    void publishProbe() {
      _publishProbe(
        maxListInFlight: maxListInFlight,
        maxDetailInFlight: maxDetailInFlight,
        listPagesFetched: listPagesFetched,
        detailsFetched: detailsFetched,
        candidateCount: statsByGid.length,
      );
    }

    void emitPartialRanked({bool force = false}) {
      if (onPartialRanked == null || candidates.isEmpty) {
        return;
      }
      final int now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - lastPartialMs < 250) {
        return;
      }
      lastPartialMs = now;

      /// 取数过程中只按「站点给出的搜索顺序」铺格子，不排名次。
      /// 排序是最后统一做一次的事：中途反复重排，看起来就像一直在重做同一件事。
      onPartialRanked(_buildInSearchOrder(
        candidates,
        Map<int, GalleryEngagementStats>.from(statsByGid),
        excludeGids: excludedGids(),
      ));
    }

    /// 与基础搜索 / 自动下载同口径：用 [applySearchFilters] 判定单本是否被本地屏蔽规则命中。
    /// 扩展列表已带 tags/uploader 时在列表阶段直接生效；旧缓存或回退排版缺标签时，
    /// 详情页返回后还会在 [applyDetailVerdicts] 再收口一次。
    Future<bool> isBlockedByLocalRules(Gallery gallery) async {
      final List<Gallery> kept = await applySearchFilters(
        <Gallery>[gallery],
        enableSingleParody: false,
        disableFilterForLanguage: disableFilterForLanguage,
        disableFilterForUploader: disableFilterForUploader,
        disableFilterForTags: skipSiteHiddenTagRules,
      );
      return kept.isEmpty;
    }

    /// 详情页信息（tags / uploader）就绪后统一收口：
    /// 1) 本地屏蔽规则命中 → 记入 blockedGids，从界面进度、最终排行与缓存里剔除；
    /// 2) 「仅单原作」仍用同一份详情标签判定。
    Future<void> applyDetailVerdicts(Gallery gallery) async {
      if (blockedGids.contains(gallery.gid)) {
        return;
      }
      if (await isBlockedByLocalRules(gallery)) {
        blockedGids.add(gallery.gid);
        multiParodyGids.remove(gallery.gid);
        return;
      }
      if (!singleParodyOn) {
        return;
      }
      if (gallery.tags.isNotEmpty) {
        recordSingleParodyTags(gallery.gid, gallery.tags);
        if (tagsAreMultiParody(gallery.tags)) {
          multiParodyGids.add(gallery.gid);
        } else {
          multiParodyGids.remove(gallery.gid);
        }
      } else {
        _applyKnownSingleParodyVerdict(gallery, multiParodyGids);
      }
    }

    Future<void> fetchOne(Gallery gallery) async {
      try {
        GalleryEngagementStats? stored = galleryEngagementStatsStore.get(gallery.gid);
        if (stored != null) {
          statsByGid[gallery.gid] = stored;

          /// 次数缓存命中时不再为取数抓详情页；但只要本地还有 tag/uploader 规则
          /// （或开了「仅单原作」）且缓存列表没带齐 tags/uploader，就得补抓一次详情页，
          /// 否则缓存越热、屏蔽规则与单原作过滤越容易失效。
          final bool needLanguageTags = !disableFilterForLanguage &&
              siteSetting.excludedLanguageMasks.isNotEmpty &&
              gallery.tags.isEmpty;
          final bool needDetailForRules = (detailRuleNeeds.tag && gallery.tags.isEmpty) ||
              (detailRuleNeeds.uploader && gallery.uploader == null) ||
              needLanguageTags;
          final bool needDetailForSingleParody = singleParodyOn &&
              gallery.tags.isEmpty &&
              singleParodyVerdictFromCache(gallery.gid) == null;
          if (needDetailForRules || needDetailForSingleParody) {
            detailInFlight++;
            if (detailInFlight > maxDetailInFlight) {
              maxDetailInFlight = detailInFlight;
            }
            publishProbe();
            try {
              await _fetchDetailTagsOnly(gallery, cancelToken: cancelToken);
            } finally {
              detailInFlight--;
              publishProbe();
            }
          }
          await applyDetailVerdicts(gallery);
        } else {
          detailInFlight++;
          if (detailInFlight > maxDetailInFlight) {
            maxDetailInFlight = detailInFlight;
          }
          publishProbe();
          try {
            ({GalleryEngagementStats stats, LinkedHashMap<String, List<GalleryTag>> tags, String? uploader})? result;
            Object? lastError;
            for (int attempt = 0; attempt < _maxDetailAttempts; attempt++) {
              if (cancelToken?.isCancelled ?? false) {
                return;
              }
              try {
                result = await _fetchOneNetwork(gallery, cancelToken: cancelToken);
                break;
              } on DioException catch (e) {
                if (CancelToken.isCancel(e)) {
                  rethrow;
                }
                lastError = e;
              } catch (e) {
                lastError = e;
              }
              if (attempt + 1 < _maxDetailAttempts) {
                await Future.delayed(Duration(milliseconds: 600 * (attempt + 1)));
              }
            }
            if (result == null) {
              /// 取次数失败不再静默丢书：记账并让这一本留空，界面上「失败」会显示出来。
              failedCount++;
              log.error('Fetch engagement stats failed after $_maxDetailAttempts attempts: ${gallery.gid}', lastError);
              return;
            }
            statsByGid[gallery.gid] = result.stats;
            if (result.tags.isNotEmpty) {
              /// 同一次详情页响应里的标签与上传者写回画廊：本地屏蔽规则（含账号 Hidden 同步组）
              /// 与「仅单原作」都用这一份权威数据判定，不再额外请求 gdata。
              gallery.tags = LinkedHashMap<String, List<GalleryTag>>.of(result.tags);
              recordSingleParodyTags(gallery.gid, result.tags);
            }
            if (result.uploader != null && result.uploader!.isNotEmpty) {
              gallery.uploader = result.uploader;
            }
            await applyDetailVerdicts(gallery);
          } finally {
            detailInFlight--;
            publishProbe();
          }
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) {
          rethrow;
        }
        log.error('Fetch engagement stats failed: ${gallery.gid}', e.errorMsg);
      } catch (e, s) {
        log.error('Fetch engagement stats failed: ${gallery.gid}', e, s);
      }
      detailsFetched++;
      publishProbe();
      emitProgress();
      emitPartialRanked();
    }

    /// 给这一页的每一本取次数（失败也走完）。它不挡翻页：页面一到，格子先上屏，
    /// 次数由这里在后台补齐，补到就刷新排序。
    Future<void> countPage(List<Gallery> books) async {
      if (books.isEmpty) {
        return;
      }
      await Future.wait(books.map((Gallery g) => withDetailSlot(() => fetchOne(g))));
      emitProgress(force: true);
      emitPartialRanked(force: true);
    }

    /// 收页：这一页的书立刻进列表（格子马上可以画），取数排到后台。
    void acceptPage(List<Gallery> books) {
      if (books.isEmpty) {
        return;
      }
      for (final Gallery gallery in books) {
        candidates.add(gallery);
      }
      pendingCounts.add(countPage(books));
      emitProgress(force: true);
      emitPartialRanked(force: true);
    }


    String? cacheKeyToRefresh;
    final Set<int> knownRawGids = <int>{};

    try {
      if (scope == StatsRankScope.currentPage) {
        List<Gallery> books = List<Gallery>.from(currentPageGallerys ?? const []);
        if (publishedAfter != null || publishedBefore != null) {
          books = books.where((g) => _inTimeRange(g, publishedAfter, publishedBefore)).toList();
        }
        scannedPages = 1;
        for (final Gallery gallery in books) {
          candidates.add(gallery);
        }
        emitProgress(force: true);
        emitPartialRanked(force: true);
        await countPage(books);
      } else {
        final SearchConfig config = resolvedConfig;
        final String windowKey = statsRankListWindowKey(
          timePresetKey: timePresetKey,
          publishedAfter: publishedAfter,
          publishedBefore: publishedBefore,
        );
        final String cacheKey = statsRankListCacheKey(
          config: config,
          timePresetKey: timePresetKey,
          publishedAfter: publishedAfter,
          publishedBefore: publishedBefore,
          seek: seek,
        );

        /// 同一个查询上次的列表先整块铺出来（本地有就立刻有格子），再去站点只补新书。
        final Set<int> alreadyListed = <int>{};
        final CachedStatsSearchList? cached = statsSearchListStore.read(
          cacheKey,
          allowLegacyWindow: statsRankWindowAllowsLegacy(windowKey),
        );
        if (cached != null) {
          knownRawGids.addAll(cached.seenGids);
          final List<Gallery> cachedInWindow = <Gallery>[];
          for (final Gallery gallery in cached.books) {
            knownRawGids.add(gallery.gid);
            if (!_inTimeRange(gallery, publishedAfter, publishedBefore)) {
              continue;
            }
            if (!alreadyListed.add(gallery.gid)) {
              continue;
            }
            cachedInWindow.add(gallery);
          }
          /// 缓存列表同样走共享过滤入口：缓存写入后账号 Hidden 同步下来的屏蔽规则可能变了，
          /// 本次必须按当前规则重新过滤；缓存里没带标签的画廊随后由详情页补全后再判。
          final List<Gallery> cachedKept = cachedInWindow.isEmpty
              ? cachedInWindow
              : await applySearchFilters(
                  cachedInWindow,
                  enableSingleParody: false,
                  disableFilterForLanguage: disableFilterForLanguage,
                  disableFilterForUploader: disableFilterForUploader,
                  disableFilterForTags: skipSiteHiddenTagRules,
                );
          for (final Gallery gallery in cachedKept) {
            candidates.add(gallery);
            if (singleParodyOn && gallery.tags.isNotEmpty) {
              /// 缓存条目里带着上次取次数时顺回来的详情标签，直接复用判定。
              recordSingleParodyTags(gallery.gid, gallery.tags);
              if (tagsAreMultiParody(gallery.tags)) {
                multiParodyGids.add(gallery.gid);
              }
            }
          }
          final List<Gallery> needCount = candidates
              .where((Gallery g) => galleryEngagementStatsStore.get(g.gid) == null)
              .toList();
          log.info(
            'Stats rank: cached list hit ${cached.books.length} books, '
            '${cachedInWindow.length} in window -> ${cachedKept.length} after local filters, '
            '${needCount.length} of them still need counts',
          );
          emitProgress(force: true);
          emitPartialRanked(force: true);
          if (needCount.isNotEmpty) {
            pendingCounts.add(countPage(needCount));
          }
        }

        ({int pages, int maxInFlight}) collected = await _collectCandidates(
          searchConfig: config,
          maxPages: maxPages,
          seek: seek,
          publishedAfter: publishedAfter,
          publishedBefore: publishedBefore,
          skipGids: alreadyListed,
          knownGids: knownRawGids,
          onPages: (int pages) {
            scannedPages = pages;
            emitProgress();
          },
          onPageCounted: acceptPage,
          isEnough: () => maxCandidates != null && candidates.length >= maxCandidates,
          cancelToken: cancelToken,
          onSnapshot: ({required int pages, required int inFlight}) {
            listPagesFetched = pages;
            if (inFlight > maxListInFlight) {
              maxListInFlight = inFlight;
            }
            publishProbe();
          },
        );
        scannedPages = collected.pages;
        listPagesFetched = collected.pages;
        if (collected.maxInFlight > maxListInFlight) {
          maxListInFlight = collected.maxInFlight;
        }
        /// 截断跑（CLI 的 maxPages/maxCandidates）不能把半份列表当成完整缓存写回。
        if (!(cancelToken?.isCancelled ?? false) &&
            candidates.isNotEmpty &&
            maxPages == null &&
            maxCandidates == null) {
          cacheKeyToRefresh = cacheKey;
          await statsSearchListStore.write(
            cacheKey,
            candidates.where((Gallery g) => !blockedGids.contains(g.gid)).toList(),
            seenGids: knownRawGids,
          );
        }
      }

      collectDone = true;
      if (pendingCounts.isNotEmpty) {
        await Future.wait(List<Future<void>>.of(pendingCounts));
      }
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(requestOptions: RequestOptions(), type: DioExceptionType.cancel, error: 'cancelled');
      }

      if (cacheKeyToRefresh != null && candidates.isNotEmpty) {
        /// 次数补齐后详情页顺带拿到的 tags/uploader 与命中屏蔽规则的 gid 一并回写缓存：
        /// 下次命中缓存时不必再为屏蔽判定重抓详情页，被屏蔽的书也不再落盘。
        await statsSearchListStore.write(
          cacheKeyToRefresh,
          candidates.where((Gallery g) => !blockedGids.contains(g.gid)).toList(),
          seenGids: knownRawGids,
        );
      }

      List<RankedGallery> ranked = _buildRanked(candidates, statsByGid, metric, excludeGids: excludedGids());
      onPartialRanked?.call(ranked);
      if (multiParodyGids.isNotEmpty) {
        log.info(
          'stats single-parody filter dropped ${multiParodyGids.length} multi-parody galleries of ${candidates.length}',
        );
      }
      if (blockedGids.isNotEmpty) {
        log.info(
          'Stats rank local filter dropped ${blockedGids.length} blocked galleries of ${candidates.length} '
          '(gids=${blockedGids.join(',')})',
        );
      }

      onProgress?.call(StatsRankProgress(
        counted: ranked.length,
        scannedPages: scannedPages,
        failed: failedCount,
        phase: 'done',
      ));

      publishProbe();
      log.info('Stats concurrency probe: ${lastProbe!.toJson()}');

      return ranked;
    } finally {
      collectDone = true;
      rankRunning = false;
      publishProbe();
    }
  }

  /// 「已取次数」= 已经拿到次数、且没被「仅单原作」剔掉的书。
  /// 列表里可以出现还没取到次数的格子（那样才不用等），所以这个数字单独数。
  int _countedOf(Iterable<int> fetchedGids, Set<int> excluded) {
    if (excluded.isEmpty) {
      return fetchedGids.length;
    }
    int counted = 0;
    for (final int gid in fetchedGids) {
      if (!excluded.contains(gid)) {
        counted++;
      }
    }
    return counted;
  }

  /// 结果列表第一阶段的形态：顺序就是站点搜索给出的顺序，名次一律留空（rank=0）。
  /// 这样一边收列表、一边补次数时，格子只会原地补上数字，不会来回跳位。
  List<RankedGallery> _buildInSearchOrder(
    List<Gallery> candidates,
    Map<int, GalleryEngagementStats> statsByGid, {
    Set<int> excludeGids = const <int>{},
  }) {
    List<RankedGallery> ordered = [];
    for (Gallery gallery in candidates) {
      if (excludeGids.contains(gallery.gid)) {
        continue;
      }
      ordered.add(RankedGallery(gallery: gallery, stats: statsByGid[gallery.gid], rank: 0));
    }
    return ordered;
  }

  List<RankedGallery> _buildRanked(
    List<Gallery> candidates,
    Map<int, GalleryEngagementStats> statsByGid,
    StatsRankMetric metric, {
    Set<int> excludeGids = const <int>{},
  }) {
    List<RankedGallery> items = [];
    for (Gallery gallery in candidates) {
      if (excludeGids.contains(gallery.gid)) {
        continue;
      }
      items.add(RankedGallery(gallery: gallery, stats: statsByGid[gallery.gid], rank: 0));
    }
    return sortRankedByMetric(items, metric);
  }

  SearchConfig _resolveSearchConfig({required StatsRankScope scope, SearchConfig? searchConfig}) {
    if (scope == StatsRankScope.currentSearch && searchConfig != null) {
      return searchConfig.copyWith()..searchType = SearchType.gallery;
    }
    if (scope == StatsRankScope.siteWide && searchConfig != null) {
      SearchConfig config = searchConfig.copyWith();
      config.searchType = SearchType.gallery;
      config.keyword = null;
      config.tags = null;
      return config;
    }
    return SearchConfig(searchType: SearchType.gallery);
  }

  /// 次数搜索就是「站内搜索」本身：同一条查询、按站点自己的 next 一页页往下，
  /// 每翻到一页就把这一页的书整页放进列表，次数在后台补齐，翻页不等取数。
  /// 不做本地二次过滤（语言/上传者/标签由站点搜索参数决定），不另开 seek 并发头，
  /// 不按去重结果跳过整页 —— 列表里的书就是搜索结果给出的书。
  Future<({int pages, int maxInFlight})> _collectCandidates({
    required SearchConfig searchConfig,
    int? maxPages,
    DateTime? seek,
    DateTime? publishedAfter,
    DateTime? publishedBefore,
    void Function(int scannedPages)? onPages,
    Set<int>? skipGids,
    Set<int>? knownGids,
    void Function(List<Gallery> books)? onPageCounted,
    bool Function()? isEnough,
    CancelToken? cancelToken,
    void Function({required int pages, required int inFlight})? onSnapshot,
  }) async {
    int scannedPages = 0;
    bool stop = false;
    DateTime? pageSeek = seek;
    String? nextGid;
    final Set<int> seen = <int>{...?skipGids};
    final bool hadKnownGids = knownGids?.isNotEmpty ?? false;

    while (!stop) {
      if (cancelToken?.isCancelled ?? false) {
        break;
      }
      if (maxPages != null && scannedPages >= maxPages) {
        break;
      }
      if (isEnough?.call() ?? false) {
        break;
      }

      GalleryPageInfo pageInfo;
      try {
        pageInfo = await ehRequest
            .requestGalleryPage(
              nextGid: nextGid,
              seek: nextGid == null ? pageSeek : null,
              searchConfig: searchConfig,
              parser: EHSpiderParser.galleryPage2GalleryPageInfo,
            )
            .timeout(const Duration(seconds: 12));
      } on TimeoutException catch (e) {
        log.error('Collect list page timeout', e);
        break;
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) {
          break;
        }
        log.error('Collect list page failed', e.errorMsg);
        break;
      } catch (e, s) {
        log.error('Collect list page failed', e, s);
        break;
      }

      /// 站点给出的这一页原样接收：只去掉重复 gid 和超出时间预设的书。
      /// 同时在 [knownGids] 里记下站点返回过的全部原始 gid（含被本地过滤掉的书），
      /// 整页都认识就说明后面更旧的页也都在缓存里，直接停，不再重翻一遍。
      final List<Gallery> books = <Gallery>[];
      int newInPage = 0;
      for (Gallery gallery in pageInfo.galleries) {
        final bool knownBefore = knownGids?.contains(gallery.gid) ?? false;
        if (!knownBefore) {
          newInPage++;
        }
        knownGids?.add(gallery.gid);
        if (!_inTimeRange(gallery, publishedAfter, publishedBefore)) {
          DateTime? published = _parsePublishTime(gallery.publishTime);
          if (publishedAfter != null && published != null && published.isBefore(publishedAfter)) {
            stop = true;
          }
          continue;
        }
        if (!seen.add(gallery.gid)) {
          continue;
        }
        books.add(gallery);
      }

      /// 本地过滤照旧走共享入口（屏蔽规则 / 仅单原作 / 已删下载记录），与基础搜索、
      /// 自动下载同口径：过滤掉的书不进列表，也就不去取次数、不占任何位置。
      final List<Gallery> filtered = books.isEmpty
          ? books
          : await applySearchFilters(
              books,
              enableSingleParody: preferenceSetting.onlySingleParody.value,
              disableFilterForLanguage: searchConfig.disableFilterForLanguage,
              disableFilterForUploader: searchConfig.disableFilterForUploader,
              disableFilterForTags: searchConfig.disableFilterForTags,
            );
      if (books.isNotEmpty) {
        log.info('Stats list page: ${books.length} -> ${filtered.length} after local filters');
      }

      if (filtered.isNotEmpty) {
        scannedPages++;
      }
      onPages?.call(scannedPages);
      onSnapshot?.call(pages: scannedPages, inFlight: 1);

      /// 这一页交给上层立刻上屏，取数在后台做，不挡翻页。
      onPageCounted?.call(filtered);

      if (stop) {
        break;
      }
      if (pageInfo.galleries.isEmpty) {
        break;
      }
      if (statsRankShouldStopAtKnownPage(
        hadKnownGids: hadKnownGids,
        rawCount: pageInfo.galleries.length,
        newInPage: newInPage,
      )) {
        log.info(
          'Stats rank: page ${scannedPages + 1} fully known (${pageInfo.galleries.length} books), stop paging',
        );
        break;
      }
      /// 站点若把同一个 next 又给回来，说明已经到底：再请求一次也只会拿到同一页。
      final String? followingGid = pageInfo.nextGid;
      pageSeek = null;
      if (followingGid == null || followingGid.isEmpty || followingGid == nextGid) {
        break;
      }
      nextGid = followingGid;
    }

    onSnapshot?.call(pages: scannedPages, inFlight: 0);
    if (cancelToken?.isCancelled ?? false) {
      throw DioException(requestOptions: RequestOptions(), type: DioExceptionType.cancel, error: 'cancelled');
    }
    return (pages: scannedPages, maxInFlight: 1);
  }
  Future<({GalleryEngagementStats stats, LinkedHashMap<String, List<GalleryTag>> tags, String? uploader})>
      _fetchOneNetwork(
    Gallery gallery, {
    CancelToken? cancelToken,
  }) async {
    ({GalleryEngagementStats stats, LinkedHashMap<String, List<GalleryTag>> tags, String? uploader}) parsed =
        await ehRequest
            .requestDetailPage(
              galleryUrl: gallery.galleryUrl.url,
              thumbnailsPageIndex: 0,
              useCacheIfAvailable: true,
              cancelToken: cancelToken,
              parser: EHSpiderParser.detailPage2EngagementStatsAndTags,
            )
            .timeout(const Duration(seconds: 15));
    await galleryEngagementStatsStore.put(gallery.gid, parsed.stats);
    return parsed;
  }

  /// 详情页没给标签（缓存命中/被削）时，用会话里已经判定过的结论兜底。
  void _applyKnownSingleParodyVerdict(Gallery gallery, Set<int> multiParodyGids) {
    if (gallery.tags.isNotEmpty && tagsAreMultiParody(gallery.tags)) {
      multiParodyGids.add(gallery.gid);
      return;
    }
    final bool? verdict = singleParodyVerdictFromCache(gallery.gid);
    if (verdict == false) {
      multiParodyGids.add(gallery.gid);
    } else if (verdict == true) {
      multiParodyGids.remove(gallery.gid);
    }
  }

  /// 只补标签与上传者，不重新取次数（次数已命中缓存）。
  /// 结论（屏蔽规则 / 仅单原作）由调用方统一走 [applyDetailVerdicts] 收口。
  Future<void> _fetchDetailTagsOnly(Gallery gallery, {CancelToken? cancelToken}) async {
    try {
      ({LinkedHashMap<String, List<GalleryTag>> tags, String? uploader}) parsed =
          await ehRequest.requestDetailPage<({LinkedHashMap<String, List<GalleryTag>> tags, String? uploader})>(
        galleryUrl: gallery.galleryUrl.url,
        cancelToken: cancelToken,
        parser: EHSpiderParser.detailPage2TagsAndUploader,
      ).timeout(const Duration(seconds: 12));
      if (parsed.tags.isNotEmpty) {
        gallery.tags = LinkedHashMap<String, List<GalleryTag>>.of(parsed.tags);
        recordSingleParodyTags(gallery.gid, parsed.tags);
      }
      if (gallery.uploader == null && (parsed.uploader?.isNotEmpty ?? false)) {
        gallery.uploader = parsed.uploader;
      }
    } catch (e) {
      log.warning('Stats detail tags failed: ${gallery.gid}', e);
    }
  }

  bool _inTimeRange(Gallery gallery, DateTime? after, DateTime? before) {
    if (after == null && before == null) {
      return true;
    }
    DateTime? published = _parsePublishTime(gallery.publishTime);
    if (published == null) {
      return true;
    }
    if (after != null && published.isBefore(after)) {
      return false;
    }
    if (before != null && !published.isBefore(before)) {
      return false;
    }
    return true;
  }

  DateTime? _parsePublishTime(String raw) {
    if (raw.isEmpty) {
      return null;
    }
    try {
      return DateFormat('yyyy-MM-dd HH:mm').parse(raw, true).toLocal();
    } catch (_) {
      try {
        return DateTime.parse(raw);
      } catch (_) {
        return null;
      }
    }
  }
}
