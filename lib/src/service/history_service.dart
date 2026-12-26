import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/service/gallery_title_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/utils/reading_history_util.dart';
import 'jh_service.dart';
import 'log.dart';

HistoryService historyService = HistoryService();

class HistoryService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String historyUpdateId = 'historyUpdateId';

  static const int pageSize = 100;

  /// Same gallery's reading time is flushed at most once per this interval.
  static const Duration readingTouchInterval = Duration(seconds: 15);

  /// Bumped whenever the persisted history order/rows may have changed.
  /// HistoryPageLogic listens to this and keeps its permanent list in sync.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// Gid of the last change, or -1 when multiple rows changed (bulk operation).
  int lastChangedGid = -1;

  final Map<int, DateTime> _lastReadingTouchAt = <int, DateTime>{};

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {
    unawaited(_reconcileReadTimesFromReadProgress());
  }

  void _notifyChanged(int gid) {
    lastChangedGid = gid;
    revision.value++;
  }

  Future<int> getPageCount() async {
    int totalCount = await GalleryHistoryDao.selectTotalCount();
    return totalCount == 0 ? 0 : (totalCount - 1) ~/ pageSize + 1;
  }

  Future<List<GalleryHistoryModel>> getByPageIndex(int pageIndex) async {
    List<GalleryHistoryV2Data> historys = await GalleryHistoryDao.selectByPageIndex(pageIndex, pageSize);
    return historys.map<GalleryHistoryModel>((h) => GalleryHistoryModel.fromJson(jsonDecode(h.jsonBody))).toList();
  }

  Future<List<GalleryHistoryV2Data>> getLatest10000RawHistory() async {
    return appDb.managers.galleryHistoryV2.orderBy((o) => o.lastReadTime.desc() & o.gid.desc()).limit(10000).get();
  }

  Future<void> record(GalleryHistoryModel gallery) async {
    log.trace('Record history: ${gallery.galleryUrl.gid}');

    try {
      await GalleryHistoryDao.replaceHistory(
        GalleryHistoryV2Data(
          gid: gallery.galleryUrl.gid,
          jsonBody: jsonEncode(gallery),
          lastReadTime: DateTime.now().toString(),
        ),
      );
      _notifyChanged(gallery.galleryUrl.gid);
    } on Exception catch (e) {
      log.error('Record history failed!', e);
    }
  }

  /// Record / refresh history when a gallery is actually opened in the reader.
  ///
  /// The details page is the only place that used to write history, so galleries
  /// read straight from the downloads/archive lists (or re-read later without
  /// reopening their details page) never entered history or kept a stale
  /// `lastReadTime`. This keeps the existing rich history entry when present and
  /// only advances its read time; otherwise it builds a new entry from local
  /// downloaded/archive metadata so the gallery shows up in history right away.
  Future<void> recordReading({
    required int gid,
    String? galleryUrl,
    String? title,
    int? pageCount,
    String? token,
    bool force = false,
  }) async {
    if (gid <= 0) {
      return;
    }

    final DateTime now = DateTime.now();
    final DateTime? lastTouch = _lastReadingTouchAt[gid];
    if (!force && lastTouch != null && now.difference(lastTouch) < readingTouchInterval) {
      return;
    }
    _lastReadingTouchAt[gid] = now;

    try {
      final GalleryHistoryV2Data? existing = await GalleryHistoryDao.selectByGid(gid);
      final String nowString = now.toString();
      if (existing != null) {
        if (nowString.compareTo(existing.lastReadTime) > 0) {
          await GalleryHistoryDao.updateLastReadTime(gid, nowString);
          _notifyChanged(gid);
        }
        return;
      }

      final GalleryHistoryModel? model = await _buildReadingHistoryModel(
        gid: gid,
        galleryUrl: galleryUrl,
        title: title,
        pageCount: pageCount,
        token: token,
      );
      if (model == null) {
        return;
      }

      await GalleryHistoryDao.replaceHistory(
        GalleryHistoryV2Data(
          gid: gid,
          jsonBody: jsonEncode(model),
          lastReadTime: nowString,
        ),
      );
      log.info('Record reading history from reader: $gid');
      _notifyChanged(gid);
    } catch (e, s) {
      log.error('Record reading history failed! gid=$gid', e, s);
    }
  }

  Future<GalleryHistoryModel?> _buildReadingHistoryModel({
    required int gid,
    String? galleryUrl,
    String? title,
    int? pageCount,
    String? token,
  }) async {
    GalleryDownloadedData? downloaded;
    ArchiveDownloadedData? archive;
    try {
      downloaded = await (appDb.select(appDb.galleryDownloaded)..where((t) => t.gid.equals(gid))).getSingleOrNull();
    } catch (e) {
      log.warning('Read downloaded metadata for history failed! gid=$gid', e);
    }
    if (downloaded == null) {
      try {
        archive = await (appDb.select(appDb.archiveDownloaded)..where((t) => t.gid.equals(gid))).getSingleOrNull();
      } catch (e) {
        log.warning('Read archive metadata for history failed! gid=$gid', e);
      }
    }

    final String? rawTitle = title ?? downloaded?.title ?? archive?.title;
    final String displayTitle = galleryTitleService.display(gid, rawTitle ?? '');

    return buildReadingHistoryModel(
      gid: gid,
      galleryUrlCandidates: <String?>[galleryUrl, downloaded?.galleryUrl, archive?.galleryUrl],
      token: token ?? downloaded?.token ?? archive?.token,
      title: displayTitle,
      coverUrl: galleryTitleService.coverOf(gid) ?? archive?.coverUrl,
      category: downloaded?.category ?? archive?.category,
      pageCount: pageCount ?? downloaded?.pageCount ?? archive?.pageCount,
      uploader: downloaded?.uploader ?? archive?.uploader,
      publishTime: downloaded?.publishTime ?? archive?.publishTime,
      tagString: downloaded?.tags ?? archive?.tags,
    );
  }

  /// One-time repair for history written before reading itself was recorded:
  /// `readIndexRecord.utime` is the real last-read time. Advance existing
  /// history rows to it, and backfill galleries that were read but never entered
  /// history (only when local download/archive metadata can provide a gallery URL).
  Future<void> _reconcileReadTimesFromReadProgress() async {
    try {
      final String? done = await localConfigService.read(configKey: ConfigEnum.readingHistoryReconciled);
      if (done == '1') {
        return;
      }

      /// Cover / title caches load asynchronously during startup; give them a
      /// short chance so backfilled history rows can carry their covers.
      for (int i = 0; i < 30 && !galleryTitleService.loaded; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }

      final List<LocalConfigData> readProgressRows = await (appDb.select(appDb.localConfig)
            ..where((t) => t.configKey.equals(ConfigEnum.readIndexRecord.key)))
          .get();

      int updated = 0;
      int inserted = 0;
      for (final LocalConfigData row in readProgressRows) {
        final int? gid = int.tryParse(row.subConfigKey);
        if (gid == null || gid <= 0) {
          continue;
        }
        final DateTime? readAt = DateTime.tryParse(row.utime);
        if (readAt == null) {
          continue;
        }
        final String readAtString = readAt.toString();

        final GalleryHistoryV2Data? existing = await GalleryHistoryDao.selectByGid(gid);
        if (existing != null) {
          if (readAtString.compareTo(existing.lastReadTime) > 0) {
            await GalleryHistoryDao.updateLastReadTime(gid, readAtString);
            updated++;
          }
          continue;
        }

        final GalleryHistoryModel? model = await _buildReadingHistoryModel(gid: gid);
        if (model == null) {
          continue;
        }
        await GalleryHistoryDao.replaceHistory(
          GalleryHistoryV2Data(
            gid: gid,
            jsonBody: jsonEncode(model),
            lastReadTime: readAtString,
          ),
        );
        inserted++;
      }

      await localConfigService.write(configKey: ConfigEnum.readingHistoryReconciled, value: '1');

      if (updated > 0 || inserted > 0) {
        log.info('Reconcile history read times from read progress: updated=$updated, inserted=$inserted');
        _notifyChanged(-1);
      }
    } catch (e, s) {
      log.error('Reconcile history read times from read progress failed!', e, s);
    }
  }

  Future<void> batchRecord(List<GalleryHistoryV2Data> galleries) async {
    log.trace('Batch record history, size: ${galleries.length}');

    try {
      for (List<GalleryHistoryV2Data> partition in galleries.partition(2000)) {
        await GalleryHistoryDao.batchReplaceHistory(partition);
        await Future.delayed(const Duration(milliseconds: 200));
      }
      if (galleries.isNotEmpty) {
        _notifyChanged(-1);
      }
    } on Exception catch (e) {
      log.error('Record history failed!', e);
    }
  }

  Future<bool> delete(int gid) async {
    log.info('Delete history: $gid');

    final bool deleted = await GalleryHistoryDao.deleteHistory(gid) > 0;
    if (deleted) {
      _notifyChanged(gid);
    }
    return deleted;
  }

  Future<bool> deleteAll() async {
    log.info('Delete all historys');
    final bool deleted = await GalleryHistoryDao.deleteAllHistory() > 0;
    if (deleted) {
      _notifyChanged(-1);
    }
    return deleted;
  }
}