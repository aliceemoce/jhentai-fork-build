// ignore_for_file: avoid_print

import 'dart:convert';

import 'package:jhentai/src/model/gallery_engagement_stats.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/gallery_stats_rank_service.dart';
import 'package:jhentai/src/service/log.dart';

/// 无界面跑一次「次数排行」，只用于核对这条链路的真实行为：
///
///   jhentai.exe --stats-rank-search "big penis" [--max-pages 3] [--metric rating]
///
/// 它不改任何持久状态，也不动鼠标：发出去的请求和界面里点「搜索」完全同一条代码路径
/// （[GalleryStatsRankService.rank]），所以日志里看到的就是界面上会发生的事。
Future<void> runStatsRankSearchCli(List<String> args) async {
  final int keywordIndex = args.indexOf('--stats-rank-search');
  final String keyword =
      keywordIndex >= 0 && keywordIndex + 1 < args.length ? args[keywordIndex + 1] : '';
  if (keyword.trim().isEmpty) {
    log.warning('stats-rank-search: need a keyword');
    print(jsonEncode({'ok': false, 'error': 'need_keyword'}));
    return;
  }

  int? maxPages;
  final int maxPagesIndex = args.indexOf('--max-pages');
  if (maxPagesIndex >= 0 && maxPagesIndex + 1 < args.length) {
    maxPages = int.tryParse(args[maxPagesIndex + 1]);
  }

  StatsRankMetric metric = StatsRankMetric.favoriteCount;
  final int metricIndex = args.indexOf('--metric');
  if (metricIndex >= 0 && metricIndex + 1 < args.length) {
    metric = args[metricIndex + 1] == 'rating'
        ? StatsRankMetric.ratingCount
        : StatsRankMetric.favoriteCount;
  }

  final SearchConfig config = SearchConfig()..keyword = keyword;
  log.info('stats-rank-search start keyword="$keyword" maxPages=$maxPages metric=${metric.name}');

  final List<RankedGallery> ranked = await GalleryStatsRankService.to.rank(
    scope: StatsRankScope.currentSearch,
    metric: metric,
    maxPages: maxPages,
    searchConfig: config,
    onProgress: (StatsRankProgress progress) {
      print(jsonEncode({
        'progress': {
          'counted': progress.counted,
          'scannedPages': progress.scannedPages,
          'detailInFlight': progress.detailInFlight,
          'failed': progress.failed,
          'phase': progress.phase,
        },
      }));
      log.info(
        'stats-rank-search progress counted=${progress.counted} '
        'pages=${progress.scannedPages} inFlight=${progress.detailInFlight} '
        'failed=${progress.failed} phase=${progress.phase}',
      );
    },
  );

  final Map<String, dynamic> summary = {
    'ok': true,
    'keyword': keyword,
    'resultCount': ranked.length,
    'probe': GalleryStatsRankService.to.lastProbe?.toJson(),
    'top': ranked
        .take(10)
        .map((RankedGallery item) => {
              'rank': item.rank,
              'gid': item.gallery.gid,
              'title': item.gallery.title,
              'favoriteCount': item.stats?.favoriteCount ?? 0,
              'ratingCount': item.stats?.ratingCount ?? 0,
            })
        .toList(),
  };
  log.info('stats-rank-search done: count=${ranked.length} probe=${GalleryStatsRankService.to.lastProbe?.toJson()}');
  print(jsonEncode(summary));
  /// CLI 入口随后会直接 exit(0)，给异步文件日志留出落盘时间，避免最后几行（过滤统计）丢失。
  await Future<void>.delayed(const Duration(milliseconds: 600));
}