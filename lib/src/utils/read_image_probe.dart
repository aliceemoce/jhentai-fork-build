import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Size;

/// Reads intrinsic pixel dimensions from an image's header only.
///
/// The reading page used to lay out every page with a half-screen placeholder
/// until the full image finished decoding; each page then resized itself and
/// shifted the whole scroll list, which made continuous reading jump around.
/// NeeView probes page sizes up front and lays out a stable strip, so we do the
/// same here by reading only the first bytes of each file instead of decoding
/// the whole picture.
class ReadImageProbe {
  ReadImageProbe._();

  static const int _initialReadBytes = 64 * 1024;
  static const int _maxJpegReadBytes = 1024 * 1024;
  static const int _maxCacheEntries = 4096;

  static final Map<String, Future<Size?>> _cache = <String, Future<Size?>>{};

  /// Cached header-dimension lookup. Returns null when the file is missing,
  /// unreadable or its format is not recognised.
  static Future<Size?> sizeOfFile(String path) {
    final Future<Size?>? cached = _cache[path];
    if (cached != null) {
      return cached;
    }
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    final Future<Size?> future = _probeFile(path);
    _cache[path] = future;
    return future;
  }

  /// Drops cached results so tests and gallery switches start clean.
  static void clearCache() {
    _cache.clear();
  }

  static Future<Size?> _probeFile(String path) async {
    RandomAccessFile? raf;
    try {
      final File file = File(path);
      raf = await file.open();
      final int length = await raf.length();
      if (length <= 0) {
        return null;
      }
      Uint8List head = await raf.read(min(length, _initialReadBytes));
      Size? size = parseImageSize(head);
      if (size != null) {
        return size;
      }
      if (length > head.length && _startsWithJpeg(head)) {
        // A large EXIF/ICC block can push SOF past the first 64KB.
        await raf.setPosition(0);
        head = await raf.read(min(length, _maxJpegReadBytes));
        size = parseImageSize(head);
      }
      return size;
    } catch (_) {
      return null;
    } finally {
      try {
        await raf?.close();
      } catch (_) {
        // ignore close errors
      }
    }
  }

  /// Parses the image size from the leading bytes of [data].
  static Size? parseImageSize(Uint8List data) {
    if (data.length < 10) {
      return null;
    }
    if (_isPng(data)) {
      return _parsePng(data);
    }
    if (_isGif(data)) {
      return _parseGif(data);
    }
    if (_isJpeg(data)) {
      return _parseJpeg(data);
    }
    if (_isWebP(data)) {
      return _parseWebP(data);
    }
    if (_isBmp(data)) {
      return _parseBmp(data);
    }
    return null;
  }

  static bool _isPng(Uint8List d) =>
      d.length >= 24 && d[0] == 0x89 && d[1] == 0x50 && d[2] == 0x4E && d[3] == 0x47 && d[4] == 0x0D && d[5] == 0x0A && d[6] == 0x1A && d[7] == 0x0A;

  static Size? _parsePng(Uint8List d) {
    // Signature(8) + IHDR length(4) + 'IHDR'(4) + width(4) + height(4)
    if (d[12] != 0x49 || d[13] != 0x48 || d[14] != 0x44 || d[15] != 0x52) {
      return null;
    }
    final int width = _readUint32BE(d, 16);
    final int height = _readUint32BE(d, 20);
    return _validSize(width, height);
  }

  static bool _isGif(Uint8List d) {
    return d.length >= 10 &&
        d[0] == 0x47 &&
        d[1] == 0x49 &&
        d[2] == 0x46 &&
        d[3] == 0x38 &&
        (d[4] == 0x37 || d[4] == 0x39) &&
        d[5] == 0x61;
  }

  static Size? _parseGif(Uint8List d) {
    final int width = d[6] | (d[7] << 8);
    final int height = d[8] | (d[9] << 8);
    return _validSize(width, height);
  }

  static bool _isJpeg(Uint8List d) => _startsWithJpeg(d);

  static bool _startsWithJpeg(Uint8List d) => d.length >= 3 && d[0] == 0xFF && d[1] == 0xD8 && d[2] == 0xFF;

