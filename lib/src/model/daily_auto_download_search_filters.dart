import 'package:jhentai/src/database/database.dart';

/// Per-keyword (and default-template) search filters for daily auto download.
class DailyAutoDownloadSearchFilters {
  final int? pageAtLeast;
  final int? pageAtMost;
  final int minimumRating;
  final bool onlySearchExpungedGalleries;
  final bool onlyShowGalleriesWithTorrents;
  final bool onlySingleParody;
  final String? language;
  final bool disableFilterForLanguage;
  final bool disableFilterForUploader;
  final bool disableFilterForTags;
  final List<TagData>? tags;
  final bool includeDoujinshi;
  final bool includeManga;
  final bool includeArtistCG;
  final bool includeGameCg;
  final bool includeWestern;
  final bool includeNonH;
  final bool includeImageSet;
  final bool includeCosplay;
  final bool includeAsianPorn;
  final bool includeMisc;

  const DailyAutoDownloadSearchFilters({
    this.pageAtLeast = 15,
    this.pageAtMost,
    this.minimumRating = 1,
    this.onlySearchExpungedGalleries = false,
    this.onlyShowGalleriesWithTorrents = false,
    this.onlySingleParody = false,
    this.language,
    this.disableFilterForLanguage = false,
    this.disableFilterForUploader = false,
    this.disableFilterForTags = false,
    this.tags,
    this.includeDoujinshi = true,
    this.includeManga = true,
    this.includeArtistCG = false,
    this.includeGameCg = false,
    this.includeWestern = false,
    this.includeNonH = false,
    this.includeImageSet = false,
    this.includeCosplay = false,
    this.includeAsianPorn = false,
    this.includeMisc = false,
  });

  static DailyAutoDownloadSearchFilters defaults() => const DailyAutoDownloadSearchFilters();

  DailyAutoDownloadSearchFilters copy() => copyWith();

  Map<String, dynamic> toJson() => {
        'pageAtLeast': pageAtLeast,
        'pageAtMost': pageAtMost,
        'minimumRating': minimumRating,
        'onlySearchExpungedGalleries': onlySearchExpungedGalleries,
        'onlyShowGalleriesWithTorrents': onlyShowGalleriesWithTorrents,
        'onlySingleParody': onlySingleParody,
        'language': language,
        'disableFilterForLanguage': disableFilterForLanguage,
        'disableFilterForUploader': disableFilterForUploader,
        'disableFilterForTags': disableFilterForTags,
        'tags': tags
            ?.map((tag) => {
                  'namespace': tag.namespace,
                  'key': tag.key,
                  'tagName': tag.tagName,
                  'translatedNamespace': tag.translatedNamespace,
                })
            .toList(),
        'includeDoujinshi': includeDoujinshi,
        'includeManga': includeManga,
        'includeArtistCG': includeArtistCG,
        'includeGameCg': includeGameCg,
        'includeWestern': includeWestern,
        'includeNonH': includeNonH,
        'includeImageSet': includeImageSet,
        'includeCosplay': includeCosplay,
        'includeAsianPorn': includeAsianPorn,
        'includeMisc': includeMisc,
      };

  factory DailyAutoDownloadSearchFilters.fromJson(Map<String, dynamic> json) {
    return DailyAutoDownloadSearchFilters(
      pageAtLeast: json['pageAtLeast'] as int?,
      pageAtMost: json['pageAtMost'] as int?,
      minimumRating: json['minimumRating'] as int? ?? 1,
      onlySearchExpungedGalleries: json['onlySearchExpungedGalleries'] as bool? ?? false,
      onlyShowGalleriesWithTorrents: json['onlyShowGalleriesWithTorrents'] as bool? ?? false,
      onlySingleParody: json['onlySingleParody'] as bool? ?? false,
      language: json['language'] as String?,
      disableFilterForLanguage: json['disableFilterForLanguage'] as bool? ?? false,
      disableFilterForUploader: json['disableFilterForUploader'] as bool? ?? false,
      disableFilterForTags: json['disableFilterForTags'] as bool? ?? false,
      tags: (json['tags'] as List?)
          ?.map((e) => TagData(
                namespace: e['namespace'] as String? ?? '',
                key: e['key'] as String? ?? '',
                tagName: e['tagName'] as String?,
                translatedNamespace: e['translatedNamespace'] as String?,
              ))
          .toList(),
      includeDoujinshi: json['includeDoujinshi'] as bool? ?? true,
      includeManga: json['includeManga'] as bool? ?? true,
      includeArtistCG: json['includeArtistCG'] as bool? ?? false,
      includeGameCg: json['includeGameCg'] as bool? ?? false,
      includeWestern: json['includeWestern'] as bool? ?? false,
      includeNonH: json['includeNonH'] as bool? ?? false,
      includeImageSet: json['includeImageSet'] as bool? ?? false,
      includeCosplay: json['includeCosplay'] as bool? ?? false,
      includeAsianPorn: json['includeAsianPorn'] as bool? ?? false,
      includeMisc: json['includeMisc'] as bool? ?? false,
    );
  }

