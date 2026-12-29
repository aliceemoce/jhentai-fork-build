import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/image_disk_cache_service.dart';

Uint8List _bytes(int length, [int fill = 1]) => Uint8List.fromList(List<int>.filled(length, fill));

void main() {
  late io.Directory tempDir;

  setUp(() async {
    tempDir = await io.Directory.systemTemp.createTemp('jh_image_disk_cache_test_');
  });

  tearDown(() async {
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('readImageDiskCache constants', () {
    test('default cap is 10GB and folder name is read_image_cache', () {
      expect(readImageDiskCacheMaxBytes, 10 * 1024 * 1024 * 1024);
      expect(readImageDiskCacheFolderName, 'read_image_cache');
      expect(imageDiskCacheService.maxBytes, readImageDiskCacheMaxBytes);
    });

    test('cacheFileName is deterministic md5 hex', () {
      final String a = ImageDiskCacheService.cacheFileName('drive-file-id-1');
      final String b = ImageDiskCacheService.cacheFileName('drive-file-id-1');
      final String c = ImageDiskCacheService.cacheFileName('drive-file-id-2');
      expect(a, b);
      expect(a, isNot(c));
      expect(a.length, 32);
    });
  });

  group('ImageDiskCacheService', () {
    test('put then get returns stored bytes and reports total size', () async {
      final ImageDiskCacheService service = ImageDiskCacheService(maxBytes: 100, rootDirectory: tempDir);
      await service.put('key-a', _bytes(16, 7));

      final Uint8List? got = await service.get('key-a');
      expect(got, isNotNull);
      expect(got!.length, 16);
      expect(got.first, 7);
      expect(await service.totalSize(), 16);

      final io.File file = io.File('${tempDir.path}${io.Platform.pathSeparator}${ImageDiskCacheService.cacheFileName('key-a')}');
      expect(await file.exists(), isTrue);
    });

    test('miss / remove / clear behavior', () async {
      final ImageDiskCacheService service = ImageDiskCacheService(maxBytes: 100, rootDirectory: tempDir);
      expect(await service.get('missing'), isNull);

      await service.put('key-a', _bytes(8));
      await service.put('key-b', _bytes(8));
      expect(await service.totalSize(), 16);

      await service.remove('key-a');
      expect(await service.get('key-a'), isNull);
      expect(await service.get('key-b'), isNotNull);
      expect(await service.totalSize(), 8);

      await service.clear();
      expect(await service.get('key-b'), isNull);
      expect(await service.totalSize(), 0);
      expect(tempDir.listSync().whereType<io.File>().length, 0);
    });

    test('evicts least recently used entry when exceeding cap', () async {
      final ImageDiskCacheService service = ImageDiskCacheService(maxBytes: 10, rootDirectory: tempDir);
      await service.put('a', _bytes(4));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await service.put('b', _bytes(4));
      expect(await service.totalSize(), 8);

      await Future<void>.delayed(const Duration(milliseconds: 10));
      await service.put('c', _bytes(4));

      // 12 > 10 → evict oldest 'a'
      expect(await service.totalSize(), 8);
      expect(await service.get('a'), isNull);
      expect(await service.get('b'), isNotNull);
      expect(await service.get('c'), isNotNull);
    });

    test('get refreshes recency so recently read entry survives eviction', () async {
      final ImageDiskCacheService service = ImageDiskCacheService(maxBytes: 10, rootDirectory: tempDir);
      await service.put('a', _bytes(4));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await service.put('b', _bytes(4));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // touch 'a' by reading it; now 'b' is least recently used
      expect(await service.get('a'), isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await service.put('c', _bytes(4));

      expect(await service.get('a'), isNotNull);
      expect(await service.get('b'), isNull);
      expect(await service.get('c'), isNotNull);
      expect(await service.totalSize(), 8);
    });

    test('reloads index from disk in a new instance and keeps LRU order', () async {
      final ImageDiskCacheService first = ImageDiskCacheService(maxBytes: 10, rootDirectory: tempDir);
      await first.put('a', _bytes(4));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await first.put('b', _bytes(4));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      // Touch 'a' so its persisted mtime is newer than 'b'
      expect(await first.get('a'), isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final ImageDiskCacheService second = ImageDiskCacheService(maxBytes: 10, rootDirectory: tempDir);
      expect(await second.totalSize(), 8);
      final Uint8List? gotA = await second.get('a');
      expect(gotA, isNotNull);
      expect(gotA!.length, 4);

      await Future<void>.delayed(const Duration(milliseconds: 20));
      await second.put('c', _bytes(4));
      // 'b' was older on disk, so it is evicted after restart
      expect(await second.get('a'), isNotNull);
      expect(await second.get('b'), isNull);
      expect(await second.get('c'), isNotNull);
    });

    test('ignores empty or oversized bytes and overwrite adjusts total size', () async {
      final ImageDiskCacheService service = ImageDiskCacheService(maxBytes: 10, rootDirectory: tempDir);
      await service.put('empty', Uint8List(0));
      await service.put('too-big', _bytes(11));
      expect(await service.totalSize(), 0);
      expect(await service.get('empty'), isNull);
      expect(await service.get('too-big'), isNull);

      await service.put('same', _bytes(4));
      await service.put('same', _bytes(8));
      expect(await service.totalSize(), 8);
      expect((await service.get('same'))!.length, 8);
    });

    test('enforceLimit trims existing directory content to the cap', () async {
      final ImageDiskCacheService writer = ImageDiskCacheService(maxBytes: 100, rootDirectory: tempDir);
      await writer.put('a', _bytes(4));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await writer.put('b', _bytes(4));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await writer.put('c', _bytes(4));

      final ImageDiskCacheService tight = ImageDiskCacheService(maxBytes: 8, rootDirectory: tempDir);
      await tight.enforceLimit();
      expect(await tight.totalSize(), 8);
      expect(await tight.get('a'), isNull);
      expect(await tight.get('b'), isNotNull);
      expect(await tight.get('c'), isNotNull);
    });

    test('cleans stale temp files on index load', () async {
      final io.File stale = io.File('${tempDir.path}${io.Platform.pathSeparator}.tmp_stale_123');
      await stale.writeAsBytes(_bytes(4));
      final ImageDiskCacheService service = ImageDiskCacheService(maxBytes: 100, rootDirectory: tempDir);
      expect(await service.totalSize(), 0);
      expect(await stale.exists(), isFalse);
    });

    test('concurrent puts stay within cap', () async {
      final ImageDiskCacheService service = ImageDiskCacheService(maxBytes: 12, rootDirectory: tempDir);
      await Future.wait(<Future<void>>[
        service.put('a', _bytes(4)),
        service.put('b', _bytes(4)),
        service.put('c', _bytes(4)),
        service.put('d', _bytes(4)),
      ]);
      expect(await service.totalSize(), lessThanOrEqualTo(12));
    });
  });
}