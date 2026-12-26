import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/single_parody_filter_util.dart';

/// 与镜像详情页 `#taglist` / `#gdn` 真实结构一致的最小片段（ex.moonchan.xyz 抓取样本）。
const String _mirrorDetailHtml = '''
<html><body>
<div id="gmid"><div id="gdn"><a href="/uploader/tester">tester</a></div></div>
<div id="taglist"><table><tbody>
<tr><td class="tc">language:</td><td><div id="td_language:chinese" class="gt" style="opacity:1.0"><a id="ta_language:chinese" href="/tag/language:chinese" class="">chinese</a></div></td></tr>
<tr><td class="tc">parody:</td><td><div id="td_parody:alpha" class="gt" style="opacity:1.0"><a href="/tag/parody:alpha" class="">alpha</a></div><div id="td_parody:beta" class="gt" style="opacity:1.0"><a href="/tag/parody:beta" class="">beta</a></div></td></tr>
<tr><td class="tc">female:</td><td><div id="td_female:very_long_hair" class="gtl" style="opacity:1.0"><a href="/tag/female:very_long_hair" class="">very long hair</a></div></td></tr>
</tbody></table></div>
</body></html>
''';

Gallery _g(int gid, {List<String> parodyKeys = const [], bool emptyTags = false}) {
  final LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap<String, List<GalleryTag>>();
  if (!emptyTags) {
    if (parodyKeys.isNotEmpty) {
      tags['parody'] = parodyKeys.map((String k) => GalleryTag(tagData: TagData(namespace: 'parody', key: k))).toList();
    } else {
      tags['language'] = [GalleryTag(tagData: TagData(namespace: 'language', key: 'chinese'))];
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
  test('镜像详情页解析出 #taglist 标签与 #gdn 上传者', () {
    final parsed = EHSpiderParser.detailPage2TagsAndUploader(Headers(), _mirrorDetailHtml);
    expect(parsed.uploader, 'tester');
    expect(parsed.tags['language']?.map((t) => t.tagData.key).toList(), ['chinese']);
    expect(parsed.tags['parody']?.map((t) => t.tagData.key).toList(), ['alpha', 'beta']);
    expect(parsed.tags['female']?.map((t) => t.tagData.key).toList(), ['very long hair']);
  });

  test('镜像后台单原作判定：多原作丢弃，单原作保留', () {
    final kept = filterMirrorSingleParodyByTags([
      _g(1, parodyKeys: ['alpha', 'beta']),
      _g(2, parodyKeys: ['alpha']),
      _g(3),
    ]);
    expect(kept.map((g) => g.gid).toList(), [2, 3]);
  });

  test('镜像后台单原作判定：取不到标签的画廊一律保留，不删空列表', () {
    final kept = filterMirrorSingleParodyByTags([_g(11, emptyTags: true), _g(12, parodyKeys: ['a', 'b'])]);
    expect(kept.map((g) => g.gid).toList(), [11]);
  });

  test('镜像后台单原作判定：空列表原样返回', () {
    expect(filterMirrorSingleParodyByTags(const <Gallery>[]), isEmpty);
  });
}