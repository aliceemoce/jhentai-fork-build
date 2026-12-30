import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_tag.dart';

/// E-Hentai 账号「Excluded Languages」（`/uconfig.php` 的 `#xlasel`，复选框
/// `xl_<mask>`）的本地复刻：镜像浏览使用匿名镜像请求，E 站账号级语言过滤
/// （服务端按登录账号执行）不会生效，只能在本地按同一套掩码判定。
///
/// 掩码编码：低字节是语言码（English=1、Chinese=10…Other=255，Japanese=0），
/// `+1024` 表示 Translated、`+2048` 表示 Rewrite；某语言勾选「全部」时会同时
/// 勾选 original / translated / rewrite 三档。
const int ehLanguageTranslatedFlag = 1024;
const int ehLanguageRewriteFlag = 2048;
const int ehLanguageOtherCode = 255;

/// 语言标签 key -> `xl_*` 语言码。日语原版在账号设置里没有可勾选项（不可排除），固定 0。
const Map<String, int> ehExcludedLanguageBaseCodes = <String, int>{
  'japanese': 0,
  'english': 1,
  'chinese': 10,
  'dutch': 20,
  'french': 30,
  'german': 40,
  'hungarian': 50,
  'italian': 60,
  'korean': 70,
  'polish': 80,
  'portuguese': 90,
  'russian': 100,
  'spanish': 110,
  'thai': 120,
  'vietnamese': 130,
  'other': 255,
};

/// 按账号 Excluded Languages 掩码判断一组 language 标签 key 是否命中过滤。
/// 画廊可能同时带多个语言标签（如 `japanese` + `chinese`，或
/// `chinese` + `english` + `japanese` + `translated`）：只要任一语言组合命中
/// 已排除档位就过滤；`translated`/`rewrite` 与所有基础语言标签分别组合判断。
bool isLanguageTagKeysExcludedByAccountFilter(Iterable<String> languageTagKeys, Set<int> excludedMasks) {
  if (excludedMasks.isEmpty) {
    return false;
  }

  bool translated = false;
  bool rewrite = false;
  final Set<int> baseCodes = <int>{};
  for (final String rawKey in languageTagKeys) {
    final String key = rawKey.trim().toLowerCase();
    if (key.isEmpty) {
      continue;
    }
    if (key == 'translated') {
      translated = true;
      continue;
    }
    if (key == 'rewrite') {
      rewrite = true;
      continue;
    }
    baseCodes.add(ehExcludedLanguageBaseCodes[key] ?? ehLanguageOtherCode);
  }

  bool matchesBase(int baseCode) {
    if (translated && excludedMasks.contains(baseCode + ehLanguageTranslatedFlag)) {
      return true;
    }
    if (rewrite && excludedMasks.contains(baseCode + ehLanguageRewriteFlag)) {
      return true;
    }
    if (!translated && !rewrite && baseCode != 0 && excludedMasks.contains(baseCode)) {
      return true;
    }
    return false;
  }

  /// 没有基础语言标签：原版按日语原版处理（不可排除）；只有 translated/rewrite
  /// 的按日语翻译/改写档判定。
  if (baseCodes.isEmpty) {
    return (translated || rewrite) && matchesBase(0);
  }
  return baseCodes.any(matchesBase);
}

/// 画廊是否应被账号 Excluded Languages 过滤隐藏。
/// 列表未带回标签（`tags` 为空）时无法判定，先放行，由详情页补全标签后再判。
bool isGalleryExcludedByAccountLanguageFilter(Gallery gallery, Set<int> excludedMasks) {
  if (excludedMasks.isEmpty || gallery.tags.isEmpty) {
    return false;
  }
  final List<GalleryTag> languageTags = gallery.tags['language'] ?? const <GalleryTag>[];
  return isLanguageTagKeysExcludedByAccountFilter(
    languageTags.map((GalleryTag tag) => tag.tagData.key),
    excludedMasks,
  );
}
