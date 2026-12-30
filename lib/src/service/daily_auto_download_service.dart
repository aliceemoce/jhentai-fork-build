import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/daily_auto_download_run_source.dart';
import 'package:jhentai/src/model/daily_auto_download_profile.dart';
import 'package:jhentai/src/model/daily_auto_download_result.dart';
import 'package:jhentai/src/model/daily_auto_download_search_filters.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/recent_auto_download_cleanup_service.dart';
import 'package:jhentai/src/service/windows_daily_auto_download_task_sync.dart';
import 'package:jhentai/src/setting/daily_auto_download_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/equivalent_artist_util.dart';
import 'package:jhentai/src/utils/single_parody_filter_util.dart';
import 'package:intl/intl.dart';
import 'package:retry/retry.dart';

import 'jh_service.dart';
import 'log.dart';
import 'path_service.dart';

DailyAutoDownloadService dailyAutoDownloadService = DailyAutoDownloadService();

class DailyAutoDownloadService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  Timer? _scheduleTimer;
  bool _running = false;
  bool _cancelRequested = false;
  int _blockedByRulesDuringSearch = 0;

  /// Request cancel of the current daily / tag-bulk run (best-effort between pages).
  void requestCancel() {
    _cancelRequested = true;
  }

  @override
  List<JHLifeCircleBean> get initDependencies => [
        pathService,
        log,
        dailyAutoDownloadSetting,
        galleryDownloadService,
        localBlockRuleService,
        userSetting,
        downloadSetting,
      ];

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {
    _scheduleTimer?.cancel();
    if (GetPlatform.isWindows) {
      final String? err = dailyAutoDownloadSetting.enabled.value
          ? await WindowsDailyAutoDownloadTaskSync.syncScheduleTime(
              dailyAutoDownloadSetting.scheduleTimeLocal.value,
            )
          : await WindowsDailyAutoDownloadTaskSync.removeScheduleTime();
      if (err != null) {
        log.warning('Startup Windows daily task sync failed: $err');
      }
    }
    if (!dailyAutoDownloadSetting.enabled.value) {
      return;
    }
    _scheduleTimer = Timer.periodic(const Duration(minutes: 1), (_) => _maybeRunInAppSchedule());
  }

  Future<void> _maybeRunInAppSchedule() async {
    if (_running || !dailyAutoDownloadSetting.enabled.value) {
      return;
    }
    if (!userSetting.hasLoggedIn()) {
      return;
    }
    final parts = dailyAutoDownloadSetting.scheduleTimeLocal.value.split(':');
    if (parts.length != 2) {
      return;
    }
    final now = DateTime.now();
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) {
      return;
    }
    if (now.hour != hour || now.minute != minute) {
      return;
    }
    final schedulerDayLocal = _formatLocalDate(DateTime.now());
    if (dailyAutoDownloadSetting.lastInAppSchedulerRunDateLocal.value == schedulerDayLocal) {
      return;
    }
    // In-app schedule must not wait for the whole download queue; that freezes/whites out the UI.
    await runDailyAutoDownload(
      runSource: DailyAutoDownloadRunSource.inApp,
      waitForDownloads: false,
    );
  }

  DateTime _defaultTargetLocalDay() {
    final today = DateTime.now();
    return DateTime(today.year, today.month, today.day).subtract(const Duration(days: 1));
  }

  Future<List<DailyAutoDownloadResult>> runDailyAutoDownloadBackfill({required int days}) async {
    final results = <DailyAutoDownloadResult>[];
    var totalNew = 0;
    var totalUpdate = 0;
    var totalSearched = 0;

    for (var offset = days; offset >= 1; offset--) {
      final today = DateTime.now();
      final day = DateTime(today.year, today.month, today.day).subtract(Duration(days: offset));
      log.info('Daily auto download backfill day ${_formatLocalDate(day)} ($offset days ago)');
      final result = await runDailyAutoDownload(
        force: true,
        targetLocalDay: day,
        runSource: DailyAutoDownloadRunSource.backfill,
        persistLastRun: false,
        waitForDownloads: false,
      );
      results.add(result);
      totalNew += result.queuedNewCount;
      totalUpdate += result.queuedUpdateCount;
      totalSearched += result.searchedCount;
    }

    log.info(
      'Daily auto download backfill finished: days=$days searched=$totalSearched new=$totalNew update=$totalUpdate',
    );
    return results;
  }

  Future<DailyAutoDownloadResult> runDailyAutoDownload({
    bool force = false,
    DateTime? targetLocalDay,
    DailyAutoDownloadRunSource runSource = DailyAutoDownloadRunSource.manual,
    bool persistLastRun = true,
    bool? waitForDownloads,
  }) async {
    if (_running) {
      return DailyAutoDownloadResult(
        success: false,
        runDateUtc: _formatUtcDate(DateTime.now().toUtc()),
        errors: ['dailyAutoDownloadAlreadyRunning'],
      );
    }

    if (!userSetting.hasLoggedIn()) {
      return DailyAutoDownloadResult(
        success: false,
        runDateUtc: _formatUtcDate(DateTime.now().toUtc()),
        errors: ['needLoginToOperate'],
      );
    }

    final localDay = targetLocalDay ?? _defaultTargetLocalDay();
    final runDateLocal = _formatLocalDate(localDay);
    final schedulerDayLocal = _formatLocalDate(DateTime.now());

    if (!force) {
      if (runSource == DailyAutoDownloadRunSource.inApp &&
          dailyAutoDownloadSetting.lastInAppSchedulerRunDateLocal.value == schedulerDayLocal) {
        log.info('Daily auto download skipped: in-app scheduler already ran on $schedulerDayLocal');
        return DailyAutoDownloadResult(
          success: true,
          runDateUtc: runDateLocal,
          errors: ['dailyAutoDownloadAlreadyRanToday'],
        );
      }
      if (runSource == DailyAutoDownloadRunSource.scheduled &&
          dailyAutoDownloadSetting.lastScheduledRunDateLocal.value == schedulerDayLocal) {
        log.info('Daily auto download skipped: scheduled task already ran on $schedulerDayLocal');
        return DailyAutoDownloadResult(
          success: true,
          runDateUtc: runDateLocal,
          errors: ['dailyAutoDownloadAlreadyRanToday'],
        );
      }
    }

    _running = true;
    _cancelRequested = false;
    _blockedByRulesDuringSearch = 0;
    log.info('Daily auto download started for local day $runDateLocal');

    final errors = <String>[];
    final queuedGids = <int>[];
    var searchedCount = 0;
    var queuedNewCount = 0;
    var queuedUpdateCount = 0;
    var skippedCount = 0;
    var blockedCount = 0;

    try {
      for (final profile in dailyAutoDownloadSetting.profiles) {
        if (_cancelRequested) {
          errors.add('cancelled');
          break;
        }
        final config = _buildSearchConfig(profile);
        log.info('Daily auto download profile "${profile.name}": ${config.computeFullKeywords()}');

        List<Gallery> galleries;
        try {
          galleries = await _searchAllPages(config, localDay, profile: profile);
        } catch (e, stack) {
          log.error('Daily auto download search failed for ${profile.name}', e, stack);
          errors.add('${profile.name}: $e');
          continue;
        }

        searchedCount += galleries.length;
        final filters = profile.filters;

        for (final gallery in galleries) {
          if (_cancelRequested) {
            errors.add('cancelled');
            break;
          }
          if (gallery.blockedByLocalRules) {
            blockedCount++;
            continue;
          }

          if (!filters.isCategoryAllowed(gallery.category)) {
            skippedCount++;
            continue;
          }

          if (!filters.isWithinPageRange(gallery.pageCount)) {
            skippedCount++;
            continue;
          }

          final existing = galleryDownloadService.galleries.singleWhereOrNull((g) => g.gid == gallery.gid);
          if (existing == null) {
            final queued = await _queueNewDownload(gallery);
            if (queued) {
              queuedNewCount++;
              queuedGids.add(gallery.gid);
            } else {
              skippedCount++;
            }
            continue;
          }

          if (!dailyAutoDownloadSetting.checkUpdatesForExisting.value) {
            skippedCount++;
            continue;
          }

          final progress = galleryDownloadService.galleryDownloadInfos[gallery.gid]?.downloadProgress;
          if (progress?.downloadStatus != DownloadStatus.downloaded) {
            skippedCount++;
            continue;
          }

          final updated = await _tryQueueUpdate(existing);
          if (updated) {
            queuedUpdateCount++;
            queuedGids.add(gallery.gid);
          } else {
            skippedCount++;
          }
        }
        if (_cancelRequested) {
          break;
        }
      }
    } finally {
      _running = false;
      _cancelRequested = false;
    }

    blockedCount += _blockedByRulesDuringSearch;

    final result = DailyAutoDownloadResult(
      success: errors.isEmpty,
      runDateUtc: runDateLocal,
      searchedCount: searchedCount,
      queuedNewCount: queuedNewCount,
      queuedUpdateCount: queuedUpdateCount,
      skippedCount: skippedCount,
      blockedCount: blockedCount,
      errors: errors,
      queuedGids: queuedGids,
    );

    if (persistLastRun) {
      await dailyAutoDownloadSetting.saveLastRun(
        contentDateLocal: runDateLocal,
        summary: jsonEncode(result.toJson()),
        runSource: runSource,
        schedulerDayLocal: schedulerDayLocal,
      );
    }
    await _writeRunLog(result);

    log.info(
      'Daily auto download finished: targetDay=$runDateLocal searched=$searchedCount new=$queuedNewCount update=$queuedUpdateCount skipped=$skippedCount blocked=$blockedCount',
    );

    final shouldWait = waitForDownloads ?? dailyAutoDownloadSetting.waitForDownloadsComplete.value;
    if (shouldWait && queuedGids.isNotEmpty) {
      await waitForActiveDownloads();
    }

    return result;
  }

  /// One-shot: search all galleries matching [keyword] (no publish-day filter) and enqueue new downloads.
  /// Uses [filters] or the daily-auto-download default search filters. Does not add to the daily profile list.
  Future<DailyAutoDownloadResult> downloadAllMatchingKeyword({
    required String keyword,
    required String displayName,
    DailyAutoDownloadSearchFilters? filters,
  }) async {
    if (_running) {
      return DailyAutoDownloadResult(
        success: false,
        runDateUtc: _formatUtcDate(DateTime.now().toUtc()),
        errors: ['dailyAutoDownloadAlreadyRunning'],
      );
    }

    if (!userSetting.hasLoggedIn()) {
      return DailyAutoDownloadResult(
        success: false,
        runDateUtc: _formatUtcDate(DateTime.now().toUtc()),
        errors: ['needLoginToOperate'],
      );
    }

    final trimmed = keyword.trim();
    if (trimmed.isEmpty) {
      return DailyAutoDownloadResult(
        success: false,
        runDateUtc: _formatUtcDate(DateTime.now().toUtc()),
        errors: ['dailyAutoDownloadKeywordRequired'],
      );
    }

    final effectiveFilters = (filters ?? dailyAutoDownloadSetting.getDefaultFilters()).copy();
    final profile = DailyAutoDownloadProfile(
      name: displayName,
      keyword: trimmed,
      filters: effectiveFilters,
    );

    _running = true;
    _cancelRequested = false;
    _blockedByRulesDuringSearch = 0;
    log.info('Tag bulk download started: $trimmed');

    final errors = <String>[];
    final queuedGids = <int>[];
    var searchedCount = 0;
    var queuedNewCount = 0;
    var skippedCount = 0;
    var blockedCount = 0;

    try {
      final config = _buildSearchConfig(profile);
      List<Gallery> galleries;
      try {
        galleries = await _searchAllPagesNoDateFilter(config, filters: effectiveFilters);
      } catch (e, stack) {
        log.error('Tag bulk download search failed for $trimmed', e, stack);
        errors.add('$displayName: $e');
        galleries = const [];
      }

      searchedCount = galleries.length;

      for (final gallery in galleries) {
        if (_cancelRequested) {
          errors.add('cancelled');
          break;
        }

        if (gallery.blockedByLocalRules) {
          blockedCount++;
          continue;
        }

        if (!effectiveFilters.isCategoryAllowed(gallery.category)) {
          skippedCount++;
          continue;
        }

        if (!effectiveFilters.isWithinPageRange(gallery.pageCount)) {
          skippedCount++;
          continue;
        }

        if (galleryDownloadService.containGallery(gallery.gid)) {
          skippedCount++;
          continue;
        }

        final queued = await _queueNewDownload(gallery);
        if (queued) {
          queuedNewCount++;
          queuedGids.add(gallery.gid);
        } else {
          skippedCount++;
        }
      }
    } finally {
      _running = false;
      _cancelRequested = false;
    }

    blockedCount += _blockedByRulesDuringSearch;

    final result = DailyAutoDownloadResult(
      success: errors.isEmpty || (errors.length == 1 && errors.first == 'cancelled'),
      runDateUtc: _formatLocalDate(DateTime.now()),
      searchedCount: searchedCount,
      queuedNewCount: queuedNewCount,
      queuedUpdateCount: 0,
      skippedCount: skippedCount,
      blockedCount: blockedCount,
      errors: errors,
      queuedGids: queuedGids,
    );

    log.info(
      'Tag bulk download finished: keyword=$trimmed searched=$searchedCount new=$queuedNewCount skipped=$skippedCount blocked=$blockedCount cancelled=${errors.contains('cancelled')}',
    );
    return result;
  }

  Future<void> waitForActiveDownloads({Duration timeout = const Duration(hours: 12)}) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final active = galleryDownloadService.galleries.any((g) {
        final status = galleryDownloadService.galleryDownloadInfos[g.gid]?.downloadProgress.downloadStatus;
        return status == DownloadStatus.downloading || status == DownloadStatus.paused;
      });
      if (!active) {
        return;
      }
      await Future.delayed(const Duration(seconds: 5));
    }
    log.warning('Daily auto download waitForActiveDownloads timed out');
  }

  SearchConfig _buildSearchConfig(DailyAutoDownloadProfile profile) {
    final keyword = profile.keyword?.trim().isNotEmpty == true
        ? profile.keyword!.trim()
        : profile.tags.map((t) => '${t.namespace}:"${t.key}\$"').join(' ');
    final f = profile.filters;

    return SearchConfig(
      includeDoujinshi: f.includeDoujinshi,
      includeManga: f.includeManga,
      includeArtistCG: f.includeArtistCG,
      includeGameCg: f.includeGameCg,
      includeWestern: f.includeWestern,
      includeNonH: f.includeNonH,
      includeImageSet: f.includeImageSet,
      includeCosplay: f.includeCosplay,
      includeAsianPorn: f.includeAsianPorn,
      includeMisc: f.includeMisc,
      keyword: keyword,
      tags: f.tags?.map((t) => TagData(
            namespace: t.namespace,
            key: t.key,
            tagName: t.tagName,
            translatedNamespace: t.translatedNamespace,
          )).toList(),
      language: f.language,
      onlySearchExpungedGalleries: f.onlySearchExpungedGalleries,
      onlyShowGalleriesWithTorrents: f.onlyShowGalleriesWithTorrents,
      pageAtLeast: f.pageAtLeast,
      pageAtMost: f.pageAtMost,
      minimumRating: f.minimumRating,
      disableFilterForLanguage: f.disableFilterForLanguage,
      disableFilterForUploader: f.disableFilterForUploader,
      disableFilterForTags: f.disableFilterForTags,
    );
  }

  Future<List<Gallery>> _searchAllPages(
    SearchConfig config,
    DateTime targetLocalDay, {
    required DailyAutoDownloadProfile profile,
  }) async {
    final all = <Gallery>[];
    final seen = <int>{};
    String? nextGid;
    final filters = profile.filters;

    for (var page = 0; page < 200; page++) {
      if (_cancelRequested) {
        break;
      }
      final galleryPage = await ehRequest.requestGalleryPage(
        nextGid: nextGid,
        searchConfig: config,
        parser: EHSpiderParser.galleryPage2GalleryPageInfo,
      );

      final filtered = await _filterGalleries(galleryPage.galleries, filters: filters, keyword: config.keyword);
      for (final gallery in filtered) {
        if (!seen.add(gallery.gid)) {
          continue;
        }
        if (!filters.isWithinPageRange(gallery.pageCount)) {
          continue;
        }
        if (_isOnLocalDay(gallery, targetLocalDay)) {
          all.add(gallery);
        }
      }

      if (_shouldStopPaging(galleryPage.galleries, targetLocalDay)) {
        break;
      }

      if (galleryPage.nextGid == null) {
        break;
      }
      nextGid = galleryPage.nextGid;
    }

    return all;
  }

  /// Page through all search results for a keyword (no publish-day window).
  Future<List<Gallery>> _searchAllPagesNoDateFilter(
    SearchConfig config, {
    required DailyAutoDownloadSearchFilters filters,
  }) async {
    final all = <Gallery>[];
    final seen = <int>{};
    String? nextGid;

    for (var page = 0; page < 2000; page++) {
      if (_cancelRequested) {
        break;
      }
      final galleryPage = await ehRequest.requestGalleryPage(
        nextGid: nextGid,
        searchConfig: config,
        parser: EHSpiderParser.galleryPage2GalleryPageInfo,
      );

      final filtered = await _filterGalleries(galleryPage.galleries, filters: filters, keyword: config.keyword);
      for (final gallery in filtered) {
        if (!seen.add(gallery.gid)) {
          continue;
        }
        if (!filters.isWithinPageRange(gallery.pageCount)) {
          continue;
        }
        all.add(gallery);
      }

      if (galleryPage.nextGid == null) {
        break;
      }
      nextGid = galleryPage.nextGid;
    }

    return all;
  }

  Future<List<Gallery>> _filterGalleries(
    List<Gallery> galleries, {
    required DailyAutoDownloadSearchFilters filters,
    String? keyword,
  }) async {
    final filtered = await applySearchFilters(
      galleries,
      enableSingleParody: filters.onlySingleParody,
      disableFilterForLanguage: filters.disableFilterForLanguage,
      disableFilterForUploader: filters.disableFilterForUploader,
      disableFilterForTags: filters.disableFilterForTags,
    );
    final byRules = galleries.length - filtered.length;

    /// 等效作者标签（关键词 `[名字]`）按标题「框」本地过滤：站点把方括号当分隔符，
    /// 不滤掉标题不带框的命中（只靠标签/普通文字命中的画廊）。
    final bracketMatched = filterGalleriesByEquivalentArtistBracket(filtered, keyword, (Gallery gallery) => gallery.title);
    final byBracket = filtered.length - bracketMatched.length;

    final blockedHere = byRules + byBracket;
    _blockedByRulesDuringSearch += blockedHere;
    if (blockedHere > 0) {
      log.info('Daily auto download filtered $blockedHere/${galleries.length} galleries on this page (rules=$byRules bracket=$byBracket)');
    }
    return bracketMatched;
  }

  Future<bool> _queueNewDownload(Gallery gallery) async {
    if (galleryDownloadService.containGallery(gallery.gid)) {
      return false;
    }

    final group = downloadSetting.defaultGalleryGroup.value ??
        galleryDownloadService.allGroups.firstOrNull ??
        'daily-auto';

    final data = GalleryDownloadedData(
      gid: gallery.gid,
      token: gallery.token,
      title: gallery.title,
      category: gallery.category,
      pageCount: gallery.pageCount ?? 0,
      galleryUrl: gallery.galleryUrl.url,
      uploader: gallery.uploader,
      publishTime: gallery.publishTime,
      downloadStatusIndex: DownloadStatus.downloading.index,
      downloadOriginalImage: downloadSetting.downloadOriginalImageByDefault.value,
      sortOrder: 0,
      groupName: group,
      insertTime: DateTime.now().toString(),
      priority: GalleryDownloadService.defaultDownloadGalleryPriority,
      tags: tagMap2TagString(gallery.tags),
      tagRefreshTime: DateTime.now().toString(),
    );

    await galleryDownloadService.downloadGallery(
      data,
      applyBlockedTagRulesFilter: true,
    );
    await recentAutoDownloadCleanupService.recordDailyAutoQueued(gallery.gid);
    return true;
  }

  Future<bool> _tryQueueUpdate(GalleryDownloadedData existing) async {
    GalleryDetail detail;
    try {
      final detailPageInfo = await retry(
        () => ehRequest.requestDetailPage(
          galleryUrl: existing.galleryUrl,
          parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
        ),
        retryIf: (e) => e is DioException,
        maxAttempts: 3,
      );
      detail = detailPageInfo.galleryDetails;
    } catch (e, stack) {
      log.error('Daily auto download update check failed gid=${existing.gid}', e, stack);
      return false;
    }

    final newUrl = detail.newVersionGalleryUrl;
    if (newUrl == null) {
      return false;
    }

    await galleryDownloadService.updateGallery(existing, newUrl);
    await recentAutoDownloadCleanupService.recordDailyAutoQueued(existing.gid);
    final current = galleryDownloadService.galleries.firstWhereOrNull((g) => g.oldVersionGalleryUrl == existing.galleryUrl);
    if (current != null) {
      await recentAutoDownloadCleanupService.recordDailyAutoQueued(current.gid);
    }
    return true;
  }

  Future<void> _writeRunLog(DailyAutoDownloadResult result) async {
    try {
      final dir = Directory(log.logDirPath ?? p.join(pathService.getVisibleDir().path, 'logs'));
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      final file = File('${dir.path}/daily_auto_download_${result.runDateUtc}.json');
      await file.writeAsString(jsonEncode(result.toJson()));
    } catch (e, stack) {
      log.error('Failed to write daily auto download log', e, stack);
    }
  }

  bool _isOnLocalDay(Gallery gallery, DateTime targetLocalDay) {
    final publishedUtc = _parsePublishTimeUtc(gallery.publishTime);
    if (publishedUtc == null) {
      return false;
    }
    final publishedLocal = publishedUtc.toLocal();
    return publishedLocal.year == targetLocalDay.year &&
        publishedLocal.month == targetLocalDay.month &&
        publishedLocal.day == targetLocalDay.day;
  }

  bool _shouldStopPaging(List<Gallery> pageGallerys, DateTime targetLocalDay) {
    if (pageGallerys.isEmpty) {
      return false;
    }
    final dayStartLocal = DateTime(targetLocalDay.year, targetLocalDay.month, targetLocalDay.day);
    for (final gallery in pageGallerys) {
      final publishedUtc = _parsePublishTimeUtc(gallery.publishTime);
      if (publishedUtc == null) {
        continue;
      }
      if (!publishedUtc.toLocal().isBefore(dayStartLocal)) {
        return false;
      }
    }
    return true;
  }

  DateTime? _parsePublishTimeUtc(String publishTime) {
    try {
      return DateFormat('yyyy-MM-dd HH:mm', 'en_US').parseUtc(publishTime);
    } catch (_) {
      return null;
    }
  }

  String _formatLocalDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _formatUtcDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}
