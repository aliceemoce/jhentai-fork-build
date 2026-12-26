import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../setting/mouse_setting.dart';

class EHWheelSpeedControllerForReadPage extends StatelessWidget {
  final Widget child;
  final ScrollOffsetController scrollOffsetController;
  final bool stopScrollWhenCtrlPressed;

  /// Called instead of the free pixel scroll when provided: the wheel acts as
  /// NeeView `NextScrollPage`/`PrevScrollPage` (user `UserSetting.json` binds
  /// WheelDown/WheelUp to them), scrolling 0.9 viewport per wheel event and
  /// turning the page at the list boundary.
  final void Function(bool next)? onWheelScrollPage;

  const EHWheelSpeedControllerForReadPage({
    Key? key,
    required this.child,
    required this.scrollOffsetController,
    required this.stopScrollWhenCtrlPressed,
    this.onWheelScrollPage,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Listener(
      /// For some reason (probably because of the high resolution monitor), scroll by mouse wheel is very slow,
      /// so i call [animateTo] to simulate a faster scroll speed.
      onPointerSignal: (PointerSignalEvent event) {
        if (event is PointerScrollEvent) {
          if (stopScrollWhenCtrlPressed) {
            final ctrlPressed =
                HardwareKeyboard.instance.logicalKeysPressed.any((key) => key == LogicalKeyboardKey.controlLeft || key == LogicalKeyboardKey.controlRight);
            if (ctrlPressed) {
              return;
            }
          }

          if (onWheelScrollPage != null) {
            if (event.scrollDelta.dy == 0) {
              return;
            }
            GestureBinding.instance.pointerSignalResolver.resolve(event);
            onWheelScrollPage!(event.scrollDelta.dy > 0);
            return;
          }

          final double delta = event.scrollDelta.dy * mouseSetting.wheelScrollSpeed.value;

          if (delta != 0.0) {
            GestureBinding.instance.pointerSignalResolver.resolve(event);

            GestureBinding.instance.pointerSignalResolver.register(
              event,
              (_) {
                scrollOffsetController.animateScroll(
                  offset: delta,
                  duration: const Duration(milliseconds: 200),
                );
              },
            );
          }
        }
      },
      child: child,
    );
  }
}
