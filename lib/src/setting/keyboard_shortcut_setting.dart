import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/key_combo.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';

KeyboardShortcutSetting keyboardShortcutSetting = KeyboardShortcutSetting();

// ---------------------------------------------------------------------------
// Binding model
// ---------------------------------------------------------------------------

enum ReadActionBindingType { keyboard, mouseButton4, mouseButton5 }

/// A single input source bound to a [ReadAction].
/// Either a keyboard key (optionally with modifiers) or a mouse side button.
class ReadActionBinding {
  final ReadActionBindingType type;

  /// Keyboard key id. Only set when [type] == [ReadActionBindingType.keyboard].
  final int? keyId;

  /// Modifier bitmask (see [KeyCombo.shiftMask] etc.). Only meaningful for
  /// keyboard bindings; 0 means the bare key.
  final int modifiers;

  const ReadActionBinding.keyboard(this.keyId, [this.modifiers = 0]) : type = ReadActionBindingType.keyboard;

  const ReadActionBinding.mouseButton4()
      : type = ReadActionBindingType.mouseButton4,
        keyId = null,
        modifiers = 0;

  const ReadActionBinding.mouseButton5()
      : type = ReadActionBindingType.mouseButton5,
        keyId = null,
        modifiers = 0;

  bool get isKeyboard => type == ReadActionBindingType.keyboard;

  bool get isMouseButton4 => type == ReadActionBindingType.mouseButton4;

  bool get isMouseButton5 => type == ReadActionBindingType.mouseButton5;

  LogicalKeyboardKey? get logicalKey {
    if (!isKeyboard || keyId == null) {
      return null;
    }
    return LogicalKeyboardKey.findKeyByKeyId(keyId!);
  }

  /// Exact key combination matched by this binding, or null for non-keyboard bindings.
  KeyCombo? get keyCombo {
    final LogicalKeyboardKey? key = logicalKey;
    if (!isKeyboard || key == null) {
      return null;
    }
    return KeyCombo(key, modifiers);
  }

  /// Physical mouse button code, or null for keyboard bindings.
  int? get mouseButton {
    if (isMouseButton4) {
      return kForwardMouseButton;
    }
    if (isMouseButton5) {
      return kBackMouseButton;
    }
    return null;
  }

  /// Human-readable display name shown in the settings UI.
  String get displayName {
    if (isKeyboard) {
      final LogicalKeyboardKey? key = logicalKey;
      if (key == null) {
        return '';
      }
      return '${KeyCombo(key, modifiers).modifiersPrefix}${key.debugName ?? ''}';
    }
    if (isMouseButton4) {
      return 'mouseButton4Name';
    }
    return 'mouseButton5Name';
  }

  Map<String, dynamic> toJson() {
    if (isKeyboard) {
      return {
        'type': 'keyboard',
        'keyId': keyId,
        if (modifiers != 0) 'modifiers': modifiers,
      };
    }
    if (isMouseButton4) {
      return {'type': 'mouseButton4'};
    }
    return {'type': 'mouseButton5'};
  }

  static ReadActionBinding? fromJson(dynamic raw) {
    if (raw is! Map) {
      return null;
    }
    final String? type = raw['type'] as String?;
    if (type == 'keyboard') {
      final int modifiers = (raw['modifiers'] as num?)?.toInt() ?? 0;
      return ReadActionBinding.keyboard(raw['keyId'] as int?, modifiers);
    }
    if (type == 'mouseButton4') {
      return const ReadActionBinding.mouseButton4();
    }
    if (type == 'mouseButton5') {
      return const ReadActionBinding.mouseButton5();
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    if (other is! ReadActionBinding) {
      return false;
    }
    return type == other.type && keyId == other.keyId && modifiers == other.modifiers;
  }

  @override
  int get hashCode => Object.hash(type, keyId, modifiers);
}

// ---------------------------------------------------------------------------
// Setting
// ---------------------------------------------------------------------------

class KeyboardShortcutSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  /// Config schema version.
  /// - v1 (or missing): original upstream layout, Space toggles menu.
  /// - v2: NeeView-style Space/Shift+Space scroll, Down/Up jump between books.
  /// - v3: Down/Up scroll the page like Space/Shift+Space; next/prev book move
  ///   to Ctrl+Down/Ctrl+Up so plain arrow keys always move the view.
  /// - v4: mirrors the user's own NeeView `UserSetting.json` + scripts:
  ///   Space/Shift+Space scroll 0.9 viewport (`NextScrollPage`/`PrevScrollPage`,
  ///   wheel does the same), Down/Up jump between readable books
  ///   (`NextValidBook`/`PrevValidBook`); Ctrl+Down/Ctrl+Up stay as extra
  ///   book-switch slots.
  static const int configVersion = 4;

