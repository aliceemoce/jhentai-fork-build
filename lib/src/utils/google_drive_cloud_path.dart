/// 旧版 Google Drive 云端直存路径标记。
///
/// 旧 DB 可能仍保存 `gdrive:<fileId>/<fileName>`；新链路把 Google Drive 视为本机已挂载盘，
/// 解析时映射到挂载盘真实文件路径，不再按 Drive 文件 id 取字节。
const String googleDriveCloudPathPrefix = 'gdrive:';

bool isGoogleDriveCloudPath(String? storedPath) {
  return storedPath != null &&
      storedPath.startsWith(googleDriveCloudPathPrefix) &&
      storedPath.length > googleDriveCloudPathPrefix.length;
}

/// 判断一组已保存的图片路径是否全部是本地文件：至少有一条非空本地路径，
/// 且不包含任何旧版 `gdrive:` 直存路径。
bool hasOnlyLocalGalleryImagePaths(Iterable<String?> storedPaths) {
  bool hasLocal = false;
  for (final String? storedPath in storedPaths) {
    if (storedPath == null || storedPath.isEmpty) {
      continue;
    }
    if (isGoogleDriveCloudPath(storedPath)) {
      return false;
    }
    hasLocal = true;
  }
  return hasLocal;
}

String encodeGoogleDriveCloudPath(String fileId, String fileName) {
  return '$googleDriveCloudPathPrefix$fileId/$fileName';
}

({String fileId, String fileName})? decodeGoogleDriveCloudPath(String? storedPath) {
  if (!isGoogleDriveCloudPath(storedPath)) {
    return null;
  }
  final String rest = storedPath!.substring(googleDriveCloudPathPrefix.length);
  final int slash = rest.indexOf('/');
  final String fileId = slash >= 0 ? rest.substring(0, slash) : rest;
  final String fileName = slash >= 0 ? rest.substring(slash + 1) : '';
  if (fileId.isEmpty) {
    return null;
  }
  return (fileId: fileId, fileName: fileName);
}