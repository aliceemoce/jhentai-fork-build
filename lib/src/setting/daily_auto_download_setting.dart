import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/daily_auto_download_run_source.dart';
import 'package:jhentai/src/model/daily_auto_download_profile.dart';
import 'package:jhentai/src/model/daily_auto_download_search_filters.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/windows_daily_auto_download_task_sync.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/shared_search_filter_util.dart';

import '../service/jh_service.dart';
import '../service/log.dart';

DailyAutoDownloadSetting dailyAutoDownloadSetting = DailyAutoDownloadSetting();

class DailyAutoDownloadSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  RxBool enabled = false.obs;
  /// HH:mm local time, used when app stays open
  RxString scheduleTimeLocal = '03:00'.obs;
  RxBool waitForDownloadsComplete = true.obs;
  RxBool checkUpdatesForExisting = true.obs;
  RxString lastRunDateUtc = ''.obs;
  RxString lastRunSummary = ''.obs;
  /// Local calendar day when in-app scheduler last fired (not content target day).
  RxString lastInAppSchedulerRunDateLocal = ''.obs;
  /// Local calendar day when Windows scheduled task / CLI last fired.
  RxString lastScheduledRunDateLocal = ''.obs;
  RxList<DailyAutoDownloadProfile> profiles = DailyAutoDownloadProfile.defaultProfiles().obs;
  bool _profilesNeedPersist = false;

  /// Default search filters template for newly added keyword profiles.
  RxnInt pageAtLeast = RxnInt(15);
  RxnInt pageAtMost = RxnInt(null);
  RxnString language = RxnString(null);
  RxInt minimumRating = 1.obs;
  RxBool onlySearchExpungedGalleries = false.obs;
  RxBool onlyShowGalleriesWithTorrents = false.obs;
  RxBool onlySingleParody = false.obs;
  RxBool disableFilterForLanguage = false.obs;
  RxBool disableFilterForUploader = false.obs;
  RxBool disableFilterForTags = false.obs;
  RxList<TagData> tags = <TagData>[].obs;

  RxBool includeDoujinshi = true.obs;
  RxBool includeManga = true.obs;
  RxBool includeArtistCG = false.obs;
  RxBool includeGameCg = false.obs;
  RxBool includeWestern = false.obs;
  RxBool includeNonH = false.obs;
  RxBool includeImageSet = false.obs;
  RxBool includeCosplay = false.obs;
  RxBool includeAsianPorn = false.obs;
  RxBool includeMisc = false.obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.dailyAutoDownloadSetting;

  /// Snapshot of current default (template) search filters.
  DailyAutoDownloadSearchFilters getDefaultFilters() {
    return DailyAutoDownloadSearchFilters(
      pageAtLeast: pageAtLeast.value,
      pageAtMost: pageAtMost.value,
      minimumRating: minimumRating.value,
      onlySearchExpungedGalleries: onlySearchExpungedGalleries.value,
      onlyShowGalleriesWithTorrents: onlyShowGalleriesWithTorrents.value,
      onlySingleParody: onlySingleParody.value,
      language: language.value,
      disableFilterForLanguage: disableFilterForLanguage.value,
      disableFilterForUploader: disableFilterForUploader.value,
      disableFilterForTags: disableFilterForTags.value,
      tags: tags.toList(),
      includeDoujinshi: includeDoujinshi.value,
      includeManga: includeManga.value,
      includeArtistCG: includeArtistCG.value,
      includeGameCg: includeGameCg.value,
      includeWestern: includeWestern.value,
      includeNonH: includeNonH.value,
      includeImageSet: includeImageSet.value,
      includeCosplay: includeCosplay.value,
      includeAsianPorn: includeAsianPorn.value,
      includeMisc: includeMisc.value,
    );
  }

  /// Apply shared search-page filter snapshot to the daily default template (bidirectional sync).
  Future<void> syncFromSharedSearchFilter() async {
    final shared = await readSharedSearchFilter();
    if (shared == null) {
      return;
    }
    includeDoujinshi.value = shared.includeDoujinshi;
    includeManga.value = shared.includeManga;
    includeArtistCG.value = shared.includeArtistCG;
    includeGameCg.value = shared.includeGameCg;
    includeWestern.value = shared.includeWestern;
    includeNonH.value = shared.includeNonH;
    includeImageSet.value = shared.includeImageSet;
    includeCosplay.value = shared.includeCosplay;
    includeAsianPorn.value = shared.includeAsianPorn;
    includeMisc.value = shared.includeMisc;
    language.value = shared.language;
    onlySearchExpungedGalleries.value = shared.onlySearchExpungedGalleries;
    onlyShowGalleriesWithTorrents.value = shared.onlyShowGalleriesWithTorrents;
    pageAtLeast.value = shared.pageAtLeast;
    pageAtMost.value = shared.pageAtMost;
    minimumRating.value = shared.minimumRating;
    disableFilterForLanguage.value = shared.disableFilterForLanguage;
    disableFilterForUploader.value = shared.disableFilterForUploader;
    disableFilterForTags.value = shared.disableFilterForTags;
    tags.value = shared.tags?.map((t) => TagData(
          namespace: t.namespace,
          key: t.key,
          tagName: t.tagName,
          translatedNamespace: t.translatedNamespace,
        )).toList() ?? [];
  }

  /// Persist daily default template shared fields back to the search-page shared filter store and broadcast.
  Future<void> persistDefaultFiltersToShared() async {
    final shared = SearchConfig(
      includeDoujinshi: includeDoujinshi.value,
      includeManga: includeManga.value,
      includeArtistCG: includeArtistCG.value,
      includeGameCg: includeGameCg.value,
      includeWestern: includeWestern.value,
      includeNonH: includeNonH.value,
      includeImageSet: includeImageSet.value,
      includeCosplay: includeCosplay.value,
      includeAsianPorn: includeAsianPorn.value,
      includeMisc: includeMisc.value,
      language: language.value,
      onlySearchExpungedGalleries: onlySearchExpungedGalleries.value,
      onlyShowGalleriesWithTorrents: onlyShowGalleriesWithTorrents.value,
      pageAtLeast: pageAtLeast.value,
      pageAtMost: pageAtMost.value,
      minimumRating: minimumRating.value,
      disableFilterForLanguage: disableFilterForLanguage.value,
      disableFilterForUploader: disableFilterForUploader.value,
      disableFilterForTags: disableFilterForTags.value,
      tags: tags.map((t) => TagData(
            namespace: t.namespace,
            key: t.key,
            tagName: t.tagName,
            translatedNamespace: t.translatedNamespace,
          )).toList(),
    );
    await persistAndBroadcastSharedSearchFilter(shared);
  }

  @override
  void applyBeanConfig(String configString) {
    final map = jsonDecode(configString) as Map<String, dynamic>;
    enabled.value = map['enabled'] ?? enabled.value;
    scheduleTimeLocal.value = map['scheduleTimeLocal'] ?? scheduleTimeLocal.value;
    waitForDownloadsComplete.value = map['waitForDownloadsComplete'] ?? waitForDownloadsComplete.value;
    checkUpdatesForExisting.value = map['checkUpdatesForExisting'] ?? checkUpdatesForExisting.value;
    lastRunDateUtc.value = map['lastRunDateUtc'] ?? lastRunDateUtc.value;
    lastRunSummary.value = map['lastRunSummary'] ?? lastRunSummary.value;
    lastInAppSchedulerRunDateLocal.value =
        map['lastInAppSchedulerRunDateLocal'] ?? lastInAppSchedulerRunDateLocal.value;
    lastScheduledRunDateLocal.value = map['lastScheduledRunDateLocal'] ?? lastScheduledRunDateLocal.value;

    // Load default filters before profiles so migration can copy them.
    if (map.containsKey('pageAtLeast')) {
      pageAtLeast.value = map['pageAtLeast'] as int?;
    }
    if (map.containsKey('pageAtMost')) {
      pageAtMost.value = map['pageAtMost'] as int?;
    }
    if (map.containsKey('language')) {
      language.value = map['language'] as String?;
    }
    minimumRating.value = map['minimumRating'] ?? minimumRating.value;
    onlySearchExpungedGalleries.value = map['onlySearchExpungedGalleries'] ?? onlySearchExpungedGalleries.value;
    onlyShowGalleriesWithTorrents.value =
        map['onlyShowGalleriesWithTorrents'] ?? onlyShowGalleriesWithTorrents.value;
    onlySingleParody.value = map['onlySingleParody'] ?? preferenceSetting.onlySingleParody.value;
    disableFilterForLanguage.value = map['disableFilterForLanguage'] ?? disableFilterForLanguage.value;
    disableFilterForUploader.value = map['disableFilterForUploader'] ?? disableFilterForUploader.value;
    disableFilterForTags.value = map['disableFilterForTags'] ?? disableFilterForTags.value;

    includeDoujinshi.value = map['includeDoujinshi'] ?? includeDoujinshi.value;
    includeManga.value = map['includeManga'] ?? includeManga.value;
    includeArtistCG.value = map['includeArtistCG'] ?? includeArtistCG.value;
    includeGameCg.value = map['includeGameCg'] ?? includeGameCg.value;
    includeWestern.value = map['includeWestern'] ?? includeWestern.value;
    includeNonH.value = map['includeNonH'] ?? includeNonH.value;
    includeImageSet.value = map['includeImageSet'] ?? includeImageSet.value;
    includeCosplay.value = map['includeCosplay'] ?? includeCosplay.value;
    includeAsianPorn.value = map['includeAsianPorn'] ?? includeAsianPorn.value;
    includeMisc.value = map['includeMisc'] ?? includeMisc.value;

    if (map['profiles'] != null) {
      final rawList = (map['profiles'] as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      final fallback = getDefaultFilters();
      final migrated = rawList.map((raw) {
        var profile = DailyAutoDownloadProfile.fromJson(raw, fallbackFilters: fallback);
        profile = _migrateProfileKeyword(profile);
        return profile;
      }).toList();
      final needKeywordPersist =
          rawList.any((raw) => (raw['keyword'] as String?)?.trim().isNotEmpty != true && (raw['name'] as String?)?.trim().isNotEmpty == true);
      final needFiltersPersist = rawList.any((raw) => !DailyAutoDownloadProfile.jsonHasFilters(raw));
      _profilesNeedPersist = needKeywordPersist || needFiltersPersist;
      profiles.value = migrated;
    }
  }

  DailyAutoDownloadProfile _migrateProfileKeyword(DailyAutoDownloadProfile profile) {
    if (profile.keyword?.trim().isNotEmpty == true) {
      return profile;
    }
    // Legacy tag-only profiles: use profile name as keyword (matches manual search box).
    if (profile.name.trim().isNotEmpty) {
      return profile.copyWith(keyword: profile.name.trim());
    }
    return profile;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'enabled': enabled.value,
      'scheduleTimeLocal': scheduleTimeLocal.value,
      'waitForDownloadsComplete': waitForDownloadsComplete.value,
      'checkUpdatesForExisting': checkUpdatesForExisting.value,
      'lastRunDateUtc': lastRunDateUtc.value,
      'lastRunSummary': lastRunSummary.value,
      'lastInAppSchedulerRunDateLocal': lastInAppSchedulerRunDateLocal.value,
      'lastScheduledRunDateLocal': lastScheduledRunDateLocal.value,
      'profiles': profiles.map((p) => p.toJson()).toList(),
      'pageAtLeast': pageAtLeast.value,
      'pageAtMost': pageAtMost.value,
      'language': language.value,
      'minimumRating': minimumRating.value,
      'onlySearchExpungedGalleries': onlySearchExpungedGalleries.value,
      'onlyShowGalleriesWithTorrents': onlyShowGalleriesWithTorrents.value,
      'onlySingleParody': onlySingleParody.value,
      'disableFilterForLanguage': disableFilterForLanguage.value,
      'disableFilterForUploader': disableFilterForUploader.value,
      'disableFilterForTags': disableFilterForTags.value,
      'includeDoujinshi': includeDoujinshi.value,
      'includeManga': includeManga.value,
      'includeArtistCG': includeArtistCG.value,
      'includeGameCg': includeGameCg.value,
      'includeWestern': includeWestern.value,
      'includeNonH': includeNonH.value,
      'includeImageSet': includeImageSet.value,
      'includeCosplay': includeCosplay.value,
      'includeAsianPorn': includeAsianPorn.value,
      'includeMisc': includeMisc.value,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {
    await syncFromSharedSearchFilter();
    if (_profilesNeedPersist) {
      _profilesNeedPersist = false;
      await saveBeanConfig();
    }
  }

  Future<void> saveEnabled(bool value) async {
    enabled.value = value;
    await saveBeanConfig();
    final String? err = value
        ? await WindowsDailyAutoDownloadTaskSync.syncScheduleTime(scheduleTimeLocal.value)
        : await WindowsDailyAutoDownloadTaskSync.removeScheduleTime();
    if (err != null) {
      log.warning('Failed to sync Windows scheduled task after saveEnabled($value): $err');
    }
  }

  Future<void> saveScheduleTimeLocal(String value) async {
    scheduleTimeLocal.value = value;
    await saveBeanConfig();
    final String? err = enabled.value
        ? await WindowsDailyAutoDownloadTaskSync.syncScheduleTime(value)
        : await WindowsDailyAutoDownloadTaskSync.removeScheduleTime();
    if (err != null) {
      log.warning('Failed to sync Windows scheduled task to $value: $err');
    }
  }

  Future<void> saveWaitForDownloadsComplete(bool value) async {
    waitForDownloadsComplete.value = value;
    await saveBeanConfig();
  }

  Future<void> saveCheckUpdatesForExisting(bool value) async {
    checkUpdatesForExisting.value = value;
    await saveBeanConfig();
  }

  Future<void> saveProfiles(List<DailyAutoDownloadProfile> value) async {
    profiles.value = value;
    await saveBeanConfig();
  }

  Future<void> savePageAtLeast(int? value) async {
    pageAtLeast.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> savePageAtMost(int? value) async {
    pageAtMost.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveLanguage(String? value) async {
    language.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveMinimumRating(int value) async {
    minimumRating.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveOnlySearchExpungedGalleries(bool value) async {
    onlySearchExpungedGalleries.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveOnlyShowGalleriesWithTorrents(bool value) async {
    onlyShowGalleriesWithTorrents.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveDisableFilterForLanguage(bool value) async {
    disableFilterForLanguage.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveDisableFilterForUploader(bool value) async {
    disableFilterForUploader.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveDisableFilterForTags(bool value) async {
    disableFilterForTags.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeDoujinshi(bool value) async {
    includeDoujinshi.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeManga(bool value) async {
    includeManga.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeArtistCG(bool value) async {
    includeArtistCG.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeGameCg(bool value) async {
    includeGameCg.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeWestern(bool value) async {
    includeWestern.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeNonH(bool value) async {
    includeNonH.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeImageSet(bool value) async {
    includeImageSet.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeCosplay(bool value) async {
    includeCosplay.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeAsianPorn(bool value) async {
    includeAsianPorn.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  Future<void> saveIncludeMisc(bool value) async {
    includeMisc.value = value;
    await saveBeanConfig();
    await persistDefaultFiltersToShared();
  }

  /// Prefer [DailyAutoDownloadSearchFilters.isCategoryAllowed] on the profile's filters.
  bool isCategoryAllowed(String category) => getDefaultFilters().isCategoryAllowed(category);

  Future<void> saveLastRun({
    required String contentDateLocal,
    required String summary,
    required DailyAutoDownloadRunSource runSource,
    required String schedulerDayLocal,
  }) async {
    lastRunDateUtc.value = contentDateLocal;
    lastRunSummary.value = summary;
    switch (runSource) {
      case DailyAutoDownloadRunSource.inApp:
        lastInAppSchedulerRunDateLocal.value = schedulerDayLocal;
      case DailyAutoDownloadRunSource.scheduled:
        lastScheduledRunDateLocal.value = schedulerDayLocal;
      case DailyAutoDownloadRunSource.manual:
      case DailyAutoDownloadRunSource.backfill:
        break;
    }
    await saveBeanConfig();
  }
}
