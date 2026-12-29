import 'dart:io' as io;

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';

const int _zipEocdRecordSize = 22;
const int _zipEocdMaxTailBytes = _zipEocdRecordSize + 0xFFFF;

/// 快速判断一个文件是否带有合法的 ZIP End of Central Directory 记录。
///
/// `archive` 包的 `ZipDecoder` 找不到 EOCD 时会从文件尾逐字节向前扫描整个
/// 文件（`ZipDirectory._findEocdrSignature`）。aria2 预分配/BT 取消留下的
/// 全 0 大文件没有 EOCD，直接交给 `ZipDecoder` 会把一个 CPU 核占满数小时。
/// 正常 ZIP 的 EOCD 一定在最后 65557 字节内，这里只读文件尾部做 O(64KB)
/// 预检，避免进入解压流程。
Future<bool> hasZipEndOfCentralDirectory(String path) async {
  io.RandomAccessFile? raf;
  try {
    final io.File file = io.File(path);
    final int length = await file.length();
    if (length < _zipEocdRecordSize) {
      return false;
    }
    raf = await file.open(mode: io.FileMode.read);
    final int tailLength = length < _zipEocdMaxTailBytes ? length : _zipEocdMaxTailBytes;
    await raf.setPosition(length - tailLength);
    final Uint8List tail = await raf.read(tailLength);
    if (tail.length < _zipEocdRecordSize) {
      return false;
    }
    for (int i = tail.length - _zipEocdRecordSize; i >= 0; i--) {
      if (tail[i] == 0x50 &&
          tail[i + 1] == 0x4b &&
          tail[i + 2] == 0x05 &&
          tail[i + 3] == 0x06) {
        final int commentLength = tail[i + 20] | (tail[i + 21] << 8);
        if (i + _zipEocdRecordSize + commentLength == tail.length) {
          return true;
        }
      }
    }
    return false;
  } catch (_) {
    return false;
  } finally {
    await raf?.close();
  }
}

Future<bool> extractZipArchive(String archivePath, String extractPath) async {
  if (!await hasZipEndOfCentralDirectory(archivePath)) {
    return false;
  }
  return compute(
    (List<String> path) async {
      InputFileStream? inputStream;
      try {
        inputStream = InputFileStream(path[0]);
        await extractArchiveToDisk(ZipDecoder().decodeBuffer(inputStream), path[1]);
      } on Exception catch (_) {
        return false;
      } finally {
        inputStream?.close();
      }
      return true;
    },
    [archivePath, extractPath],
  );
}

Future<List<int>> extractGZipArchive(String archivePath) {
  return compute(
    (String path) async {
      InputFileStream inputStream = InputFileStream(path);
      try {
        return GZipDecoder().decodeBuffer(inputStream);
      } on Exception catch (_) {
        return [];
      } finally {
        inputStream.close();
      }
    },
    archivePath,
  );
}