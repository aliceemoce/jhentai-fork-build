import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/daily_auto_download_profile.dart';
import 'package:jhentai/src/model/daily_auto_download_result.dart';
import 'package:jhentai/src/model/daily_auto_download_search_filters.dart';
import 'package:jhentai/src/service/daily_auto_download_service.dart';
import 'package:jhentai/src/setting/daily_auto_download_setting.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';

/// Search keywords for daily auto download / one-shot bulk enqueue.
class KeywordAutoDownloadUtil {
  KeywordAutoDownloadUtil._();

  static String buildTagSearchKeyword(TagData tagData) => '${tagData.namespace}:"${tagData.key}\$"';

  static String buildUploaderSearchKeyword(String uploader) => 'uploader:"$uploader"';

  static DailyAutoDownloadSearchFilters filtersForKeyword(String keyword) {
    final base = dailyAutoDownloadSetting.getDefaultFilters().copy();
    if (_isUploaderKeyword(keyword)) {
      return base.copyWith(disableFilterForUploader: true);
    }
    return base;
  }

  static bool _isUploaderKeyword(String keyword) {
    return RegExp(r'^\s*uploader\s*:', caseSensitive: false).hasMatch(keyword.trim());
  }

  static String profileKeyword(DailyAutoDownloadProfile profile) {
    if (profile.keyword?.trim().isNotEmpty == true) {
      return profile.keyword!.trim();
    }
    if (profile.tags.isNotEmpty) {
      return profile.tags.map(buildTagSearchKeyword).join('  ');
    }
    return profile.name;
  }

  static bool hasDuplicateKeyword(String keyword, {int? excludeIndex}) {
    final normalized = keyword.trim().toLowerCase();
    for (var i = 0; i < dailyAutoDownloadSetting.profiles.length; i++) {
      if (excludeIndex != null && i == excludeIndex) {
        continue;
      }
      if (profileKeyword(dailyAutoDownloadSetting.profiles[i]).trim().toLowerCase() == normalized) {
        return true;
      }
    }
    return false;
  }

  static bool containsKeyword(String keyword) {
    final normalized = keyword.trim().toLowerCase();
    if (normalized.isEmpty) {
      return false;
    }
    return dailyAutoDownloadSetting.profiles.any(
      (profile) => profileKeyword(profile).trim().toLowerCase() == normalized,
    );
  }

  static Future<bool> addKeywordToDailyAutoDownload({
    required String keyword,
    required String displayName,
    DailyAutoDownloadSearchFilters? filters,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) {
      toast('dailyAutoDownloadKeywordRequired'.tr);
      return false;
    }
    if (hasDuplicateKeyword(trimmed)) {
      toast('dailyAutoDownloadDuplicateKeyword'.tr);
      return false;
    }

    final name = displayName.trim().isNotEmpty ? displayName.trim() : trimmed;
    final effectiveFilters = filters ?? filtersForKeyword(trimmed);
    final updated = List<DailyAutoDownloadProfile>.from(dailyAutoDownloadSetting.profiles)
      ..add(DailyAutoDownloadProfile(
        name: name,
        keyword: trimmed,
        filters: effectiveFilters,
      ));
    await dailyAutoDownloadSetting.saveProfiles(updated);
    toast('addedToDailyAutoDownload'.tr);
    return true;
  }

  static Future<bool> removeKeywordFromDailyAutoDownload({
    required String keyword,
  }) async {
    final normalized = keyword.trim().toLowerCase();
    if (normalized.isEmpty) {
      return false;
    }

    final updated = dailyAutoDownloadSetting.profiles.where((profile) {
      return profileKeyword(profile).trim().toLowerCase() != normalized;
    }).toList();

    if (updated.length == dailyAutoDownloadSetting.profiles.length) {
      return false;
    }

    await dailyAutoDownloadSetting.saveProfiles(updated);
    toast('removedFromDailyAutoDownload'.tr);
    return true;
  }

  static Future<bool> toggleKeywordInDailyAutoDownload({
    required String keyword,
    required String displayName,
    DailyAutoDownloadSearchFilters? filters,
  }) async {
    if (containsKeyword(keyword)) {
      await removeKeywordFromDailyAutoDownload(keyword: keyword);
      return false;
    }

    await addKeywordToDailyAutoDownload(
      keyword: keyword,
      displayName: displayName,
      filters: filters,
    );
    return true;
  }

  /// One-shot bulk enqueue with the same progress dialog as the UI button.
  /// When [autoConfirm] is true, skips the confirm dialog (remote/acceptance).
  /// When [cancelAfterMs] > 0, requests cancel after that delay so acceptance can
  /// close the progress overlay via [Get.back] without queuing the full result set.
  static Future<DailyAutoDownloadResult?> downloadAllMatchingKeyword({
    required String keyword,
    required String displayName,
    DailyAutoDownloadSearchFilters? filters,
    required String confirmTitleKey,
    required String runningTitleKey,
    required String cancelledTitleKey,
    bool autoConfirm = false,
    int cancelAfterMs = 0,
    bool showResultSnack = true,
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) {
      toast('dailyAutoDownloadKeywordRequired'.tr);
      return null;
    }

    if (!autoConfirm) {
      final confirmed = await Get.dialog<bool>(
        EHDialog(
          title: confirmTitleKey.tr,
          content: 'downloadAllForSearchKeywordConfirm'.trArgs([trimmed]),
        ),
      );
      if (confirmed != true) {
        return null;
      }
    }

    Get.dialog(
      PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(runningTitleKey.tr),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text('downloadAllForTagRunningHint'.tr),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => dailyAutoDownloadService.requestCancel(),
              child: Text('cancel'.tr),
            ),
          ],
        ),
      ),
      barrierDismissible: false,
    );

    if (cancelAfterMs > 0) {
      Future<void>.delayed(Duration(milliseconds: cancelAfterMs), () {
        dailyAutoDownloadService.requestCancel();
      });
    }

    final effectiveFilters = filters ?? filtersForKeyword(trimmed);
    final result = await dailyAutoDownloadService.downloadAllMatchingKeyword(
      keyword: trimmed,
      displayName: displayName,
      filters: effectiveFilters,
    );

    // Close the progress overlay only. backRoute() with no currentRoute can pop the
    // desktop nested navigator and leave a blank/white window after bulk download.
    if (Get.isDialogOpen == true) {
      Get.back();
    }

    if (result.errors.contains('needLoginToOperate')) {
      toast('needLoginToOperate'.tr);
      return result;
    }
    if (result.errors.contains('dailyAutoDownloadAlreadyRunning')) {
      toast('downloadAllForTagBusy'.tr);
      return result;
    }

    if (showResultSnack) {
      final cancelled = result.errors.contains('cancelled');
      final title = cancelled ? cancelledTitleKey.tr : confirmTitleKey.tr;
      final msg = 'downloadAllForTagResult'.trArgs([
        result.searchedCount.toString(),
        result.queuedNewCount.toString(),
        result.skippedCount.toString(),
      ]);
      snack(title, msg, isShort: false);
    }
    return result;
  }
}
