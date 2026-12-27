import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/key_combo.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/utils/neeview_reading_util.dart';

void main() {
  group('NeeView NScroll step (computeNeeViewScrollStep)', () {
    test('remaining below EndMargin(10) counts as at the end -> turn page', () {
      expect(computeNeeViewScrollStep(remaining: 0, viewport: 1000), isNull);
      expect(computeNeeViewScrollStep(remaining: 9.99, viewport: 1000), isNull);
      expect(computeNeeViewScrollStep(remaining: -5, viewport: 1000), isNull);
    });

    test('remaining just above EndMargin scrolls the remainder', () {
      expect(computeNeeViewScrollStep(remaining: 10, viewport: 1000), 10);
      expect(computeNeeViewScrollStep(remaining: 300, viewport: 1000), 300);
    });

    test('half a screen scrolls the whole remainder', () {
      // 500 / 500 + 0.9 = 1.9 -> n = 1
      expect(neeViewScrollRate, 0.5);
      expect(computeNeeViewScrollStep(remaining: 500, viewport: 1000), 500);
    });

    test('less than two 0.5-screen steps: scroll the whole remainder', () {
      // 950 / 500 + 0.9 = 2.8 -> n = 2 -> 475
      expect(computeNeeViewScrollStep(remaining: 950, viewport: 1000), 475);
    });

    test('one full screen splits into two even 0.5-screen steps', () {
      // 1000 / 500 + 0.9 = 2.9 -> n = 2
      expect(computeNeeViewScrollStep(remaining: 1000, viewport: 1000), 500);
    });

    test('1.9 screens splits into four even steps', () {
      // 1900 / 500 + 0.9 = 4.7 -> n = 4
      expect(computeNeeViewScrollStep(remaining: 1900, viewport: 1000), closeTo(1900 / 4, 0.0001));
    });

    test('unattached/invalid viewport falls back to the whole remainder', () {
      expect(computeNeeViewScrollStep(remaining: 300, viewport: 0), 300);
    });
  });

  group('NeeView NextValidBook readability rule', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('jhentai_neeview_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<void> writeFile(String name, int bytes) async {
      await File('${tempDir.path}${Platform.pathSeparator}$name').writeAsBytes(List<int>.filled(bytes, 1));
    }

    test('counts only whitelisted image extensions larger than 2048 bytes', () async {
      for (int i = 0; i < 4; i++) {
        await writeFile('$i.jpg', 3000);
      }
      await writeFile('tiny.png', 2048); // not > 2048
      await writeFile('note.txt', 5000); // not an image
      await writeFile('upper.JPEG', 3000);

      expect(await countValidImagesInDirectory(tempDir.path, stopAt: 10), 5);
      expect(await countValidImagesInDirectory(tempDir.path, stopAt: 3), 3);
    });

    test('gallery is readable when valid images >= min(10, pageCount)', () async {
      for (int i = 0; i < 6; i++) {
        await writeFile('$i.webp', 4096);
      }

      expect(isGalleryReadable(6, 6), isTrue);
      expect(isGalleryReadable(6, 5), isFalse);
      expect(isGalleryReadable(0, 100), isFalse);
      expect(await isGalleryReadableOnDisk(directoryPath: tempDir.path, pageCount: 6), isTrue);
      expect(await isGalleryReadableOnDisk(directoryPath: tempDir.path, pageCount: 11), isFalse);
      expect(await isGalleryReadableOnDisk(directoryPath: '${tempDir.path}${Platform.pathSeparator}missing', pageCount: 6), isFalse);
    });
  });

  group('KeyboardShortcutSetting NeeView defaults', () {
    late KeyboardShortcutSetting setting;

    setUp(() {
      setting = KeyboardShortcutSetting()..resetToDefault();
    });

    test('Space scrolls down, Shift+Space scrolls up (NeeView NextScrollPage/PrevScrollPage)', () {
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space, KeyCombo.shiftMask)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space)), isNot(ReadAction.toggleMenu));
    });

    test('Down/Up scroll like Space, Ctrl+Down/Up jump books, Left/Right turn pages, Ctrl+Left/Right go to last/first page', () {
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowUp)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown, KeyCombo.ctrlMask)), ReadAction.nextBook);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowUp, KeyCombo.ctrlMask)), ReadAction.prevBook);
      expect(setting.bindingsFor(ReadAction.scrollDown)[1], ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId));
      expect(setting.bindingsFor(ReadAction.scrollUp)[1], ReadActionBinding.keyboard(LogicalKeyboardKey.arrowUp.keyId));
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowLeft)), ReadAction.toLeft);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowRight)), ReadAction.toRight);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowRight, KeyCombo.ctrlMask)), ReadAction.toFirstPage);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowLeft, KeyCombo.ctrlMask)), ReadAction.toLastPage);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.pageDown)), ReadAction.toNext);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.pageUp)), ReadAction.toPrev);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.escape)), ReadAction.back);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.f11)), ReadAction.toggleFullScreen);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.keyM)), ReadAction.toggleFirstPageAlone);
    });

    test('buildHandlerMap dispatches exact key combos including modifiers', () {
      final List<String> calls = [];
      final Map<ReadAction, VoidCallback> callbacks = {
        for (final ReadAction action in ReadAction.values) action: () => calls.add(action.name),
      };
      final Map<KeyCombo, VoidCallback> handlers = setting.buildHandlerMap(callbacks);

      handlers[const KeyCombo(LogicalKeyboardKey.space)]!();
      handlers[const KeyCombo(LogicalKeyboardKey.space, KeyCombo.shiftMask)]!();
      handlers[const KeyCombo(LogicalKeyboardKey.arrowDown)]!();
      handlers[const KeyCombo(LogicalKeyboardKey.arrowUp)]!();
      handlers[const KeyCombo(LogicalKeyboardKey.arrowDown, KeyCombo.ctrlMask)]!();
      handlers[const KeyCombo(LogicalKeyboardKey.arrowUp, KeyCombo.ctrlMask)]!();
      handlers[const KeyCombo(LogicalKeyboardKey.arrowRight, KeyCombo.ctrlMask)]!();
      handlers[const KeyCombo(LogicalKeyboardKey.arrowLeft, KeyCombo.ctrlMask)]!();

      expect(calls, [
        'scrollDown',
        'scrollUp',
        'scrollDown',
        'scrollUp',
        'nextBook',
        'prevBook',
        'toFirstPage',
        'toLastPage',
      ]);
    });

    test('JSON round trip keeps modifiers', () {
      setting.bindings[ReadAction.toNext] = [
        ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId, KeyCombo.altMask | KeyCombo.shiftMask),
        null,
      ];
      final String json = setting.toConfigString();
      final Map decoded = jsonDecode(json) as Map;
      expect(decoded['version'], KeyboardShortcutSetting.configVersion);

      final KeyboardShortcutSetting restored = KeyboardShortcutSetting()..applyBeanConfig(json);
      expect(
        restored.bindingsFor(ReadAction.toNext)[0],
        ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId, KeyCombo.altMask | KeyCombo.shiftMask),
      );
      expect(
        restored.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space, KeyCombo.altMask | KeyCombo.shiftMask)),
        ReadAction.toNext,
      );
      // Defaults for the new actions survive a v2 round trip.
      expect(restored.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), ReadAction.scrollDown);
    });

    test('v1 config: legacy Space -> toggleMenu is migrated away, custom bindings kept', () {
      final String v1 = jsonEncode({
        'toNext': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.keyK.keyId},
          null,
        ],
        'toggleMenu': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId},
          null,
        ],
        'toPrev': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.pageUp.keyId},
          null,
        ],
      });

      setting.applyBeanConfig(v1);

      expect(setting.bindingsFor(ReadAction.toggleMenu)[0], isNull);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.keyK)), ReadAction.toNext);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.pageUp)), ReadAction.toPrev);
      // Actions missing from the old config get the new defaults.
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space, KeyCombo.shiftMask)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), ReadAction.scrollDown);
    });

    test('v2 config: default Down/Up nextBook/prevBook migrate to scrollDown/scrollUp', () {
      final String v2 = jsonEncode({
        'version': 2,
        'scrollDown': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId},
          null,
        ],
        'scrollUp': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId, 'modifiers': KeyCombo.shiftMask},
          null,
        ],
        'nextBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowDown.keyId},
          null,
        ],
        'prevBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowUp.keyId},
          null,
        ],
      });

      setting.applyBeanConfig(v2);

      // v2 -> v3 moves Down/Up to scrolling and book switching to Ctrl+Down/Up.
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space, KeyCombo.shiftMask)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowUp)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown, KeyCombo.ctrlMask)), ReadAction.nextBook);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowUp, KeyCombo.ctrlMask)), ReadAction.prevBook);
    });

    test('v3 config: keeps Space/Down scroll and Shift+Space/Up scroll, Ctrl+Down/Up books', () {
      final String v3 = jsonEncode({
        'version': 3,
        'scrollDown': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId},
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowDown.keyId},
        ],
        'scrollUp': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId, 'modifiers': KeyCombo.shiftMask},
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowUp.keyId},
        ],
        'nextBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowDown.keyId, 'modifiers': KeyCombo.ctrlMask},
          null,
        ],
        'prevBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowUp.keyId, 'modifiers': KeyCombo.ctrlMask},
          null,
        ],
      });

      setting.applyBeanConfig(v3);

      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space, KeyCombo.shiftMask)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowUp)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown, KeyCombo.ctrlMask)), ReadAction.nextBook);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowUp, KeyCombo.ctrlMask)), ReadAction.prevBook);
      expect(setting.bindingsFor(ReadAction.scrollDown)[1], ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId));
    });

    test('v4 config: default Down/Up book switch migrates back to the user 0.5-screen scroll layout', () {
      final String v4 = jsonEncode({
        'version': 4,
        'scrollDown': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId},
          null,
        ],
        'scrollUp': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId, 'modifiers': KeyCombo.shiftMask},
          null,
        ],
        'nextBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowDown.keyId},
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowDown.keyId, 'modifiers': KeyCombo.ctrlMask},
        ],
        'prevBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowUp.keyId},
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.arrowUp.keyId, 'modifiers': KeyCombo.ctrlMask},
        ],
      });

      setting.applyBeanConfig(v4);

      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.space, KeyCombo.shiftMask)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowUp)), ReadAction.scrollUp);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown, KeyCombo.ctrlMask)), ReadAction.nextBook);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowUp, KeyCombo.ctrlMask)), ReadAction.prevBook);
      expect(setting.bindingsFor(ReadAction.nextBook)[1], isNull);
    });

    test('v4 config: customized bindings are preserved', () {
      final String v4 = jsonEncode({
        'version': 4,
        'scrollDown': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.keyD.keyId},
          null,
        ],
        'nextBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.keyK.keyId},
          null,
        ],
      });

      setting.applyBeanConfig(v4);

      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.keyD)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.keyK)), ReadAction.nextBook);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), isNull);
    });

    test('v3 config: customized bindings are preserved', () {
      final String v3 = jsonEncode({
        'version': 3,
        'scrollDown': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.keyD.keyId},
          null,
        ],
        'nextBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.keyK.keyId},
          null,
        ],
      });

      setting.applyBeanConfig(v3);

      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.keyD)), ReadAction.scrollDown);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.keyK)), ReadAction.nextBook);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), isNull);
    });

    test('v2 config: customized nextBook binding is preserved', () {
      final String v2 = jsonEncode({
        'version': 2,
        'scrollDown': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId},
          null,
        ],
        'scrollUp': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.space.keyId, 'modifiers': KeyCombo.shiftMask},
          null,
        ],
        'nextBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.keyK.keyId},
          null,
        ],
        'prevBook': [
          {'type': 'keyboard', 'keyId': LogicalKeyboardKey.keyJ.keyId},
          null,
        ],
      });

      setting.applyBeanConfig(v2);

      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.keyK)), ReadAction.nextBook);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.keyJ)), ReadAction.prevBook);
      expect(setting.resolveActionForKeyCombo(const KeyCombo(LogicalKeyboardKey.arrowDown)), isNull);
      expect(setting.bindingsFor(ReadAction.scrollDown).contains(ReadActionBinding.keyboard(LogicalKeyboardKey.arrowDown.keyId)), isFalse);
    });

    test('conflict detection is modifier-aware', () {
      final ReadActionBinding shiftSpace = ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId, KeyCombo.shiftMask);
      expect(setting.isBindingConflicting(shiftSpace, ReadAction.toNext), isTrue);
      expect(setting.getActionForBinding(shiftSpace, ReadAction.toNext), ReadAction.scrollUp);
      expect(
        setting.isBindingConflicting(ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId), ReadAction.toNext),
        isTrue,
      );
      expect(
        setting.isBindingConflicting(ReadActionBinding.keyboard(LogicalKeyboardKey.space.keyId, KeyCombo.ctrlMask), ReadAction.toNext),
        isFalse,
      );
    });
  });
}