import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/gallery_stats_rank_service.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

/// 与镜像详情页 `#taglist` / `#gdn` 真实结构一致的最小片段（ex.moonchan.xyz 抓取样本）。
const String _detailHtml = '''
<html><body>
<div id="gn">sample title</div>
<div id="gdn"><a href="/uploader/tester">tester</a></div>
<div id="favcount">12 times</div>
<div id="rating_count">34</div>
<div id="taglist"><table><tbody>
<tr><td class="tc">language:</td><td><div id="td_language:chinese" class="gt"><a id="ta_language:chinese" href="/tag/language:chinese">chinese</a></div></td></tr>
<tr><td class="tc">parody:</td><td><div id="td_parody:alpha" class="gt"><a href="/tag/parody:alpha">alpha</a></div></td></tr>
</tbody></table></div>
</body></html>
''';

void main() {
  test('次数搜索详情解析一次返回次数 + 标签 + 上传者（屏蔽规则可直接判定）', () {
    final parsed = EHSpiderParser.detailPage2EngagementStatsAndTags(Headers(), _detailHtml);
    expect(parsed.stats.favoriteCount, 12);
    expect(parsed.stats.ratingCount, 34);
    expect(parsed.uploader, 'tester');
    expect(parsed.tags['language']?.map((t) => t.tagData.key).toList(), ['chinese']);
    expect(parsed.tags['parody']?.map((t) => t.tagData.key).toList(), ['alpha']);
  });

  test('次数搜索详情缺上传者/标签时返回空而不抛错（取不到则放行）', () {
    final parsed = EHSpiderParser.detailPage2EngagementStatsAndTags(Headers(), '<html><body></body></html>');
    expect(parsed.stats.favoriteCount, 0);
    expect(parsed.stats.ratingCount, 0);
    expect(parsed.uploader, isNull);
    expect(parsed.tags, isEmpty);
  });

  test('次数搜索排除集合取屏蔽与多原作的并集且去重', () {
    final Set<int> excluded = statsRankExcludedGids(
      blockedGids: <int>{1, 2},
      multiParodyGids: <int>{2, 3},
    );
    expect(excluded, <int>{1, 2, 3});
    expect(statsRankExcludedGids(blockedGids: <int>{}, multiParodyGids: <int>{}), isEmpty);
  });
}