  static Size? _parseJpeg(Uint8List d) {
    int p = 2;
    while (p + 3 < d.length) {
      if (d[p] != 0xFF) {
        p++;
        continue;
      }
      // skip fill bytes
      while (p < d.length && d[p] == 0xFF) {
        p++;
      }
      if (p >= d.length) {
        return null;
      }
      final int marker = d[p];
      p++;
      // standalone markers without payload
      if (marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD9)) {
        continue;
      }
      if (marker == 0xDA || marker == 0xD9) {
        // start of scan / end of image; no SOF found
        return null;
      }
      if (p + 1 >= d.length) {
        return null;
      }
      final int segmentLength = (d[p] << 8) | d[p + 1];
      if (segmentLength < 2) {
        return null;
      }
      final bool isSof = (marker >= 0xC0 && marker <= 0xC3) || (marker >= 0xC5 && marker <= 0xC7) || (marker >= 0xC9 && marker <= 0xCB) || (marker >= 0xCD && marker <= 0xCF);
      if (isSof) {
        // segment: length(2) precision(1) height(2) width(2)
        if (p + 6 >= d.length) {
          return null;
        }
        final int height = (d[p + 3] << 8) | d[p + 4];
        final int width = (d[p + 5] << 8) | d[p + 6];
        return _validSize(width, height);
      }
      p += segmentLength;
    }
    return null;
  }

  static bool _isWebP(Uint8List d) {
    return d.length >= 16 && d[0] == 0x52 && d[1] == 0x49 && d[2] == 0x46 && d[3] == 0x46 && d[8] == 0x57 && d[9] == 0x45 && d[10] == 0x42 && d[11] == 0x50;
  }

  static Size? _parseWebP(Uint8List d) {
    final String fourcc = String.fromCharCodes(d.sublist(12, 16));
    if (fourcc == 'VP8X') {
      if (d.length < 30) {
        return null;
      }
      final int width = 1 + (d[24] | (d[25] << 8) | (d[26] << 16));
      final int height = 1 + (d[27] | (d[28] << 8) | (d[29] << 16));
      return _validSize(width, height);
    }
    if (fourcc == 'VP8 ') {
      if (d.length < 30) {
        return null;
      }
      // frame tag(3) + sync code 9D 01 2A(3) at 20..25, then 14-bit w/h at 26..29
      if (d[23] != 0x9D || d[24] != 0x01 || d[25] != 0x2A) {
        return null;
      }
      final int width = (d[26] | (d[27] << 8)) & 0x3FFF;
      final int height = (d[28] | (d[29] << 8)) & 0x3FFF;
      return _validSize(width, height);
    }
    if (fourcc == 'VP8L') {
      if (d.length < 25 || d[20] != 0x2F) {
        return null;
      }
      final int bits = d[21] | (d[22] << 8) | (d[23] << 16) | (d[24] << 24);
      final int width = 1 + (bits & 0x3FFF);
      final int height = 1 + ((bits >> 14) & 0x3FFF);
      return _validSize(width, height);
    }
    return null;
  }

  static bool _isBmp(Uint8List d) => d.length >= 26 && d[0] == 0x42 && d[1] == 0x4D;

  static Size? _parseBmp(Uint8List d) {
    final int width = _readInt32LE(d, 18).abs();
    final int height = _readInt32LE(d, 22).abs();
    return _validSize(width, height);
  }

  static Size? _validSize(int width, int height) {
    if (width <= 0 || height <= 0) {
      return null;
    }
    return Size(width.toDouble(), height.toDouble());
  }

  static int _readUint32BE(Uint8List d, int offset) {
    return (d[offset] << 24) | (d[offset + 1] << 16) | (d[offset + 2] << 8) | d[offset + 3];
  }

  static int _readInt32LE(Uint8List d, int offset) {
    final int value = d[offset] | (d[offset + 1] << 8) | (d[offset + 2] << 16) | (d[offset + 3] << 24);
    return value & 0x80000000 != 0 ? value - 0x100000000 : value;
  }
}

/// Page indices ordered by distance from [anchor] (anchor first, then
/// anchor+1, anchor-1, anchor+2, anchor-2, ...), so the pages the user is
/// looking at (and the next ones to scroll into view) get probed first.
List<int> computePageProbeOrder(int count, int anchor) {
  if (count <= 0) {
    return const <int>[];
  }
  final int center = anchor.clamp(0, count - 1);
  final List<int> order = <int>[center];
  for (int distance = 1; order.length < count; distance++) {
    final int next = center + distance;
    if (next < count) {
      order.add(next);
    }
    final int prev = center - distance;
    if (prev >= 0) {
      order.add(prev);
    }
  }
  return order;
}

/// Accumulates a wheel notched delta on top of the still-pending scroll
/// target, so rapid wheel/touchpad events do not drop the tail of the previous
/// 200ms animation (NeeView's `SetPoint(point + delta, 0.2s)` semantics).
double computeAccumulatedWheelTarget({
  required double base,
  required double delta,
  required double minExtent,
  required double maxExtent,
}) {
  final double minValue = minExtent.isFinite ? minExtent : double.negativeInfinity;
  final double maxValue = maxExtent.isFinite ? maxExtent : double.infinity;
  return (base + delta).clamp(minValue, maxValue).toDouble();
}