import 'dart:collection';

import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_tag.dart';

/// 等效作者标签（F93，2026-12-22 用户确认的标准）。
///
/// 同人志标题惯用 `[作者] 标题` / `[社团 (作者)] 标题` 的写法，但站点并不保证
/// 每个画廊都有 `artist` 标签（例如 AI Generated 画廊基本没有）。这里按下面口径
/// 从标题首括号推导一个虚拟的作者标签，只在画廊本身没有 `artist` / `group` 标签时启用：
///
/// 1. 只在画廊没有 `artist` / `group` 标签时启用；
/// 2. 剥掉开头的展会/期号前缀（`(C99)`、`(C107)` 等）；
/// 3. 只看标题首括号，不往后找第二个括号；首括号是平台/格式词（Pixiv、Patreon、
///    AI Generated、DL版…）时直接放弃；
/// 4. 首括号形如 `Circle (Artist)` 时括号内当作者、括号外当社团；否则整个括号内容当作者；
/// 5. 归一化后与已有标签（artist / parody / character）对齐，对不上才补虚拟标签。
///
/// 虚拟标签写入 `artist`（以及可选的 `group`）命名空间，并带 `isEquivalent = true`，
/// 界面可据此区分（例如点击按关键词搜索而不是 `artist:"x$"` 查询）。

const String equivalentArtistNamespace = 'artist';
const String equivalentGroupNamespace = 'group';

/// 标题首括号里明显不是作者名的平台/格式词；命中即放弃（不往后找括号）。
const Set<String> _nonAuthorLeadWords = {
  'pixiv',
  'patreon',
  'fanbox',
  'fantia',
  'twitter',
  'ai generated',
  'ai-generated',
  'dl版',
  'dl',
  'digital',
  'chinese',
  'english',
  'japanese',
  'translated',
  '中文',
  '汉化',
  '漢化',
  '中国翻訳',
  '中文翻訳',
  '無修正',
  '无修正',
  'uncensored',
  'decensored',
  'mosaic',
  'sample',
  'preview',
  'webtoon',
  '全彩',
  '彩色',
  '合集',
  'mmd',
  '3d',
  'animation',
  'animated',
  'gif',
  'webp',
};

/// 展会/期号前缀，如 `(C99)`、`(C107)`、`(COMIC1☆27)`、`(例大祭20)`。
/// 只剥这类前缀；`(TheBardSpirit) [标题]` 这种普通括号不剥。
final RegExp _eventPrefixRegExp = RegExp(
  r'^\(\s*(?:c\d{2,3}|comic1[^()]*|comitia[^()]*|criteria[^()]*|例大祭[^()]*|紅楼夢[^()]*|紅楼[^()]*|歌姫[^()]*|砲雷[^()]*|せとうち[^()]*|ぷにケット[^()]*|シンデレラ[^()]*)\s*\)\s*',
  caseSensitive: false,
);

final RegExp _leadBracketRegExp = RegExp(r'^\[([^\[\]]{1,100})\]\s*');
final RegExp _circleArtistRegExp = RegExp(r'^(.*?)\s*[（(]\s*([^()（）]{1,60})\s*[)）]\s*$');
final RegExp _multiSpaceRegExp = RegExp(r'\s+');

/// 站点详情页/标签串里 `group`、`artist` 排在 `male` / `female` / `other` 等之前。
const Set<String> _tailNamespaces = {'male', 'female', 'mixed', 'other', 'temp'};

class EquivalentArtist {
  final String artist;
  final String? group;

  const EquivalentArtist({required this.artist, this.group});

  @override
  String toString() => 'EquivalentArtist{artist: $artist, group: $group}';
}

/// 归一化：全角 ASCII → 半角、空白折叠、小写。
String normalizeEquivalentName(String name) {
  return _toHalfWidth(name).replaceAll(_multiSpaceRegExp, ' ').trim().toLowerCase();
}

