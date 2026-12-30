import 'dart:collection';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/my_tags_block_sync.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/utils/account_language_filter_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/single_parody_rules.dart';

/// Keep galleries that are not multi-parody: parody namespace has 0 or 1 tag.
List<Gallery> filterSingleParody(List<Gallery> galleries, {required bool enabled}) {
  if (!enabled) {
    return galleries;
  }
  if (galleries.isEmpty) {
    return galleries;
  }
  return galleries.where(galleryMatchesSingleParody).toList();
}

/// Keep galleries that are not multi-parody: parody namespace has 0 or 1 tag.
/// When preference is off, returns [galleries] unchanged.
List<Gallery> filterSingleParodyIfNeeded(List<Gallery> galleries) {
  return filterSingleParody(galleries, enabled: preferenceSetting.onlySingleParody.value);
}

/// Sync rule for list HTML only (never final authority when filter is on).
/// - Empty tags → reject (unknown must not pass until gdata).
/// - parody count must be ≤ 1 (0 = 无原作标签，仍算单原作；>1 = 多原作丢掉).
bool galleryMatchesSingleParody(Gallery gallery) {
  if (gallery.tags.isEmpty) {
    return false;
  }
  return tagsAllowSingleParody(gallery.tags);
}

/// Session cache: gid → gdata tags already verified for single-parody.
/// Avoids repeat gdata on loadMore / weak-tag merge for the same gid.
final Map<int, LinkedHashMap<String, List<GalleryTag>>> _singleParodyGdataCache = {};

/// gids that gdata said are multi-parody (keep rejecting without re-fetch).
final Set<int> _singleParodyGdataMultiReject = {};

/// Clear session gdata verdicts (e.g. after preference toggle). Optional public hook.
void clearSingleParodyGdataCache() {
  _singleParodyGdataCache.clear();
  _singleParodyGdataMultiReject.clear();
}

/// gdata（`https://exhentai.org/api.php`）被站点限流/IP 封禁时，每一批都会失败：
/// 继续逐批重试只会把封禁时间往后拖、把列表拖慢，所以失败后进入短期冷却，期间直接放行。
DateTime? _gdataCooldownUntil;
const Duration _gdataCooldown = Duration(minutes: 10);

bool get _isGdataCoolingDown {
  final DateTime? until = _gdataCooldownUntil;
  if (until == null) {
    return false;
  }
  if (DateTime.now().isAfter(until)) {
    _gdataCooldownUntil = null;
    return false;
  }
  return true;
}

void _markGdataFailed() {
  _gdataCooldownUntil = DateTime.now().add(_gdataCooldown);
}

/// 把权威标签（详情页）写进同一份会话缓存：
/// 后续翻页、切频道、增量结果都直接复用，不再重复抓同一本。
void recordSingleParodyTags(int gid, LinkedHashMap<String, List<GalleryTag>> tags) {
  if (tags.isEmpty) {
    return;
  }
  if (tagsAreMultiParody(tags)) {
    _singleParodyGdataCache.remove(gid);
    _singleParodyGdataMultiReject.add(gid);
    return;
  }
  _singleParodyGdataMultiReject.remove(gid);
  _singleParodyGdataCache[gid] = LinkedHashMap<String, List<GalleryTag>>.of(tags);
}

/// true = 已知单原作，false = 已知多原作，null = 未知。
bool? singleParodyVerdictFromCache(int gid) {
  if (_singleParodyGdataMultiReject.contains(gid)) {
    return false;
  }
  if (_singleParodyGdataCache.containsKey(gid)) {
    return true;
  }
  return null;
}

/// 会话缓存里已判定的单原作标签（详情页与 gdata 共用同一份缓存）。
/// 镜像列表后台补标签时命中缓存的 gid 直接复用，不再重复抓详情页。
LinkedHashMap<String, List<GalleryTag>>? singleParodyCachedTags(int gid) {
  final LinkedHashMap<String, List<GalleryTag>>? cached = _singleParodyGdataCache[gid];
  return cached == null ? null : LinkedHashMap<String, List<GalleryTag>>.of(cached);
}

