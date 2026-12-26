import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/daily_auto_download_search_filters.dart';

class DailyAutoDownloadProfile {
  final String name;
  final List<TagData> tags;
  final String? keyword;
  final DailyAutoDownloadSearchFilters filters;

  const DailyAutoDownloadProfile({
    required this.name,
    this.tags = const [],
    this.keyword,
    this.filters = const DailyAutoDownloadSearchFilters(),
  });

  static List<DailyAutoDownloadProfile> defaultProfiles() => [
        DailyAutoDownloadProfile(
          name: 'ntr',
          keyword: 'ntr',
          filters: DailyAutoDownloadSearchFilters.defaults().copy(),
        ),
        DailyAutoDownloadProfile(
          name: 'ahegao ntr',
          keyword: 'ahegao ntr',
          filters: DailyAutoDownloadSearchFilters.defaults().copy(),
        ),
        DailyAutoDownloadProfile(
          name: 'big penis ahegao',
          keyword: 'big penis ahegao',
          filters: DailyAutoDownloadSearchFilters.defaults().copy(),
        ),
      ];

  Map<String, dynamic> toJson() => {
        'name': name,
        'keyword': keyword,
        'tags': tags
            .map((t) => {
                  'namespace': t.namespace,
                  'key': t.key,
                })
            .toList(),
        'filters': filters.toJson(),
      };

  /// [fallbackFilters] used when JSON has no `filters` (legacy configs).
  factory DailyAutoDownloadProfile.fromJson(
    Map<String, dynamic> json, {
    DailyAutoDownloadSearchFilters? fallbackFilters,
  }) {
    final filtersJson = json['filters'];
    final DailyAutoDownloadSearchFilters filters;
    if (filtersJson is Map) {
      filters = DailyAutoDownloadSearchFilters.fromJson(Map<String, dynamic>.from(filtersJson));
    } else {
      filters = (fallbackFilters ?? DailyAutoDownloadSearchFilters.defaults()).copy();
    }

    return DailyAutoDownloadProfile(
      name: json['name'] as String? ?? '',
      keyword: json['keyword'] as String?,
      tags: (json['tags'] as List?)
              ?.map((e) => TagData(
                    namespace: e['namespace'] as String? ?? '',
                    key: e['key'] as String? ?? '',
                  ))
              .toList() ??
          const [],
      filters: filters,
    );
  }

  static bool jsonHasFilters(Map<String, dynamic> json) => json['filters'] is Map;

  DailyAutoDownloadProfile copyWith({
    String? name,
    List<TagData>? tags,
    String? keyword,
    DailyAutoDownloadSearchFilters? filters,
  }) {
    return DailyAutoDownloadProfile(
      name: name ?? this.name,
      tags: tags ?? this.tags.map((t) => TagData(namespace: t.namespace, key: t.key)).toList(),
      keyword: keyword ?? this.keyword,
      filters: filters ?? this.filters.copy(),
    );
  }
}
