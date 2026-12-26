import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_engagement_stats.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/gallery_stats_rank_service.dart';
import 'package:jhentai/src/service/stats_search_list_store.dart';
import 'package:path/path.dart' as p;

Gallery _g(int gid) {
  return Gallery(
    galleryUrl: GalleryUrl(isEH: true, gid: gid, token: '0123456789'),
    title: 't$gid',
    category: 'Doujinshi',
    cover: GalleryImage(url: 'https://example.com/$gid.jpg'),
    rating: 4.0,
    hasRated: false,
    publishTime: '2026-01-01 00:00',
    isExpunged: false,
    tags: LinkedHashMap<String, List<GalleryTag>>(),
  );
}

RankedGallery _ranked(int gid, int favoriteCount, int ratingCount) {
  return RankedGallery(
    gallery: _g(gid),
    stats: GalleryEngagementStats(favoriteCount: favoriteCount, ratingCount: ratingCount),
    rank: 0,
  );
}

class _TestStatsSearchListStore extends StatsSearchListStore {
  _TestStatsSearchListStore(this._path);

  final String _path;

  @override
  String get filePath => _path;
}

void main() {
  group('stable stats rank list cache key', () {
    SearchConfig config() => SearchConfig()..keyword = 'big';

    test('relative time presets do not depend on DateTime.now()', () {
      final DateTime firstRun = DateTime(2026, 12, 21, 10, 48, 31, 123, 456);
      final DateTime secondRun = DateTime(2026, 12, 21, 11, 3, 9, 987, 654);
      final String keyA = statsRankListCacheKey(
        config: config(),
        timePresetKey: 'last30Days',
        publishedAfter: firstRun.subtract(const Duration(days: 30)),
      );
      final String keyB = statsRankListCacheKey(
        config: config(),
        timePresetKey: 'last30Days',
        publishedAfter: secondRun.subtract(const Duration(days: 30)),
      );
      expect(keyA, keyB);
      expect(keyA, contains('preset:last30Days'));
    });

    test('different presets and custom ranges stay distinct', () {
      final String last7 = statsRankListCacheKey(
        config: config(),
        timePresetKey: 'last7Days',
        publishedAfter: DateTime(2026, 12, 14),
      );
      final String last30 = statsRankListCacheKey(
        config: config(),
        timePresetKey: 'last30Days',
        publishedAfter: DateTime(2026, 12, 14),
      );
      final String customA = statsRankListCacheKey(
        config: config(),
        timePresetKey: 'custom',
        publishedAfter: DateTime(2026, 1, 1),
        publishedBefore: DateTime(2026, 2, 1),
      );
      final String customB = statsRankListCacheKey(
        config: config(),
        timePresetKey: 'custom',
        publishedAfter: DateTime(2026, 1, 1),
        publishedBefore: DateTime(2026, 3, 1),
      );
      expect(last7, isNot(last30));
      expect(customA, isNot(customB));
      expect(customA, contains('range:'));
    });

    test('legacy window matching only for unlimited / relative presets', () {
      expect(statsRankWindowAllowsLegacy('all'), isTrue);
      expect(statsRankWindowAllowsLegacy('preset:last30Days'), isTrue);
      expect(statsRankWindowAllowsLegacy('range:2026-01-01~2026-02-01'), isFalse);
    });
  });

  group('stop paging once a whole page is already known', () {
    test('no new gid on page with known set stops', () {
      expect(statsRankShouldStopAtKnownPage(hadKnownGids: true, rawCount: 25, newInPage: 0), isTrue);
    });

    test('page with any new gid keeps paging', () {
      expect(statsRankShouldStopAtKnownPage(hadKnownGids: true, rawCount: 25, newInPage: 1), isFalse);
    });

    test('first crawl without cache never stops early', () {
      expect(statsRankShouldStopAtKnownPage(hadKnownGids: false, rawCount: 25, newInPage: 0), isFalse);
    });
  });

  group('local metric resort', () {
    test('sorts by favorite/rating count without another search', () {
      final List<RankedGallery> source = <RankedGallery>[
        _ranked(10, 5, 900),
        _ranked(20, 80, 100),
        _ranked(30, 80, 700),
      ];
      final List<RankedGallery> byFavorite = sortRankedByMetric(source, StatsRankMetric.favoriteCount);
      expect(byFavorite.map((e) => e.gallery.gid).toList(), <int>[30, 20, 10]);
      expect(byFavorite.map((e) => e.rank).toList(), <int>[1, 2, 3]);

      final List<RankedGallery> byRating = sortRankedByMetric(source, StatsRankMetric.ratingCount);
      expect(byRating.map((e) => e.gallery.gid).toList(), <int>[10, 30, 20]);
      expect(byRating.map((e) => e.rank).toList(), <int>[1, 2, 3]);
    });
  });

  group('StatsSearchListStore seen gids and legacy key migration', () {
    late Directory tempDir;
    late _TestStatsSearchListStore store;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('stats_rank_store_test_');
      store = _TestStatsSearchListStore(p.join(tempDir.path, 'stats_search_lists.json'));
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('persists seen gids (including filtered-out gids) across reload', () async {
      final String key = statsRankListCacheKey(config: SearchConfig()..keyword = 'big');
      await store.write(key, <Gallery>[_g(1), _g(2)], seenGids: <int>{1, 2, 3});
      final CachedStatsSearchList? hit = store.read(key);
      expect(hit, isNotNull);
      expect(hit!.books.map((e) => e.gid).toList(), <int>[1, 2]);
      expect(hit.seenGids, <int>{1, 2, 3});

      // 落盘 JSON 同时保存列表与 seen（含被过滤掉的 3）。
      final Map<String, dynamic> persisted =
          jsonDecode(File(store.filePath).readAsStringSync()) as Map<String, dynamic>;
      final Map<String, dynamic> saved = persisted[key] as Map<String, dynamic>;
      expect((saved['books'] as List).map((e) => (e as Map)['gid']).toList(), <int>[1, 2]);
      expect((saved['seen'] as List).toSet(), <int>{1, 2, 3});
    });

    test('legacy key with timestamp after/before is migrated on next write', () async {
      final String legacyKey = jsonEncode(<String, dynamic>{
        'q': 'big',
        'lang': null,
        'sfl': false,
        'sfu': false,
        'sft': false,
        'after': '2026-11-21T05:21:43.038952',
        'before': null,
        'seek': null,
      });
      final String newKey = statsRankListCacheKey(
        config: SearchConfig()..keyword = 'big',
        timePresetKey: 'last30Days',
        publishedAfter: DateTime(2026, 11, 21, 9, 30),
      );
      await store.write(legacyKey, <Gallery>[_g(7)], seenGids: <int>{7, 8});

      // 精确键优先；没有旧版时间窗匹配时不允许乱套。
      expect(store.read(newKey), isNull);
      expect(store.read(newKey, allowLegacyWindow: false), isNull);

      final CachedStatsSearchList? migrated = store.read(newKey, allowLegacyWindow: true);
      expect(migrated, isNotNull);
      expect(migrated!.key, legacyKey);
      expect(migrated.books.single.gid, 7);
      expect(migrated.seenGids, <int>{7, 8});

      await store.write(newKey, <Gallery>[_g(7)], seenGids: migrated.seenGids);
      expect(store.read(legacyKey), isNull);
      expect(store.read(newKey), isNotNull);

      // 落盘内容也只保留新键。
      final Map<String, dynamic> persisted =
          jsonDecode(File(store.filePath).readAsStringSync()) as Map<String, dynamic>;
      expect(persisted.keys.toList(), <String>[newKey]);
      expect((persisted[newKey]['seen'] as List).toSet(), <int>{7, 8});
    });
  });
}