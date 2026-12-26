/// Google Drive 云端直存路径标记。
///
/// 云端直存模式下，下载完成的图片不在本地落盘，[GalleryImage.path] 存为
/// `gdrive:<fileId>/<fileName>`：既保留原始文件名（扩展名/动画判断），
/// 又能让封面、阅读页直接按 Drive 文件 id 取字节。
const String googleDriveCloudPathPrefix = 'gdrive:';

bool isGoogleDriveCloudPath(String? storedPath) {
  return storedPath != null &&
      storedPath.startsWith(googleDriveCloudPathPrefix) &&
      storedPath.length > googleDriveCloudPathPrefix.length;
}

/// 判断一组已保存的图片路径是否全部是本地文件：至少有一条非空本地路径，
/// 且不包含任何 `gdrive:` 云端直存路径。
///
/// 第三方阅读器只接受本地目录：云端直存画廊的图片在 Google Drive，本地目录
/// 不存在，交给第三方阅读器只会打开空窗口/卡在不存在的 SMB 路径上，必须回退
/// 到内置阅读页按需从 Drive 读取。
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