/// When filter is on: drop clear multi from list HTML; gdata is final authority.
/// Keep only when gdata tags say parody.length ≤ 1 (含 0 个原作标签).
/// Do not fetch detail HTML — that was N extra page requests per list page and caused lag.
/// Same-session gid cache: flip/weak-channel must not re-hit gdata for known gids.
Future<List<Gallery>> filterSingleParodyVerified(List<Gallery> galleries, {required bool enabled}) async {
  if (!enabled) {
    return galleries;
  }
  if (galleries.isEmpty) {
    return galleries;
  }

  final List<Gallery> needsVerify = [];
  int droppedListMulti = 0;
  int reusedCache = 0;
  int reusedReject = 0;
  final List<Gallery> keptFromCache = [];

  for (final Gallery gallery in galleries) {
    if (_singleParodyGdataMultiReject.contains(gallery.gid)) {
      reusedReject++;
      continue;
    }
    final LinkedHashMap<String, List<GalleryTag>>? cached = _singleParodyGdataCache[gallery.gid];
    if (cached != null) {
      gallery.tags = LinkedHashMap<String, List<GalleryTag>>.of(cached);
      keptFromCache.add(gallery);
      reusedCache++;
      continue;
    }
    if (gallery.tags.isNotEmpty) {
      final int listParodyCount = gallery.tags['parody']?.length ?? 0;
      if (listParodyCount > 1) {
        droppedListMulti++;
        continue;
      }
    }
    needsVerify.add(gallery);
  }

  if (needsVerify.isEmpty) {
    log.debug(
      'filterSingleParodyVerifiedIfNeeded verify=0 of ${galleries.length} '
      'droppedListMulti=$droppedListMulti reusedCache=$reusedCache reusedReject=$reusedReject',
    );
    return keptFromCache;
  }

  log.debug(
    'filterSingleParodyVerifiedIfNeeded verify=${needsVerify.length} of ${galleries.length} '
    'droppedListMulti=$droppedListMulti reusedCache=$reusedCache reusedReject=$reusedReject',
  );

  final Map<int, LinkedHashMap<String, List<GalleryTag>>> tagsByGid = {};
  /// gdata 请求失败（网络抖动、E 站限流、镜像标签接口不可达）时这些 gid 无法判定，
  /// 必须原样保留，不能因为「拿不到元数据」就把整页画廊丢空。
  final Set<int> unverifiableGids = <int>{};
  const int batchSize = 25;
  if (_isGdataCoolingDown) {
    unverifiableGids.addAll(needsVerify.map((g) => g.gid));
    log.info(
      'filterSingleParodyVerifiedIfNeeded gdata cooling down, keep unverified size=${needsVerify.length}',
    );
  } else {
    for (int i = 0; i < needsVerify.length; i += batchSize) {
      final int end = (i + batchSize > needsVerify.length) ? needsVerify.length : i + batchSize;
      final List<Gallery> batch = needsVerify.sublist(i, end);
      try {
        final Map<int, LinkedHashMap<String, List<GalleryTag>>> batchTags =
            await ehRequest.requestGalleryMetadatas<Map<int, LinkedHashMap<String, List<GalleryTag>>>>(
          list: batch.map((g) => (gid: g.gid, token: g.token)).toList(),
          parser: _safeGdataTagsByGid,
        ).timeout(const Duration(seconds: 20));
        tagsByGid.addAll(batchTags);
      } catch (e) {
        unverifiableGids.addAll(batch.map((g) => g.gid));
        _markGdataFailed();
        log.warning(
          'filterSingleParodyVerifiedIfNeeded gdata failed, keep batch unverified size=${batch.length} '
          'gids=${batch.map((g) => g.gid).join(",")}',
          e,
        );
        /// gdata 一旦失败（IP 封禁/限流）后续批次必然同样失败，剩下的直接放行。
        for (int j = end; j < needsVerify.length; j++) {
          unverifiableGids.add(needsVerify[j].gid);
        }
        break;
      }
    }
  }

  final List<Gallery> kept = List<Gallery>.of(keptFromCache);
  int droppedNoMeta = 0;
  int droppedGdataMulti = 0;
  for (final Gallery gallery in needsVerify) {
    final LinkedHashMap<String, List<GalleryTag>>? fullTags = tagsByGid[gallery.gid];
    if (fullTags == null) {
      if (unverifiableGids.contains(gallery.gid)) {
        kept.add(gallery);
      } else {
        droppedNoMeta++;
      }
      continue;
    }
    final int parodyCount = fullTags['parody']?.length ?? 0;
    if (parodyCount > 1) {
      droppedGdataMulti++;
      _singleParodyGdataMultiReject.add(gallery.gid);
      continue;
    }
    _singleParodyGdataCache[gallery.gid] = LinkedHashMap<String, List<GalleryTag>>.of(fullTags);
    gallery.tags = LinkedHashMap<String, List<GalleryTag>>.of(fullTags);
    kept.add(gallery);
  }

  log.debug(
    'filterSingleParodyVerifiedIfNeeded kept=${kept.length} droppedNoMeta=$droppedNoMeta droppedGdataMulti=$droppedGdataMulti',
  );
  return kept;
}

