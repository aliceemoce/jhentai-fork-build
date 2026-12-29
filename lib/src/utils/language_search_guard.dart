import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/search_config.dart';

/// Language namespace must not be used as a search term (用户原文：禁止搜索语言相关的标签).
class LanguageSearchGuard {
  static final RegExp _englishNs = RegExp(r'(^|[\s\-+~])language\s*:', caseSensitive: false);
  static final RegExp _chineseNs = RegExp(r'(^|[\s\-+~])语言\s*:');

  static bool isLanguageNamespace(String? namespace) {
    if (namespace == null || namespace.isEmpty) {
      return false;
    }
    final String n = namespace.trim().toLowerCase();
    return n == 'language' || n == 'l' || namespace.trim() == '语言';
  }

  static bool keywordContainsLanguageTag(String? keyword) {
    if (keyword == null || keyword.trim().isEmpty) {
      return false;
    }
    return _englishNs.hasMatch(keyword) || _chineseNs.hasMatch(keyword);
  }

  static bool tagDataIsLanguage(TagData tag) {
    return isLanguageNamespace(tag.namespace) || isLanguageNamespace(tag.translatedNamespace);
  }

  /// True when this search would query by language / 语言 / language field.
  static bool searchConfigUsesLanguageTag(SearchConfig config) {
    if (config.language != null && config.language!.trim().isNotEmpty) {
      return true;
    }
    if (keywordContainsLanguageTag(config.keyword)) {
      return true;
    }
    if (keywordContainsLanguageTag(config.computeFullKeywords())) {
      return true;
    }
    final List<TagData>? tags = config.tags;
    if (tags != null) {
      for (final TagData tag in tags) {
        if (tagDataIsLanguage(tag)) {
          return true;
        }
      }
    }
    return false;
  }
}
