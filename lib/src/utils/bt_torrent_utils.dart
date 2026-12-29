import 'package:jhentai/src/model/gallery_torrent.dart';

/// F58 BT 种子优先下载的纯函数工具（不依赖网络与插件，便于单测）。

const Set<String> _btImageExtensions = <String>{
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'bmp',
  'avif',
};

/// 从画廊种子列表里挑「未过期」的最优种子：做种数降序 → 下载次数降序。
///
/// 不要求当前做种数 > 0：用户要求有种子就优先走 BT，1 天或 3 天未完成再由
/// BT 服务层回退普通下载；0 做种的种子由超时机制兜底。
GalleryTorrent? selectBestTorrent(List<GalleryTorrent> torrents) {
  final List<GalleryTorrent> usable = torrents
      .where((GalleryTorrent t) => !t.outdated && (t.magnetUrl.isNotEmpty || t.torrentUrl.isNotEmpty))
      .toList();
  if (usable.isEmpty) {
    return null;
  }
  usable.sort((GalleryTorrent a, GalleryTorrent b) {
    final int bySeeds = b.seeds.compareTo(a.seeds);
    if (bySeeds != 0) {
      return bySeeds;
    }
    return b.downloads.compareTo(a.downloads);
  });
  return usable.first;
}

/// 是否是 BT 下载结果中需要导入画廊的图片文件。
bool isBtImageFile(String filePath) {
  final String normalized = filePath.replaceAll('\\', '/');
  final String name = normalized.split('/').last;
  if (name.isEmpty || name.startsWith('.')) {
    return false;
  }
  final int dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) {
    return false;
  }
  return _btImageExtensions.contains(name.substring(dot + 1).toLowerCase());
}

/// 自然排序：`1.jpg, 2.jpg, 10.jpg` 而不是 `1.jpg, 10.jpg, 2.jpg`。
List<String> sortBtImagePaths(List<String> paths) {
  final List<String> sorted = List<String>.from(paths);
  sorted.sort(compareBtNaturalPath);
  return sorted;
}

/// 按归一化路径做自然比较（忽略大小写；数字段按数值比较）。
int compareBtNaturalPath(String a, String b) {
  return _compareNatural(_normalizeForCompare(a), _normalizeForCompare(b));
}

String _normalizeForCompare(String p) => p.replaceAll('\\', '/').toLowerCase();

int _compareNatural(String a, String b) {
  int i = 0;
  int j = 0;
  while (i < a.length && j < b.length) {
    final bool aDigit = _isDigit(a.codeUnitAt(i));
    final bool bDigit = _isDigit(b.codeUnitAt(j));
    if (aDigit && bDigit) {
      int i2 = i;
      int j2 = j;
      while (i2 < a.length && _isDigit(a.codeUnitAt(i2))) {
        i2++;
      }
      while (j2 < b.length && _isDigit(b.codeUnitAt(j2))) {
        j2++;
      }
      final String na = _stripLeadingZeros(a.substring(i, i2));
      final String nb = _stripLeadingZeros(b.substring(j, j2));
      if (na.length != nb.length) {
        return na.length.compareTo(nb.length);
      }
      final int cmp = na.compareTo(nb);
      if (cmp != 0) {
        return cmp;
      }
      i = i2;
      j = j2;
      continue;
    }
    final int ca = a.codeUnitAt(i);
    final int cb = b.codeUnitAt(j);
    if (ca != cb) {
      return ca.compareTo(cb);
    }
    i++;
    j++;
  }
  final int remainingA = a.length - i;
  final int remainingB = b.length - j;
  return remainingA.compareTo(remainingB);
}

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

String _stripLeadingZeros(String digits) {
  int i = 0;
  while (i < digits.length - 1 && digits.codeUnitAt(i) == 0x30) {
    i++;
  }
  return digits.substring(i);
}

/// 每 GB 的字节数（预算判断用）。
const int btStagingBytesPerGB = 1024 * 1024 * 1024;

/// F86：解析种子列表里的体积文案（如 `192.9 MiB`、`4.69 GiB`、`1.2 GB`）为字节数。
///
/// 解析失败返回 null；仅用于 BT 暂存预算预估（宁可高估不漏算）。
int? parseBtTorrentSizeBytes(String size) {
  final RegExpMatch? match = RegExp(r'([\d.]+)\s*([KMGT]?i?B)\b', caseSensitive: false).firstMatch(size.trim());
  if (match == null) {
    return null;
  }
  final double? value = double.tryParse(match.group(1)!);
  if (value == null || value.isNaN || value.isInfinite) {
    return null;
  }
  const Map<String, double> factors = <String, double>{
    'B': 1,
    'KB': 1000,
    'KIB': 1024,
    'MB': 1000 * 1000,
    'MIB': 1024 * 1024,
    'GB': 1000 * 1000 * 1000,
    'GIB': 1024 * 1024 * 1024,
    'TB': 1000 * 1000 * 1000 * 1000,
    'TIB': 1024 * 1024 * 1024 * 1024,
  };
  final double? factor = factors[match.group(2)!.toUpperCase()];
  if (factor == null) {
    return null;
  }
  return (value * factor).round();
}

/// F86：BT 本地暂存目录 `bt_staging` 是否已达上限。
///
/// [maxStagingGB] <= 0 表示不限制；达到或超过上限时新画廊不再启动 BT，
/// 直接走逐图直存 Google Drive（不落本地暂存）。
bool isBtStagingOverBudget({required int stagingBytes, required int maxStagingGB}) {
  if (maxStagingGB <= 0) {
    return false;
  }
  return stagingBytes >= maxStagingGB * btStagingBytesPerGB;
}

/// F86：从 `bt_staging` 下的目录名里找出不再被任何 BT 任务跟踪的孤立 gid。
///
/// 只保留能解析为正整数的目录名；非数字目录一律忽略，避免误删用户文件。
Set<int> findOrphanBtStagingGids({required Iterable<String> directoryNames, required Set<int> trackedGids}) {
  final Set<int> result = <int>{};
  for (final String name in directoryNames) {
    final int? gid = int.tryParse(name.trim());
    if (gid == null || gid <= 0) {
      continue;
    }
    if (!trackedGids.contains(gid)) {
      result.add(gid);
    }
  }
  return result;
}