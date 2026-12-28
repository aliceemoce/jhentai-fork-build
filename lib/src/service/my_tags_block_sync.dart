import 'dart:async';

import 'package:get/get.dart';
import 'package:jhentai/src/model/tag_set.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/uuid_util.dart';

/// Bidirectional sync: local gallery tag-equal block rules <-> website My Tags Hidden (Tagset#1).
/// Does NOT re-register MyTags as ExtraBlockRuleProvider (no double filter).
class MyTagsBlockSync {
  static const String siteHiddenSyncGroupId = 'site_hidden_sync';
  static const Duration pushDelay = Duration(milliseconds: 450);

  static bool _pullingFromSite = false;
  static bool _pushBusy = false;

  static const Duration autoRefreshMaxAge = Duration(seconds: 60);
  static DateTime? _lastHiddenPullAt;
  static DateTime? _lastHiddenRefreshAttemptAt;
  static Future<void>? _hiddenRefreshInFlight;

  static bool get isPullingFromSite => _pullingFromSite;

  /// 镜像浏览是匿名请求，站点不会替我们应用账号 My Tags Hidden；本地
  /// `site_hidden_sync/*` 只是上次同步的快照。列表过滤 / 次数搜索开始前调用：
  /// 距上次尝试超过 [maxAge] 就重新从账号拉一次 My Tags 并替换本地同步组，
  /// 失败保留现有规则、不打空，也不把 Cookie 发给普通匿名镜像。
  static Future<void> ensureHiddenRulesFresh({
    bool force = false,
    Duration maxAge = autoRefreshMaxAge,
    int timeoutMs = 4000,
  }) async {
    if (!mirrorDownloadSetting.enableMirrorBrowse.isTrue) {
      return;
    }
    if (!userSetting.hasLoggedIn()) {
      return;
    }
    final DateTime now = DateTime.now();
    if (!force) {
      final DateTime? lastAttempt = _lastHiddenRefreshAttemptAt;
      if (lastAttempt != null && now.difference(lastAttempt) < maxAge) {
        return;
      }
    }
    final Future<void>? running = _hiddenRefreshInFlight;
    if (running != null) {
      await running;
      return;
    }
    final Future<void> task = _refreshHiddenRulesFromSite(timeoutMs: timeoutMs);
    _hiddenRefreshInFlight = task;
    try {
      await task;
    } finally {
      if (identical(_hiddenRefreshInFlight, task)) {
        _hiddenRefreshInFlight = null;
      }
    }
  }

  static Future<void> _refreshHiddenRulesFromSite({required int timeoutMs}) async {
    _lastHiddenRefreshAttemptAt = DateTime.now();
    try {
      final MyTagsRefreshResult result = await myTagsSetting.refreshAllOnlineTagSets(
        timeoutMs: timeoutMs,
        includeOtherTagSets: false,
        maxAttempts: 1,
      );
      if (!result.ok) {
        log.info(
          'MyTagsBlockSync auto refresh failed (${result.error ?? result.message}); '
          'keep local hidden rules from ${_lastHiddenPullAt?.toIso8601String() ?? "previous snapshot"}',
        );
      }
    } catch (e, s) {
      log.error('MyTagsBlockSync auto refresh failed, keep existing local hidden rules', e, s);
    }
  }

  /// Each Hidden expression must be its own group: within a group rules are AND.
  static String groupIdForExpression(String expression) => '$siteHiddenSyncGroupId/$expression';

  static bool isSyncGroupId(String? groupId) {
    if (groupId == null) {
      return false;
    }
    return groupId == siteHiddenSyncGroupId || groupId.startsWith('$siteHiddenSyncGroupId/');
  }

  static bool isSyncableTagRule(LocalBlockRule rule) {
    return rule.target == LocalBlockTargetEnum.gallery &&
        rule.attribute == LocalBlockAttributeEnum.tag &&
        rule.pattern == LocalBlockPatternEnum.equal &&
        rule.expression.contains(':');
  }

  static String expressionOf(WatchedTag tag) => '${tag.tagData.namespace}:${tag.tagData.key}';

  static Future<void> _clearLocalSyncGroups() async {
    final List<LocalBlockRule> all = await localBlockRuleService.getBlockRules();
    final Set<String> groupIds = all
        .where((r) => isSyncGroupId(r.groupId))
        .map((r) => r.groupId!)
        .toSet();
    for (final String groupId in groupIds) {
      await localBlockRuleService.removeLocalBlockRulesByGroupId(groupId);
    }
  }

