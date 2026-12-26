import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/gallery_title_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

void main() {
  group('GalleryTitleService', () {
    late GalleryTitleService service;
    late bool originalPreference;

    setUp(() {
      service = GalleryTitleService();
      originalPreference = preferenceSetting.preferJapaneseTitle.value;
    });

    tearDown(() {
      preferenceSetting.preferJapaneseTitle.value = originalPreference;
    });

    test('defaults to the Japanese title when known', () {
      service.remember(gid: 100, japanese: '日本語タイトル', english: 'English Title');

      expect(service.display(100, 'Fallback'), '日本語タイトル');
      expect(service.japaneseOf(100), '日本語タイトル');
      expect(service.englishOf(100), 'English Title');
    });

    test('falls back to the caller title until a Japanese title is learned', () {
      expect(service.display(200, 'English Only'), 'English Only');
      expect(service.display(200, 'English Only'), 'English Only');
    });

    test('switches to English when the preference is off, keeping both', () {
      service.remember(gid: 300, japanese: '日本語', english: 'English');
      preferenceSetting.preferJapaneseTitle.value = false;

      expect(service.display(300, 'Fallback'), 'English');
      expect(service.secondaryOf(300), '日本語');

      preferenceSetting.preferJapaneseTitle.value = true;
      expect(service.display(300, 'Fallback'), '日本語');
      expect(service.secondaryOf(300), 'English');
    });

    test('ignores empty titles and non-positive gids', () {
      service.remember(gid: 0, japanese: 'x');
      service.remember(gid: 400, japanese: '  ', english: '');

      expect(service.display(400, 'Fallback'), 'Fallback');
      expect(service.japaneseOf(0), isNull);
    });
  });
}