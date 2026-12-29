import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

/// EH exact-tag suffix $ inside quotes ("sanuki$") or unquoted (sanuki$).
final RegExp _exactTagSearchTextPattern = RegExp(
  r'([a-zA-Z]+):(?:"[^"]*\$"|[^\s"]+\$)',
);

/// Same token but only when not already weak-prefixed (dual-channel strong leg).
final RegExp _strongExactTagToken = RegExp(
  r'''(?<![\w:])(?<!weak:)([a-zA-Z]+):"([^"]+)\$"''',
);

/// Exact tag token present (artist:"sanuki$" etc.), including weak:artist:"…$".
bool searchConfigHasExactTagToken(SearchConfig config) {
  if (config.searchType != SearchType.gallery && config.searchType != SearchType.watched) {
    return false;
  }
  final String full = config.computeFullKeywords();
  if (full.trim().isEmpty) {
    return false;
  }
  return _exactTagSearchTextPattern.hasMatch(full);
}

/// Exact tag token: namespace:"key$" (optional existing weak: prefix).
final RegExp _exactTagToken = RegExp(
  r'''(?<![\w:])(?:weak:)?([a-zA-Z]+):"([^"]+)\$"''',
);

/// EH hides exact-tag hits unless site filters are disabled (f_sft/f_sfu/f_sfl).
SearchConfig withExactTagSiteFiltersIfNeeded(SearchConfig config) {
  if (searchConfigHasExactTagToken(config)) {
    return withWeakSearchSiteFilters(config);
  }
  return config;
}

/// Whether this gallery search should also hit the site weak-tag channel.
bool searchConfigNeedsWeakDualChannel(SearchConfig config) {
  if (!preferenceSetting.includeWeakTagSearch.value) {
    return false;
  }
  final String full = config.computeFullKeywords();
  if (full.trim().isEmpty) {
    return false;
  }
  return _strongExactTagToken.hasMatch(full);
}

/// Rewrite exact tag tokens to the weak channel; leave other words untouched.
String applyWeakChannelToExactTags(String input) {
  return input.replaceAllMapped(_exactTagToken, (Match m) {
    final String whole = m.group(0)!;
    if (whole.startsWith('weak:')) {
      return whole;
    }
    return 'weak:$whole';
  });
}

SearchConfig buildWeakChannelSearchConfig(SearchConfig strong) {
  final String full = strong.computeFullKeywords();
  final String weakKeywords = applyWeakChannelToExactTags(full);
  return strong.copyWith(
    keyword: weakKeywords,
    tags: [],
  );
}

/// Exact-tag weak dual-channel must hit EH like the site weak channel: disable site filters.
SearchConfig withWeakSearchSiteFilters(SearchConfig config) {
  return config.copyWith(
    disableFilterForLanguage: true,
    disableFilterForUploader: true,
    disableFilterForTags: true,
  );
}

/// Strong hits first; weak-only galleries appended. Dedup by gid.
List<Gallery> mergeStrongPreferredGalleries(List<Gallery> strong, List<Gallery> weak) {
  final Set<int> seen = <int>{};
  final List<Gallery> out = <Gallery>[];
  for (final Gallery g in strong) {
    if (seen.add(g.gid)) {
      out.add(g);
    }
  }
  for (final Gallery g in weak) {
    if (seen.add(g.gid)) {
      out.add(g);
    }
  }
  return out;
}
