import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/blocked_gallery_guard.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:path/path.dart' as p;
RecentAutoDownloadCleanupService recentAutoDownloadCleanupService = RecentAutoDownloadCleanupService();

class RecentAutoDownloadCleanupResult {
  final bool ok;
  final String cutoffIso;
  final int scannedCount;
  final int recentCount;
  final int provenAutoCount;
  final int blockedByTagCount;
  final int deletedCount;
  final List<int> deletedGids;
  final Map<String, int> skipCounts;
  final List<Map<String, dynamic>> skipped;
  final int tagRuleGroupCount;
  final List<String> hiddenTagExpressions;
  final bool loggedIn;
  final bool tagRefreshOk;
  final String? tagRefreshError;
  final String? tagRefreshMessage;
  final int onlineTagSetCount;
  final int hiddenTagCount;
  final Map<String, bool> tagSetsEnable;

  const RecentAutoDownloadCleanupResult({
    required this.ok,
    required this.cutoffIso,
    required this.scannedCount,
    required this.recentCount,
    required this.provenAutoCount,
    required this.blockedByTagCount,
    required this.deletedCount,
    required this.deletedGids,
    required this.skipCounts,
    required this.skipped,
    required this.tagRuleGroupCount,
    required this.hiddenTagExpressions,
    required this.loggedIn,
    required this.tagRefreshOk,
    this.tagRefreshError,
    this.tagRefreshMessage,
    required this.onlineTagSetCount,
    required this.hiddenTagCount,
    required this.tagSetsEnable,
  });

  Map<String, dynamic> toJson() => {
        'ok': ok,
        'cutoffIso': cutoffIso,
        'scannedCount': scannedCount,
        'recentCount': recentCount,
        'provenAutoCount': provenAutoCount,
        'blockedByTagCount': blockedByTagCount,
        'deletedCount': deletedCount,
        'deletedGids': deletedGids,
        'skipCounts': skipCounts,
        'skipped': skipped,
        'tagRuleGroupCount': tagRuleGroupCount,
        'hiddenTagExpressions': hiddenTagExpressions,
        'loggedIn': loggedIn,
        'tagRefreshOk': tagRefreshOk,
        'tagRefreshError': tagRefreshError,
        'tagRefreshMessage': tagRefreshMessage,
        'onlineTagSetCount': onlineTagSetCount,
        'hiddenTagCount': hiddenTagCount,
        'tagSetsEnable': tagSetsEnable,
      };
}

class ShortPageDownloadsPruneResult {
  const ShortPageDownloadsPruneResult({
    required this.ok,
    required this.minPageCount,
    required this.scannedCount,
    required this.matchedCount,
    required this.deletedCount,
    required this.deletedGids,
    required this.wouldDeleteGids,
    required this.dryRun,
    required this.deleteImages,
    required this.skipCounts,
    required this.skipped,
  });

  final bool ok;
  final int minPageCount;
  final int scannedCount;
  final int matchedCount;
  final int deletedCount;
  final List<int> deletedGids;
  final List<int> wouldDeleteGids;
  final bool dryRun;
  final bool deleteImages;
  final Map<String, int> skipCounts;
  final List<Map<String, dynamic>> skipped;

  Map<String, dynamic> toJson() => {
        'ok': ok,
        'minPageCount': minPageCount,
        'scannedCount': scannedCount,
        'matchedCount': matchedCount,
        'deletedCount': deletedCount,
        'deletedGids': deletedGids,
        'wouldDeleteGids': wouldDeleteGids,
        'dryRun': dryRun,
        'deleteImages': deleteImages,
        'skipCounts': skipCounts,
        'skipped': skipped,
      };
}

