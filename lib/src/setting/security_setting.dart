import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:extended_image/extended_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_windowmanager_plus/flutter_windowmanager_plus.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path/path.dart';

import '../service/jh_service.dart';

SecuritySetting securitySetting = SecuritySetting();

class SecuritySetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  RxBool enableBlur = false.obs;
  RxnString encryptedPassword = RxnString(null);
  RxBool enablePasswordAuth = false.obs;
  RxBool enableBiometricAuth = false.obs;
  RxBool enableAuthOnResume = false.obs;
  RxBool hideImagesInAlbum = false.obs;

  RxBool supportBiometricAuth = false.obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.securitySetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    enableBlur.value = map['enableBlur'] ?? enableBlur.value;
    encryptedPassword.value = map['encryptedPassword'] ?? encryptedPassword.value;
    enablePasswordAuth.value = map['enablePasswordAuth'] ?? enablePasswordAuth.value;
    enableBiometricAuth.value = map['enableBiometricAuth'] ?? enableBiometricAuth.value;
    enableAuthOnResume.value = map['enableAuthOnResume'] ?? enableAuthOnResume.value;
    hideImagesInAlbum.value = map['hideImagesInAlbum'] ?? hideImagesInAlbum.value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'enableBlur': enableBlur.value,
      'encryptedPassword': encryptedPassword.value,
      'enablePasswordAuth': enablePasswordAuth.value,
      'enableBiometricAuth': enableBiometricAuth.value,
      'enableAuthOnResume': enableAuthOnResume.value,
      'hideImagesInAlbum': hideImagesInAlbum.value,
    });
  }

  @override
  Future<void> doInitBean() async {
    // 生物识别能力探测已挪到 [doAfterBeanReady]：
    // 这个探测要经过系统生物识别服务，在这台机器上出现过长时间不返回；
    // 它原本卡在启动链里同步等待，一挂住界面就永远出不来。
  }

  /// 探测本机是否具备生物识别能力。
  ///
  /// 只在应用就绪之后异步执行，结果写进 [supportBiometricAuth] 由界面响应。
  /// 探测不成功一律按「不支持」处理——它只影响设置页是否出现那个开关，
  /// 不能反过来拖住启动。
  Future<void> _detectBiometricSupport() async {
    try {
      final List<BiometricType> types = await LocalAuthentication().getAvailableBiometrics();
      if (GetPlatform.isWindows) {
        /**
         * @see [local_auth_windows](https://github.com/flutter/packages/blob/733869c981a3d0c649d904febc486b47ddb5f672/packages/local_auth/local_auth_windows/lib/local_auth_windows.dart#L54)
         */
        supportBiometricAuth.value = types.any((t) => t == BiometricType.strong);
      } else if (GetPlatform.isMobile) {
        supportBiometricAuth.value = types.isNotEmpty;
      }
      log.debug('Init SecuritySetting.supportBiometricAuth: ${supportBiometricAuth.value}');
    } catch (e, s) {
      log.error('Init SecuritySetting biometric probe failed', e, s);
      supportBiometricAuth.value = false;
    }
  }

  @override
  void doAfterBeanReady() {
    // 放在这里而不是启动链里：应用就绪回调此时界面已经建好，
    // 即使系统服务迟迟不响应，用户看到的也是正常界面而不是黑屏干等。
    unawaited(_detectBiometricSupport());

    if (GetPlatform.isAndroid) {
      ever(enableBlur, (_) {
        if (enableBlur.isTrue) {
          FlutterWindowManagerPlus.addFlags(FlutterWindowManagerPlus.FLAG_SECURE);
        } else {
          FlutterWindowManagerPlus.clearFlags(FlutterWindowManagerPlus.FLAG_SECURE);
          saveEnableAuthOnResume(false);
        }
        SystemChrome.setSystemUIOverlayStyle(
          const SystemUiOverlayStyle(systemStatusBarContrastEnforced: true),
        );
      });
    }
    
    ever(enableAuthOnResume, (_) {
      if (enableAuthOnResume.isTrue) {
        saveEnableBlur(true);
      }
    });

    ever(hideImagesInAlbum, (_) {
      Directory directory = Directory(downloadSetting.downloadPath.value);
      File file = File(join(directory.path, '.nomedia'));
      if (hideImagesInAlbum.isTrue) {
        file.create();
      } else {
        file.delete().ignore();
      }
    });
  }

  Future<void> saveEnableBlur(bool enableBlur) async {
    log.debug('saveEnableBlur:$enableBlur');
    this.enableBlur.value = enableBlur;
    await saveBeanConfig();
  }

  Future<void> savePassword(String rawPassword) async {
    String md5 = keyToMd5(rawPassword);
    log.debug('saveEncryptedPassword:$md5');
    this.encryptedPassword.value = md5;
    await saveBeanConfig();
  }

  Future<void> saveEnablePasswordAuth(bool enablePasswordAuth) async {
    log.debug('saveEnablePasswordAuth:$enablePasswordAuth');
    this.enablePasswordAuth.value = enablePasswordAuth;
    await saveBeanConfig();
  }

  Future<void> saveEnableBiometricAuth(bool enableBiometricAuth) async {
    log.debug('saveEnableBiometricAuth:$enableBiometricAuth');
    this.enableBiometricAuth.value = enableBiometricAuth;
    await saveBeanConfig();
  }

  Future<void> saveEnableAuthOnResume(bool enableAuthOnResume) async {
    log.debug('saveEnableAuthOnResume:$enableAuthOnResume');
    this.enableAuthOnResume.value = enableAuthOnResume;
    await saveBeanConfig();
  }

  Future<void> saveHideImagesInAlbum(bool hideImagesInAlbum) async {
    log.debug('saveHideImagesInAlbum:$hideImagesInAlbum');
    this.hideImagesInAlbum.value = hideImagesInAlbum;
    await saveBeanConfig();
  }
}
