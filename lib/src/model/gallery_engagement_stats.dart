import 'package:jhentai/src/model/gallery.dart';

/// Engagement counts from gallery detail page (heart / star icons).
class GalleryEngagementStats {
  final int favoriteCount;
  final int ratingCount;

  const GalleryEngagementStats({
    required this.favoriteCount,
    required this.ratingCount,
  });
}

enum StatsRankMetric {
  /// Heart icon — times favorited
  favoriteCount,

  /// Star icon number — times rated (not average rating)
  ratingCount,
}

enum StatsRankScope {
  currentPage,
  currentSearch,
  siteWide,
}

enum StatsRankTimePreset {
  unlimited,
  yesterday,
  last7Days,
  last30Days,
  last365Days,
  custom,
}

class RankedGallery {
  final Gallery gallery;

  /// 还没取到次数时为 null：格子先出来，次数到货再补，不占位成 0/0。
  final GalleryEngagementStats? stats;
  final int rank;

  const RankedGallery({
    required this.gallery,
    required this.stats,
    required this.rank,
  });

  bool get counted => stats != null;

  int score(StatsRankMetric metric) {
    final GalleryEngagementStats? value = stats;
    if (value == null) {
      return 0;
    }
    return metric == StatsRankMetric.favoriteCount ? value.favoriteCount : value.ratingCount;
  }
}

/// 按指标本地重排并重新编号名次（收藏次数 / 评分次数同一份详情数据里都有）。
/// 纯函数：返回新列表，不改原列表；同分按 gid 倒序。
List<RankedGallery> sortRankedByMetric(List<RankedGallery> items, StatsRankMetric metric) {
  final List<RankedGallery> ranked = List<RankedGallery>.of(items);
  ranked.sort((RankedGallery a, RankedGallery b) {
    final int cmp = b.score(metric).compareTo(a.score(metric));
    if (cmp != 0) {
      return cmp;
    }
    return b.gallery.gid.compareTo(a.gallery.gid);
  });
  final List<RankedGallery> out = <RankedGallery>[];
  for (int i = 0; i < ranked.length; i++) {
    out.add(RankedGallery(gallery: ranked[i].gallery, stats: ranked[i].stats, rank: i + 1));
  }
  return out;
}

/// 单一口径：进度里只有「已经取到次数的画廊数」。
/// 过程本身不攒候选池，翻到一页就立刻取这一页的次数，取完才翻下一页，
/// 所以不存在「选进来但还没取数」的书。
class StatsRankProgress {
  /// Books that already have engagement counts (== length of the ranked list).
  final int counted;

  /// Accepted list pages (pages that contributed at least one new book).
  final int scannedPages;

  /// Detail (engagement count) requests in flight right now.
  final int detailInFlight;

  /// Books whose detail page failed even after retries.
  final int failed;

  final String phase;

  const StatsRankProgress({
    required this.counted,
    this.scannedPages = 0,
    this.detailInFlight = 0,
    this.failed = 0,
    this.phase = 'fetch',
  });
}