class BlockedDownloadsPruneResult {
  final bool ok;
  final String? cutoffIso;
  final int scannedCount;
  final int blockedCount;
  final int deletedCount;
  final List<int> deletedGids;
  final List<int> wouldDeleteGids;
  final bool dryRun;
  final bool onlyIncomplete;
  final int recentDays;
  final Map<String, int> skipCounts;
  final List<Map<String, dynamic>> skipped;
  final int tagRuleGroupCount;
  final List<String> hiddenTagExpressions;
  final bool loggedIn;
  final bool tagRefreshOk;
  final String? tagRefreshError;
  final String? tagRefreshMessage;
  final int onlineTagSetCount;
  final int hiddenTagCount;
  final Map<String, bool> tagSetsEnable;

  const BlockedDownloadsPruneResult({
    required this.ok,
    this.cutoffIso,
    required this.scannedCount,
    required this.blockedCount,
    required this.deletedCount,
    required this.deletedGids,
    required this.wouldDeleteGids,
    required this.dryRun,
    required this.onlyIncomplete,
    required this.recentDays,
    required this.skipCounts,
    required this.skipped,
    required this.tagRuleGroupCount,
    required this.hiddenTagExpressions,
    required this.loggedIn,
    required this.tagRefreshOk,
    this.tagRefreshError,
    this.tagRefreshMessage,
    required this.onlineTagSetCount,
    required this.hiddenTagCount,
    required this.tagSetsEnable,
  });

  Map<String, dynamic> toJson() => {
        'ok': ok,
        if (cutoffIso != null) 'cutoffIso': cutoffIso,
        'scannedCount': scannedCount,
        'blockedCount': blockedCount,
        'deletedCount': deletedCount,
        'deletedGids': deletedGids,
        'wouldDeleteGids': wouldDeleteGids,
        'dryRun': dryRun,
        'onlyIncomplete': onlyIncomplete,
        'recentDays': recentDays,
        'skipCounts': skipCounts,
        'skipped': skipped,
        'tagRuleGroupCount': tagRuleGroupCount,
        'hiddenTagExpressions': hiddenTagExpressions,
        'loggedIn': loggedIn,
        'tagRefreshOk': tagRefreshOk,
        'tagRefreshError': tagRefreshError,
        'tagRefreshMessage': tagRefreshMessage,
        'onlineTagSetCount': onlineTagSetCount,
        'hiddenTagCount': hiddenTagCount,
        'tagSetsEnable': tagSetsEnable,
      };
}

class RecentAutoDownloadCleanupService {
  static const String _ledgerFileName = 'daily_auto_download_source_ledger.json';
  static final RegExp _logNameReg = RegExp(r'^daily_auto_download_(\d{4}-\d{2}-\d{2})\.json$');

  String get ledgerPath => p.join(pathService.getVisibleDir().path, _ledgerFileName);

  Future<void> recordDailyAutoQueued(int gid, {DateTime? queuedAt}) async {
    final Map<String, dynamic> ledger = await _readLedger();
    ledger['$gid'] = {
      'source': 'daily-auto',
      'queuedAt': (queuedAt ?? DateTime.now()).toIso8601String(),
    };
    await _writeLedger(ledger);
  }

  Future<Map<int, DateTime>> loadProvenDailyAutoGidsSince(DateTime cutoff) async {
    final Map<int, DateTime> result = {};

    final ledger = await _readLedger();
    ledger.forEach((gidString, value) {
      final int? gid = int.tryParse(gidString);
      final Map<String, dynamic>? entry = value is Map<String, dynamic> ? value : (value is Map ? Map<String, dynamic>.from(value) : null);
      final DateTime? queuedAt = entry == null ? null : DateTime.tryParse('${entry['queuedAt'] ?? ''}');
      if (gid != null && queuedAt != null && !queuedAt.isBefore(cutoff)) {
        result[gid] = queuedAt;
      }
    });

    final Directory logDir = Directory(log.logDirPath ?? p.join(pathService.getVisibleDir().path, 'logs'));
    if (!logDir.existsSync()) {
      return result;
    }

    for (final entity in logDir.listSync()) {
      if (entity is! File) {
        continue;
      }
      final match = _logNameReg.firstMatch(p.basename(entity.path));
      if (match == null) {
        continue;
      }
      final DateTime? runDate = DateTime.tryParse(match.group(1)!);
      if (runDate == null || runDate.isBefore(DateTime(cutoff.year, cutoff.month, cutoff.day))) {
        continue;
      }
      try {
        final dynamic decoded = jsonDecode(await entity.readAsString());
        if (decoded is! Map) {
          continue;
        }
        final List<dynamic> gids = (decoded['queuedGids'] as List?) ?? const [];
        for (final dynamic raw in gids) {
          final int? gid = raw is int ? raw : int.tryParse('$raw');
          if (gid == null) {
            continue;
          }
          result.putIfAbsent(gid, () => runDate);
        }
      } catch (e) {
        log.warning('Read daily-auto log failed: ${entity.path}', e);
      }
    }

    return result;
  }

