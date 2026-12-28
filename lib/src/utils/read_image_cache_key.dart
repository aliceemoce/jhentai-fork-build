/// F116：阅读图片磁盘缓存（read_image_cache）的稳定 key。
///
/// 在线阅读的图片 URL 会带会话相关的 `keystamp` / 镜像 token / 临时代理参数，
/// 直接拿完整 URL 做 key 会导致退出重进后 key 变化、缓存永远不命中。
/// 这里把同一张图归一成稳定身份：
/// - 镜像/图床文件名能解析出 `<gid>-<page>.<ext>` 或 `<page>.<ext>` 时，
///   key = `read-image:<gid>:<page>:<ext>`；
/// - 解析不出时退化为去掉易变查询参数的规范化 URL。
/// 云端直存则以数据库里的 `gdrive:<fileId>/<fileName>` 原路径为稳定身份。
library;

import 'google_drive_cloud_path.dart';

const String _readImageKeyPrefix = 'read-image:';

/// 会话/令牌类查询参数，每次请求可能变化，不能进入缓存 key。
const Set<String> _volatileImageQueryKeys = <String>{
  'keystamp',
  'fileindex',
  'nl',
  'xres',
};

final RegExp _galleryPageFileName = RegExp(r'^(\d+)-(\d+)\.([a-zA-Z0-9]+)$');
final RegExp _pageFileName = RegExp(r'^(\d+)\.([a-zA-Z0-9]+)$');
final RegExp _galleryPath = RegExp(r'/galleries/(\d+)(?:/|$)');

/// 在线图片稳定缓存 key。
String computeReadImageCacheKey({
  required String url,
  int? gid,
}) {
  final Uri? uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) {
    return '${_readImageKeyPrefix}url:$url';
  }

  final List<String> segments = uri.pathSegments.where((String s) => s.isNotEmpty).toList();
  if (segments.isNotEmpty) {
    final String fileName = segments.last;
    final RegExpMatch? galleryPageMatch = _galleryPageFileName.firstMatch(fileName);
    if (galleryPageMatch != null) {
      final String parsedGid = galleryPageMatch.group(1)!;
      final String page = galleryPageMatch.group(2)!;
      final String ext = galleryPageMatch.group(3)!.toLowerCase();
      return '${_readImageKeyPrefix}$parsedGid:$page:$ext';
    }

    final RegExpMatch? pageMatch = _pageFileName.firstMatch(fileName);
    if (pageMatch != null) {
      final int? effectiveGid = (gid != null && gid > 0) ? gid : _parseGalleryIdFromPath(uri.path);
      if (effectiveGid != null) {
        final String page = pageMatch.group(1)!;
        final String ext = pageMatch.group(2)!.toLowerCase();
        return '${_readImageKeyPrefix}$effectiveGid:$page:$ext';
      }
    }
  }

  return '${_readImageKeyPrefix}url:${_canonicalizeImageUrl(uri)}';
}

String _canonicalizeImageUrl(Uri uri) {
  final Map<String, String> keptQuery = <String, String>{};
  uri.queryParametersAll.forEach((String key, List<String> values) {
    if (_volatileImageQueryKeys.contains(key.toLowerCase())) {
      return;
    }
    keptQuery[key] = values.join(',');
  });
  final List<String> sortedKeys = keptQuery.keys.toList()..sort();
  final String query = sortedKeys.isEmpty
      ? ''
      : '?${sortedKeys.map((String k) => '$k=${Uri.encodeQueryComponent(keptQuery[k]!)}').join('&')}';
  final String port = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}$port${uri.path}$query';
}

int? _parseGalleryIdFromPath(String path) {
  final RegExpMatch? match = _galleryPath.firstMatch(path);
  if (match == null) {
    return null;
  }
  return int.tryParse(match.group(1)!);
}

/// 云端直存图片（`gdrive:<fileId>/<fileName>`）的稳定缓存 key。
/// 直接沿用 F87/F98 写 `read_image_cache` 时的 Google Drive fileId 作 key，
/// 这样升级后之前已缓存的 10GB 云端阅读图片能立刻命中，不随挂载盘 G: 是否在线变化。
String computeCloudReadImageCacheKey(String storedPath) {
  final ({String fileId, String fileName})? info = decodeGoogleDriveCloudPath(storedPath);
  return info?.fileId ?? storedPath;
}