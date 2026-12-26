import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/utils/single_parody_filter_util.dart';

Gallery _g({required int gid, required List<String> parodyKeys, bool emptyTags = false}) {
  final tags = LinkedHashMap<String, List<GalleryTag>>();
  if (!emptyTags) {
    if (parodyKeys.isNotEmpty) {
      tags['parody'] = parodyKeys
          .map((k) => GalleryTag(tagData: TagData(namespace: 'parody', key: k)))
          .toList();
    } else {
      tags['artist'] = [GalleryTag(tagData: TagData(namespace: 'artist', key: 'sanuki'))];
    }
  }
  return Gallery(
    galleryUrl: GalleryUrl(isEH: true, gid: gid, token: '0123456789'),
    title: 't$gid',
    category: 'Doujinshi',
    cover: GalleryImage(url: 'https://example.com/c.jpg'),
    rating: 4.0,
    hasRated: false,
    publishTime: '2020-01-01',
    isExpunged: false,
    tags: tags,
  );
}

void main() {
  test('zero parody tags still match single-parody rule', () {
    expect(galleryMatchesSingleParody(_g(gid: 1, parodyKeys: [])), isTrue);
  });

  test('exactly one parody matches', () {
    expect(galleryMatchesSingleParody(_g(gid: 2, parodyKeys: ['original'])), isTrue);
  });

  test('multi parody does not match', () {
    expect(galleryMatchesSingleParody(_g(gid: 3, parodyKeys: ['a', 'b'])), isFalse);
  });

  test('completely empty tags do not match (unknown)', () {
    expect(galleryMatchesSingleParody(_g(gid: 4, parodyKeys: [], emptyTags: true)), isFalse);
  });
}