Future<List<Gallery>> filterSingleParodyVerifiedIfNeeded(List<Gallery> galleries) async {
  return filterSingleParodyVerified(galleries, enabled: preferenceSetting.onlySingleParody.value);
}

/// 后台「仅单原作」过滤完成后，对比提交列表与保留列表，得出应移除的 gid 集合。
/// 只在接受到详情页判定（或 gdata）后才会出现在 kept 之外；判定失败/无标签的
/// 画廊在过滤函数里已放行保留，不会出现在返回值里。同 gid 多次提交只算一次。
Set<int> singleParodyRemovedGids(Iterable<Gallery> submitted, Iterable<Gallery> kept) {
  final Set<int> keptGids = kept.map((Gallery gallery) => gallery.galleryUrl.gid).toSet();
  return submitted
      .map((Gallery gallery) => gallery.galleryUrl.gid)
      .where((int gid) => !keptGids.contains(gid))
      .toSet();
}

/// 镜像列表页不带标签、站点 gdata 又被 IP 封禁时，唯一现成且权威的标签来源是详情页：
/// 浏览链路本来就能经镜像打开详情页，标签就在同一份 HTML 的 `#taglist` 里。
/// 先走一次轻量判定（列表自带标签或 gdata 一次判 25 本，便宜），仍没结论的才补详情页；
/// 单页失败一律放行（拿不到标签绝不能把整页删空）。
Future<List<Gallery>> filterSingleParodyByDetailPagesIfNeeded(List<Gallery> galleries) async {
  if (!preferenceSetting.onlySingleParody.value || galleries.isEmpty) {
    return galleries;
  }
  final List<Gallery> verified = await filterSingleParodyVerified(galleries, enabled: true);
  return filterSingleParodyByDetailPages(verified);
}

Future<List<Gallery>> filterSingleParodyByDetailPages(
  List<Gallery> galleries, {
  int concurrency = 8,
  Duration timeout = const Duration(seconds: 8),
}) async {
  if (galleries.isEmpty) {
    return galleries;
  }

  final List<Gallery?> kept = List<Gallery?>.filled(galleries.length, null);
  int cursor = 0;
  int fetched = 0;
  int dropped = 0;
  int failed = 0;

  Future<void> worker() async {
    while (true) {
      final int index = cursor++;
      if (index >= galleries.length) {
        return;
      }
      final Gallery gallery = galleries[index];

      final bool? cached = singleParodyVerdictFromCache(gallery.gid);
      if (cached == true) {
        kept[index] = gallery;
        continue;
      }
      if (cached == false) {
        dropped++;
        continue;
      }

      /// 列表页自带标签时直接用，不必为同一本多打一次详情页。
      if (gallery.tags.isNotEmpty) {
        if (galleryMatchesSingleParody(gallery)) {
          kept[index] = gallery;
        } else {
          dropped++;
        }
        continue;
      }

      /// 启动期镜像连接很忙，8 秒超时偶尔会抖一次；失败重试一次再放行，
      /// 否则抖掉的那几本会带着多原作漏进列表。
      LinkedHashMap<String, List<GalleryTag>>? tags;
      Object? lastError;
      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          tags = await ehRequest.requestDetailPage<LinkedHashMap<String, List<GalleryTag>>>(
            galleryUrl: gallery.galleryUrl.url,
            parser: EHSpiderParser.detailPage2Tags,
          ).timeout(timeout);
          lastError = null;
          break;
        } catch (e) {
          lastError = e;
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
        }
      }

      if (tags == null) {
        failed++;
        kept[index] = gallery;
        log.warning('filterSingleParodyByDetailPages detail failed, keep gid=${gallery.gid}', lastError);
        continue;
      }

      fetched++;
      if (tags.isEmpty) {
        kept[index] = gallery;
        continue;
      }
      gallery.tags = LinkedHashMap<String, List<GalleryTag>>.of(tags);
      recordSingleParodyTags(gallery.gid, tags);
      if (tagsAreMultiParody(tags)) {
        dropped++;
      } else {
        kept[index] = gallery;
      }
    }
  }

  final int workers = concurrency.clamp(1, galleries.length);
  await Future.wait(List<Future<void>>.generate(workers, (_) => worker()));

  final List<Gallery> result = kept.whereType<Gallery>().toList();
  log.debug(
    'filterSingleParodyByDetailPages total=${galleries.length} kept=${result.length} '
    'fetched=$fetched dropped=$dropped failed=$failed',
  );
  return result;
}

