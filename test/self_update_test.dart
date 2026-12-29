import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/self_update_service.dart';
import 'package:path/path.dart' as p;

void main() {
  group('SelfUpdateManifest', () {
    const String validJson = '{"version":"8.0.23+595","build":595,"sha256":"'
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",'
        '"url":"https://github.com/aliceemoce/jhentai-fork-build/releases/download/v8.0.23+595/JHenTai-fork-8.0.23+595-windows.zip",'
        '"notes":"fix"}';

    test('parses valid latest.json', () {
      final SelfUpdateManifest? manifest = SelfUpdateManifest.tryParse(validJson);
      expect(manifest, isNotNull);
      expect(manifest!.version, '8.0.23+595');
      expect(manifest.build, 595);
      expect(manifest.sha256.length, 64);
      expect(manifest.url, contains('JHenTai-fork-8.0.23+595-windows.zip'));
      expect(manifest.notes, 'fix');
    });

    test('build number comparison', () {
      final SelfUpdateManifest manifest = SelfUpdateManifest.tryParse(validJson)!;
      expect(manifest.isNewerThanBuild(594), isTrue);
      expect(manifest.isNewerThanBuild(595), isFalse);
      expect(manifest.isNewerThanBuild(596), isFalse);
    });

    test('rejects malformed payloads', () {
      expect(SelfUpdateManifest.tryParse('not json'), isNull);
      expect(SelfUpdateManifest.tryParse('[]'), isNull);
      expect(SelfUpdateManifest.tryParse('{"version":"8.0.23+595","build":595,"sha256":"short","url":"https://x"}'), isNull);
      expect(SelfUpdateManifest.tryParse('{"version":"","build":595,"sha256":"${'a' * 64}","url":"https://x"}'), isNull);
      expect(SelfUpdateManifest.tryParse('{"version":"8.0.23+595","build":0,"sha256":"${'a' * 64}","url":"https://x"}'), isNull);
      expect(SelfUpdateManifest.tryParse('{"version":"8.0.23+595","build":595,"sha256":"${'a' * 64}","url":""}'), isNull);
    });
  });

  group('handoff args', () {
    test('parse and strip --self-update-handoff', () {
      final List<String> args = <String>['--self-update-handoff=4321', '-g', 'https://e-hentai.org/g/1/a'];
      expect(parseSelfUpdateHandoffArg(args)?.oldPid, 4321);
      expect(stripSelfUpdateHandoffArg(args), <String>['-g', 'https://e-hentai.org/g/1/a']);
      expect(parseSelfUpdateHandoffArg(<String>['--self-update-handoff=0']), isNull);
      expect(parseSelfUpdateHandoffArg(<String>['-g', 'https://e-hentai.org/g/1/a']), isNull);
    });
  });

  group('sha256', () {
    test('known vector', () {
      expect(sha256BytesHex('abc'.codeUnits), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    });
  });

  group('current.json pointer', () {
    late Directory tempDir;
    late SelfUpdateService service;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('jhentai_self_update_test_');
      service = SelfUpdateService(rootPath: tempDir.path);
    });

    tearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('write -> read roundtrip', () async {
      final SelfUpdateCurrent current = SelfUpdateCurrent(
        version: '8.0.23+595',
        build: 595,
        directory: p.join(tempDir.path, 'versions', '8.0.23+595'),
        sha256: 'a' * 64,
        installedAt: '2026-12-28T20:00:00.000',
        previousDirectory: 'C:/old/release',
      );
      await service.writeCurrent(current);
      final SelfUpdateCurrent? parsed = service.readCurrent();
      expect(parsed, isNotNull);
      expect(parsed!.version, '8.0.23+595');
      expect(parsed.build, 595);
      expect(parsed.directory, current.directory);
      expect(parsed.previousDirectory, 'C:/old/release');
    });

    test('atomic switch keeps previous pointer and rollback restores it', () async {
      final SelfUpdateCurrent first = SelfUpdateCurrent(
        version: '8.0.23+594',
        build: 594,
        directory: p.join(tempDir.path, 'versions', '8.0.23+594'),
        sha256: 'a' * 64,
        installedAt: 't1',
      );
      await service.writeCurrent(first);
      final SelfUpdateCurrent second = SelfUpdateCurrent(
        version: '8.0.23+595',
        build: 595,
        directory: p.join(tempDir.path, 'versions', '8.0.23+595'),
        sha256: 'b' * 64,
        installedAt: 't2',
        previousDirectory: first.directory,
      );
      await service.writeCurrent(second);
      expect(service.readCurrent()!.version, '8.0.23+595');

      final bool rolledBack = await service.rollback();
      expect(rolledBack, isTrue);
      final SelfUpdateCurrent? restored = service.readCurrent();
      expect(restored!.version, '8.0.23+594');
      expect(restored.directory, first.directory);
    });

    test('rollback without previous pointer returns false', () async {
      expect(await service.rollback(), isFalse);
    });

    test('cleanupOldVersions keeps current and previous only', () async {
      final Directory versions = Directory(p.join(tempDir.path, 'versions'))..createSync(recursive: true);
      for (final String name in <String>['8.0.23+593', '8.0.23+594', '8.0.23+595', '.extract-8.0.23+596-1']) {
        Directory(p.join(versions.path, name)).createSync(recursive: true);
      }
      await service.cleanupOldVersions(
        keepDirectories: <String>[
          p.join(versions.path, '8.0.23+595'),
          p.join(versions.path, '8.0.23+594'),
        ],
      );
      final List<String> remain = versions.listSync().map((FileSystemEntity e) => p.basename(e.path)).toList()..sort();
      expect(remain, <String>['8.0.23+594', '8.0.23+595']);
    });

    test('sameFilePath normalizes separators and casing', () {
      expect(sameFilePath('C:/Users/x/jhentai', 'C:/Users/x/jhentai/'), isTrue);
    });
  });
}