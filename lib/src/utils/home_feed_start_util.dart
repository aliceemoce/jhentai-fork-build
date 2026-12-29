import 'package:intl/intl.dart';

import '../model/gallery.dart';
import '../setting/preference_setting.dart';

/// Whether home feed should skip recent uploads and start from [homeFeedStartDaysAgo].
bool homeFeedExcludeRecentActive() => preferenceSetting.homeFeedExcludeRecent.value;

/// UTC midnight at today minus configured days — used as seek date and publish cutoff.
DateTime homeFeedStartDateUtc() {
  final DateTime nowUtc = DateTime.now().toUtc();
  final int days = preferenceSetting.homeFeedStartDaysAgo.value;
  return DateTime.utc(nowUtc.year, nowUtc.month, nowUtc.day).subtract(Duration(days: days));
}

/// Local calendar date for EH seek parameter and UI state.
DateTime homeFeedStartDateLocal() {
  final DateTime startUtc = homeFeedStartDateUtc();
  return DateTime(startUtc.year, startUtc.month, startUtc.day);
}

DateTime? homeFeedPublishCutoffUtc() {
  if (!homeFeedExcludeRecentActive()) {
    return null;
  }
  return homeFeedStartDateUtc();
}

DateTime? parseGalleryPublishTimeUtc(String publishTime) {
  if (publishTime.trim().isEmpty) {
    return null;
  }
  try {
    return DateFormat('yyyy-MM-dd HH:mm', 'en_US').parseUtc(publishTime);
  } catch (_) {
    try {
      return DateTime.parse(publishTime).toUtc();
    } catch (_) {
      return null;
    }
  }
}

/// Drop galleries published on/after the home-feed cutoff (newer than configured start).
List<Gallery> filterGalleriesBeforeHomeFeedCutoff(List<Gallery> galleries) {
  final DateTime? cutoff = homeFeedPublishCutoffUtc();
  if (cutoff == null || galleries.isEmpty) {
    return galleries;
  }

  return galleries.where((Gallery g) {
    final DateTime? published = parseGalleryPublishTimeUtc(g.publishTime);
    if (published == null) {
      return true;
    }
    return published.isBefore(cutoff);
  }).toList();
}
