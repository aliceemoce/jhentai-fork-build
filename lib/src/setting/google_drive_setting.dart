import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';

GoogleDriveSetting googleDriveSetting = GoogleDriveSetting();

/// 下载内容上传 Google Drive 的设置。
///
/// 授权 token 不写在这里（单独存放在 `google_drive_auth.json`），
/// 本 Bean 只存开关、云端目标路径与目标文件夹 id 缓存。
class GoogleDriveSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  /// 目标路径与本地下载库对应：本地 `H:\jhentai\download`
  /// 对应云端共享盘 `H盘/jhentai/download`。
  static const String defaultFolderPath = 'H盘/jhentai/download';

  /// 旧 F55 默认值，读取到它时迁移到 [defaultFolderPath]。
  static const String legacyDefaultFolderName = 'JHenTai';

  /// 画廊下载完成后自动上传到 Google Drive（默认开启；未授权时不会入队）。
  RxBool enableAutoUpload = true.obs;

  /// 挂载盘直存：下载图片字节直接写入本机已挂载的 Google Drive 盘；
  /// 封面与阅读按普通本地文件读取（默认开启）。
  RxBool enableDirectCloudDownload = true.obs;

  /// Google Drive 云端目标路径（多级用 `/` 分隔，对应挂载盘根目录下的相对目录）。
  RxString folderName = defaultFolderPath.obs;

  /// 本机已挂载 Google Drive 盘的根目录，默认 `G:\`。
  ///
  /// 直存图片作为本地文件写入该挂载盘，阅读时也直接读取该盘文件；
  /// 应用不再绕开挂载层通过 Drive API 整文件下载。
  static const String defaultMountRootPath = 'G:\\';

  RxString mountRootPath = defaultMountRootPath.obs;

  /// 已解析的 [folderName] 对应的 Drive 目标文件夹 id 缓存。
  RxString remoteRootFolderId = ''.obs;

  /// [remoteRootFolderId] 对应的路径；路径变化后缓存自动失效。
  RxString remoteRootFolderName = ''.obs;

  /// 归一化云端路径：反斜杠转 `/`、去空白与多余斜杠；空则回落默认目标。
  static String normalizeFolderPath(String? raw) {
    final String replaced = (raw ?? '').replaceAll('\\', '/');
    final List<String> segments = replaced
        .split('/')
        .map((String segment) => segment.trim())
        .where((String segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) {
      return defaultFolderPath;
    }
    return segments.join('/');
  }

  /// 归一化挂载盘根路径：去空白与尾部分隔符；空则回落默认 `G:\`。
  static String normalizeMountRootPath(String? raw) {
    String normalized = (raw ?? '').trim();
    if (normalized.isEmpty) {
      return defaultMountRootPath;
    }
    normalized = normalized.replaceAll('/', '\\');
    while (normalized.length > 1 && (normalized.endsWith('\\') || normalized.endsWith('/'))) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  @override
  ConfigEnum get configEnum => ConfigEnum.googleDriveSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);
    enableAutoUpload.value = map['enableAutoUpload'] ?? enableAutoUpload.value;
    enableDirectCloudDownload.value = map['enableDirectCloudDownload'] ?? enableDirectCloudDownload.value;
    String storedPath = normalizeFolderPath(map['folderName'] as String?);
    if (storedPath == legacyDefaultFolderName) {
      storedPath = defaultFolderPath;
    }
    folderName.value = storedPath;
    mountRootPath.value = normalizeMountRootPath(map['mountRootPath'] as String?);
    remoteRootFolderId.value = map['remoteRootFolderId'] ?? remoteRootFolderId.value;
    remoteRootFolderName.value = map['remoteRootFolderName'] ?? remoteRootFolderName.value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'enableAutoUpload': enableAutoUpload.value,
      'enableDirectCloudDownload': enableDirectCloudDownload.value,
      'folderName': folderName.value,
      'mountRootPath': mountRootPath.value,
      'remoteRootFolderId': remoteRootFolderId.value,
      'remoteRootFolderName': remoteRootFolderName.value,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}

  Future<void> saveEnableAutoUpload(bool value) async {
    log.debug('saveEnableAutoUpload: $value');
    enableAutoUpload.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableDirectCloudDownload(bool value) async {
    log.debug('saveEnableDirectCloudDownload: $value');
    enableDirectCloudDownload.value = value;
    await saveBeanConfig();
  }

  Future<void> saveFolderName(String name) async {
    String normalized = normalizeFolderPath(name);
    log.debug('saveFolderName: $normalized');
    folderName.value = normalized;
    if (remoteRootFolderName.value != normalized) {
      remoteRootFolderId.value = '';
      remoteRootFolderName.value = '';
    }
    await saveBeanConfig();
  }

  Future<void> saveMountRootPath(String raw) async {
    String normalized = normalizeMountRootPath(raw);
    log.debug('saveMountRootPath: $normalized');
    mountRootPath.value = normalized;
    await saveBeanConfig();
  }

  Future<void> saveRemoteRootFolder(String name, String id) async {
    remoteRootFolderName.value = name;
    remoteRootFolderId.value = id;
    await saveBeanConfig();
  }
}