  static final Map<ReadAction, List<ReadActionBinding?>> _defaults = {
    ReadAction.toNext: [ReadActionBinding.keyboard(LogicalKeyboardKey.pageDown.keyId), null],
    ReadAction.toPrev: [ReadActionBinding.keyboard(LogicalKeyboardKey.pageUp.keyId), null],
    ReadAction.toLeft: [ReadActionBinding.keyboard(LogicalKeyboardKey.arrowLeft.keyId), null],
    ReadAction.toRight: [ReadActionBinding.keyboard(LogicalKeyboardKey.arrowRight.keyId), null],
    ReadAction.back: [ReadActionBinding.keyboard(LogicalKeyboardKey.escape.keyId), null],

    /// Space is NeeView's scroll-down key (`NextScrollPage`); the menu can still
    /// be opened by the center tap zone or by assigning a key here.
    ReadAction.toggleMenu: [null, null],
    ReadAction.toggleFirstPageAlone: [ReadActionBinding.keyboard(LogicalKeyboardKey.keyM.keyId), null],
    ReadAction.toggleFullScreen: [ReadActionBinding.keyboard(LogicalKeyboardKey.f11.keyId), null],

    /// User NeeView: `NextScrollPage`/`PrevScrollPage` = Space / Shift+Space /
    /// WheelDown / WheelUp (wheel is dispatched separately).
    ReadAction.scrollDown: [ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId), null],
    ReadAction.scrollUp: [ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId, KeyCombo.shiftMask), null],

    /// User NeeView: `NextValidBook`/`PrevValidBook` scripts are bound to
    /// Down/Up (built-in NextBook/PrevBook are cleared there). Keep
    /// Ctrl+Down/Ctrl+Up as second slots so book switching is still reachable.
    ReadAction.nextBook: [
      ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId),
      ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId, KeyCombo.ctrlMask),
    ],
    ReadAction.prevBook: [
      ReadActionBinding.keyboard(LogicalKeyboardKey.arrowUp.keyId),
      ReadActionBinding.keyboard(LogicalKeyboardKey.arrowUp.keyId, KeyCombo.ctrlMask),
    ],
    ReadAction.toFirstPage: [ReadActionBinding.keyboard(LogicalKeyboardKey.arrowRight.keyId, KeyCombo.ctrlMask), null],
    ReadAction.toLastPage: [ReadActionBinding.keyboard(LogicalKeyboardKey.arrowLeft.keyId, KeyCombo.ctrlMask), null],
  };

  /// Two binding slots per action (keyboard key or mouse side button, or null).
  final RxMap<ReadAction, List<ReadActionBinding?>> bindings = RxMap<ReadAction, List<ReadActionBinding?>>({});

  @override
  ConfigEnum get configEnum => ConfigEnum.keyboardShortcutSetting;

  @override
  Future<void> doInitBean() async {
    resetToDefault();
  }

  @override
  void doAfterBeanReady() {}

  @override
  void applyBeanConfig(String configString) {
    resetToDefault();
    try {
      final Map map = jsonDecode(configString) as Map;
      final int version = (map['version'] as num?)?.toInt() ?? 1;
      for (final ReadAction action in ReadAction.values) {
        final value = map[action.name];
        if (value == null) {
          continue;
        }

        if (value is List) {
          // New format: list of up to 2 bindings
          final list = value.map(ReadActionBinding.fromJson).take(2).toList();
          while (list.length < 2) {
            list.add(null);
          }
          bindings[action] = list;
        } else {
          // Old format: single binding object
          bindings[action] = [ReadActionBinding.fromJson(value), null];
        }
      }
      if (version < 2) {
        _migrateFromV1();
      }
      if (version < 3) {
        _migrateFromV2();
      }
      if (version < 4) {
        _migrateFromV3();
      }
    } catch (e) {
      log.error('Failed to parse keyboard shortcut settings, reset to default', e);
      resetToDefault();
    }
  }

  /// v1 stored Space as `toggleMenu`. v2 gives Space to NeeView-style scrolling,
  /// so drop the legacy plain-Space menu binding to avoid a silent conflict.
  void _migrateFromV1() {
    final ReadActionBinding plainSpace = ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId);
    final List<ReadActionBinding?>? menuBindings = bindings[ReadAction.toggleMenu];
    if (menuBindings == null) {
      return;
    }
    bool changed = false;
    for (int i = 0; i < menuBindings.length; i++) {
      if (menuBindings[i] == plainSpace) {
        menuBindings[i] = null;
        changed = true;
      }
    }
    if (changed) {
      bindings[ReadAction.toggleMenu] = menuBindings;
    }
  }

  /// v2 bound plain Down/Up to nextBook/prevBook. Users expect the arrow keys
  /// to scroll the view, so move unchanged default book bindings to
  /// Ctrl+Down/Ctrl+Up and add Down/Up as the second scroll slots. Customized
  /// bindings are preserved as-is.
  void _migrateFromV2() {
    final ReadActionBinding arrowDown = ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId);
    final ReadActionBinding arrowUp = ReadActionBinding.keyboard(LogicalKeyboardKey.arrowUp.keyId);
    final ReadActionBinding ctrlDown = ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId, KeyCombo.ctrlMask);
    final ReadActionBinding ctrlUp = ReadActionBinding.keyboard(LogicalKeyboardKey.arrowUp.keyId, KeyCombo.ctrlMask);

    bool hadDefaultNextBook = _matchesBindings(bindings[ReadAction.nextBook], [arrowDown, null]);
    bool hadDefaultPrevBook = _matchesBindings(bindings[ReadAction.prevBook], [arrowUp, null]);

    if (hadDefaultNextBook) {
      bindings[ReadAction.nextBook] = [ctrlDown, null];
      _appendSecondBinding(ReadAction.scrollDown, arrowDown);
    }
    if (hadDefaultPrevBook) {
      bindings[ReadAction.prevBook] = [ctrlUp, null];
      _appendSecondBinding(ReadAction.scrollUp, arrowUp);
    }
  }

  /// v3 moved book switching to Ctrl+Down/Ctrl+Up and added Down/Up as second
  /// scroll slots. The user's own NeeView setup binds Space/Shift+Space (and
  /// wheel) to `NextScrollPage`/`PrevScrollPage` and Down/Up to
  /// `NextValidBook`/`PrevValidBook`, so restore untouched v3 defaults to v4
  /// and keep Down/Up as book switch (plus the v3 Ctrl+Down/Ctrl+Up slots).
  /// Customized bindings are preserved as-is.
  void _migrateFromV3() {
    final ReadActionBinding space = ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId);
    final ReadActionBinding shiftSpace = ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId, KeyCombo.shiftMask);
    final ReadActionBinding arrowDown = ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId);
    final ReadActionBinding arrowUp = ReadActionBinding.keyboard(LogicalKeyboardKey.arrowUp.keyId);
    final ReadActionBinding ctrlDown = ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId, KeyCombo.ctrlMask);
    final ReadActionBinding ctrlUp = ReadActionBinding.keyboard(LogicalKeyboardKey.arrowUp.keyId, KeyCombo.ctrlMask);

    if (_matchesBindings(bindings[ReadAction.scrollDown], [space, arrowDown])) {
      bindings[ReadAction.scrollDown] = [space, null];
    }
    if (_matchesBindings(bindings[ReadAction.scrollUp], [shiftSpace, arrowUp])) {
      bindings[ReadAction.scrollUp] = [shiftSpace, null];
    }
    if (_matchesBindings(bindings[ReadAction.nextBook], [ctrlDown, null])) {
      bindings[ReadAction.nextBook] = [arrowDown, ctrlDown];
    }
    if (_matchesBindings(bindings[ReadAction.prevBook], [ctrlUp, null])) {
      bindings[ReadAction.prevBook] = [arrowUp, ctrlUp];
    }
  }

  bool _matchesBindings(List<ReadActionBinding?>? actual, List<ReadActionBinding?> expected) {
    if (actual == null || actual.length < expected.length) {
      return false;
    }
    for (int i = 0; i < expected.length; i++) {
      if (actual[i] != expected[i]) {
        return false;
      }
    }
    return true;
  }

  void _appendSecondBinding(ReadAction action, ReadActionBinding binding) {
    final List<ReadActionBinding?> list = List<ReadActionBinding?>.from(bindings[action] ?? [null, null]);
    while (list.length < 2) {
      list.add(null);
    }
    for (final ReadActionBinding? existing in list) {
      if (existing == binding) {
        return;
      }
      if (existing != null && existing.isKeyboard && existing.keyCombo == binding.keyCombo) {
        return;
      }
    }
    if (list[1] == null) {
      list[1] = binding;
      bindings[action] = list;
    }
  }

  @override
  String toConfigString() {
    final Map<String, dynamic> map = {'version': configVersion};
    for (final ReadAction action in ReadAction.values) {
      map[action.name] = bindings[action]?.map((b) => b?.toJson()).toList();
    }
    return jsonEncode(map);
  }

  void resetToDefault() {
    for (final ReadAction action in ReadAction.values) {
      bindings[action] = List.from(_defaults[action]!);
    }
  }

  // ---------------------------------------------------------------------------
  // Query helpers
  // ---------------------------------------------------------------------------

  List<ReadActionBinding?> bindingsFor(ReadAction action) => bindings[action] ?? [null, null];

  /// Returns the action whose binding matches [binding], skipping [excludeAction].
  ReadAction? getActionForBinding(ReadActionBinding binding, ReadAction excludeAction) {
    return _getActionForBindingWithExclude(binding, excludeAction, null);
  }

  ReadAction? _getActionForBindingWithExclude(ReadActionBinding binding, ReadAction excludeAction, int? excludeSlot) {
    for (final MapEntry<ReadAction, List<ReadActionBinding?>> entry in bindings.entries) {
      final bool isExcludedAction = entry.key == excludeAction;
      for (int i = 0; i < entry.value.length; i++) {
        if (isExcludedAction && i == excludeSlot) {
          continue;
        }
        if (entry.value[i] == binding) {
          return entry.key;
        }
      }
    }
    return null;
  }

  bool isBindingConflicting(ReadActionBinding binding, ReadAction excludeAction) {
    return getActionForBinding(binding, excludeAction) != null;
  }

  bool isBindingConflictingWithSlot(ReadActionBinding binding, ReadAction excludeAction, int excludeSlot) {
    return _getActionForBindingWithExclude(binding, excludeAction, excludeSlot) != null;
  }

  /// Resolves an exact key combo (key + modifiers) to its [ReadAction].
  /// Later actions win when the same combo is bound more than once, matching
  /// the handler map overwrite order.
  ReadAction? resolveActionForKeyCombo(KeyCombo combo) {
    ReadAction? matched;
    for (final ReadAction action in ReadAction.values) {
      final List<ReadActionBinding?> list = bindings[action] ?? const [];
      for (final ReadActionBinding? b in list) {
        if (b == null || !b.isKeyboard) {
          continue;
        }
        if (b.keyCombo == combo) {
          matched = action;
        }
      }
    }
    return matched;
  }

  // ---------------------------------------------------------------------------
  // Mutation
  // ---------------------------------------------------------------------------

  Future<void> bind(ReadAction action, int slotIndex, ReadActionBinding? binding) async {
    log.debug('bind: ${action.name}[$slotIndex] -> ${binding?.displayName}');
    final list = List<ReadActionBinding?>.from(bindings[action] ?? [null, null]);
    while (list.length < 2) {
      list.add(null);
    }
    list[slotIndex] = binding;
    bindings[action] = list;
    await saveBeanConfig();
  }

  Future<void> resetAndSave() async {
    log.debug('resetKeyboardShortcuts to default');
    resetToDefault();
    await saveBeanConfig();
  }

  // ---------------------------------------------------------------------------
  // Handler map builders (consumed by ReadPage)
  // ---------------------------------------------------------------------------

  /// Keyboard handler map for [EHKeyboardListener] / desktop global dispatch.
  Map<KeyCombo, VoidCallback> buildHandlerMap(Map<ReadAction, VoidCallback> callbacks) {
    final Map<KeyCombo, VoidCallback> result = {};
    for (final MapEntry<ReadAction, List<ReadActionBinding?>> entry in bindings.entries) {
      final VoidCallback? callback = callbacks[entry.key];
      if (callback == null) {
        continue;
      }
      for (final ReadActionBinding? b in entry.value) {
        if (b == null || !b.isKeyboard) {
          continue;
        }
        final KeyCombo? combo = b.keyCombo;
        if (combo != null) {
          result[combo] = callback;
        }
      }
    }
    return result;
  }

  /// Mouse handler map for [EHMouseButtonListener].
  Map<int, VoidCallback> buildMouseHandlerMap(Map<ReadAction, VoidCallback> callbacks) {
    final Map<int, VoidCallback> result = {};
    for (final MapEntry<ReadAction, List<ReadActionBinding?>> entry in bindings.entries) {
      final VoidCallback? callback = callbacks[entry.key];
      if (callback == null) {
        continue;
      }
      for (final ReadActionBinding? b in entry.value) {
        if (b == null) {
          continue;
        }
        final int? button = b.mouseButton;
        if (button != null) {
          result[button] = callback;
        }
      }
    }
    return result;
  }
}
