import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:path/path.dart' as p;

/// F87：正常阅读时云端直存图片的本地磁盘缓存上限（10GB）。
const int readImageDiskCacheMaxBytes = 10 * 1024 * 1024 * 1024;

/// F87：阅读图片磁盘缓存目录名（位于应用数据目录下）。
const String readImageDiskCacheFolderName = 'read_image_cache';

ImageDiskCacheService imageDiskCacheService = ImageDiskCacheService();

class _ImageDiskCacheEntry {
  int size;
  int lastAccessMs;

  _ImageDiskCacheEntry(this.size, this.lastAccessMs);
}

/// F87：阅读图片本地磁盘缓存（LRU，默认上限 10GB）。
///
/// - 文件平铺存放，文件名 = md5(key)，key 为 Google Drive fileId；
/// - 写入先落 `.tmp_*` 临时文件再 rename，避免半截文件被读到；
/// - 内存索引从目录扫描得到（size + mtime），命中时刷新 mtime，重启后 LRU 顺序仍然有效；
/// - 写入后超过 [maxBytes] 时按最久未使用先淘汰，直到不超上限。
class ImageDiskCacheService {
  ImageDiskCacheService({
    this.maxBytes = readImageDiskCacheMaxBytes,
    Directory? rootDirectory,
  }) : _overrideRoot = rootDirectory;

  final int maxBytes;
  final Directory? _overrideRoot;

  final Map<String, _ImageDiskCacheEntry> _entries = <String, _ImageDiskCacheEntry>{};
  int _totalBytes = 0;
  bool _indexLoaded = false;
  Future<void>? _indexLoadingFuture;
  Future<void> _writeLock = Future<void>.value();

  Directory get rootDir => _overrideRoot ?? Directory(p.join(pathService.getVisibleDir().path, readImageDiskCacheFolderName));

  String get rootPath => rootDir.path;

  static String cacheFileName(String key) => md5.convert(utf8.encode(key)).toString();

  void _logInfo(String message) {
    if (_overrideRoot != null) {
      return;
    }
    try {
      log.info(message);
    } catch (_) {}
  }

  void _logDebug(String message) {
    if (_overrideRoot != null) {
      return;
    }
    try {
      log.debug(message);
    } catch (_) {}
  }

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _writeLock = _writeLock.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  Future<void> _ensureIndexLoaded() async {
    if (_indexLoaded) {
      return;
    }
    _indexLoadingFuture ??= _loadIndex();
    try {
      await _indexLoadingFuture;
    } catch (_) {}
  }

  Future<void> _loadIndex() async {
    try {
      final Directory dir = rootDir;
      if (!await dir.exists()) {
        return;
      }
      await for (final FileSystemEntity entity in dir.list(followLinks: false)) {
        if (entity is! File) {
          continue;
        }
        final String name = p.basename(entity.path);
        try {
          if (name.startsWith('.tmp_')) {
            await entity.delete();
            continue;
          }
          final FileStat stat = await entity.stat();
          if (stat.size <= 0) {
            await entity.delete();
            continue;
          }
          _entries[name] = _ImageDiskCacheEntry(stat.size, stat.modified.millisecondsSinceEpoch);
        } catch (_) {}
      }
      _totalBytes = _entries.values.fold<int>(0, (int sum, _ImageDiskCacheEntry entry) => sum + entry.size);
    } catch (e) {
      _logDebug('ImageDiskCache: load index failed: $e');
    } finally {
      _indexLoaded = true;
    }
  }