  Future<RecentAutoDownloadCleanupResult> pruneBlockedRecentAutoDownloads({
    Duration recent = const Duration(days: 10),
    bool deleteImages = true,
  }) async {
    final cutoff = DateTime.now().subtract(recent);
    final provenAuto = await loadProvenDailyAutoGidsSince(cutoff);
    final List<GalleryDownloadedData> rows = List<GalleryDownloadedData>.from(galleryDownloadService.galleries);

    final refresh = await myTagsSetting.refreshAllOnlineTagSets(timeoutMs: 30000);
    final Map<String, List<LocalBlockRule>> groupedRules = await blockedGalleryGuard.loadGalleryTagRuleGroups();
    final List<String> hiddenTagExpressions = groupedRules.values
        .expand((rules) => rules.map((rule) => rule.expression))
        .toSet()
        .take(80)
        .toList();

    int recentCount = 0;
    int provenAutoCount = 0;
    int blockedByTagCount = 0;
    int deletedCount = 0;
    final List<int> deletedGids = [];
    final Map<String, int> skipCounts = {
      'not_recent': 0,
      'no_proven_daily_auto_source': 0,
      'no_blocked_tag_hit': 0,
      'no_tag_block_rules_loaded': 0,
    };
    final List<Map<String, dynamic>> skipped = [];

    void noteSkip(int gid, String reason, {DateTime? insertTime, DateTime? autoQueuedAt}) {
      skipCounts[reason] = (skipCounts[reason] ?? 0) + 1;
      if (reason == 'not_recent' || skipped.length >= 200) {
        return;
      }
      skipped.add({
        'gid': gid,
        'reason': reason,
        if (insertTime != null) 'insertTime': insertTime.toIso8601String(),
        if (autoQueuedAt != null) 'autoQueuedAt': autoQueuedAt.toIso8601String(),
      });
    }

    for (final row in rows) {
      final DateTime? insertTime = DateTime.tryParse(row.insertTime);
      if (insertTime == null || insertTime.isBefore(cutoff)) {
        noteSkip(row.gid, 'not_recent');
        continue;
      }
      recentCount++;

      final DateTime? autoQueuedAt = provenAuto[row.gid];
      if (autoQueuedAt == null) {
        noteSkip(row.gid, 'no_proven_daily_auto_source', insertTime: insertTime);
        continue;
      }
      provenAutoCount++;

      if (groupedRules.isEmpty) {
        noteSkip(row.gid, 'no_tag_block_rules_loaded', insertTime: insertTime, autoQueuedAt: autoQueuedAt);
        continue;
      }

      final bool blockedByTag = await blockedGalleryGuard.isBlockedByTagRules(row, groupedRules);
      if (!blockedByTag) {
        noteSkip(row.gid, 'no_blocked_tag_hit', insertTime: insertTime, autoQueuedAt: autoQueuedAt);
        continue;
      }
      blockedByTagCount++;

      await galleryDownloadService.deleteGallery(row, deleteImages: deleteImages, isManual: false);
      deletedCount++;
      deletedGids.add(row.gid);
    }

    return RecentAutoDownloadCleanupResult(
      ok: true,
      cutoffIso: cutoff.toIso8601String(),
      scannedCount: rows.length,
      recentCount: recentCount,
      provenAutoCount: provenAutoCount,
      blockedByTagCount: blockedByTagCount,
      deletedCount: deletedCount,
      deletedGids: deletedGids,
      skipCounts: skipCounts,
      skipped: skipped,
      tagRuleGroupCount: groupedRules.length,
      hiddenTagExpressions: hiddenTagExpressions,
      loggedIn: refresh.loggedIn,
      tagRefreshOk: refresh.ok,
      tagRefreshError: refresh.error,
      tagRefreshMessage: refresh.message,
      onlineTagSetCount: refresh.onlineTagSetCount,
      hiddenTagCount: refresh.hiddenTagCount,
      tagSetsEnable: refresh.tagSetsEnable,
    );
  }

