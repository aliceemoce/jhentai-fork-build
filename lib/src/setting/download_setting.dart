import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:path/path.dart';

import '../service/jh_service.dart';
import 'google_drive_setting.dart';
import '../utils/toast_util.dart';

DownloadSetting downloadSetting = DownloadSetting();

class DownloadSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  late String defaultDownloadPath;
  late RxString downloadPath;
  RxBool downloadOriginalImageByDefault = false.obs;
  RxnString defaultGalleryGroup = RxnString();
  RxnString defaultArchiveGroup = RxnString();
  RxBool prioritizeRecentGalleryGroups = true.obs;
  List<String> recentGalleryGroups = [];
  late String defaultExtraGalleryScanPath;
  late RxList<String> extraGalleryScanPath;
  late RxString singleImageSavePath;
  late RxString tempDownloadPath;
  RxInt downloadTaskConcurrency = 6.obs;
  RxInt maximum = 2.obs;
  Rx<Duration> period = const Duration(seconds: 1).obs;
  RxBool downloadAllGalleriesOfSamePriority = false.obs;
  RxBool useJH2UpdateGallery = true.obs;
  RxInt archiveDownloadIsolateCount = 1.obs;
  RxBool manageArchiveDownloadConcurrency = true.obs;
  RxBool deleteArchiveFileAfterDownload = true.obs;
  RxBool restoreTasksAutomatically = false.obs;
  /// Forbidden by product rule: never auto-clear tasks the user did not manually delete.
  RxBool removeMissingDownloadsAutomatically = false.obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.downloadSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    if (!GetPlatform.isIOS) {
      downloadPath.value = map['downloadPath'] ?? downloadPath.value;
      singleImageSavePath.value = map['singleImageSavePath'] ?? singleImageSavePath.value;
    }
    if (map['extraGalleryScanPath'] != null) {
      extraGalleryScanPath.addAll(map['extraGalleryScanPath'].cast<String>());
      extraGalleryScanPath.value = extraGalleryScanPath.toSet().toList();
    }
    downloadOriginalImageByDefault.value = map['downloadOriginalImageByDefault'] ?? downloadOriginalImageByDefault.value;
    defaultGalleryGroup.value = map['defaultGalleryGroup'];
    defaultArchiveGroup.value = map['defaultArchiveGroup'];
    prioritizeRecentGalleryGroups.value = map['prioritizeRecentGalleryGroups'] ?? prioritizeRecentGalleryGroups.value;
    if (map['recentGalleryGroups'] != null) {
      recentGalleryGroups = map['recentGalleryGroups'].cast<String>();
    }
    downloadTaskConcurrency.value = map['downloadTaskConcurrency'];
    maximum.value = map['maximum'];
    period.value = Duration(milliseconds: map['period']);
    downloadAllGalleriesOfSamePriority.value =
        map['downloadAllGalleriesOfSamePriority'] ?? map['downloadAllGallerysOfSamePriority'] ?? downloadAllGalleriesOfSamePriority.value;
    useJH2UpdateGallery.value = map['useJH2UpdateGallery'] ?? useJH2UpdateGallery.value;
    archiveDownloadIsolateCount.value = map['archiveDownloadIsolateCount'] ?? archiveDownloadIsolateCount.value;
    if (archiveDownloadIsolateCount.value > 10) {
      archiveDownloadIsolateCount.value = 10;
    }
    manageArchiveDownloadConcurrency.value = map['manageArchiveDownloadConcurrency'] ?? manageArchiveDownloadConcurrency.value;
    deleteArchiveFileAfterDownload.value = map['deleteArchiveFileAfterDownload'] ?? deleteArchiveFileAfterDownload.value;
    restoreTasksAutomatically.value = map['restoreTasksAutomatically'] ?? restoreTasksAutomatically.value;
    removeMissingDownloadsAutomatically.value = map['removeMissingDownloadsAutomatically'] ?? removeMissingDownloadsAutomatically.value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'downloadPath': downloadPath.value,
      'extraGalleryScanPath': extraGalleryScanPath.value,
      'singleImageSavePath': singleImageSavePath.value,
      'downloadOriginalImageByDefault': downloadOriginalImageByDefault.value,
      'defaultGalleryGroup': defaultGalleryGroup.value,
      'defaultArchiveGroup': defaultArchiveGroup.value,
      'prioritizeRecentGalleryGroups': prioritizeRecentGalleryGroups.value,
      'recentGalleryGroups': recentGalleryGroups,
      'downloadTaskConcurrency': downloadTaskConcurrency.value,
      'maximum': maximum.value,
      'period': period.value.inMilliseconds,
      'downloadAllGalleriesOfSamePriority': downloadAllGalleriesOfSamePriority.value,
      'useJH2UpdateGallery': useJH2UpdateGallery.value,
      'archiveDownloadIsolateCount': archiveDownloadIsolateCount.value,
      'manageArchiveDownloadConcurrency': manageArchiveDownloadConcurrency.value,
      'deleteArchiveFileAfterDownload': deleteArchiveFileAfterDownload.value,
      'restoreTasksAutomatically': restoreTasksAutomatically.value,
      'removeMissingDownloadsAutomatically': removeMissingDownloadsAutomatically.value,
    });
  }

  @override
  Future<void> doInitBean() async {
    defaultDownloadPath = join(pathService.getVisibleDir().path, 'download');
    downloadPath = defaultDownloadPath.obs;
    defaultExtraGalleryScanPath = join(pathService.getVisibleDir().path, 'local_gallery');
    extraGalleryScanPath = <String>[defaultExtraGalleryScanPath].obs;
    singleImageSavePath = join(pathService.getVisibleDir().path, 'save').obs;
    tempDownloadPath = join(pathService.tempDir.path, EHConsts.appName).obs;
  }

  @override
  void doAfterBeanReady() {
    /// 下载目录可能是伸向网络盘（SMB）的符号链接；盘离线时 `Directory.create`
    /// 要等 SMB 超时（本机实测 47.5 秒），放在 doInitBean 里会把整个启动链和首帧
    /// 一起卡住（`first frame drawn in 50866ms`）。这里改到首帧后的异步 IO，
    /// 网络盘不可用只影响下载并提示，不再阻塞界面启动。
    unawaited(_prepareDownloadDirectoriesAfterStartup());
  }

  Future<void> _prepareDownloadDirectoriesAfterStartup() async {
    await _ensureDownloadDirExists();
    await _clearTempDownloadPath();
  }

  Future<void> saveDownloadPath(String downloadPath) async {
    log.debug('saveDownloadPath:$downloadPath');
    this.downloadPath.value = downloadPath;
    await saveBeanConfig();
  }

  Future<void> addExtraGalleryScanPath(String newPath) async {
    log.debug('addExtraGalleryScanPath:$newPath');
    extraGalleryScanPath.add(newPath);
    await saveBeanConfig();
  }

  Future<void> removeExtraGalleryScanPath(String path) async {
    log.debug('removeExtraGalleryScanPath:$path');
    extraGalleryScanPath.remove(path);
    await saveBeanConfig();
  }

  Future<void> saveSingleImageSavePath(String singleImageSavePath) async {
    log.debug('saveSingleImageSavePath:$singleImageSavePath');
    this.singleImageSavePath.value = singleImageSavePath;
    await saveBeanConfig();
  }

  Future<void> saveDownloadOriginalImageByDefault(bool value) async {
    log.debug('saveDownloadOriginalImageByDefault:$value');
    this.downloadOriginalImageByDefault.value = value;
    await saveBeanConfig();
  }

  Future<void> saveDefaultGalleryGroup(String? group) async {
    log.debug('saveDefaultGalleryGroup:$group');
    this.defaultGalleryGroup.value = group;
    await saveBeanConfig();
  }

  Future<void> saveDefaultArchiveGroup(String? group) async {
    log.debug('saveDefaultArchiveGroup:$group');
    this.defaultArchiveGroup.value = group;
    await saveBeanConfig();
  }

  Future<void> savePrioritizeRecentGalleryGroups(bool value) async {
    log.debug('savePrioritizeRecentGalleryGroups:$value');
    prioritizeRecentGalleryGroups.value = value;
    await saveBeanConfig();
  }

  List<String> get preferredGalleryGroups => prioritizeRecentGalleryGroups.isTrue ? recentGalleryGroups : const [];

  Future<void> saveRecentGalleryGroup(String group) async {
    log.debug('saveRecentGalleryGroup:$group');
    if (prioritizeRecentGalleryGroups.isFalse) {
      return;
    }
    recentGalleryGroups.removeWhere((candidate) => candidate == group);
    recentGalleryGroups.insert(0, group);
    await saveBeanConfig();
  }

  Future<void> saveDownloadTaskConcurrency(int downloadTaskConcurrency) async {
    log.debug('saveDownloadTaskConcurrency:$downloadTaskConcurrency');
    this.downloadTaskConcurrency.value = downloadTaskConcurrency;
    await saveBeanConfig();
  }

  Future<void> saveMaximum(int maximum) async {
    log.debug('saveMaximum:$maximum');
    this.maximum.value = maximum;
    await saveBeanConfig();
  }

  Future<void> savePeriod(Duration period) async {
    log.debug('savePeriod:$period');
    this.period.value = period;
    await saveBeanConfig();
  }

  Future<void> saveDownloadAllGalleriesOfSamePriority(bool value) async {
    log.debug('saveDownloadAllGalleriesOfSamePriority:$value');
    downloadAllGalleriesOfSamePriority.value = value;
    await saveBeanConfig();
  }
  
  Future<void> saveUseJH2UpdateGallery(bool value) async {
    log.debug('saveUseJH2UpdateGallery:$value');
    useJH2UpdateGallery.value = value;
    await saveBeanConfig();
  }

  Future<void> saveArchiveDownloadIsolateCount(int count) async {
    log.debug('saveArchiveDownloadIsolateCount:$count');
    archiveDownloadIsolateCount.value = count;
    await saveBeanConfig();
  }

  Future<void> saveManageArchiveDownloadConcurrency(bool value) async {
    log.debug('saveManageArchiveDownloadConcurrency:$value');
    manageArchiveDownloadConcurrency.value = value;
    await saveBeanConfig();
  }

  Future<void> saveDeleteArchiveFileAfterDownload(bool value) async {
    log.debug('saveDeleteArchiveFileAfterDownload:$value');
    deleteArchiveFileAfterDownload.value = value;
    await saveBeanConfig();
  }

  Future<void> saveRestoreTasksAutomatically(bool value) async {
    log.debug('saveRestoreTasksAutomatically:$value');
    restoreTasksAutomatically.value = value;
    await saveBeanConfig();
  }

  Future<void> saveRemoveMissingDownloadsAutomatically(bool value) async {
    log.debug('saveRemoveMissingDownloadsAutomatically:$value');
    removeMissingDownloadsAutomatically.value = value;
    await saveBeanConfig();
  }

  Future<void> _ensureDownloadDirExists() async {
    /// 云端直存开启后图片直接写 Google Drive，启动时不再触碰可能是离线 SMB 的本地下载目录；
    /// 否则 SMB 离线时这里会等待二十多秒再报 PathNotFoundException。
    if (!googleDriveSetting.enableDirectCloudDownload.value) {
      try {
        await Directory(downloadPath.value).create(recursive: true);
      } on Exception catch (e) {
        toast('brokenDownloadPathHint'.tr);
        log.error(e);
        log.uploadError(
          e,
          extraInfos: {
            'defaultDownloadPath': this.defaultDownloadPath,
            'downloadPath': this.downloadPath.value,
            'exists': pathService.getVisibleDir().existsSync(),
          },
        );
      }
    }

    /// 本地目录独立创建：上面下载盘（SMB）失败时，本地额外扫描目录和单图
    /// 保存目录仍必须就绪，不能被一起跳过。
    try {
      await Directory(defaultExtraGalleryScanPath).create(recursive: true);
      await Directory(singleImageSavePath.value).create(recursive: true);
    } on Exception catch (e) {
      log.error(e);
    }
  }

  Future<void> _clearTempDownloadPath() async {
    try {
      Directory directory = Directory(tempDownloadPath.value);
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
      await Directory(tempDownloadPath.value).create();
    } on Exception catch (e) {
      log.error(e);
    }
  }
}