  DailyAutoDownloadSearchFilters copyWith({
    int? pageAtLeast,
    int? pageAtMost,
    int? minimumRating,
    bool? onlySearchExpungedGalleries,
    bool? onlyShowGalleriesWithTorrents,
    bool? onlySingleParody,
    String? language,
    bool? disableFilterForLanguage,
    bool? disableFilterForUploader,
    bool? disableFilterForTags,
    List<TagData>? tags,
    bool? includeDoujinshi,
    bool? includeManga,
    bool? includeArtistCG,
    bool? includeGameCg,
    bool? includeWestern,
    bool? includeNonH,
    bool? includeImageSet,
    bool? includeCosplay,
    bool? includeAsianPorn,
    bool? includeMisc,
    bool clearPageAtLeast = false,
    bool clearPageAtMost = false,
    bool clearLanguage = false,
    bool clearTags = false,
  }) {
    return DailyAutoDownloadSearchFilters(
      pageAtLeast: clearPageAtLeast ? null : (pageAtLeast ?? this.pageAtLeast),
      pageAtMost: clearPageAtMost ? null : (pageAtMost ?? this.pageAtMost),
      minimumRating: minimumRating ?? this.minimumRating,
      onlySearchExpungedGalleries: onlySearchExpungedGalleries ?? this.onlySearchExpungedGalleries,
      onlyShowGalleriesWithTorrents: onlyShowGalleriesWithTorrents ?? this.onlyShowGalleriesWithTorrents,
      onlySingleParody: onlySingleParody ?? this.onlySingleParody,
      language: clearLanguage ? null : (language ?? this.language),
      disableFilterForLanguage: disableFilterForLanguage ?? this.disableFilterForLanguage,
      disableFilterForUploader: disableFilterForUploader ?? this.disableFilterForUploader,
      disableFilterForTags: disableFilterForTags ?? this.disableFilterForTags,
      tags: clearTags ? null : (tags ?? this.tags?.map((t) => TagData(namespace: t.namespace, key: t.key, tagName: t.tagName, translatedNamespace: t.translatedNamespace)).toList()),
      includeDoujinshi: includeDoujinshi ?? this.includeDoujinshi,
      includeManga: includeManga ?? this.includeManga,
      includeArtistCG: includeArtistCG ?? this.includeArtistCG,
      includeGameCg: includeGameCg ?? this.includeGameCg,
      includeWestern: includeWestern ?? this.includeWestern,
      includeNonH: includeNonH ?? this.includeNonH,
      includeImageSet: includeImageSet ?? this.includeImageSet,
      includeCosplay: includeCosplay ?? this.includeCosplay,
      includeAsianPorn: includeAsianPorn ?? this.includeAsianPorn,
      includeMisc: includeMisc ?? this.includeMisc,
    );
  }

  bool isCategoryAllowed(String category) {
    switch (category.toLowerCase()) {
      case 'doujinshi':
        return includeDoujinshi;
      case 'manga':
        return includeManga;
      case 'artist cg':
      case 'artistcg':
        return includeArtistCG;
      case 'game cg':
      case 'gamecg':
        return includeGameCg;
      case 'western':
        return includeWestern;
      case 'non-h':
      case 'nonh':
        return includeNonH;
      case 'image set':
      case 'imageset':
        return includeImageSet;
      case 'cosplay':
        return includeCosplay;
      case 'asian porn':
      case 'asianporn':
        return includeAsianPorn;
      case 'misc':
        return includeMisc;
      default:
        return false;
    }
  }

  bool isWithinPageRange(int? pageCount) {
    if (pageCount == null) {
      return true;
    }
    if (pageAtLeast != null && pageCount < pageAtLeast!) {
      return false;
    }
    if (pageAtMost != null && pageCount > pageAtMost!) {
      return false;
    }
    return true;
  }
}
