import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:retry/retry.dart';

import '../exception/eh_site_exception.dart';
import '../model/tag_set.dart';
import '../network/eh_request.dart';
import '../service/jh_service.dart';
import '../service/my_tags_block_sync.dart';
import '../setting/network_setting.dart';
import '../utils/eh_spider_parser.dart';
import '../service/log.dart';

class MyTagsRefreshResult {
  final bool loggedIn;
  final bool ok;
  final String? error;
  final String? message;
  final int onlineTagSetCount;
  final int hiddenTagCount;
  final Map<String, bool> tagSetsEnable;

  const MyTagsRefreshResult({
    required this.loggedIn,
    required this.ok,
    this.error,
    this.message,
    required this.onlineTagSetCount,
    required this.hiddenTagCount,
    required this.tagSetsEnable,
  });

  Map<String, dynamic> toJson() => {
        'loggedIn': loggedIn,
        'ok': ok,
        'error': error,
        'message': message,
        'onlineTagSetCount': onlineTagSetCount,
        'hiddenTagCount': hiddenTagCount,
        'tagSetsEnable': tagSetsEnable,
      };
}

MyTagsSetting myTagsSetting = MyTagsSetting();

/// 只拉站方 My Tags 供界面着色/显示；网站 Hidden 只走站方搜索过滤（漏斗「禁用标签过滤」），
/// 不得再挂进 ExtraBlockRuleProvider / executeRules（助手曾歪曲 048 造成双重过滤，2026-08-27 拆除）。
class MyTagsSetting with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  Map<int, ({bool enable, Color? tagSetBackGroundColor, List<WatchedTag> tags})> onlineTags = {};

  static const int defaultTagSetNo = 1;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([userSetting]);

  @override
  Future<void> doInitBean() async {
    /// listen to login and logout
    ever(userSetting.ipbMemberId, (v) {
      if (userSetting.hasLoggedIn()) {
        refreshAllOnlineTagSets();
      } else {
        _clearOnlineTagSets();
      }
    });
  }

  @override
  Future<void> doAfterBeanReady() async {
    await refreshAllOnlineTagSets();
  }

  Future<MyTagsRefreshResult> refreshAllOnlineTagSets({int? timeoutMs}) async {
    if (!userSetting.hasLoggedIn()) {
      return snapshotRefreshState(ok: false, error: 'not_logged_in');
    }

    /// 镜像模式下公共列表走匿名镜像，但账号侧屏蔽规则（My Tags Hidden）必须照常
    /// 从账号刷新：标签数据只可能来自带 EX Cookie 的原站或已启用的通用反代，
    /// 绝不发给普通匿名镜像。刷新失败时本地上次同步的 `site_hidden_sync/*` 规则保持不动。
    if (mirrorDownloadSetting.enableMirrorBrowse.isTrue) {
      log.info('MyTagsSetting refresh in mirror browse mode: use authenticated origin/reverse proxy only');
    }

    final int prevConnect = networkSetting.connectTimeout.value;
    final int prevReceive = networkSetting.receiveTimeout.value;
    if (timeoutMs != null) {
      ehRequest.setConnectTimeout(timeoutMs);
      ehRequest.setReceiveTimeout(timeoutMs);
    }

    log.info('refresh MyTagsSetting');

    ({List<({int number, String name})> tagSets, bool tagSetEnable, Color? tagSetBackgroundColor, List<WatchedTag> tags, String apikey}) defaultTagSetPageInfo;
    try {
      defaultTagSetPageInfo = await retry(
        () => ehRequest.requestMyTagsPage(tagSetNo: defaultTagSetNo, parser: EHSpiderParser.myTagsPage2TagSetNamesAndTagSetsAndApikey),
        retryIf: (e) => e is DioException,
        maxAttempts: 3,
      );
    } on DioException catch (e) {
      log.error('getTagSetFailed'.tr, e.errorMsg);
      return snapshotRefreshState(ok: false, error: 'dio', message: e.errorMsg ?? e.message ?? e.toString());
    } on EHSiteException catch (e) {
      log.error('getTagSetFailed'.tr, e.message);
      return snapshotRefreshState(ok: false, error: 'site', message: e.message);
    } catch (e) {
      log.error('getTagSetFailed'.tr, e.toString());
      return snapshotRefreshState(ok: false, error: 'unknown', message: e.toString());
    } finally {
      if (timeoutMs != null) {
        ehRequest.setConnectTimeout(prevConnect);
        ehRequest.setReceiveTimeout(prevReceive);
      }
    }

    onlineTags[defaultTagSetNo] = (
      enable: defaultTagSetPageInfo.tagSetEnable,
      tagSetBackGroundColor: defaultTagSetPageInfo.tagSetBackgroundColor,
      tags: defaultTagSetPageInfo.tags,
    );
    log.info('refresh default tag set success, length: ${onlineTags[defaultTagSetNo]!.tags.length}');

    final List<Future<void>> others = [];
    for (({int number, String name}) tagSet in defaultTagSetPageInfo.tagSets) {
      if (tagSet.number == defaultTagSetNo) {
        continue;
      }
      others.add(refreshOnlineTagSets(tagSet.number));
    }
    if (others.isNotEmpty) {
      await Future.wait(others);
    }
    final MyTagsRefreshResult refreshResult = snapshotRefreshState(ok: true);
    await MyTagsBlockSync.afterMyTagsRefresh(refreshOk: true);
    return refreshResult;
  }

  MyTagsRefreshResult snapshotRefreshState({bool ok = true, String? error, String? message}) {
    final Map<String, bool> tagSetsEnable = {};
    int hiddenTagCount = 0;
    onlineTags.forEach((tagSetNo, tagSetInfo) {
      tagSetsEnable['$tagSetNo'] = tagSetInfo.enable;
      if (!tagSetInfo.enable) {
        return;
      }
      hiddenTagCount += tagSetInfo.tags.where((tag) => tag.hidden).length;
    });
    return MyTagsRefreshResult(
      loggedIn: userSetting.hasLoggedIn(),
      ok: ok,
      error: error,
      message: message,
      onlineTagSetCount: onlineTags.length,
      hiddenTagCount: hiddenTagCount,
      tagSetsEnable: tagSetsEnable,
    );
  }

  /// 账号页（`/mytags`）带 E 站登录 Cookie 请求原站/已启用通用反代。出口 IP 被
  /// E 站限流封禁（ban 页）或 EX 站 Sad Panda 时，由 [EHRequest.requestMyTagsPage]
  /// 内部切换到经真实站点验证可用的代理池出口后重试；全部失败则抛回给调用方，
  /// 本地已同步的 `site_hidden_sync/*` 规则保持不动。
  Future<void> refreshOnlineTagSets(int tagSetNo, {bool syncHiddenToLocal = false}) async {
    if (!userSetting.hasLoggedIn()) {
      return;
    }

    log.info('refreshOnlineTagSets tagSetNo: $tagSetNo');

    ({List<({int number, String name})> tagSets, bool tagSetEnable, Color? tagSetBackgroundColor, List<WatchedTag> tags, String apikey}) pageInfo;
    try {
      pageInfo = await retry(
        () => ehRequest.requestMyTagsPage(tagSetNo: tagSetNo, parser: EHSpiderParser.myTagsPage2TagSetNamesAndTagSetsAndApikey),
        retryIf: (e) => e is DioException,
        maxAttempts: 3,
      );
    } on DioException catch (e) {
      log.error('getTagSetFailed'.tr, e.errorMsg);
      return;
    } on EHSiteException catch (e) {
      log.error('getTagSetFailed'.tr, e.message);
      return;
    } catch (e) {
      log.error('getTagSetFailed'.tr, e.toString());
      return;
    }

    onlineTags[tagSetNo] = (
      enable: pageInfo.tagSetEnable,
      tagSetBackGroundColor: pageInfo.tagSetBackgroundColor,
      tags: pageInfo.tags,
    );
    log.info('refresh tag set: $tagSetNo success, length: ${onlineTags[tagSetNo]!.tags.length}');
    if (syncHiddenToLocal && tagSetNo == defaultTagSetNo) {
      await MyTagsBlockSync.afterMyTagsRefresh(refreshOk: true);
    }
  }

  ({Color? tagSetBackGroundColor, WatchedTag tag})? getOnlineTagSetByTagData(TagData tagData) {
    for (({bool enable, Color? tagSetBackGroundColor, List<WatchedTag> tags}) tagSetInfo in onlineTags.values) {
      WatchedTag? tagSet = tagSetInfo.tags.firstWhereOrNull((tagSet) => tagSet.tagData.namespace == tagData.namespace && tagSet.tagData.key == tagData.key);
      if (tagSet != null) {
        return (tagSetBackGroundColor: tagSetInfo.tagSetBackGroundColor, tag: tagSet);
      }
    }

    return null;
  }

  /// Whether the given tag is marked as watched in any online tag set.
  bool containWatchedOnlineTag(TagData tagData) {
    for (({bool enable, Color? tagSetBackGroundColor, List<WatchedTag> tags}) tagSetInfo in onlineTags.values) {
      WatchedTag? tagSet = tagSetInfo.tags.firstWhereOrNull(
        (tagSet) => tagSet.tagData.namespace == tagData.namespace && tagSet.tagData.key == tagData.key,
      );
      if (tagSet != null && tagSet.watched) {
        return true;
      }
    }

    return false;
  }

  /// Whether the given tag is marked as hidden in any online tag set.
  bool containHiddenOnlineTag(TagData tagData) {
    for (({bool enable, Color? tagSetBackGroundColor, List<WatchedTag> tags}) tagSetInfo in onlineTags.values) {
      WatchedTag? tagSet = tagSetInfo.tags.firstWhereOrNull(
        (tagSet) => tagSet.tagData.namespace == tagData.namespace && tagSet.tagData.key == tagData.key,
      );
      if (tagSet != null && tagSet.hidden) {
        return true;
      }
    }

    return false;
  }

  Future<void> _clearOnlineTagSets() async {
    onlineTags.clear();
    log.debug('clear MyTagsSetting success');
  }
}
