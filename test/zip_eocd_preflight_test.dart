import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/archive_util.dart';

Uint8List _emptyZipWithComment(int commentLength) {
  final Uint8List bytes = Uint8List(22 + commentLength);
  bytes.setAll(0, <int>[0x50, 0x4b, 0x05, 0x06]);
  bytes[20] = commentLength & 0xff;
  bytes[21] = (commentLength >> 8) & 0xff;
  for (int i = 0; i < commentLength; i++) {
    bytes[22 + i] = 0x41;
  }
  return bytes;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('zip-eocd-preflight-');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<String> writeFile(String name, List<int> bytes) async {
    final File file = File('${tempDir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  test('accepts a normal empty ZIP (EOCD at the end)', () async {
    final String path = await writeFile('empty.zip', _emptyZipWithComment(0));
    expect(await hasZipEndOfCentralDirectory(path), isTrue);
  });

  test('accepts a ZIP with the maximum 65535-byte comment', () async {
    final String path = await writeFile('comment.zip', _emptyZipWithComment(0xffff));
    expect(await hasZipEndOfCentralDirectory(path), isTrue);
  });

  test('rejects a zero-filled placeholder like aborted aria2 BT staging file', () async {
    final File file = File('${tempDir.path}${Platform.pathSeparator}placeholder.zip');
    final RandomAccessFile raf = await file.open(mode: FileMode.write);
    await raf.setPosition(256 * 1024);
    await raf.writeByte(0);
    await raf.close();
    expect(await file.length(), 256 * 1024 + 1);
    expect(await hasZipEndOfCentralDirectory(file.path), isFalse);
  });

  test('rejects truncated ZIP without EOCD', () async {
    final String path = await writeFile('truncated.zip', <int>[0x50, 0x4b, 0x03, 0x04, 1, 2, 3, 4]);
    expect(await hasZipEndOfCentralDirectory(path), isFalse);
  });

  test('rejects EOCD signature followed by mismatched comment length', () async {
    final Uint8List bytes = _emptyZipWithComment(4);
    bytes[20] = 0;
    bytes[21] = 0;
    final String path = await writeFile('bad-comment.zip', bytes);
    expect(await hasZipEndOfCentralDirectory(path), isFalse);
  });

  test('extractZipArchive returns false quickly for a zero-filled placeholder', () async {
    final File file = File('${tempDir.path}${Platform.pathSeparator}placeholder.zip');
    final RandomAccessFile raf = await file.open(mode: FileMode.write);
    await raf.setPosition(512 * 1024);
    await raf.writeByte(0);
    await raf.close();
    final Stopwatch watch = Stopwatch()..start();
    final bool ok = await extractZipArchive(file.path, '${tempDir.path}${Platform.pathSeparator}out');
    watch.stop();
    expect(ok, isFalse);
    expect(watch.elapsedMilliseconds, lessThan(1500));
  });
}