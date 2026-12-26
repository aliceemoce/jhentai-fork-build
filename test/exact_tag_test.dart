import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/utils/weak_tag_search_util.dart';

void main() {
  test('exact tag detection', () {
    final c = SearchConfig(keyword: 'artist:"sanuki\$"');
    expect(c.computeFullKeywords(), 'artist:"sanuki\$"');
    expect(searchConfigHasExactTagToken(c), isTrue);
    final p = withExactTagSiteFiltersIfNeeded(c).toQueryParameters();
    expect(p['f_sft'], 'on');
    expect(p['f_sfu'], 'on');
    expect(p['f_sfl'], 'on');
  });

  test('skipsOnlineHiddenRules only when user enables all three disable toggles', () {
    final off = SearchConfig(keyword: 'artist:"sanuki\$"');
    expect(off.skipsOnlineHiddenRules, isFalse);

    final on = SearchConfig(
      keyword: 'artist:"sanuki\$"',
      disableFilterForLanguage: true,
      disableFilterForUploader: true,
      disableFilterForTags: true,
    );
    expect(on.skipsOnlineHiddenRules, isTrue);
    expect(on.disableFilterForTags, isTrue);
    final p = on.toQueryParameters();
    expect(p['f_sft'], 'on');
  });
}