  /// 读取缓存；命中时刷新最近使用时间。未命中/损坏返回 null。
  Future<Uint8List?> get(String key) async {
    try {
      await _ensureIndexLoaded();
      final String name = cacheFileName(key);
      final _ImageDiskCacheEntry? entry = _entries[name];
      if (entry == null) {
        return null;
      }
      final File file = File(p.join(rootPath, name));
      if (!await file.exists()) {
        _entries.remove(name);
        _totalBytes = math.max(0, _totalBytes - entry.size);
        return null;
      }
      final Uint8List bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        await _deleteEntryLocked(name);
        return null;
      }
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      entry.lastAccessMs = nowMs;
      unawaited(
        file.setLastModified(DateTime.fromMillisecondsSinceEpoch(nowMs)).then<void>(
              (_) {},
              onError: (Object _) {},
            ),
      );
      return bytes;
    } catch (e) {
      _logDebug('ImageDiskCache: get failed: $e');
      return null;
    }
  }

  /// 写入缓存（覆盖同名 key），写入后按 LRU 淘汰到不超过 [maxBytes]。
  Future<void> put(String key, Uint8List bytes) async {
    if (bytes.isEmpty || maxBytes <= 0 || bytes.length > maxBytes) {
      return;
    }
    try {
      await _ensureIndexLoaded();
      await _synchronized(() => _putLocked(key, bytes));
    } catch (e) {
      _logDebug('ImageDiskCache: put failed: $e');
    }
  }

  Future<void> _putLocked(String key, Uint8List bytes) async {
    final Directory dir = rootDir;
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final String name = cacheFileName(key);
    final String finalPath = p.join(dir.path, name);
    final String tmpPath = p.join(dir.path, '.tmp_${name}_${DateTime.now().microsecondsSinceEpoch}');
    final File tmpFile = File(tmpPath);
    try {
      await tmpFile.writeAsBytes(bytes, flush: true);
      final File dest = File(finalPath);
      if (await dest.exists()) {
        await dest.delete();
      }
      await tmpFile.rename(finalPath);
    } catch (e) {
      try {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
      } catch (_) {}
      rethrow;
    }
    final int oldSize = _entries[name]?.size ?? 0;
    _entries[name] = _ImageDiskCacheEntry(bytes.length, DateTime.now().millisecondsSinceEpoch);
    _totalBytes += bytes.length - oldSize;
    await _evictLocked(protectedName: name);
  }

  Future<void> _evictLocked({String? protectedName}) async {
    if (maxBytes <= 0 || _totalBytes <= maxBytes) {
      return;
    }
    final List<MapEntry<String, _ImageDiskCacheEntry>> sorted = _entries.entries.toList()
      ..sort((MapEntry<String, _ImageDiskCacheEntry> a, MapEntry<String, _ImageDiskCacheEntry> b) {
        return a.value.lastAccessMs.compareTo(b.value.lastAccessMs);
      });
    int removed = 0;
    int freedBytes = 0;
    for (final MapEntry<String, _ImageDiskCacheEntry> entry in sorted) {
      if (_totalBytes <= maxBytes) {
        break;
      }
      if (entry.key == protectedName) {
        continue;
      }
      await _deleteEntryLocked(entry.key);
      removed++;
      freedBytes += entry.value.size;
    }
    if (removed > 0) {
      _logInfo(
        'ImageDiskCache: evicted $removed LRU file(s), freed ${(freedBytes / 1024 / 1024).toStringAsFixed(1)} MB, '
        'total ${(_totalBytes / 1024 / 1024).toStringAsFixed(1)} MB',
      );
    }
  }

  Future<void> _deleteEntryLocked(String name) async {
    final _ImageDiskCacheEntry? entry = _entries.remove(name);
    if (entry != null) {
      _totalBytes = math.max(0, _totalBytes - entry.size);
    }
    try {
      final File file = File(p.join(rootPath, name));
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// 删除指定 key 的磁盘缓存（例如加载失败后点击重试）。
  Future<void> remove(String key) async {
    try {
      await _ensureIndexLoaded();
      await _synchronized(() async {
        await _deleteEntryLocked(cacheFileName(key));
      });
    } catch (e) {
      _logDebug('ImageDiskCache: remove failed: $e');
    }
  }

  /// 清空全部阅读图片磁盘缓存。
  Future<void> clear() async {
    try {
      await _ensureIndexLoaded();
      await _synchronized(() async {
        final Directory dir = rootDir;
        if (await dir.exists()) {
          await for (final FileSystemEntity entity in dir.list(followLinks: false)) {
            if (entity is File) {
              try {
                await entity.delete();
              } catch (_) {}
            }
          }
        }
        _entries.clear();
        _totalBytes = 0;
      });
    } catch (e) {
      _logDebug('ImageDiskCache: clear failed: $e');
    }
  }

  /// 当前缓存总字节数。
  Future<int> totalSize() async {
    await _ensureIndexLoaded();
    return _totalBytes;
  }

  /// 启动时兜底：若目录中已有超出上限的缓存（例如上限被调小），立即按 LRU 淘汰。
  Future<void> enforceLimit() async {
    try {
      await _ensureIndexLoaded();
      await _synchronized(_evictLocked);
    } catch (e) {
      _logDebug('ImageDiskCache: enforceLimit failed: $e');
    }
  }
}