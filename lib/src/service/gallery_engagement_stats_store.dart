import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/model/gallery_engagement_stats.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:path/path.dart' as p;

/// Persistent favoriteCount / ratingCount by gid. Shared by every page.
GalleryEngagementStatsStore galleryEngagementStatsStore = GalleryEngagementStatsStore();

class GalleryEngagementStatsStore with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String fileName = 'gallery_engagement_stats.json';

  final Map<int, GalleryEngagementStats> _byGid = {};

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService, log];

  String get filePath => p.join(pathService.getVisibleDir().path, fileName);

  @override
  Future<void> doInitBean() async {
    await _load();
  }

  @override
  Future<void> doAfterBeanReady() async {}

  GalleryEngagementStats? get(int gid) => _byGid[gid];

  Future<void> put(int gid, GalleryEngagementStats stats) async {
    GalleryEngagementStats? old = _byGid[gid];
    if (old != null && old.favoriteCount == stats.favoriteCount && old.ratingCount == stats.ratingCount) {
      return;
    }
    _byGid[gid] = stats;
    await _persist();
  }

  Future<void> putFromCounts({
    required int gid,
    required int favoriteCount,
    required int ratingCount,
  }) {
    return put(gid, GalleryEngagementStats(favoriteCount: favoriteCount, ratingCount: ratingCount));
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
      raw.forEach((key, value) {
        final int? gid = int.tryParse(key.toString());
        if (gid == null || value is! Map) {
          return;
        }
        final int favoriteCount = (value['favoriteCount'] as num?)?.toInt() ?? 0;
        final int ratingCount = (value['ratingCount'] as num?)?.toInt() ?? 0;
        _byGid[gid] = GalleryEngagementStats(favoriteCount: favoriteCount, ratingCount: ratingCount);
      });
      log.info('Engagement stats store loaded: count=${_byGid.length}');
    } catch (e, s) {
      log.error('Failed to load engagement stats store', e, s);
    }
  }

  Future<void> _persist() async {
    try {
      final File file = File(filePath);
      if (!file.existsSync()) {
        file.createSync(recursive: true);
      }
      final Map<String, dynamic> out = {};
      _byGid.forEach((gid, stats) {
        out[gid.toString()] = {
          'favoriteCount': stats.favoriteCount,
          'ratingCount': stats.ratingCount,
          'at': DateTime.now().toIso8601String(),
        };
      });
      await file.writeAsString(jsonEncode(out), flush: true);
    } catch (e, s) {
      log.error('Failed to persist engagement stats store', e, s);
    }
  }
}
