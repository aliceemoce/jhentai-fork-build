import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';

BtDownloadSetting btDownloadSetting = BtDownloadSetting();

/// F58 BT 种子优先下载设置。
///
/// - [enableTorrentFirst]：下载画廊时若存在可用种子，先走 aria2 BT 下载；
/// - [fallbackDays]：种子下载超过 1 天或 3 天仍未完成，停止 BT 并回退普通下载；
/// - [aria2Path]：可选的 aria2c.exe 路径覆盖（为空时使用 assets 内置的官方 1.37.0 版本）；
/// - [maxStagingGB]：BT 本地暂存目录（bt_staging）占用上限（GB），0 表示不限；达到上限后新画廊跳过 BT，直接逐图直存 Google Drive。
class BtDownloadSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  static const List<int> allowedFallbackDays = <int>[1, 3];
  static const List<int> allowedMaxStagingGB = <int>[0, 10, 20, 50, 100];
  static const int defaultMaxStagingGB = 20;
  static const String defaultGitHubRelayRepo = 'your-github-account/github-to-gdrive-backup';
  static const String defaultGitHubRelayWorkflow = 'bt-relay.yml';
  static const String defaultGitHubRelayRef = 'main';

  RxBool enableTorrentFirst = true.obs;

  RxInt fallbackDays = 1.obs;

  RxString aria2Path = ''.obs;

  RxInt maxStagingGB = defaultMaxStagingGB.obs;

  /// F88：云端直存开启时，优先用 GitHub Actions 中转下载种子并把图片直接上传 Google Drive。
  RxBool enableGitHubBtRelay = false.obs;

  RxString githubRelayRepo = defaultGitHubRelayRepo.obs;

  RxString githubRelayWorkflow = defaultGitHubRelayWorkflow.obs;

  RxString githubRelayRef = defaultGitHubRelayRef.obs;

  /// GitHub PAT（需要 actions:write 权限），仅保存在本机配置中，不写日志。
  RxString githubRelayToken = ''.obs;

  static int normalizeFallbackDays(dynamic raw) {
    final int? days = raw is num ? raw.toInt() : int.tryParse('$raw');
    if (days == null || !allowedFallbackDays.contains(days)) {
      return 1;
    }
    return days;
  }

  static int normalizeMaxStagingGB(dynamic raw) {
    final int? gb = raw is num ? raw.toInt() : int.tryParse('$raw');
    if (gb == null || !allowedMaxStagingGB.contains(gb)) {
      return defaultMaxStagingGB;
    }
    return gb;
  }

  @override
  ConfigEnum get configEnum => ConfigEnum.btDownloadSetting;

  @override
  void applyBeanConfig(String configString) {
    final Map map = jsonDecode(configString);
    enableTorrentFirst.value = map['enableTorrentFirst'] ?? enableTorrentFirst.value;
    fallbackDays.value = normalizeFallbackDays(map['fallbackDays'] ?? fallbackDays.value);
    aria2Path.value = map['aria2Path'] ?? aria2Path.value;
    maxStagingGB.value = normalizeMaxStagingGB(map['maxStagingGB'] ?? maxStagingGB.value);
    enableGitHubBtRelay.value = map['enableGitHubBtRelay'] == true;
    githubRelayRepo.value = _normalizeText(map['githubRelayRepo'], defaultGitHubRelayRepo);
    githubRelayWorkflow.value = _normalizeText(map['githubRelayWorkflow'], defaultGitHubRelayWorkflow);
    githubRelayRef.value = _normalizeText(map['githubRelayRef'], defaultGitHubRelayRef);
    githubRelayToken.value = (map['githubRelayToken'] ?? '').toString().trim();
  }

  static String _normalizeText(dynamic raw, String fallback) {
    final String value = (raw ?? '').toString().trim();
    return value.isEmpty ? fallback : value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'enableTorrentFirst': enableTorrentFirst.value,
      'fallbackDays': fallbackDays.value,
      'aria2Path': aria2Path.value,
      'maxStagingGB': maxStagingGB.value,
      'enableGitHubBtRelay': enableGitHubBtRelay.value,
      'githubRelayRepo': githubRelayRepo.value,
      'githubRelayWorkflow': githubRelayWorkflow.value,
      'githubRelayRef': githubRelayRef.value,
      'githubRelayToken': githubRelayToken.value,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}

  Future<void> saveEnableTorrentFirst(bool value) async {
    log.debug('saveEnableTorrentFirst: $value');
    enableTorrentFirst.value = value;
    await saveBeanConfig();
  }

  Future<void> saveFallbackDays(int value) async {
    final int normalized = normalizeFallbackDays(value);
    log.debug('saveFallbackDays: $normalized');
    fallbackDays.value = normalized;
    await saveBeanConfig();
  }

  Future<void> saveAria2Path(String value) async {
    log.debug('saveAria2Path: $value');
    aria2Path.value = value.trim();
    await saveBeanConfig();
  }

  Future<void> saveMaxStagingGB(int value) async {
    final int normalized = normalizeMaxStagingGB(value);
    log.debug('saveMaxStagingGB: $normalized');
    maxStagingGB.value = normalized;
    await saveBeanConfig();
  }

  Future<void> saveEnableGitHubBtRelay(bool value) async {
    log.debug('saveEnableGitHubBtRelay: $value');
    enableGitHubBtRelay.value = value;
    await saveBeanConfig();
  }

  Future<void> saveGitHubRelayRepo(String value) async {
    final String normalized = _normalizeText(value, defaultGitHubRelayRepo);
    log.debug('saveGitHubRelayRepo: $normalized');
    githubRelayRepo.value = normalized;
    await saveBeanConfig();
  }

  Future<void> saveGitHubRelayWorkflow(String value) async {
    final String normalized = _normalizeText(value, defaultGitHubRelayWorkflow);
    log.debug('saveGitHubRelayWorkflow: $normalized');
    githubRelayWorkflow.value = normalized;
    await saveBeanConfig();
  }

  Future<void> saveGitHubRelayRef(String value) async {
    final String normalized = _normalizeText(value, defaultGitHubRelayRef);
    log.debug('saveGitHubRelayRef: $normalized');
    githubRelayRef.value = normalized;
    await saveBeanConfig();
  }

  Future<void> saveGitHubRelayToken(String value) async {
    final String normalized = value.trim();
    log.debug('saveGitHubRelayToken: ${normalized.isEmpty ? 'empty' : 'set'}');
    githubRelayToken.value = normalized;
    await saveBeanConfig();
  }
}
