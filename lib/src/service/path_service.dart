import 'dart:io';

import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';

import 'jh_service.dart';
import 'log.dart';

PathService pathService = PathService();

class PathService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  /// visible for all
  late Directory tempDir;

  /// visible on ios&windows&macos
  Directory? appDocDir;

  /// visible on windows
  Directory? appSupportDir;

  /// visible on android
  Directory? externalStorageDir;

  Directory? systemDownloadDir;

  @override
  List<JHLifeCircleBean> get initDependencies => [];

  @override
  Future<void> doInitBean() async {
    // 逐个取，某一个拿不到不至于让整批目录一起变空：
    // 目录全空会让取路径的地方直接崩，进而把启动链永久卡住。
    try {
      tempDir = await getTemporaryDirectory();
    } catch (e, s) {
      log.error('getTemporaryDirectory failed', e, s);
    }
    try {
      appDocDir = await getApplicationDocumentsDirectory();
    } catch (e, s) {
      log.error('getApplicationDocumentsDirectory failed', e, s);
    }
    try {
      appSupportDir = await getApplicationSupportDirectory();
    } catch (e, s) {
      log.error('getApplicationSupportDirectory failed', e, s);
    }
    /// 无界面验证 / 便携运行时可用环境变量隔离应用数据目录，避免影响正式数据。
    final String dataDirOverride = Platform.environment['JHENTAI_DATA_DIR']?.trim() ?? '';
    if (dataDirOverride.isNotEmpty) {
      try {
        appSupportDir = Directory(dataDirOverride)..createSync(recursive: true);
      } catch (e, s) {
        log.error('JHENTAI_DATA_DIR override failed: $dataDirOverride', e, s);
      }
    }
    try {
      systemDownloadDir = await getDownloadsDirectory();
    } catch (e, s) {
      log.error('getDownloadsDirectory failed', e, s);
    }
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Directory getVisibleDir() {
    if (Platform.isAndroid && externalStorageDir != null) {
      return externalStorageDir!;
    }
    if (GetPlatform.isWindows && appSupportDir != null) {
      return appSupportDir!;
    }
    if (GetPlatform.isLinux && appSupportDir != null) {
      return appSupportDir!;
    }
    return appDocDir ?? appSupportDir ?? systemDownloadDir!;
  }
}
