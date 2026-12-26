import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop_thumbnail/desktop_thumbnail_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mobile_v2/search_page_mobile_v2_logic.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/pages/stats_search/stats_search_page_logic.dart';
import 'package:jhentai/src/service/local_config_service.dart';

Future<SearchConfig?> readSharedSearchFilter() async {
  final String? configString = await localConfigService.read(
    configKey: ConfigEnum.searchConfig,
    subConfigKey: SearchPageLogicMixin.searchPageConfigKey,
  );
  if (configString == null) {
    return null;
  }
  return SearchConfig.fromJson(
      jsonDecode(configString) as Map<String, dynamic>);
}

Future<void> persistAndBroadcastSharedSearchFilter(
    SearchConfig searchConfig) async {
  await localConfigService.write(
    configKey: ConfigEnum.searchConfig,
    subConfigKey: SearchPageLogicMixin.searchPageConfigKey,
    value: jsonEncode(searchConfig.copyWith(keyword: '')),
  );

  _broadcastSharedSearchFilter(searchConfig);
}

void _broadcastSharedSearchFilter(SearchConfig searchConfig) {
  if (Get.isRegistered<DesktopSearchPageLogic>()) {
    final DesktopSearchPageLogic logic = Get.find<DesktopSearchPageLogic>();
    for (final tabLogic in logic.state.tabLogics) {
      tabLogic.state.searchConfig.applySharedFiltersFrom(searchConfig);
      tabLogic.updateSafely();
    }
  }

  if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
    final DesktopThumbnailSearchPageLogic logic =
        Get.find<DesktopThumbnailSearchPageLogic>();
    for (final tabLogic in logic.state.tabLogics) {
      tabLogic.state.searchConfig.applySharedFiltersFrom(searchConfig);
      tabLogic.updateSafely();
    }
  }

  for (final SearchPageMobileV2Logic logic in SearchPageMobileV2Logic.stack) {
    logic.state.searchConfig.applySharedFiltersFrom(searchConfig);
    logic.updateSafely();
  }

  if (Get.isRegistered<StatsSearchPageLogic>()) {
    final StatsSearchPageLogic logic = Get.find<StatsSearchPageLogic>();
    logic.state.searchConfig.applySharedFiltersFrom(searchConfig);
    logic.updateSafely();
  }
}

Map<String, dynamic> sharedSearchFilterSnapshot(SearchConfig searchConfig) {
  return {
    'includeDoujinshi': searchConfig.includeDoujinshi,
    'includeManga': searchConfig.includeManga,
    'includeArtistCG': searchConfig.includeArtistCG,
    'includeGameCg': searchConfig.includeGameCg,
    'includeWestern': searchConfig.includeWestern,
    'includeNonH': searchConfig.includeNonH,
    'includeImageSet': searchConfig.includeImageSet,
    'includeCosplay': searchConfig.includeCosplay,
    'includeAsianPorn': searchConfig.includeAsianPorn,
    'includeMisc': searchConfig.includeMisc,
    'language': searchConfig.language,
    'onlySearchExpungedGalleries': searchConfig.onlySearchExpungedGalleries,
    'onlyShowGalleriesWithTorrents': searchConfig.onlyShowGalleriesWithTorrents,
    'pageAtLeast': searchConfig.pageAtLeast,
    'pageAtMost': searchConfig.pageAtMost,
    'minimumRating': searchConfig.minimumRating,
    'disableFilterForLanguage': searchConfig.disableFilterForLanguage,
    'disableFilterForUploader': searchConfig.disableFilterForUploader,
    'disableFilterForTags': searchConfig.disableFilterForTags,
    'tagCount': searchConfig.tags?.length ?? 0,
    'tags': searchConfig.tags
        ?.map((tag) => {
              'namespace': tag.namespace,
              'key': tag.key,
              'tagName': tag.tagName,
              'translatedNamespace': tag.translatedNamespace,
            })
        .toList(),
  };
}
