import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/read_image_cache_key.dart';

void main() {
  group('computeReadImageCacheKey', () {
    test('mirror /c2/<token>/<gid>-<page>.webp is stable across tokens', () {
      final String a = computeReadImageCacheKey(
        url: 'https://proxy.4545810.xyz/c2/fr8kw0dggs3pbj1ath/3937826-2.webp'
            '?proxy_host=praogxqcch.hath.network&proxy_scheme=https',
        gid: 3937826,
      );
      final String b = computeReadImageCacheKey(
        url: 'https://proxy.other.example/c2/differenttoken12345/3937826-2.webp'
            '?proxy_host=other.hath.network&proxy_scheme=https',
        gid: 3937826,
      );
      expect(a, 'read-image:3937826:2:webp');
      expect(b, a);
    });

    test('gallery page file uses gallery gid from widget or path', () {
      expect(
        computeReadImageCacheKey(url: 'https://i.nhentai.net/galleries/123456/7.webp', gid: 999),
        'read-image:999:7:webp',
      );
      expect(
        computeReadImageCacheKey(url: 'https://i.nhentai.net/galleries/123456/7.webp'),
        'read-image:123456:7:webp',
      );
    });

    test('url fallback drops volatile keystamp/fileindex query but keeps identity', () {
      final String a = computeReadImageCacheKey(
        url: 'https://i.example.com/fullimg/abc/001.webp?keystamp=111-aaa&fileindex=0',
      );
      final String b = computeReadImageCacheKey(
        url: 'https://i.example.com/fullimg/abc/001.webp?keystamp=222-bbb&fileindex=0',
      );
      expect(a, b);
      expect(a, 'read-image:url:https://i.example.com/fullimg/abc/001.webp');
    });

    test('url fallback keeps meaningful query params sorted', () {
      final String a = computeReadImageCacheKey(
        url: 'https://img.example.com/view?b=2&a=1&keystamp=x',
      );
      final String b = computeReadImageCacheKey(
        url: 'https://img.example.com/view?a=1&b=2&keystamp=y',
      );
      expect(a, b);
      expect(a, 'read-image:url:https://img.example.com/view?a=1&b=2');
    });

    test('cloud key reuses legacy F87 Google Drive fileId key', () {
      expect(
        computeCloudReadImageCacheKey('gdrive:fileId123/001.webp'),
        'fileId123',
      );
      expect(
        computeCloudReadImageCacheKey('gdrive:fileId123/other-name.webp'),
        'fileId123',
      );
    });
  });
}