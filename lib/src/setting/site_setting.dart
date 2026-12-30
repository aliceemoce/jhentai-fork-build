import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:retry/retry.dart';

import '../exception/eh_site_exception.dart';
import '../model/profile.dart';
import '../service/jh_service.dart';
import '../service/log.dart';
import 'eh_setting.dart';

SiteSetting siteSetting = SiteSetting();

class SiteSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  static RxBool preferJapaneseTitle = true.obs;

  static Rx<FrontPageDisplayType> frontPageDisplayType = FrontPageDisplayType.compact.obs;

  static RxBool isLargeThumbnail = false.obs;
  static RxInt thumbnailRows = 4.obs;
  static RxInt thumbnailsCountPerPage = 40.obs;

  /// 账号 `/uconfig.php`「Excluded Languages」已勾选的 `xl_<mask>` 列表。
  /// 镜像浏览匿名请求拿不到账号服务端过滤，本地列表/排行/自动下载统一按它过滤。
  static RxList<int> excludedLanguageMasks = <int>[].obs;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([userSetting, ehSetting]);

  @override
  ConfigEnum get configEnum => ConfigEnum.siteSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    preferJapaneseTitle.value = map['preferJapaneseTitle'] ?? true;
    frontPageDisplayType.value = FrontPageDisplayType.values[map['frontPageDisplayType']];
    isLargeThumbnail.value = map['isLargeThumbnail'];
    thumbnailRows.value = map['thumbnailRows'];
    thumbnailsCountPerPage.value = map['thumbnailsCountPerPage'];
    excludedLanguageMasks.assignAll(((map['excludedLanguageMasks'] as List?) ?? const [])
        .map((e) => e is int ? e : int.tryParse('$e') ?? 0)
        .where((e) => e > 0));
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'preferJapaneseTitle': preferJapaneseTitle.value,
      'frontPageDisplayType': frontPageDisplayType.value.index,
      'isLargeThumbnail': isLargeThumbnail.value,
      'thumbnailRows': thumbnailRows.value,
      'thumbnailsCountPerPage': thumbnailsCountPerPage.value,
      'excludedLanguageMasks': excludedLanguageMasks.toList(),
    });
  }

  @override
  Future<void> doInitBean() async {
    /// listen to login and logout
    ever(userSetting.ipbMemberId, (v) {
      if (userSetting.hasLoggedIn()) {
        fetchDataFromEH();
      } else {
        preferJapaneseTitle.value = true;
        frontPageDisplayType.value = FrontPageDisplayType.compact;
        isLargeThumbnail.value = false;
        thumbnailRows.value = 4;
        thumbnailsCountPerPage.value = 40;
        excludedLanguageMasks.clear();
        super.clearBeanConfig();
      }
    });

    ever(ehSetting.site, (_) {
      fetchDataFromEH();
    });
  }

  @override
  void doAfterBeanReady() {
    fetchDataFromEH();
  }

  Future<void> fetchDataFromEH() async {
    if (!userSetting.hasLoggedIn()) {
      return;
    }

    /// 镜像浏览模式下跳过整页站点设置同步：`/uconfig.php` 只有原站提供，镜像站没有这条路径。
    /// 打原站就会拉起代理池换节点、消耗 E 站出口 IP 并刷 ban 日志——这正是镜像模式要
    /// 规避的东西。设置项沿用当前值（缩略图行列、标题语言等在无登录分支里已给默认）。
    ///
    /// 但账号「Excluded Languages」必须单独同步：镜像浏览匿名请求不会执行账号语言过滤，
    /// 本地搜索/排行/自动下载全靠这份掩码复刻；只走带登录 Cookie 的原站/已启用通用反代，
    /// 失败保留上次同步结果。
    if (mirrorDownloadSetting.enableMirrorBrowse.isTrue) {
      log.info('Skip fetch site setting: mirror browse mode');
      await fetchExcludedLanguagesFromEH();
      return;
    }

    String site = ehSetting.site.value;
    log.info('Fetch site setting from $site');

    ({
      bool preferJapaneseTitle,
      List<Profile> profiles,
      FrontPageDisplayType frontPageDisplayType,
      bool isLargeThumbnail,
      int thumbnailRows,
      List<int> excludedLanguageMasks,
    }) settings;

    // 站点设置页同样会吃到按出口 IP 算的真 ban（"This IP address has been
    // temporarily banned ... The ban expires in ..."）。这是启动阶段最先打出去的
    // 请求之一：以前 catch 到 EHSiteException 只 log 一句就 return，既不换 IP 也不
    // 重试，界面就是「获取画廊数据失败」却没有触发自动换 IP。这里和画廊列表/详情
    // 页保持一致：真 ban 就换一个没被冷却的节点，再重试原请求。
    int banRetries = 0;
    while (true) {
      try {
        settings = await retry(
          () => ehRequest.requestSettingPage(EHSpiderParser.settingPage2SiteSetting),
          retryIf: (e) => e is DioException,
          maxAttempts: 3,
        );
        break;
      } on DioException catch (e) {
        log.error('Fetch site setting from $site fail', e.errorMsg);
        return;
      } on EHSiteException catch (e) {
        if (banRetries < 15 &&
            await switchNodeOnSiteIpBan(e, tag: 'fetchSiteSetting')) {
          banRetries++;
          continue;
        }
        log.error('Fetch site setting from $site fail', e.message);
        return;
      }
    }

    log.info('Fetch site setting from $site success');

    preferJapaneseTitle.value = settings.preferJapaneseTitle;
    frontPageDisplayType.value = settings.frontPageDisplayType;
    isLargeThumbnail.value = settings.isLargeThumbnail;
    thumbnailRows.value = settings.thumbnailRows;
    thumbnailsCountPerPage.value = thumbnailRows.value * (isLargeThumbnail.value ? 5 : 10);
    excludedLanguageMasks.assignAll(settings.excludedLanguageMasks);
    await saveBeanConfig();
  }

  /// 仅同步账号 Excluded Languages（`/uconfig.php` `#xlasel` 的 `xl_*` 勾选掩码）。
  /// 用于镜像浏览模式：浏览请求匿名走镜像，E 站账号级服务端语言过滤不生效，
  /// 必须在本地按同一份账号配置过滤。带登录 Cookie 请求原站，失败保留旧掩码。
  Future<void> fetchExcludedLanguagesFromEH() async {
    if (!userSetting.hasLoggedIn()) {
      return;
    }
    try {
      final List<int> masks = await retry(
        () => ehRequest.requestExcludedLanguages(parser: EHSpiderParser.settingPage2ExcludedLanguageMasks),
        retryIf: (e) => e is DioException,
        maxAttempts: 3,
      );
      excludedLanguageMasks.assignAll(masks);
      await saveBeanConfig();
      log.info('Fetch excluded languages success: ${masks.length}');
    } on DioException catch (e) {
      log.error('Fetch excluded languages fail', e.errorMsg);
    } on EHSiteException catch (e) {
      log.error('Fetch excluded languages fail', e.message);
    } catch (e) {
      log.error('Fetch excluded languages fail', e.toString());
    }
  }
}

enum FrontPageDisplayType {
  minimal,
  minimalPlus,
  compact,
  extended,
  thumbnail,
}