  /// Replace local sync groups with current Tagset#1 Hidden tags (one group per tag = OR).
  static Future<Map<String, dynamic>> pullHiddenToLocal() async {
    if (!userSetting.hasLoggedIn()) {
      return {'ok': false, 'error': 'not_logged_in'};
    }

    final setInfo = myTagsSetting.onlineTags[MyTagsSetting.defaultTagSetNo];
    if (setInfo == null) {
      return {'ok': false, 'error': 'my_tags_not_loaded'};
    }

    final List<WatchedTag> hidden = setInfo.tags.where((t) => t.hidden).toList();

    _pullingFromSite = true;
    try {
      await _clearLocalSyncGroups();
      final List<String> expressions = [];
      for (final WatchedTag t in hidden) {
        final String expression = expressionOf(t);
        final String groupId = groupIdForExpression(expression);
        final rule = LocalBlockRule(
          groupId: groupId,
          target: LocalBlockTargetEnum.gallery,
          attribute: LocalBlockAttributeEnum.tag,
          pattern: LocalBlockPatternEnum.equal,
          expression: expression,
        );
        final result = await localBlockRuleService.replaceBlockRulesByGroup(groupId, [rule]);
        if (!result.success) {
          return {'ok': false, 'error': result.msg ?? 'replace_failed', 'count': expressions.length};
        }
        expressions.add(expression);
      }
      _lastHiddenPullAt = DateTime.now();
      _lastHiddenRefreshAttemptAt = _lastHiddenPullAt;
      log.info('MyTagsBlockSync pullHiddenToLocal count=${expressions.length}');
      return {
        'ok': true,
        'count': expressions.length,
        'expressions': expressions,
      };
    } finally {
      _pullingFromSite = false;
    }
  }

  /// After My Tags refresh: pull Hidden into local sync group.
  static Future<Map<String, dynamic>> afterMyTagsRefresh({required bool refreshOk}) async {
    if (!refreshOk) {
      return {'ok': false, 'error': 'refresh_not_ok', 'skipped': true};
    }
    return pullHiddenToLocal();
  }

  /// Push one local tag-equal expression to site Hidden (idempotent if already present).
  static Future<Map<String, dynamic>> pushExpressionToSite(String expression) async {
    if (!userSetting.hasLoggedIn()) {
      return {'ok': false, 'error': 'not_logged_in', 'expression': expression};
    }
    if (!expression.contains(':')) {
      return {'ok': false, 'error': 'not_tag_expression', 'expression': expression};
    }

    final existing = myTagsSetting.onlineTags[MyTagsSetting.defaultTagSetNo]?.tags ?? const <WatchedTag>[];
    WatchedTag? hit;
    for (final t in existing) {
      if (expressionOf(t) == expression) {
        hit = t;
        break;
      }
    }
    if (hit != null && hit.hidden) {
      return {'ok': true, 'skipped': true, 'reason': 'already_hidden', 'expression': expression, 'tagId': hit.tagId};
    }

    try {
      await ehRequest.requestAddWatchedTag(
        tag: expression,
        tagWeight: 10,
        watch: false,
        hidden: true,
        tagSetNo: MyTagsSetting.defaultTagSetNo,
      );
      log.info('MyTagsBlockSync pushExpressionToSite ok $expression');
      return {'ok': true, 'expression': expression};
    } catch (e, s) {
      log.error('MyTagsBlockSync pushExpressionToSite failed $expression', e, s);
      return {'ok': false, 'error': e.toString(), 'expression': expression};
    }
  }

