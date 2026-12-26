import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:jhentai/src/database/dao/block_rule_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/equivalent_artist_util.dart';

BlockedGalleryGuard blockedGalleryGuard = BlockedGalleryGuard();

class BlockedGalleryGuard {
  Future<Map<String, List<LocalBlockRule>>> loadGalleryTagRuleGroups() async {
    final Map<String, List<LocalBlockRule>> groups = {};

    final dbRules = await BlockRuleDao.selectBlockRulesByTarget(LocalBlockTargetEnum.gallery.code);
    for (final data in dbRules) {
      final rule = LocalBlockRule(
        id: data.id,
        groupId: data.groupId,
        target: LocalBlockTargetEnum.fromCode(data.target),
        attribute: LocalBlockAttributeEnum.fromCode(data.attribute),
        pattern: LocalBlockPatternEnum.fromCode(data.pattern),
        expression: data.expression,
      );
      if (!_countsAsBlockedTagRule(rule)) {
        continue;
      }
      final String key = rule.groupId ?? 'db-${rule.id ?? rule.expression}';
      groups.putIfAbsent(key, () => []).add(rule);
    }

    for (final provider in localBlockRuleService.extraBlockRuleProviders) {
      if (provider.target != LocalBlockTargetEnum.gallery) {
        continue;
      }
      provider.extraGroupedRules.forEach((groupId, rules) {
        final filtered = rules.where(_countsAsBlockedTagRule).toList();
        if (filtered.isEmpty) {
          return;
        }
        groups.putIfAbsent(groupId, () => []).addAll(filtered);
      });
    }

    return groups;
  }

  Future<bool> isGalleryDownloadBlocked(
    GalleryDownloadedData row, {
    Map<String, List<LocalBlockRule>>? groupedRules,
    // 保留参数兼容旧调用；网站 Hidden 已拆除，不再预拉 My Tags。
    bool refreshTagsIfNeeded = true,
  }) async {
    final Map<String, List<LocalBlockRule>> rules = groupedRules ?? await loadGalleryTagRuleGroups();
    if (await isBlockedByTagRules(row, rules)) {
      return true;
    }
    return isGalleryGidBlocked(row.gid);
  }

  /// gid 级屏蔽（删除时写入的 `attribute: gid` 规则）。
  ///
  /// 只允许在「无窗自动入队」路径上使用（原文三十三 / 第 17 条）：
  /// 用户手动点下载、浏览、搜索不得被拦。
  Future<bool> isGalleryGidBlocked(int gid) async {
    try {
      final dbRules = await BlockRuleDao.selectBlockRulesByTarget(LocalBlockTargetEnum.gallery.code);
      for (final data in dbRules) {
        if (data.attribute != LocalBlockAttributeEnum.gid.code) {
          continue;
        }
        if (data.pattern != LocalBlockPatternEnum.equal.code) {
          continue;
        }
        if (data.expression.trim() == gid.toString()) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  Future<bool> isBlockedByTagRules(
    GalleryDownloadedData row,
    Map<String, List<LocalBlockRule>> groupedRules,
  ) async {
    if (groupedRules.isEmpty) {
      return false;
    }

    final Gallery? gallery = toGalleryFromDownloaded(row);
    if (gallery == null) {
      return false;
    }
    await tagTranslationService.translateTagsIfNeeded(gallery.tags);

    for (final List<LocalBlockRule> rules in groupedRules.values) {
      if (_tagRuleGroupHits(gallery, rules)) {
        return true;
      }
    }

    return false;
  }

  Gallery? toGalleryFromDownloaded(GalleryDownloadedData row) {
    final LinkedHashMap<String, List<GalleryTag>> tags = LinkedHashMap.of(
      tagDataString2TagDataList(row.tags)
          .map((tagData) => GalleryTag(tagData: tagData))
          .groupListsBy((tag) => tag.tagData.namespace),
    );
    applyEquivalentArtistTag(tags, row.title);

    GalleryUrl? galleryUrl = GalleryUrl.tryParse(row.galleryUrl);
    if (galleryUrl == null && row.token.length == 10) {
      galleryUrl = GalleryUrl(isEH: row.galleryUrl.contains('e-hentai.org'), gid: row.gid, token: row.token);
    }
    if (galleryUrl == null) {
      return null;
    }

    return Gallery(
      galleryUrl: galleryUrl,
      title: row.title,
      category: row.category,
      cover: GalleryImage(url: ''),
      pageCount: row.pageCount,
      rating: 0,
      hasRated: false,
      language: null,
      uploader: row.uploader,
      publishTime: row.publishTime,
      isExpunged: false,
      tags: tags,
    );
  }

  bool isIncompleteDownloadStatus(int downloadStatusIndex) {
    return downloadStatusIndex != DownloadStatus.downloaded.index;
  }

  bool _countsAsBlockedTagRule(LocalBlockRule rule) {
    if (rule.target != LocalBlockTargetEnum.gallery || rule.attribute != LocalBlockAttributeEnum.tag) {
      return false;
    }
    return rule.pattern == LocalBlockPatternEnum.equal ||
        rule.pattern == LocalBlockPatternEnum.like ||
        rule.pattern == LocalBlockPatternEnum.regex;
  }

  bool _tagRuleGroupHits(Gallery gallery, List<LocalBlockRule> rules) {
    for (final rule in rules) {
      final handler = localBlockRuleService.getHandlerByRule(rule);
      if (!handler.executeRule(gallery, rule)) {
        return false;
      }
    }
    return true;
  }
}
