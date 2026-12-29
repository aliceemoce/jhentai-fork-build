import 'package:jhentai/src/model/gallery_count.dart';

import 'gallery.dart';

enum FavoriteSortOrder { favoritedTime, publishedTime }

class GalleryPageInfo {
  final GalleryCount? totalCount;

  final FavoriteSortOrder? favoriteSortOrder;

  final List<Gallery> galleries;

  final String? prevGid;

  final String? nextGid;

  /// From page script `mindate` / `maxdate` (Jump/Seek range).
  final DateTime? minDate;
  final DateTime? maxDate;

  GalleryPageInfo({
    required this.galleries,
    this.favoriteSortOrder,
    this.totalCount,
    this.prevGid,
    this.nextGid,
    this.minDate,
    this.maxDate,
  });
}