  /// Delete site Hidden matching expression (by tagId lookup after memory refresh).
  static Future<Map<String, dynamic>> deleteExpressionOnSite(String expression) async {
    if (!userSetting.hasLoggedIn()) {
      return {'ok': false, 'error': 'not_logged_in', 'expression': expression};
    }

    final existing = myTagsSetting.onlineTags[MyTagsSetting.defaultTagSetNo]?.tags ?? const <WatchedTag>[];
    WatchedTag? hit;
    for (final t in existing) {
      if (expressionOf(t) == expression) {
        hit = t;
        break;
      }
    }
    if (hit == null) {
      return {'ok': true, 'skipped': true, 'reason': 'not_on_site', 'expression': expression};
    }
    if (!hit.hidden) {
      return {'ok': true, 'skipped': true, 'reason': 'not_hidden', 'expression': expression, 'tagId': hit.tagId};
    }

    try {
      await ehRequest.requestDeleteWatchedTag(
        watchedTagId: hit.tagId,
        tagSetNo: MyTagsSetting.defaultTagSetNo,
      );
      log.info('MyTagsBlockSync deleteExpressionOnSite ok $expression tagId=${hit.tagId}');
      return {'ok': true, 'expression': expression, 'tagId': hit.tagId};
    } catch (e, s) {
      log.error('MyTagsBlockSync deleteExpressionOnSite failed $expression', e, s);
      return {'ok': false, 'error': e.toString(), 'expression': expression};
    }
  }

  /// After local group replace/upsert: push tag-equal rules (skip during site pull).
  static Future<Map<String, dynamic>> pushLocalTagRules(List<LocalBlockRule> rules) async {
    if (_pullingFromSite) {
      return {'ok': true, 'skipped': true, 'reason': 'pulling_from_site'};
    }
    if (!userSetting.hasLoggedIn()) {
      return {'ok': false, 'error': 'not_logged_in'};
    }
    if (_pushBusy) {
      return {'ok': false, 'error': 'busy'};
    }

    final List<LocalBlockRule> tagRules = rules.where(isSyncableTagRule).toList();
    if (tagRules.isEmpty) {
      return {'ok': true, 'pushed': 0, 'skipped': true, 'reason': 'no_tag_rules'};
    }

    _pushBusy = true;
    final List<Map<String, dynamic>> results = [];
    try {
      for (final rule in tagRules) {
        results.add(await pushExpressionToSite(rule.expression));
        await Future<void>.delayed(pushDelay);
      }
      await myTagsSetting.refreshOnlineTagSets(MyTagsSetting.defaultTagSetNo);
      return {
        'ok': results.every((r) => r['ok'] == true),
        'pushed': results.where((r) => r['ok'] == true && r['skipped'] != true).length,
        'results': results,
      };
    } finally {
      _pushBusy = false;
    }
  }

  /// After local group remove: delete matching Hidden on site for syncable expressions.
  static Future<Map<String, dynamic>> afterLocalGroupRemoved({
    required String groupId,
    required List<LocalBlockRule> removedRules,
  }) async {
    if (_pullingFromSite) {
      return {'ok': true, 'skipped': true, 'reason': 'pulling_from_site'};
    }

    final List<LocalBlockRule> tagRules = removedRules.where(isSyncableTagRule).toList();
    if (tagRules.isEmpty) {
      return {'ok': true, 'deleted': 0, 'skipped': true, 'groupId': groupId};
    }

    await myTagsSetting.refreshOnlineTagSets(MyTagsSetting.defaultTagSetNo);

    final List<Map<String, dynamic>> results = [];
    for (final rule in tagRules) {
      results.add(await deleteExpressionOnSite(rule.expression));
      await Future<void>.delayed(pushDelay);
    }
    await myTagsSetting.refreshOnlineTagSets(MyTagsSetting.defaultTagSetNo);
    return {
      'ok': results.every((r) => r['ok'] == true),
      'deleted': results.where((r) => r['ok'] == true && r['skipped'] != true).length,
      'groupId': groupId,
      'results': results,
    };
  }

  /// Ensure a tag-equal local rule exists (for remote/test). Returns groupId used.
  static Future<Map<String, dynamic>> upsertLocalTagEqual(String expression, {String? groupId}) async {
    final String gid = groupId ?? newUUID();
    final rule = LocalBlockRule(
      groupId: gid,
      target: LocalBlockTargetEnum.gallery,
      attribute: LocalBlockAttributeEnum.tag,
      pattern: LocalBlockPatternEnum.equal,
      expression: expression,
    );
    // replaceBlockRulesByGroup awaits site push when not pulling.
    final result = await localBlockRuleService.replaceBlockRulesByGroup(gid, [rule]);
    if (!result.success) {
      return {'ok': false, 'error': result.msg, 'groupId': gid};
    }
    return {'ok': true, 'groupId': gid, 'expression': expression};
  }
}