  Future<bool> isGalleryDownloadBlocked(
    GalleryDownloadedData row, {
    bool refreshTagsIfNeeded = true,
  }) {
    return blockedGalleryGuard.isGalleryDownloadBlocked(
      row,
      refreshTagsIfNeeded: refreshTagsIfNeeded,
    );
  }

  Future<BlockedDownloadsPruneResult> pruneBlockedDownloads({
    int recentDays = 10,
    bool onlyIncomplete = false,
    bool deleteImages = true,
    bool dryRun = false,
  }) async {
    final DateTime? cutoff = recentDays > 0 ? DateTime.now().subtract(Duration(days: recentDays)) : null;
    final List<GalleryDownloadedData> rows = List<GalleryDownloadedData>.from(galleryDownloadService.galleries);

    final refresh = await myTagsSetting.refreshAllOnlineTagSets(timeoutMs: 30000);
    final Map<String, List<LocalBlockRule>> groupedRules = await blockedGalleryGuard.loadGalleryTagRuleGroups();
    final List<String> hiddenTagExpressions = groupedRules.values
        .expand((rules) => rules.map((rule) => rule.expression))
        .toSet()
        .take(80)
        .toList();

    int blockedCount = 0;
    int deletedCount = 0;
    final List<int> deletedGids = [];
    final List<int> wouldDeleteGids = [];
    final Map<String, int> skipCounts = {
      'not_in_recent_window': 0,
      'not_incomplete': 0,
      'no_blocked_tag_hit': 0,
      'no_tag_block_rules_loaded': 0,
      'cannot_build_gallery': 0,
    };
    final List<Map<String, dynamic>> skipped = [];

    void noteSkip(int gid, String reason, {DateTime? insertTime, String? title, int? downloadStatusIndex}) {
      skipCounts[reason] = (skipCounts[reason] ?? 0) + 1;
      if (skipped.length >= 200) {
        return;
      }
      skipped.add({
        'gid': gid,
        'reason': reason,
        if (insertTime != null) 'insertTime': insertTime.toIso8601String(),
        if (title != null) 'title': title,
        if (downloadStatusIndex != null) 'downloadStatusIndex': downloadStatusIndex,
      });
    }

    for (final row in rows) {
      final DateTime? insertTime = DateTime.tryParse(row.insertTime);
      if (cutoff != null && (insertTime == null || insertTime.isBefore(cutoff))) {
        noteSkip(row.gid, 'not_in_recent_window', insertTime: insertTime, title: row.title);
        continue;
      }

      if (onlyIncomplete && !blockedGalleryGuard.isIncompleteDownloadStatus(row.downloadStatusIndex)) {
        noteSkip(
          row.gid,
          'not_incomplete',
          insertTime: insertTime,
          title: row.title,
          downloadStatusIndex: row.downloadStatusIndex,
        );
        continue;
      }

      if (groupedRules.isEmpty) {
        noteSkip(row.gid, 'no_tag_block_rules_loaded', insertTime: insertTime, title: row.title);
        continue;
      }

      if (blockedGalleryGuard.toGalleryFromDownloaded(row) == null) {
        noteSkip(row.gid, 'cannot_build_gallery', insertTime: insertTime, title: row.title);
        continue;
      }

      final bool blockedByTag = await blockedGalleryGuard.isBlockedByTagRules(row, groupedRules);
      if (!blockedByTag) {
        noteSkip(row.gid, 'no_blocked_tag_hit', insertTime: insertTime, title: row.title);
        continue;
      }

      blockedCount++;
      wouldDeleteGids.add(row.gid);
      if (dryRun) {
        continue;
      }

      await galleryDownloadService.deleteGallery(row, deleteImages: deleteImages, isManual: false);
      deletedCount++;
      deletedGids.add(row.gid);
    }

    return BlockedDownloadsPruneResult(
      ok: true,
      cutoffIso: cutoff?.toIso8601String(),
      scannedCount: rows.length,
      blockedCount: blockedCount,
      deletedCount: deletedCount,
      deletedGids: deletedGids,
      wouldDeleteGids: wouldDeleteGids,
      dryRun: dryRun,
      onlyIncomplete: onlyIncomplete,
      recentDays: recentDays,
      skipCounts: skipCounts,
      skipped: skipped,
      tagRuleGroupCount: groupedRules.length,
      hiddenTagExpressions: hiddenTagExpressions,
      loggedIn: refresh.loggedIn,
      tagRefreshOk: refresh.ok,
      tagRefreshError: refresh.error,
      tagRefreshMessage: refresh.message,
      onlineTagSetCount: refresh.onlineTagSetCount,
      hiddenTagCount: refresh.hiddenTagCount,
      tagSetsEnable: refresh.tagSetsEnable,
    );
  }

