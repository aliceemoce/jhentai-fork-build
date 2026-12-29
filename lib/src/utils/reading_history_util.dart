import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_url.dart';

/// Parse the `namespace:key,namespace:key` tag string stored in the downloaded /
/// archive tables into the format used by [GalleryHistoryModel.tags].
/// Entries without a namespace separator are dropped because
/// `galleryHistoryModel2Gallery` splits every entry by ':'.
List<String> parseHistoryTagString(String? tags) {
  if (tags == null || tags.isEmpty) {
    return const <String>[];
  }
  return tags
      .split(',')
      .map((String tag) => tag.trim())
      .where((String tag) {
        final List<String> parts = tag.split(':');
        return parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty;
      })
      .toList();
}

String? pickValidGalleryUrl(Iterable<String?> candidates) {
  for (final String? candidate in candidates) {
    if (candidate == null || candidate.isEmpty) {
      continue;
    }
    if (GalleryUrl.tryParse(candidate) != null) {
      return candidate;
    }
  }
  return null;
}

/// Build a [GalleryHistoryModel] for a gallery that is being read without a
/// details-page record (e.g. opened straight from the downloads list).
/// Returns null when no valid E-Hentai / ExHentai gallery URL is known.
GalleryHistoryModel? buildReadingHistoryModel({
  required int gid,
  List<String?> galleryUrlCandidates = const <String?>[],
  String? token,
  String? title,
  String? coverUrl,
  String? category,
  int? pageCount,
  String? uploader,
  String? publishTime,
  String? tagString,
}) {
  if (gid <= 0) {
    return null;
  }

  final String? url = pickValidGalleryUrl(galleryUrlCandidates);
  final GalleryUrl? galleryUrl;
  if (url != null) {
    galleryUrl = GalleryUrl.tryParse(url);
  } else if (token != null && token.length == 10) {
    galleryUrl = GalleryUrl(isEH: true, gid: gid, token: token);
  } else {
    galleryUrl = null;
  }
  if (galleryUrl == null) {
    return null;
  }

  return GalleryHistoryModel(
    galleryUrl: galleryUrl,
    title: title ?? '',
    category: category ?? '',
    coverUrl: coverUrl ?? '',
    pageCount: pageCount ?? 0,
    rating: 0,
    language: '',
    uploader: uploader ?? '',
    publishTime: publishTime ?? '',
    isExpunged: false,
    tags: parseHistoryTagString(tagString),
  );
}

/// Move [gallery] to the front of [galleries] (history is ordered by latest
/// read time desc). Returns true when the visible order changed.
bool moveGalleryToFront(List<Gallery> galleries, Gallery gallery) {
  final int index = galleries.indexWhere((Gallery g) => g.galleryUrl.gid == gallery.galleryUrl.gid);
  if (index == 0) {
    return false;
  }
  if (index > 0) {
    galleries.removeAt(index);
  }
  galleries.insert(0, gallery);
  return true;
}