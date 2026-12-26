import 'dart:collection';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/utils/equivalent_artist_util.dart';

GalleryTag _tag(String namespace, String key, {bool equivalent = false}) =>
    GalleryTag(tagData: TagData(namespace: namespace, key: key), isEquivalent: equivalent);

LinkedHashMap<String, List<GalleryTag>> _tags(Map<String, List<String>> raw) {
  return LinkedHashMap<String, List<GalleryTag>>.of({
    for (final MapEntry<String, List<String>> entry in raw.entries)
      entry.key: entry.value.map((key) => _tag(entry.key, key)).toList(),
  });
}

void main() {
  group('parseEquivalentArtistFromTitle', () {
    test('[作者] 标题 取首括号内容', () {
      final EquivalentArtist? parsed = parseEquivalentArtistFromTitle('[Mitora] Afternoon with her [AI Generated]');
      expect(parsed?.artist, 'Mitora');
      expect(parsed?.group, isNull);
    });

    test('[社团 (作者)] 括号内是作者，括号外是社团', () {
      final EquivalentArtist? parsed = parseEquivalentArtistFromTitle(
        '[Hyper Houbokujou (Hitsujinx)] Noble Witch and the NTR Curse [English] [Digital] [Censored]',
      );
      expect(parsed?.artist, 'Hitsujinx');
      expect(parsed?.group, 'Hyper Houbokujou');
    });

    test('剥掉开头展会/期号前缀后再取首括号', () {
      expect(parseEquivalentArtistFromTitle('(C99) [Hyper Houbokujou (Hitsujinx)] Noble')?.artist, 'Hitsujinx');
      expect(parseEquivalentArtistFromTitle('(C107) [Mitora] Title')?.artist, 'Mitora');
      expect(parseEquivalentArtistFromTitle('(COMIC1☆27) [れんじれんじ (ノベジカズヲ)] Title')?.artist, 'ノベジカズヲ');
    });

    test('普通括号前缀不当展会前缀处理', () {
      expect(parseEquivalentArtistFromTitle('(TheBardSpirit) [Some Title] (Patreon)'), isNull);
    });

    test('日文/全角括号也能解析', () {
      expect(parseEquivalentArtistFromTitle('[タツキチ] Melusine ga Mama ni Naru Made')?.artist, 'タツキチ');
      expect(parseEquivalentArtistFromTitle('［Mitora］ Afternoon')?.artist, 'Mitora');
      expect(parseEquivalentArtistFromTitle('[社团（作者）] 标题')?.artist, '作者');
    });

    test('平台/格式词首括号直接放弃，不往后找第二个括号', () {
      expect(parseEquivalentArtistFromTitle('[Pixiv] にぃるにうむ (99338112) [AI Generated] Part.02'), isNull);
      expect(parseEquivalentArtistFromTitle('[Patreon] Some Creator Title'), isNull);
      expect(parseEquivalentArtistFromTitle('[AI Generated] Toratora - Title'), isNull);
      expect(parseEquivalentArtistFromTitle('[AI-Generated] Some Title'), isNull);
      expect(parseEquivalentArtistFromTitle('[Pixiv & Fanbox] 真理-Mari Title'), isNull);
      expect(parseEquivalentArtistFromTitle('[Pixiv/Fanbox] 真理-Mari Title'), isNull);
      expect(parseEquivalentArtistFromTitle('[DL版] [Some Artist] Title'), isNull);
      expect(parseEquivalentArtistFromTitle('[Pixiv] [Some Artist] Title'), isNull);
      expect(parseEquivalentArtistFromTitle('［pixiv］ Some Title'), isNull);
    });

    test('标题没有首括号时返回 null', () {
      expect(parseEquivalentArtistFromTitle('Toratora - Chizuru NTR'), isNull);
      expect(parseEquivalentArtistFromTitle('aly [AI Generated]'), isNull);
      expect(parseEquivalentArtistFromTitle(''), isNull);
    });

    test('与已有 parody/character 标签同名时不算作者', () {
      expect(parseEquivalentArtistFromTitle('[Blue Archive] Tachibana Hikari', excludedNames: ['Blue Archive']), isNull);
      expect(parseEquivalentArtistFromTitle('[BlueArchive] Tachibana Hikari', excludedNames: ['blue archive']), isNull);
      expect(parseEquivalentArtistFromTitle('[Blue Archive] Tachibana Hikari', excludedNames: ['original']), isNotNull);
    });
  });

  group('applyEquivalentArtistTag', () {
    test('无 artist/group 标签时补虚拟作者标签，并排在人物标签之前', () {
      final LinkedHashMap<String, List<GalleryTag>> tags = _tags({
        'language': ['chinese', 'translated'],
        'parody': ['original'],
        'female': ['big breasts'],
        'male': ['sole male'],
        'other': ['ai generated'],
      });

      expect(applyEquivalentArtistTag(tags, '[Mitora] Afternoon with her [AI Generated]'), isTrue);
      expect(tags.keys.toList(), ['language', 'parody', 'artist', 'female', 'male', 'other']);
      expect(tags['artist']!.single.tagData.key, 'Mitora');
      expect(tags['artist']!.single.tagData.namespace, 'artist');
      expect(tags['artist']!.single.isEquivalent, isTrue);
    });

    test('[社团 (作者)] 同时补 group 与 artist 虚拟标签', () {
      final LinkedHashMap<String, List<GalleryTag>> tags = _tags({
        'parody': ['original'],
        'female': ['glasses'],
      });

      expect(applyEquivalentArtistTag(tags, '[れんじれんじ (ノベジカズヲ)] Title'), isTrue);
      expect(tags.keys.toList(), ['parody', 'group', 'artist', 'female']);
      expect(tags['group']!.single.tagData.key, 'れんじれんじ');
      expect(tags['group']!.single.isEquivalent, isTrue);
      expect(tags['artist']!.single.tagData.key, 'ノベジカズヲ');
    });

    test('已有 artist 或 group 标签时不补', () {
      final LinkedHashMap<String, List<GalleryTag>> withArtist = _tags({
        'artist': ['someone'],
        'female': ['glasses'],
      });
      expect(applyEquivalentArtistTag(withArtist, '[Mitora] Title'), isFalse);
      expect(withArtist['artist']!.single.tagData.key, 'someone');
      expect(withArtist.containsKey('group'), isFalse);

      final LinkedHashMap<String, List<GalleryTag>> withGroup = _tags({
        'group': ['some circle'],
        'female': ['glasses'],
      });
      expect(applyEquivalentArtistTag(withGroup, '[Mitora] Title'), isFalse);
      expect(withGroup.containsKey('artist'), isFalse);
    });

    test('空标签表不补（避免破坏 tags.isEmpty 的标签回填判定）', () {
      final LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap();
      expect(applyEquivalentArtistTag(tags, '[Mitora] Title'), isFalse);
      expect(tags, isEmpty);
    });

    test('首括号是平台/格式词或与 parody 标签同名时不补', () {
      final LinkedHashMap<String, List<GalleryTag>> comic = _tags({
        'parody': ['blue archive'],
        'female': ['halo'],
      });
      expect(applyEquivalentArtistTag(comic, '[Blue Archive] Tachibana Hikari [AI Generated]'), isFalse);
      expect(comic.containsKey('artist'), isFalse);

      final LinkedHashMap<String, List<GalleryTag>> pixiv = _tags({
        'other': ['ai generated'],
      });
      expect(applyEquivalentArtistTag(pixiv, '[Pixiv] にぃるにうむ (99338112) [AI Generated]'), isFalse);
      expect(pixiv.containsKey('artist'), isFalse);
    });

    test('重复调用幂等', () {
      final LinkedHashMap<String, List<GalleryTag>> tags = _tags({
        'parody': ['original'],
      });
      expect(applyEquivalentArtistTag(tags, '[Mitora] Title'), isTrue);
      expect(applyEquivalentArtistTag(tags, '[Mitora] Title'), isFalse);
      expect(tags['artist']!, hasLength(1));
      expect(tags['artist']!.single.tagData.key, 'Mitora');
    });
  });

  group('GalleryTag.isEquivalent 序列化', () {
    test('虚拟标签的 isEquivalent 会写入 JSON 并还原', () {
      final GalleryTag tag = _tag('artist', 'Mitora', equivalent: true);
      final GalleryTag restored = GalleryTag.fromJson(tag.toJson());
      expect(restored.isEquivalent, isTrue);
      expect(restored.tagData.key, 'Mitora');
    });

    test('普通标签 JSON 不新增字段且还原为 false', () {
      final GalleryTag tag = _tag('artist', 'someone');
      expect(tag.toJson().containsKey('isEquivalent'), isFalse);
      expect(GalleryTag.fromJson(tag.toJson()).isEquivalent, isFalse);
    });
  });
}