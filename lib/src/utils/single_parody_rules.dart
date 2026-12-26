import 'package:jhentai/src/model/gallery_tag.dart';

/// 单原作判定的纯规则：全部入口（列表、次数搜索、详情页判定）共用同一口径。
/// 0 个原作标签 = 无原作标签，不算多原作；≥2 个原作标签才算多原作。
const String parodyNamespace = 'parody';

int parodyTagCount(Map<String, List<GalleryTag>> tags) => tags[parodyNamespace]?.length ?? 0;

bool tagsAllowSingleParody(Map<String, List<GalleryTag>> tags) => parodyTagCount(tags) <= 1;

bool tagsAreMultiParody(Map<String, List<GalleryTag>> tags) => parodyTagCount(tags) > 1;