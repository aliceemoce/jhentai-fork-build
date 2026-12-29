import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../setting/mouse_setting.dart';
import '../utils/read_image_probe.dart';

class EHWheelSpeedControllerForReadPage extends StatefulWidget {
  final Widget child;
  final ScrollOffsetController scrollOffsetController;
  final bool stopScrollWhenCtrlPressed;

  /// Called before scrolling, [next] is true if scrolling towards the end of the list
  final void Function(bool next)? onWheelScroll;

  const EHWheelSpeedControllerForReadPage({
    Key? key,
    required this.child,
    required this.scrollOffsetController,
    required this.stopScrollWhenCtrlPressed,
    this.onWheelScroll,
  }) : super(key: key);

  @override
  State<EHWheelSpeedControllerForReadPage> createState() => _EHWheelSpeedControllerForReadPageState();
}

class _EHWheelSpeedControllerForReadPageState extends State<EHWheelSpeedControllerForReadPage> {
  /// Target offset of the still-running wheel animation. Rapid wheel/touchpad
  /// events accumulate on this target instead of restarting from the current
  /// (mid-animation) pixel position, which used to drop the tail of the
  /// previous notch and made fast scrolling feel sticky.
  double? _pendingTarget;
  int _animationToken = 0;
  bool _animationActive = false;
  DateTime? _lastWheelAt;

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) {
      return;
    }
    if (widget.stopScrollWhenCtrlPressed) {
      final ctrlPressed =
          HardwareKeyboard.instance.logicalKeysPressed.any((key) => key == LogicalKeyboardKey.controlLeft || key == LogicalKeyboardKey.controlRight);
      if (ctrlPressed) {
        return;
      }
    }

    final double delta = event.scrollDelta.dy * mouseSetting.wheelScrollSpeed.value;
    if (delta == 0.0) {
      return;
    }

    widget.onWheelScroll?.call(delta > 0);

    GestureBinding.instance.pointerSignalResolver.resolve(event);
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _scrollByWheel(delta),
    );
  }

  void _scrollByWheel(double delta) {
    ScrollPosition position;
    try {
      position = widget.scrollOffsetController.position;
    } catch (_) {
      widget.scrollOffsetController.animateScroll(
        offset: delta,
        duration: const Duration(milliseconds: 200),
      );
      return;
    }

    final double current = position.pixels;
    // If the previous wheel animation was interrupted by a drag/keyboard
    // scroll more than one animation duration ago its pending target is stale.
    final bool activeRecently = _animationActive &&
        _lastWheelAt != null &&
        DateTime.now().difference(_lastWheelAt!) < const Duration(milliseconds: 230);
    final double base = activeRecently && _pendingTarget != null ? _pendingTarget! : current;
    _lastWheelAt = DateTime.now();
    final double target = computeAccumulatedWheelTarget(
      base: base,
      delta: delta,
      minExtent: position.minScrollExtent,
      maxExtent: position.maxScrollExtent,
    );
    _pendingTarget = target;

    final double relative = target - current;
    if (relative.abs() < 0.01) {
      return;
    }

    final int token = ++_animationToken;
    _animationActive = true;
    widget.scrollOffsetController.animateScroll(
      offset: relative,
      duration: const Duration(milliseconds: 200),
    ).whenComplete(() {
      if (token == _animationToken) {
        _animationActive = false;
        _pendingTarget = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // NOTE: pointer events land here, above the scrollable list, so a mouse
    // wheel change is handled once per event regardless of nested listeners.
    return Listener(
      onPointerSignal: _onPointerSignal,
      child: widget.child,
    );
  }
}