/// 镜像列表后台判定「仅单原作」：此时 [Gallery.tags] 已由镜像详情页 `#taglist` 补齐，
/// 是权威标签（等价 F35 的 verify 口径），直接按原作标签数判定，不再打 gdata。
/// 取不到标签（tags 为空）的画廊一律保留，绝不因元数据缺失删空列表。
List<Gallery> filterMirrorSingleParodyByTags(List<Gallery> galleries) {
  if (galleries.isEmpty) {
    return galleries;
  }
  final List<Gallery> kept = [];
  for (final Gallery gallery in galleries) {
    if (gallery.tags.isEmpty) {
      kept.add(gallery);
      continue;
    }
    recordSingleParodyTags(gallery.gid, gallery.tags);
    if (tagsAreMultiParody(gallery.tags)) {
      continue;
    }
    kept.add(gallery);
  }
  return kept;
}

/// 本地屏蔽规则里必须拿到详情页信息才能判定的规则种类：
/// 标签规则（tag）需要 tags，上传者规则（uploader）需要 uploader。
/// 镜像缩略图列表页两者都不带，只能从详情页 `#taglist` / `#gdn` 补齐。
/// [skipSiteHiddenSyncGroups] 对应搜索筛选里的「禁用标签过滤」（请求参数 f_sft=on）：
/// 用户明确要求不按标签过滤，跳过账号 Hidden 同步组；本机自建规则仍生效。
Future<({bool tag, bool uploader})> galleryDetailDependentRuleNeeds({
  bool skipSiteHiddenSyncGroups = false,
}) async {
  try {
    final List<LocalBlockRule> rules = await localBlockRuleService.getBlockRules();
    bool needTag = false;
    bool needUploader = false;
    for (final LocalBlockRule rule in rules) {
      if (rule.target != LocalBlockTargetEnum.gallery) {
        continue;
      }
      if (skipSiteHiddenSyncGroups && MyTagsBlockSync.isSyncGroupId(rule.groupId)) {
        continue;
      }
      if (rule.attribute == LocalBlockAttributeEnum.tag) {
        needTag = true;
      } else if (rule.attribute == LocalBlockAttributeEnum.uploader) {
        needUploader = true;
      }
    }
    return (tag: needTag, uploader: needUploader);
  } catch (e, s) {
    log.error('read detail dependent gallery block rules failed', e, s);
    return (tag: false, uploader: false);
  }
}

/// 是否存在依赖详情页标签 / 上传者的画廊屏蔽规则。
Future<bool> hasGalleryDetailDependentBlockRules({bool skipSiteHiddenSyncGroups = false}) async {
  final ({bool tag, bool uploader}) needs = await galleryDetailDependentRuleNeeds(
    skipSiteHiddenSyncGroups: skipSiteHiddenSyncGroups,
  );
  return needs.tag || needs.uploader;
}

