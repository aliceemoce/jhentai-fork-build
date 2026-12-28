import 'dart:io';

import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/google_drive_upload_service.dart';
import 'package:jhentai/src/utils/google_drive_cloud_path.dart';
import 'package:path/path.dart' as p;

/// Resolve stored cover/image path (absolute extra-scan root, mounted Drive disk, or relative download dir).
String resolveGalleryImageAbsolutePath(String storedPath, {int? gid}) {
  if (isGoogleDriveCloudPath(storedPath)) {
    return googleDriveUploadService.resolveMountedPathForCloudPath(storedPath, gid: gid) ?? storedPath;
  }
  if (p.isAbsolute(storedPath)) {
    return storedPath;
  }
  return GalleryDownloadService.computeImageDownloadAbsolutePathFromRelativePath(storedPath);
}

/// True when [storedPath] points at a local path whose storage is currently reachable.
///
/// 下载根目录是离线 SMB 符号链接时直接返回 false，绝不在这里做同步 `existsSync`，
/// 否则卡片/搜索页构建帧会被几十秒的网络 IO 卡死。
bool isLocalGalleryPathAvailable(String? storedPath) {
  if (storedPath == null || storedPath.isEmpty || isGoogleDriveCloudPath(storedPath)) {
    return true;
  }
  return galleryDownloadService.isLocalStoragePathAvailable(resolveGalleryImageAbsolutePath(storedPath));
}

/// True when [storedPath] points at an existing local file.
bool galleryImageFileExists(String? storedPath, {int? gid}) {
  if (storedPath == null || storedPath.isEmpty) {
    return false;
  }
  if (isGoogleDriveCloudPath(storedPath)) {
    final String? resolved = googleDriveUploadService.resolveMountedPathForCloudPath(storedPath, gid: gid);
    if (resolved == null) {
      return false;
    }
    if (!galleryDownloadService.isLocalStoragePathAvailable(resolved)) {
      return false;
    }
    return File(resolved).existsSync();
  }
  if (!galleryDownloadService.isLocalStoragePathAvailable(resolveGalleryImageAbsolutePath(storedPath))) {
    return false;
  }
  return File(resolveGalleryImageAbsolutePath(storedPath)).existsSync();
}

/// Matches [EHImage] file-vs-network decision for diagnostics.
///
/// 注意：这里绝不能对「已下载」的图做同步 `existsSync`。下载目录是指向
/// SMB（`\\192.0.2.12\...`）的符号链接，每张卡片一次网络 stat，一屏
/// 45 张封面就是几十次网络往返，构建帧被拖成几秒——下载页因此一片灰。
/// 数据库里 `downloaded` 就是文件存在的记录，直接按文件加载。
bool shouldLoadGalleryImageFromFile(GalleryImage image) {
  final String? path = image.path;
  if (path == null || path.isEmpty) {
    return false;
  }
  if (image.downloadStatus == DownloadStatus.downloaded ||
      image.downloadStatus == DownloadStatus.paused ||
      image.downloadStatus == DownloadStatus.downloading) {
    return true;
  }
  return galleryImageFileExists(path);
}

/// Prefer downloaded first-page cover on search cards when the file is on disk.
void attachDownloadedCoverIfAvailable(Gallery gallery) {
  if (!galleryDownloadService.containGallery(gallery.gid)) {
    return;
  }

  final GalleryDownloadInfo? info = galleryDownloadService.galleryDownloadInfos[gallery.gid];
  if (info == null || info.images.isEmpty) {
    return;
  }

  final GalleryImage? firstImage = info.images.first;
  if (firstImage == null) {
    return;
  }

  final String? localPath = firstImage.path;
  if (localPath == null || localPath.isEmpty) {
    return;
  }

  if (firstImage.downloadStatus != DownloadStatus.downloaded) {
    return;
  }

  if (!galleryImageFileExists(localPath, gid: gallery.gid)) {
    return;
  }

  gallery.cover = gallery.cover.copyWith(
    path: localPath,
    downloadStatus: firstImage.downloadStatus,
  );
}

void attachDownloadedCoversIfAvailable(Iterable<Gallery> galleries) {
  for (final Gallery gallery in galleries) {
    attachDownloadedCoverIfAvailable(gallery);
  }
}
