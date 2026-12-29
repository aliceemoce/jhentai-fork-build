import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/read_image_probe.dart';

Uint8List _bytes(List<int> values) => Uint8List.fromList(values);

Uint8List _png(int width, int height) {
  final ByteData data = ByteData(33);
  final List<int> signature = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  for (int i = 0; i < signature.length; i++) {
    data.setUint8(i, signature[i]);
  }
  // IHDR length = 13
  data.setUint8(8, 0);
  data.setUint8(9, 0);
  data.setUint8(10, 0);
  data.setUint8(11, 13);
  data.setUint8(12, 0x49);
  data.setUint8(13, 0x48);
  data.setUint8(14, 0x44);
  data.setUint8(15, 0x52);
  data.setUint32(16, width);
  data.setUint32(20, height);
  return data.buffer.asUint8List();
}

Uint8List _gif(int width, int height) {
  return _bytes(<int>[
    0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
    width & 0xFF, (width >> 8) & 0xFF,
    height & 0xFF, (height >> 8) & 0xFF,
    ...List<int>.filled(16, 0),
  ]);
}

Uint8List _jpeg(int width, int height) {
  return _bytes(<int>[
    0xFF, 0xD8, // SOI
    0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // APP0 (16 bytes)
    0xFF, 0xC0, 0x00, 0x11, 0x08, // SOF0, length, precision
    (height >> 8) & 0xFF, height & 0xFF,
    (width >> 8) & 0xFF, width & 0xFF,
    ...List<int>.filled(16, 0),
  ]);
}

Uint8List _webpVp8x(int width, int height) {
  final int w = width - 1;
  final int h = height - 1;
  return _bytes(<int>[
    0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00,
    0x57, 0x45, 0x42, 0x50,
    0x56, 0x50, 0x38, 0x58, 0x0A, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00,
    w & 0xFF, (w >> 8) & 0xFF, (w >> 16) & 0xFF,
    h & 0xFF, (h >> 8) & 0xFF, (h >> 16) & 0xFF,
  ]);
}

Uint8List _webpVp8Lossy(int width, int height) {
  // Layout of a 'VP8 ' chunk: fourcc(4) + size(4) + frame tag(3) +
  // start code 9D 01 2A + width(2 LE, 14-bit) + height(2 LE, 14-bit).
  return _bytes(<int>[
    0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00,
    0x57, 0x45, 0x42, 0x50,
    0x56, 0x50, 0x38, 0x20, 0x00, 0x00, 0x00, 0x00,
    0x70, 0x81, 0x0E,
    0x9D, 0x01, 0x2A,
    width & 0xFF, (width >> 8) & 0xFF,
    height & 0xFF, (height >> 8) & 0xFF,
  ]);
}

Uint8List _webpVp8l(int width, int height) {
  final int bits = ((width - 1) & 0x3FFF) | (((height - 1) & 0x3FFF) << 14);
  return _bytes(<int>[
    0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00,
    0x57, 0x45, 0x42, 0x50,
    0x56, 0x50, 0x38, 0x4C, 0x05, 0x00, 0x00, 0x00,
    0x2F,
    bits & 0xFF, (bits >> 8) & 0xFF, (bits >> 16) & 0xFF, (bits >> 24) & 0xFF,
  ]);
}

Uint8List _bmp(int width, int height) {
  final ByteData data = ByteData(54);
  data.setUint8(0, 0x42);
  data.setUint8(1, 0x4D);
  data.setUint32(10, 54, Endian.little);
  data.setUint32(14, 40, Endian.little);
  data.setInt32(18, width, Endian.little);
  data.setInt32(22, height, Endian.little);
  return data.buffer.asUint8List();
}

void main() {
  group('ReadImageProbe.parseImageSize', () {
    test('PNG IHDR', () {
      expect(ReadImageProbe.parseImageSize(_png(1280, 1820)), const Size(1280, 1820));
    });

    test('GIF header', () {
      expect(ReadImageProbe.parseImageSize(_gif(800, 1169)), const Size(800, 1169));
    });

    test('JPEG SOF0', () {
      expect(ReadImageProbe.parseImageSize(_jpeg(1624, 2400)), const Size(1624, 2400));
    });

    test('WebP VP8 lossy size (format of real downloaded pages)', () {
      expect(ReadImageProbe.parseImageSize(_webpVp8Lossy(1280, 1805)), const Size(1280, 1805));
    });

    test('WebP VP8X canvas size', () {
      expect(ReadImageProbe.parseImageSize(_webpVp8x(3000, 4000)), const Size(3000, 4000));
    });

    test('WebP VP8L lossless size', () {
      expect(ReadImageProbe.parseImageSize(_webpVp8l(720, 1080)), const Size(720, 1080));
    });

    test('BMP info header', () {
      expect(ReadImageProbe.parseImageSize(_bmp(640, 480)), const Size(640, 480));
    });

    test('garbage and short input return null', () {
      expect(ReadImageProbe.parseImageSize(_bytes(<int>[1, 2, 3])), isNull);
      expect(ReadImageProbe.parseImageSize(_bytes(List<int>.filled(64, 0x41))), isNull);
    });
  });

  group('ReadImageProbe.sizeOfFile', () {
    test('reads size from a temp file and caches it', () async {
      ReadImageProbe.clearCache();
      final Directory dir = await Directory.systemTemp.createTemp('jh_probe_test_');
      try {
        final File file = File('${dir.path}/page.png');
        await file.writeAsBytes(_png(900, 1200));
        expect(await ReadImageProbe.sizeOfFile(file.path), const Size(900, 1200));
        // Second lookup hits the cache even if the file is gone.
        await file.delete();
        expect(await ReadImageProbe.sizeOfFile(file.path), const Size(900, 1200));
      } finally {
        await dir.delete(recursive: true);
      }
      ReadImageProbe.clearCache();
    });

    test('missing file returns null', () async {
      expect(await ReadImageProbe.sizeOfFile(r'Z:\definitely-missing\page.jpg'), isNull);
    });
  });

  group('computePageProbeOrder', () {
    test('probes outward from the current page', () {
      expect(computePageProbeOrder(5, 2), <int>[2, 3, 1, 4, 0]);
      expect(computePageProbeOrder(4, 0), <int>[0, 1, 2, 3]);
      expect(computePageProbeOrder(4, 3), <int>[3, 2, 1, 0]);
    });

    test('clamps out-of-range anchor and handles empty', () {
      expect(computePageProbeOrder(3, 99), <int>[2, 1, 0]);
      expect(computePageProbeOrder(0, 5), isEmpty);
    });
  });

  group('computeAccumulatedWheelTarget', () {
    test('keeps accumulating on the pending target', () {
      // Two wheel notches while the first 200ms animation is still running.
      final double pending = computeAccumulatedWheelTarget(base: 0, delta: 500, minExtent: 0, maxExtent: 5000);
      expect(pending, 500);
      final double next = computeAccumulatedWheelTarget(base: pending, delta: 500, minExtent: 0, maxExtent: 5000);
      expect(next, 1000);
    });

    test('clamps to scroll extents and reverses cleanly', () {
      expect(
        computeAccumulatedWheelTarget(base: 800, delta: 500, minExtent: 0, maxExtent: 1000),
        1000,
      );
      expect(
        computeAccumulatedWheelTarget(base: 100, delta: -500, minExtent: 0, maxExtent: 1000),
        0,
      );
      expect(
        computeAccumulatedWheelTarget(base: 1000, delta: -300, minExtent: 0, maxExtent: 1000),
        700,
      );
    });
  });
}