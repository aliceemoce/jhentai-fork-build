import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';

import '../config/ui_config.dart';
import '../service/windows_service.dart';

mixin WindowWidgetMixin<T extends StatefulWidget> on State<T>, WindowListener {
  final FocusNode focusNode = FocusNode();

  Brightness? get titleBarBrightness => null;

  Color? get titleBarColor => null;

  double? get fullScreenTopPadding => null;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _syncChromeStateWhenReady();
  }

  @override
  void dispose() {
    super.dispose();
    windowManager.removeListener(this);
  }

  @override
  void onWindowMaximize() {
    setState(() {
      if (windowService.windowManagerInited) {
        windowService.saveMaximizeWindow(true);
      }
    });
  }

  @override
  void onWindowUnmaximize() {
    setState(() {
      if (windowService.windowManagerInited) {
        windowService.saveMaximizeWindow(false);
      }
    });
  }

  @override
  void onWindowResize() {
    if (GetPlatform.isLinux) {
      windowService.handleWindowResized();
    }
  }

  @override
  void onWindowResized() {
    windowService.handleWindowResized();
  }

  @override
  void onWindowEnterFullScreen() {
    setState(() {
      windowService.saveFullScreen(true);
    });
  }

  @override
  void onWindowLeaveFullScreen() {
    setState(() {
      windowService.saveFullScreen(false);
    });
  }

  @override
  void onWindowFocus() {
    windowService.syncChromeStateFromWindowManager().then((_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  Future<void> _syncChromeStateWhenReady() async {
    for (int i = 0; i < 100; i++) {
      if (!mounted) {
        return;
      }
      if (windowService.windowManagerInited) {
        await windowService.syncChromeStateFromWindowManager();
        if (mounted) {
          setState(() {});
        }
        return;
      }
      await Future.delayed(const Duration(milliseconds: 50));
    }
  }

  Widget buildWindow({required Widget child}) {
    return wrapKeyboardListener(
      child: GetPlatform.isWindows
          ? buildWindowsTitle(child)
          : GetPlatform.isLinux
              ? buildLinuxTitle(child)
              : GetPlatform.isMacOS
                  ? buildMaxOSTitle(child)
                  : child,
    );
  }

  Widget wrapKeyboardListener({required Widget child}) {
    return KeyboardListener(
      focusNode: focusNode,
      autofocus: true,
      onKeyEvent: (KeyEvent event) async {
        if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.f11) {
          await toggleFullScreen();
        }
      },
      child: child,
    );
  }

  Widget buildWindowsTitle(Widget child) {
    final brightness = titleBarBrightness ?? Theme.of(context).brightness;
    final barColor = titleBarColor ?? UIConfig.backGroundColor(context);
    final bool compactChrome = windowService.isFullScreen;
    final double titleBarHeight =
        compactChrome ? (fullScreenTopPadding ?? UIConfig.desktopFullScreenTopPadding) : UIConfig.desktopTitleBarHeight;

    return Column(
      children: [
        ColoredBox(
          color: barColor,
          child: Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onPanStart: (_) => windowManager.startDragging(),
                  onDoubleTap: compactChrome ? null : toggleMaximize,
                  child: Container(constraints: BoxConstraints(minHeight: titleBarHeight)),
                ),
              ),
              if (!compactChrome) WindowCaptionButton.minimize(brightness: brightness, onPressed: toggleMinimize),
              if (!compactChrome && windowService.isMaximized)
                WindowCaptionButton.unmaximize(brightness: brightness, onPressed: windowManager.unmaximize),
              if (!compactChrome && !windowService.isMaximized)
                WindowCaptionButton.maximize(brightness: brightness, onPressed: windowManager.maximize),
              WindowCaptionButton.close(brightness: brightness, onPressed: windowManager.close),
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }

  Widget buildLinuxTitle(Widget child) {
    return Column(
      children: [
        Container(height: 8, color: titleBarColor ?? UIConfig.backGroundColor(context)),
        Expanded(child: child),
      ],
    );
  }

  Widget buildMaxOSTitle(Widget child) {
    return Column(
      children: [
        Container(height: 8, color: titleBarColor ?? UIConfig.backGroundColor(context)),
        Expanded(child: child),
      ],
    );
  }

  Future<void> toggleFullScreen() async {
    bool isFullScreen = await windowManager.isFullScreen();
    if (isFullScreen) {
      return windowManager.setFullScreen(false);
    } else {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      }
      return windowManager.setFullScreen(true);
    }
  }

  Future<void> toggleMaximize() async {
    bool isMaximized = await windowManager.isMaximized();
    if (!isMaximized) {
      windowManager.maximize();
    } else {
      windowManager.unmaximize();
    }
  }

  Future<void> toggleMinimize() async {
    bool isMinimized = await windowManager.isMinimized();
    if (isMinimized) {
      windowManager.restore();
    } else {
      windowManager.minimize();
    }
  }
}