/// 搜索结果过滤的唯一共享入口：基础搜索 / 自动下载 / 统计排行三处都必须走这里。
///
/// 口径（三处一致，调用方不得再直传 [skipExtraBlockRuleProviders]）：
/// - 本地屏蔽规则（含「已删下载记录」gid 规则）一律生效，不跳过：
///   [DeletedDownloadRecordService] 的语义是「never shows them again」。
/// - [disableFilterForTags] 开（f_sft=on）：按「禁用标签过滤」语义跳过账号 Hidden
///   同步组，不再按标签隐藏；本机自建规则仍生效。
/// - [disableFilterForLanguage] 关（f_sfl 未传）且已同步到账号 Excluded Languages 掩码时，
///   本地按该掩码复刻 E 站账号语言过滤（镜像浏览匿名请求时服务端过滤不生效，必须本地做）；
///   开（f_sfl=on）时本地也不过滤语言，并同时作用于发给站点的请求参数。
/// - [disableFilterForUploader] 只作用于发给站点的请求参数（search_config.dart 的 f_sfu），
///   本地过滤层无对应规则。
Future<List<Gallery>> applySearchFilters(
  List<Gallery> galleries, {
  required bool enableSingleParody,
  required bool disableFilterForLanguage,
  required bool disableFilterForUploader,
  required bool disableFilterForTags,
  bool skipTagTranslate = false,
  void Function(int blockedByRules)? onBlockedByRules,
}) {
  return applyGalleryRulesAndSingleParody(
    galleries,
    enableSingleParody: enableSingleParody,
    // 恒 false：已删下载记录等 gid 额外规则对三处统一生效，不再由调用方透传。
    skipExtraBlockRuleProviders: false,
    skipSiteHiddenSyncGroups: disableFilterForTags,
    disableFilterForLanguage: disableFilterForLanguage,
    skipTagTranslate: skipTagTranslate,
    onBlockedByRules: onBlockedByRules,
  );
}

Future<List<Gallery>> applyGalleryRulesAndSingleParody(
  List<Gallery> galleries, {
  required bool enableSingleParody,
  bool skipExtraBlockRuleProviders = false,
  bool skipSiteHiddenSyncGroups = false,
  bool disableFilterForLanguage = true,
  bool skipTagTranslate = false,
  void Function(int blockedByRules)? onBlockedByRules,
}) async {
  if (galleries.isEmpty) {
    return galleries;
  }

  List<Gallery> candidates = galleries;
  if (!disableFilterForLanguage) {
    final Set<int> excludedMasks = SiteSetting.excludedLanguageMasks.toSet();
    if (excludedMasks.isNotEmpty) {
      candidates = galleries
          .where((Gallery gallery) => !isGalleryExcludedByAccountLanguageFilter(gallery, excludedMasks))
          .toList();
    }
  }
  if (candidates.isEmpty) {
    onBlockedByRules?.call(galleries.length);
    return candidates;
  }

  if (!skipTagTranslate) {
    await Future.wait(candidates.map((gallery) => tagTranslationService.translateTagsIfNeeded(gallery.tags)));
  }

  final filtered = await localBlockRuleService.executeRules(
    candidates,
    skipExtraBlockRuleProviders: skipExtraBlockRuleProviders,
    skipSiteHiddenSyncGroups: skipSiteHiddenSyncGroups,
  );
  onBlockedByRules?.call(galleries.length - filtered.length);

  return filterSingleParodyVerified(filtered, enabled: enableSingleParody);
}

/// Skip gmetadata rows with error / missing tags (upstream parser would throw).
Map<int, LinkedHashMap<String, List<GalleryTag>>> _safeGdataTagsByGid(Headers headers, dynamic data) {
  final Map? body = data is String ? json.decode(data) as Map? : data as Map?;
  if (body == null || body['gmetadata'] is! List) {
    return {};
  }
  final Map<int, LinkedHashMap<String, List<GalleryTag>>> out = {};
  for (final dynamic raw in body['gmetadata'] as List) {
    if (raw is! Map) {
      continue;
    }
    if (raw['error'] != null || raw['tags'] is! List) {
      continue;
    }
    final dynamic gidRaw = raw['gid'];
    final int? gid = gidRaw is int ? gidRaw : int.tryParse('$gidRaw');
    if (gid == null) {
      continue;
    }
    final List<GalleryTag> tags = (raw['tags'] as List).whereType<String>().map((str) {
      final List<String> parts = str.split(':');
      final String namespace = parts.length >= 2 && parts[0].isNotEmpty ? parts[0] : 'temp';
      final String key = parts.length >= 2 ? parts.sublist(1).join(':') : parts[0];
      return GalleryTag(tagData: TagData(namespace: namespace, key: key));
    }).toList();
    out[gid] = LinkedHashMap<String, List<GalleryTag>>.of(tags.groupListsBy((t) => t.tagData.namespace));
  }
  return out;
}