  /// Delete local gallery downloads with [pageCount] strictly below [minPageCount] (default 15).
  Future<ShortPageDownloadsPruneResult> pruneShortPageDownloads({
    int minPageCount = 15,
    bool deleteImages = true,
    bool dryRun = false,
  }) async {
    if (minPageCount < 1) {
      minPageCount = 15;
    }

    final List<GalleryDownloadedData> rows = List<GalleryDownloadedData>.from(galleryDownloadService.galleries);
    final List<int> deletedGids = <int>[];
    final List<int> wouldDeleteGids = <int>[];
    final Map<String, int> skipCounts = <String, int>{};
    final List<Map<String, dynamic>> skipped = <Map<String, dynamic>>[];
    int matchedCount = 0;
    int deletedCount = 0;

    void noteSkip(int gid, String reason) {
      skipCounts[reason] = (skipCounts[reason] ?? 0) + 1;
      if (skipped.length < 30) {
        skipped.add(<String, dynamic>{'gid': gid, 'reason': reason});
      }
    }

    for (final GalleryDownloadedData row in rows) {
      if (row.pageCount >= minPageCount) {
        noteSkip(row.gid, 'page_count_at_or_above_min');
        continue;
      }

      matchedCount++;
      wouldDeleteGids.add(row.gid);
      if (dryRun) {
        continue;
      }

      await galleryDownloadService.deleteGallery(row, deleteImages: deleteImages, isManual: true);
      deletedCount++;
      deletedGids.add(row.gid);
    }

    return ShortPageDownloadsPruneResult(
      ok: true,
      minPageCount: minPageCount,
      scannedCount: rows.length,
      matchedCount: matchedCount,
      deletedCount: deletedCount,
      deletedGids: deletedGids,
      wouldDeleteGids: wouldDeleteGids,
      dryRun: dryRun,
      deleteImages: deleteImages,
      skipCounts: skipCounts,
      skipped: skipped,
    );
  }

  Future<Map<String, dynamic>> _readLedger() async {
    final File file = File(ledgerPath);
    if (!file.existsSync()) {
      return {};
    }
    try {
      final dynamic decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (e) {
      log.warning('Read daily-auto source ledger failed', e);
    }
    return {};
  }

  Future<void> _writeLedger(Map<String, dynamic> ledger) async {
    final File file = File(ledgerPath);
    if (!file.parent.existsSync()) {
      file.parent.createSync(recursive: true);
    }
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(ledger));
  }
}
