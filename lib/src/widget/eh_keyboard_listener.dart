import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:jhentai/src/model/key_combo.dart';

/// Listen to keydown events and dispatch them via a handler map.
/// Each entry in [keyHandlers] maps a [KeyCombo] (logical key + exact modifier
/// state) to a [VoidCallback].
class EHKeyboardListener extends StatelessWidget {
  final Widget child;
  final FocusNode? focusNode;

  /// Maps each key combo to its handler. Combos not present in the map are ignored.
  final Map<KeyCombo, VoidCallback> keyHandlers;

  const EHKeyboardListener({
    Key? key,
    required this.child,
    required this.keyHandlers,
    this.focusNode,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      focusNode: focusNode,
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is! KeyDownEvent) {
          return KeyEventResult.ignored;
        }

        final KeyCombo combo = KeyCombo(event.logicalKey, KeyCombo.currentModifiers());
        final VoidCallback? handler = keyHandlers[combo];
        if (handler != null) {
          handler();
          return KeyEventResult.handled;
        }

        return KeyEventResult.ignored;
      },
      child: child,
    );
  }
}