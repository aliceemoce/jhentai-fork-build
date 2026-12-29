import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/utils/single_parody_filter_util.dart';

Gallery _g(int gid) {
  return Gallery(
    galleryUrl: GalleryUrl(isEH: true, gid: gid, token: '0123456789'),
    title: 't$gid',
    category: 'Doujinshi',
    cover: GalleryImage(url: 'https://example.com/c.jpg'),
    rating: 4.0,
    hasRated: false,
    publishTime: '2020-01-01',
    isExpunged: false,
    tags: LinkedHashMap<String, List<GalleryTag>>(),
  );
}

void main() {
  test('removed gids = submitted gids missing from kept list', () {
    final submitted = <Gallery>[_g(1), _g(2), _g(3)];
    final kept = <Gallery>[_g(1), _g(3)];
    expect(singleParodyRemovedGids(submitted, kept), <int>{2});
  });

  test('nothing removed when all submitted galleries are kept (failed detail fetches pass through)', () {
    final submitted = <Gallery>[_g(10), _g(11)];
    final kept = <Gallery>[_g(10), _g(11)];
    expect(singleParodyRemovedGids(submitted, kept), isEmpty);
  });

  test('duplicate gids in submitted list are removed once and kept gids are ignored', () {
    final submitted = <Gallery>[_g(7), _g(8), _g(7)];
    final kept = <Gallery>[_g(8), _g(999)];
    expect(singleParodyRemovedGids(submitted, kept), <int>{7});
  });

  test('all multi-parody page yields every submitted gid as removed', () {
    final submitted = <Gallery>[_g(21), _g(22)];
    expect(singleParodyRemovedGids(submitted, const <Gallery>[]), <int>{21, 22});
  });
}