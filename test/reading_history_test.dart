import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/utils/reading_history_util.dart';

Gallery _g(int gid) {
  return Gallery(
    galleryUrl: GalleryUrl(isEH: true, gid: gid, token: '0123456789'),
    title: 't$gid',
    category: 'Doujinshi',
    cover: GalleryImage(url: 'https://example.com/$gid.jpg'),
    rating: 4.0,
    hasRated: false,
    publishTime: '2026-01-01 00:00',
    isExpunged: false,
    tags: LinkedHashMap<String, List<GalleryTag>>(),
  );
}

void main() {
  group('reading history helpers', () {
    test('parseHistoryTagString keeps namespace:key entries only', () {
      expect(
        parseHistoryTagString('female:big breasts, invalid, ,artist:someone, :x, female:'),
        <String>['female:big breasts', 'artist:someone'],
      );
      expect(parseHistoryTagString(null), isEmpty);
      expect(parseHistoryTagString(''), isEmpty);
    });

    test('pickValidGalleryUrl chooses the first parsable E-Hentai url', () {
      expect(
        pickValidGalleryUrl(<String?>[
          null,
          '',
          'not-a-url',
          'https://exhentai.org/g/4403892/df4b7242e6/',
          'https://e-hentai.org/g/1/aaaaaaaaaa/',
        ]),
        'https://exhentai.org/g/4403892/df4b7242e6/',
      );
      expect(pickValidGalleryUrl(<String?>[null, 'bad']), isNull);
    });

    test('buildReadingHistoryModel builds from reader / downloaded metadata', () {
      final model = buildReadingHistoryModel(
        gid: 4403892,
        galleryUrlCandidates: <String?>['bad', 'https://exhentai.org/g/4403892/df4b7242e6/'],
        title: 'Book Title',
        coverUrl: 'https://example.com/cover.webp',
        category: 'Misc',
        pageCount: 42,
        uploader: 'uploader',
        publishTime: '2026-12-14 10:00',
        tagString: 'female:big breasts,artist:someone',
      );

      expect(model, isNotNull);
      expect(model!.galleryUrl.gid, 4403892);
      expect(model.galleryUrl.token, 'df4b7242e6');
      expect(model.title, 'Book Title');
      expect(model.coverUrl, 'https://example.com/cover.webp');
      expect(model.category, 'Misc');
      expect(model.pageCount, 42);
      expect(model.uploader, 'uploader');
      expect(model.publishTime, '2026-12-14 10:00');
      expect(model.tags, <String>['female:big breasts', 'artist:someone']);
    });

    test('buildReadingHistoryModel falls back to token and rejects unknown url', () {
      final model = buildReadingHistoryModel(gid: 123, token: '0123456789', title: 'x');
      expect(model, isNotNull);
      expect(model!.galleryUrl.url, 'https://e-hentai.org/g/123/0123456789/');

      expect(buildReadingHistoryModel(gid: 0, token: '0123456789'), isNull);
      expect(buildReadingHistoryModel(gid: 123, token: 'short'), isNull);
      expect(buildReadingHistoryModel(gid: 123), isNull);
    });

    test('moveGalleryToFront moves an existing gallery to top without duplicates', () {
      final List<Gallery> galleries = <Gallery>[_g(1), _g(2), _g(3)];

      expect(moveGalleryToFront(galleries, _g(3)), isTrue);
      expect(galleries.map((Gallery g) => g.gid).toList(), <int>[3, 1, 2]);

      expect(moveGalleryToFront(galleries, _g(3)), isFalse);
      expect(galleries.map((Gallery g) => g.gid).toList(), <int>[3, 1, 2]);

      expect(moveGalleryToFront(galleries, _g(4)), isTrue);
      expect(galleries.map((Gallery g) => g.gid).toList(), <int>[4, 3, 1, 2]);
    });
  });
}