import 'dart:collection';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/utils/screen_size_util.dart';
import 'package:throttling/throttling.dart';
import 'package:window_manager/window_manager.dart';

import '../config/runtime_flags.dart';
import '../setting/preference_setting.dart';
import 'app_update_service.dart';
import 'jh_service.dart';
import 'log.dart';

WindowService windowService = WindowService();

class WindowService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  bool windowManagerInited = false;

  double windowWidth = 1280;
  double windowHeight = 720;
  bool isMaximized = false;
  bool isFullScreen = false;

  double leftColumnWidthRatio = 1 - 0.618;

  final Debouncing windowResizedDebouncing = Debouncing(duration: const Duration(milliseconds: 300));
  final Debouncing columnResizedDebouncing = Debouncing(duration: const Duration(milliseconds: 300));

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([localConfigService, preferenceSetting, appUpdateService]);

  @override
  Future<void> doInitBean() async {
    windowWidth = await localConfigService.read(configKey: ConfigEnum.windowWidth).then((value) => value != null ? double.parse(value) : windowWidth);
    windowHeight = await localConfigService.read(configKey: ConfigEnum.windowHeight).then((value) => value != null ? double.parse(value) : windowHeight);
    isMaximized = await localConfigService.read(configKey: ConfigEnum.windowMaximize).then((value) => value != null ? value == 'true' : isMaximized);
    isFullScreen = await localConfigService.read(configKey: ConfigEnum.windowFullScreen).then((value) => value != null ? value == 'true' : isFullScreen);
    leftColumnWidthRatio =
        await localConfigService.read(configKey: ConfigEnum.leftColumnWidthRatio).then((value) => value != null ? double.parse(value) : leftColumnWidthRatio);
    leftColumnWidthRatio = max(0.01, leftColumnWidthRatio);

    if (GetPlatform.isDesktop && !jhHeadlessCliMode) {
      await windowManager.ensureInitialized();

      // 不再通过「等首帧栅格化完成」的方式来显示窗口。实测那个信号在系统繁忙时能拖到
      // 几十秒（量到过 66 秒），窗口迟迟不出现，用户看到的就是「点了图标半天出不来窗口」。
      // 这里直接按保存的尺寸与外观把窗口显示出来；内容首帧本身只要两三百毫秒，
      // 不会出现长时间白屏。
      final int showWatchStart = DateTime.now().millisecondsSinceEpoch;

      await windowManager.setTitle('JHenTai');
      await windowManager.setTitleBarStyle(
        GetPlatform.isWindows ? TitleBarStyle.hidden : TitleBarStyle.normal,
      );
      await windowManager.setBackgroundColor(Colors.transparent);
      await windowManager.setSize(Size(windowWidth, windowHeight));
      await windowManager.setAlignment(Alignment.center);
      await windowManager.show();
      log.info('Startup: window shown after '
          '${DateTime.now().millisecondsSinceEpoch - showWatchStart}ms');
      await windowManager.focus();
      if (preferenceSetting.launchInFullScreen.isTrue) {
        await windowManager.setFullScreen(true);
      }
      if (isMaximized) {
        await windowManager.maximize();
      }
      await syncChromeStateFromWindowManager();
      windowManagerInited = true;
    }
  }

  @override
  Future<void> doAfterBeanReady() async {}

  void handleDoubleColumnResized(UnmodifiableListView<double> ratios) {
    if (leftColumnWidthRatio == ratios[0]) {
      return;
    }

    columnResizedDebouncing.debounce(() {
      leftColumnWidthRatio = max(0.01, ratios[0]);

      log.info('Resize left column ratio to: $leftColumnWidthRatio');
      localConfigService.write(configKey: ConfigEnum.leftColumnWidthRatio, value: leftColumnWidthRatio.toString());
    });
  }

  void handleWindowResized() {
    windowResizedDebouncing.debounce(() {
      windowWidth = fullScreenWidth;
      windowHeight = screenHeight;

      log.info('Resize window to: $windowWidth x $windowHeight');

      localConfigService.write(configKey: ConfigEnum.windowWidth, value: windowWidth.toString());
      localConfigService.write(configKey: ConfigEnum.windowHeight, value: windowHeight.toString());
    });
  }

  Future<int> saveMaximizeWindow(bool isMaximized) {
    log.info(isMaximized ? 'Maximized window' : 'Restored window');

    this.isMaximized = isMaximized;
    return localConfigService.write(configKey: ConfigEnum.windowMaximize, value: isMaximized.toString());
  }

  Future<int> saveFullScreen(bool isFullScreen) {
    log.info(isFullScreen ? 'Enter full screen' : 'Leave full screen');

    this.isFullScreen = isFullScreen;
    return localConfigService.write(configKey: ConfigEnum.windowFullScreen, value: isFullScreen.toString());
  }

  /// Align persisted chrome flags with the real window state.
  ///
  /// [windowFullScreen] can stay `true` in DB after exiting fullscreen if
  /// [onWindowLeaveFullScreen] never fired; the UI then hides caption buttons
  /// while the window is actually windowed.
  Future<void> syncChromeStateFromWindowManager() async {
    if (!GetPlatform.isDesktop) {
      return;
    }

    bool actualFullScreen = await windowManager.isFullScreen();
    bool actualMaximized = await windowManager.isMaximized();

    if (isFullScreen != actualFullScreen) {
      log.warning('Window fullscreen state desynced: cached=$isFullScreen actual=$actualFullScreen, correcting');
      isFullScreen = actualFullScreen;
      await localConfigService.write(configKey: ConfigEnum.windowFullScreen, value: isFullScreen.toString());
    }

    if (isMaximized != actualMaximized) {
      log.warning('Window maximize state desynced: cached=$isMaximized actual=$actualMaximized, correcting');
      isMaximized = actualMaximized;
      await localConfigService.write(configKey: ConfigEnum.windowMaximize, value: isMaximized.toString());
    }
  }
}