/// 标题首括号解析出的等效作者；首括号不是作者（无括号、平台/格式词、与已有
/// `parody`/`character` 标签同名等）时返回 null。
EquivalentArtist? parseEquivalentArtistFromTitle(
  String title, {
  Iterable<String> excludedNames = const [],
}) {
  String rest = _toHalfWidth(title).trimLeft();
  if (rest.isEmpty) {
    return null;
  }

  while (true) {
    final RegExpMatch? event = _eventPrefixRegExp.firstMatch(rest);
    if (event == null) {
      break;
    }
    rest = rest.substring(event.end).trimLeft();
  }

  final RegExpMatch? lead = _leadBracketRegExp.firstMatch(rest);
  if (lead == null) {
    return null;
  }

  final String content = lead.group(1)!.trim();
  if (content.isEmpty || _isNonAuthorWord(content)) {
    return null;
  }

  String artist = content;
  String? group;
  final RegExpMatch? circleArtist = _circleArtistRegExp.firstMatch(content);
  if (circleArtist != null) {
    final String outer = circleArtist.group(1)!.trim();
    final String inner = circleArtist.group(2)!.trim();
    if (outer.isNotEmpty &&
        inner.isNotEmpty &&
        normalizeEquivalentName(outer) != normalizeEquivalentName(inner) &&
        !_isNonAuthorWord(inner)) {
      artist = inner;
      group = _isNonAuthorWord(outer) ? null : outer;
    }
  }

  if (_isNonAuthorWord(artist)) {
    return null;
  }

  if (excludedNames.isNotEmpty) {
    final String artistNorm = normalizeEquivalentName(artist);
    final String artistCompact = artistNorm.replaceAll(' ', '');
    for (final String raw in excludedNames) {
      final String excludedNorm = normalizeEquivalentName(raw);
      if (excludedNorm.isEmpty) {
        continue;
      }
      if (excludedNorm == artistNorm || excludedNorm.replaceAll(' ', '') == artistCompact) {
        return null;
      }
    }
  }

  return EquivalentArtist(artist: artist, group: group);
}

/// 画廊是否已有站点标签里的 `artist` 或 `group`。
bool hasArtistOrGroupTags(Map<String, List<GalleryTag>> tags) {
  final bool hasArtist = tags[equivalentArtistNamespace]?.isNotEmpty ?? false;
  final bool hasGroup = tags[equivalentGroupNamespace]?.isNotEmpty ?? false;
  return hasArtist || hasGroup;
}

/// 给标签表补虚拟等效作者标签（含 `[Circle (Artist)]` 的社团）。
///
/// 以下情况不改动并返回 false：
/// - 标签表为空（极简/缩略图列表本来就不带标签，不能因虚拟标签破坏 `tags.isEmpty` 判定）；
/// - 已有 `artist` / `group` 标签；
/// - 标题首括号解析不出作者，或与已有 `parody` / `character` 标签同名。
bool applyEquivalentArtistTag(Map<String, List<GalleryTag>> tags, String title) {
  if (tags.isEmpty || hasArtistOrGroupTags(tags)) {
    return false;
  }

  final Set<String> excludedNames = {};
  for (final String namespace in const ['parody', 'character']) {
    for (final GalleryTag tag in tags[namespace] ?? const <GalleryTag>[]) {
      excludedNames.add(tag.tagData.key);
    }
  }

  final EquivalentArtist? parsed = parseEquivalentArtistFromTitle(title, excludedNames: excludedNames);
  if (parsed == null) {
    return false;
  }

  final List<GalleryTag> groupTags = parsed.group == null
      ? const []
      : [
          GalleryTag(
            tagData: TagData(namespace: equivalentGroupNamespace, key: parsed.group!),
            isEquivalent: true,
          ),
        ];
  final List<GalleryTag> artistTags = [
    GalleryTag(
      tagData: TagData(namespace: equivalentArtistNamespace, key: parsed.artist),
      isEquivalent: true,
    ),
  ];

  final LinkedHashMap<String, List<GalleryTag>> ordered = LinkedHashMap();
  bool inserted = false;
  for (final MapEntry<String, List<GalleryTag>> entry in tags.entries) {
    if (!inserted && _tailNamespaces.contains(entry.key)) {
      if (groupTags.isNotEmpty) {
        ordered[equivalentGroupNamespace] = groupTags;
      }
      ordered[equivalentArtistNamespace] = artistTags;
      inserted = true;
    }
    ordered[entry.key] = entry.value;
  }
  if (!inserted) {
    if (groupTags.isNotEmpty) {
      ordered[equivalentGroupNamespace] = groupTags;
    }
    ordered[equivalentArtistNamespace] = artistTags;
  }

  tags
    ..clear()
    ..addAll(ordered);
  return true;
}

bool _isNonAuthorWord(String content) {
  final String norm = normalizeEquivalentName(content);
  if (norm.isEmpty || _nonAuthorLeadWords.contains(norm)) {
    return true;
  }

  // 「Pixiv & Fanbox」「Pixiv/Fanbox」「Pixiv Fanbox」这类由噪声词组合的括号
  final List<String> parts = norm.split(RegExp(r'\s*(?:&|/|,|\+|and)\s*|\s+')).where((part) => part.isNotEmpty).toList();
  return parts.isNotEmpty && parts.every(_nonAuthorLeadWords.contains);
}

String _toHalfWidth(String input) {
  final StringBuffer buffer = StringBuffer();
  for (final int rune in input.runes) {
    if (rune == 0x3000) {
      buffer.writeCharCode(0x20);
    } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}