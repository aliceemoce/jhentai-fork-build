import 'package:flutter/services.dart';

/// A logical key plus its exact modifier state.
///
/// Used by reader shortcuts so that e.g. `Space` and `Shift+Space` can map to
/// different actions, mirroring NeeView's `NextScrollPage` / `PrevScrollPage`.
class KeyCombo {
  static const int shiftMask = 1;
  static const int ctrlMask = 2;
  static const int altMask = 4;
  static const int metaMask = 8;

  final LogicalKeyboardKey logicalKey;
  final int modifiers;

  const KeyCombo(this.logicalKey, [this.modifiers = 0]);

  /// Current modifier state read from [HardwareKeyboard].
  static int currentModifiers() {
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    int modifiers = 0;
    if (keyboard.isShiftPressed) {
      modifiers |= shiftMask;
    }
    if (keyboard.isControlPressed) {
      modifiers |= ctrlMask;
    }
    if (keyboard.isAltPressed) {
      modifiers |= altMask;
    }
    if (keyboard.isMetaPressed) {
      modifiers |= metaMask;
    }
    return modifiers;
  }

  /// Whether [key] is a bare modifier key (Shift/Ctrl/Alt/Meta/...).
  static bool isModifierKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight ||
        key == LogicalKeyboardKey.shift ||
        key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight ||
        key == LogicalKeyboardKey.control ||
        key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight ||
        key == LogicalKeyboardKey.alt ||
        key == LogicalKeyboardKey.metaLeft ||
        key == LogicalKeyboardKey.metaRight ||
        key == LogicalKeyboardKey.meta ||
        key == LogicalKeyboardKey.capsLock ||
        key == LogicalKeyboardKey.numLock ||
        key == LogicalKeyboardKey.scrollLock;
  }

  /// Prefix such as `Shift+` / `Ctrl+Alt+` for display.
  String get modifiersPrefix {
    final StringBuffer buffer = StringBuffer();
    if (modifiers & ctrlMask != 0) {
      buffer.write('Ctrl+');
    }
    if (modifiers & altMask != 0) {
      buffer.write('Alt+');
    }
    if (modifiers & shiftMask != 0) {
      buffer.write('Shift+');
    }
    if (modifiers & metaMask != 0) {
      buffer.write('Meta+');
    }
    return buffer.toString();
  }

  @override
  bool operator ==(Object other) {
    return other is KeyCombo && other.logicalKey == logicalKey && other.modifiers == modifiers;
  }

  @override
  int get hashCode => Object.hash(logicalKey, modifiers);

  @override
  String toString() => 'KeyCombo($modifiersPrefix${logicalKey.debugName ?? logicalKey.keyLabel})';
}