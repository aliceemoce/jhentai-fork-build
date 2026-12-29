import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

/// 账号 My Tags 页（E-Hentai/ExHentai `/mytags?tagset=1`）的真实 DOM 结构片段：
/// 用来锁住「镜像模式下刷新账号 Hidden 标签 → 转本地 site_hidden_sync 规则」的解析口径。
const String _myTagsHtml = '''
<html><head><title>ExHentai.org</title></head><body>
<div class="stuffbox" id="outer">
<script type="text/javascript">
var api_url = "https://s.exhentai.org/api.php";
var apiuid = 1000001;
var apikey = "0123456789abcdef0123";
</script>
<form id="tagset_form" action="" method="post">
<div id="tagset_outer">
<div><input type="button" value="Rename" /></div>
<div><select onchange="change_tagset(this.value)"><option value="1" selected="selected">Tagset #1 (3)</option></select></div>
<div><input type="checkbox" name="tagset_enable" id="tagset_enable" checked="checked" /></div>
<input type="text" id="tagcolor" value="" />
</div>
</form>
<form id="usertag_form" action="" method="post">
<div id="usertags_outer">
<div id="usertag_0">
<div><input type="text" id="tagname_new" name="tagname_new" value="" /></div>
<div><input type="checkbox" id="tagwatch_0" /></div>
<div><input type="checkbox" id="taghide_0" /></div>
</div>
<div id="usertag_1058">
<div><a href="https://exhentai.org/tag/language:english"><div id="tagpreview_1058" class="gt" title="language:english">english</div></a></div>
<div><input type="checkbox" id="tagwatch_1058" /></div>
<div><input type="checkbox" id="taghide_1058" checked="checked" /></div>
<input type="text" id="tagcolor_1058" value="" />
<input type="text" id="tagweight_1058" value="10" />
</div>
<div id="usertag_1144">
<div><a href="https://exhentai.org/tag/female:corpse"><div id="tagpreview_1144" class="gt" title="female:corpse">corpse</div></a></div>
<div><input type="checkbox" id="tagwatch_1144" /></div>
<div><input type="checkbox" id="taghide_1144" checked="checked" /></div>
<input type="text" id="tagcolor_1144" value="" />
<input type="text" id="tagweight_1144" value="10" />
</div>
<div id="usertag_3828">
<div><a href="https://exhentai.org/tag/other:3d"><div id="tagpreview_3828" class="gt" title="other:3d">3d</div></a></div>
<div><input type="checkbox" id="tagwatch_3828" checked="checked" /></div>
<div><input type="checkbox" id="taghide_3828" /></div>
<input type="text" id="tagcolor_3828" value="" />
<input type="text" id="tagweight_3828" value="0" />
</div>
</div>
</form>
</div></body></html>
''';

void main() {
  test('解析账号我的标签：Hidden 与 Watched 分开识别，模板行不计入', () {
    final page = EHSpiderParser.myTagsPage2TagSetNamesAndTagSetsAndApikey(Headers(), _myTagsHtml);

    expect(page.tagSetEnable, isTrue);
    expect(page.tagSets, [(number: 1, name: 'Tagset #1 (3)')]);
    expect(page.apikey, '0123456789abcdef0123');

    final hidden = page.tags.where((t) => t.hidden).map((t) => '${t.tagData.namespace}:${t.tagData.key}').toList();
    final watched = page.tags.where((t) => t.watched).map((t) => '${t.tagData.namespace}:${t.tagData.key}').toList();

    expect(hidden, ['language:english', 'female:corpse']);
    expect(watched, ['other:3d']);
    expect(page.tags.length, 3);
  });
}