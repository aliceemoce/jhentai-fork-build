# sanuki 解析样本（可选）

`test/parse_sanuki_html_test.dart` 的三个用例需要真实站点页面：

| 文件 | 内容 | 断言 |
|---|---|---|
| `no_filter.html` | sanuki 列表页（未过滤） | 18 条画廊，totalCount 18 |
| `filtered.html` | 同一页带过滤条件 | 0 条，totalCount 18 |
| `mytags.html` | 我的标签页（登录态） | 存在 hidden `language:translated` |

这些页面含站点内容，不适合提交到公开仓库，所以本仓库不带样本：

- 文件存在 → 用例真跑；
- 文件缺失 → 用例 `skip`，并在报告里写明缺哪个文件。

要恢复覆盖，把上述三个文件抓下来放到本目录即可。
