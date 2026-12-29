import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/windows_reparse_util.dart';

Uint8List _utf16le(String value) {
  final Uint8List out = Uint8List(value.length * 2);
  final ByteData data = ByteData.sublistView(out);
  for (int i = 0; i < value.length; i++) {
    data.setUint16(i * 2, value.codeUnitAt(i), Endian.little);
  }
  return out;
}

/// 构造 `REPARSE_DATA_BUFFER`：tag + 四个名字偏移/长度 + 可选 flags 头 + 名字缓冲区。
Uint8List _buildReparseBuffer({
  required int tag,
  required String substituteName,
  required String printName,
}) {
  final int headerLength = tag == 0xA000000C ? 20 : 16;
  final Uint8List sub = _utf16le(substituteName);
  final Uint8List pr = _utf16le(printName);
  final Uint8List out = Uint8List(headerLength + sub.length + pr.length);
  final ByteData data = ByteData.sublistView(out);
  data.setUint32(0, tag, Endian.little);
  data.setUint16(4, headerLength + sub.length + pr.length - 8, Endian.little);
  data.setUint16(8, 0, Endian.little); // SubstituteNameOffset
  data.setUint16(10, sub.length, Endian.little); // SubstituteNameLength
  data.setUint16(12, sub.length, Endian.little); // PrintNameOffset
  data.setUint16(14, pr.length, Endian.little); // PrintNameLength
  if (tag == 0xA000000C) {
    data.setUint32(16, 0, Endian.little); // Flags
  }
  out.setRange(headerLength, headerLength + sub.length, sub);
  out.setRange(headerLength + sub.length, out.length, pr);
  return out;
}

void main() {
  group('normalizeWindowsReparseTarget', () {
    test('NT 命名空间 UNC 路径规范化为 \\\\host\\share', () {
      expect(
        normalizeWindowsReparseTarget(r'\??\UNC\192.0.2.12\F$\demo\jhentai\download'),
        r'\\192.0.2.12\F$\demo\jhentai\download',
      );
    });

    test('DOS 设备前缀 \\\\?\\ 去掉并统一斜杠', () {
      expect(normalizeWindowsReparseTarget(r'\\?\C:/Users/demo/download'), r'C:\Users\demo\download');
      expect(normalizeWindowsReparseTarget(r'\??\D:\data'), r'D:\data');
      expect(normalizeWindowsReparseTarget(r'\\?\UNC\nas\share\dir'), r'\\nas\share\dir');
    });

    test('已经是普通路径时原样保留（仅统一斜杠）', () {
      expect(normalizeWindowsReparseTarget(r'\\192.0.2.12\F$\download'), r'\\192.0.2.12\F$\download');
      expect(normalizeWindowsReparseTarget('relative/target'), r'relative\target');
    });
  });

  group('parseWindowsReparseTarget', () {
    test('符号链接优先返回 PrintName 并规范化 UNC', () {
      final Uint8List buffer = _buildReparseBuffer(
        tag: 0xA000000C,
        substituteName: r'\??\UNC\192.0.2.12\F$\demo\jhentai\download',
        printName: r'\\192.0.2.12\F$\demo\jhentai\download',
      );
      expect(
        parseWindowsReparseTarget(buffer),
        r'\\192.0.2.12\F$\demo\jhentai\download',
      );
    });

    test('PrintName 为空时回退 SubstituteName', () {
      final Uint8List buffer = _buildReparseBuffer(
        tag: 0xA000000C,
        substituteName: r'\??\C:\Users\demo\gallery',
        printName: '',
      );
      expect(parseWindowsReparseTarget(buffer), r'C:\Users\demo\gallery');
    });

    test('目录联接（MOUNT_POINT）解析', () {
      final Uint8List buffer = _buildReparseBuffer(
        tag: 0xA0000003,
        substituteName: r'\??\UNC\192.0.2.12\F$\demo\jhentai\download',
        printName: r'\\192.0.2.12\F$\demo\jhentai\download',
      );
      expect(
        parseWindowsReparseTarget(buffer),
        r'\\192.0.2.12\F$\demo\jhentai\download',
      );
    });

    test('非符号链接/联接的 tag 返回 null', () {
      final Uint8List buffer = _buildReparseBuffer(
        tag: 0x8000001B, // IO_REPARSE_TAG_APPEXECLINK 之类的其它重解析点
        substituteName: r'C:\x',
        printName: r'C:\x',
      );
      expect(parseWindowsReparseTarget(buffer), isNull);
    });

    test('空/截断/越界长度安全返回 null 或空，不抛异常', () {
      expect(parseWindowsReparseTarget(Uint8List(0)), isNull);
      expect(parseWindowsReparseTarget(Uint8List(7)), isNull);
      expect(parseWindowsReparseTarget(Uint8List(12)), isNull);
      final Uint8List valid = _buildReparseBuffer(
        tag: 0xA000000C,
        substituteName: r'\??\C:\a',
        printName: r'C:\a',
      );
      // 头部合法但名字长度被写超：只读取缓冲区范围内可读部分，不越界抛异常。
      final Uint8List truncated = Uint8List.fromList(valid.sublist(0, 22));
      final ByteData data = ByteData.sublistView(truncated);
      data.setUint16(10, 500, Endian.little);
      data.setUint16(12, 500, Endian.little);
      data.setUint16(14, 500, Endian.little);
      expect(parseWindowsReparseTarget(truncated), isNull);
    });

    test('真实重解析点：FFI 可读取离线 SMB 符号链接目标', () {
      if (!Platform.isWindows) {
        return;
      }
      final String linkPath = '${Platform.environment['APPDATA']}\\top.jtmonster\\jhentai\\download';
      // 注意：不要用 isLinkSync/targetSync 探测，离线 SMB 链接会同步阻塞约 10 秒。
      // FFI 读取本身在个别时刻也可能受 SMB 重试周期影响偶发阻塞（实机插桩见过约 11 秒），
      // 所以运行时把它放进 Isolate + 800ms 超时；这里只验证真实环境下能正确读出目标。
      final String? target = readWindowsReparseTarget(linkPath);
      if (target == null) {
        return; // 本机没有该链接/不是符号链接时跳过
      }
      expect(target.isNotEmpty, isTrue);
    });
  });
}