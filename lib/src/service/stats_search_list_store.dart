import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:path/path.dart' as p;

/// 按「查询串」缓存搜索结果的画廊列表（含封面/标题等格子需要的字段）。
///
/// 次数缓存（`gallery_engagement_stats.json`）只记住「这本书收藏/评分多少」，
/// 记不住「这次搜索包含哪些书」——那一半以前每次都要重新翻站点的分页。
/// 这里补上另一半：同一个查询第二次搜索时，先把手上的列表整块铺出来，
/// 再去站点只补新出现的书（站点返回过的全部原始 gid 也记下来，整页都认识就停）。
StatsSearchListStore statsSearchListStore = StatsSearchListStore();

class CachedStatsSearchList {
  CachedStatsSearchList({
    required this.key,
    required this.books,
    required this.seenGids,
    required this.savedAt,
  });

  /// 实际命中的存储键（旧格式键被命中时可能不等于查询键）。
  final String key;

  /// 上次通过本地过滤、进入排行列表的书（按站点搜索顺序）。
  final List<Gallery> books;

  /// 上次翻列表页时站点返回过的全部原始 gid（含被本地规则过滤掉、未进入 [books] 的）。
  final Set<int> seenGids;

  final DateTime savedAt;
}

class StatsSearchListStore with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String fileName = 'stats_search_lists.json';

  /// 最多留 8 个查询串，超了按最后使用时间淘汰。
  static const int maxQueries = 8;

  /// 单个查询串最多留 2 万本，防止一个巨量查询把磁盘写爆。
  static const int maxBooksPerQuery = 20000;

  final Map<String, _CachedGalleryList> _byKey = {};

  /// 新键 -> 被它接管的旧版时间窗键（旧键把具体时刻塞进 after/before，相对时间预设永远对不上）。
  final Map<String, String> _legacyAliases = {};

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService, log];

  String get filePath => p.join(pathService.getVisibleDir().path, fileName);

  @override
  Future<void> doInitBean() async {
    await _load();
  }

  @override
  Future<void> doAfterBeanReady() async {}

  /// 读回这个查询串上次留下的列表与认识的全部 gid；没有则 null。
  ///
  /// [allowLegacyWindow] 为 true 时（无时间窗 / 相对时间预设），精确键 miss 会按
  /// 同查询条件匹配旧格式时间窗键，取最新一条，下次写回时把旧键清掉完成迁移。
  CachedStatsSearchList? read(String key, {bool allowLegacyWindow = false}) {
    final _CachedGalleryList? entry = _byKey[key];
    if (entry != null && entry.books.isNotEmpty) {
      entry.touchedAt = DateTime.now();
      return CachedStatsSearchList(
        key: key,
        books: List<Gallery>.of(entry.books),
        seenGids: Set<int>.of(entry.seenGids),
        savedAt: entry.savedAt,
      );
    }
    if (!allowLegacyWindow) {
      return null;
    }
    final ({String key, _CachedGalleryList entry})? legacy = _findLegacyWindowEntry(key);
    if (legacy == null) {
      return null;
    }
    _legacyAliases[key] = legacy.key;
    legacy.entry.touchedAt = DateTime.now();
    return CachedStatsSearchList(
      key: legacy.key,
      books: List<Gallery>.of(legacy.entry.books),
      seenGids: Set<int>.of(legacy.entry.seenGids),
      savedAt: legacy.entry.savedAt,
    );
  }

  DateTime? cachedAt(String key) => _byKey[key]?.savedAt;

  Future<void> write(String key, List<Gallery> books, {Iterable<int>? seenGids}) async {
    if (books.isEmpty) {
      return;
    }
    final List<Gallery> capped = books.length > maxBooksPerQuery ? books.sublist(0, maxBooksPerQuery) : books;
    final Set<int> seen = <int>{
      ...?seenGids,
      for (final Gallery gallery in books) gallery.gid,
    };
    final String? legacyKey = _legacyAliases.remove(key);
    if (legacyKey != null && legacyKey != key) {
      _byKey.remove(legacyKey);
    }
    _byKey[key] = _CachedGalleryList(
      books: capped,
      seenGids: seen,
      savedAt: DateTime.now(),
      touchedAt: DateTime.now(),
    );
    _evictIfNeeded();
    await _persist();
  }

  ({String key, _CachedGalleryList entry})? _findLegacyWindowEntry(String newKey) {
    final dynamic targetRaw;
    try {
      targetRaw = jsonDecode(newKey);
    } catch (_) {
      return null;
    }
    if (targetRaw is! Map) {
      return null;
    }
    final String window = targetRaw['window']?.toString() ?? '';
    final bool wantsPresetOrAll = window == 'all' || window.startsWith('preset:');
    if (!wantsPresetOrAll) {
      return null;
    }
    String? bestKey;
    _CachedGalleryList? best;
    _byKey.forEach((String key, _CachedGalleryList entry) {
      if (entry.books.isEmpty) {
        return;
      }
      final dynamic raw;
      try {
        raw = jsonDecode(key);
      } catch (_) {
        return;
      }
      if (raw is! Map || raw.containsKey('window')) {
        return;
      }
      if (raw['q'] != targetRaw['q'] ||
          raw['lang'] != targetRaw['lang'] ||
          raw['sfl'] != targetRaw['sfl'] ||
          raw['sfu'] != targetRaw['sfu'] ||
          raw['sft'] != targetRaw['sft'] ||
          raw['seek'] != targetRaw['seek']) {
        return;
      }
      final bool legacyHasRange = raw['after'] != null || raw['before'] != null;
      if (window == 'all' ? legacyHasRange : !legacyHasRange) {
        return;
      }
      if (best == null || entry.savedAt.isAfter(best!.savedAt)) {
        best = entry;
        bestKey = key;
      }
    });
    if (best == null || bestKey == null) {
      return null;
    }
    return (key: bestKey!, entry: best!);
  }

  void _evictIfNeeded() {
    if (_byKey.length <= maxQueries) {
      return;
    }
    final List<String> keys = _byKey.keys.toList()
      ..sort((String a, String b) {
        final DateTime ta = _byKey[a]!.touchedAt;
        final DateTime tb = _byKey[b]!.touchedAt;
        return ta.compareTo(tb);
      });
    while (_byKey.length > maxQueries) {
      final String removed = keys.removeAt(0);
      _byKey.remove(removed);
      _legacyAliases.removeWhere((_, String legacyKey) => legacyKey == removed);
    }
  }

  Future<void> _load() async {
    try {
      final File file = File(filePath);
      if (!file.existsSync()) {
        return;
      }
      final dynamic raw = jsonDecode(await file.readAsString());
      if (raw is! Map) {
        return;
      }
      raw.forEach((dynamic key, dynamic value) {
        if (value is! Map || value['books'] is! List) {
          return;
        }
        final List<Gallery> books = <Gallery>[];
        for (final dynamic item in value['books'] as List) {
          if (item is Map<String, dynamic>) {
            try {
              books.add(Gallery.fromJson(item));
            } catch (_) {
              // 单本损坏就跳过，不连累整个查询串。
            }
          }
        }
        final Set<int> seenGids = <int>{};
        final dynamic seenRaw = value['seen'];
        if (seenRaw is List) {
          for (final dynamic gid in seenRaw) {
            final int? parsed = gid is int ? gid : int.tryParse(gid?.toString() ?? '');
            if (parsed != null) {
              seenGids.add(parsed);
            }
          }
        }
        for (final Gallery gallery in books) {
          seenGids.add(gallery.gid);
        }
        final DateTime savedAt = DateTime.tryParse(value['at']?.toString() ?? '') ?? DateTime.now();
        _byKey[key.toString()] = _CachedGalleryList(
          books: books,
          seenGids: seenGids,
          savedAt: savedAt,
          touchedAt: savedAt,
        );
      });
      log.info('Stats search list store loaded: queries=${_byKey.length}');
    } catch (e, s) {
      log.error('Failed to load stats search list store', e, s);
    }
  }

  Future<void> _persist() async {
    try {
      final File file = File(filePath);
      if (!file.existsSync()) {
        file.createSync(recursive: true);
      }
      final Map<String, dynamic> out = <String, dynamic>{};
      _byKey.forEach((String key, _CachedGalleryList entry) {
        out[key] = <String, dynamic>{
          'at': entry.savedAt.toIso8601String(),
          'books': entry.books.map((Gallery g) => g.toJson()).toList(),
          'seen': entry.seenGids.toList(),
        };
      });
      await file.writeAsString(jsonEncode(out), flush: true);
    } catch (e, s) {
      log.error('Failed to persist stats search list store', e, s);
    }
  }
}

class _CachedGalleryList {
  _CachedGalleryList({
    required this.books,
    required this.seenGids,
    required this.savedAt,
    required this.touchedAt,
  });

  final List<Gallery> books;
  final Set<int> seenGids;
  final DateTime savedAt;
  DateTime touchedAt;
}