import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/utils/single_parody_rules.dart';

GalleryTag _tag(String namespace, String key) => GalleryTag(tagData: TagData(namespace: namespace, key: key));

void main() {
  group('single parody rules', () {
    test('无原作标签不算多原作', () {
      final tags = {'female': [_tag('female', 'big breasts')], 'language': [_tag('language', 'chinese')]};
      expect(parodyTagCount(tags), 0);
      expect(tagsAllowSingleParody(tags), isTrue);
      expect(tagsAreMultiParody(tags), isFalse);
    });

    test('一个原作标签是单原作', () {
      final tags = {'parody': [_tag('parody', 'naruto')]};
      expect(tagsAllowSingleParody(tags), isTrue);
      expect(tagsAreMultiParody(tags), isFalse);
    });

    test('两个及以上原作标签是多原作', () {
      final tags = {
        'parody': [_tag('parody', 'naruto'), _tag('parody', 'bleach')],
      };
      expect(parodyTagCount(tags), 2);
      expect(tagsAllowSingleParody(tags), isFalse);
      expect(tagsAreMultiParody(tags), isTrue);
    });

    test('空标签既不算单原作也不算多原作', () {
      expect(parodyTagCount({}), 0);
      expect(tagsAreMultiParody({}), isFalse);
    });
  });
}