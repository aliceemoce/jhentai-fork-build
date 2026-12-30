import 'dart:math';

import 'package:collection/collection.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../exception/eh_site_exception.dart';
import '../model/gallery.dart';
import '../model/gallery_detail.dart';
import '../model/gallery_image.dart';
import '../model/gallery_url.dart';
import '../model/read_page_info.dart';
import '../network/eh_request.dart';
import '../service/archive_download_service.dart';
import '../service/gallery_download/download_path_resolver.dart';
import '../service/gallery_download_service.dart';
import '../service/google_drive_upload_service.dart';
import '../service/local_config_service.dart';
import '../service/local_gallery_service.dart';
import '../service/log.dart';
import '../service/read_progress_service.dart';
import '../service/super_resolution_service.dart';
import '../setting/read_setting.dart';
import 'convert_util.dart';
import 'eh_spider_parser.dart';
import 'google_drive_cloud_path.dart';
import 'neeview_reading_util.dart';

/// 第三方阅读器只能打开真实存在的本地目录。
///
/// 云端直存画廊的图片在 Google Drive（`gdrive:` 路径），本地下载目录里没有
/// 对应文件；下载盘离线时本地目录也打不开。这两种情况都必须回退到内置阅读页，
/// 不能把外部阅读器启动到不存在的路径上。
bool isThirdPartyViewerUsableForDownloadedGallery(GalleryDownloadedData gallery) {
  if (readSetting.useThirdPartyViewer.value != true || readSetting.thirdPartyViewerPath.value == null) {
    return false;
  }

  final List<GalleryImage?> images = galleryDownloadService.galleryDownloadInfos[gallery.gid]?.images ?? const <GalleryImage?>[];
  if (!hasOnlyLocalGalleryImagePaths(images.map((GalleryImage? image) => image?.path))) {
    return false;
  }
  /// 云端直存写入的是挂载盘绝对路径（G:\...），不是本地下载目录，不能交给第三方阅读器。
  if (images.any((GalleryImage? image) =>
      googleDriveUploadService.resolveMountedDriveAbsolutePath(image?.path) != null)) {
    return false;
  }

  return galleryDownloadService.isLocalStoragePathAvailable(
    galleryDownloadService.computeGalleryDownloadAbsolutePath(gallery.title, gallery.gid),
  );
}

/// Build [ReadPageInfo] for galleries in download page, which can switch to the previous or next gallery in read page.
///
/// [initialIndex] defaults to the read progress recorded before.

Future<ReadPageInfo> buildDownloadedGalleryReadPageInfo(GalleryDownloadedData gallery, {int? initialIndex}) async {
  initialIndex ??= await readProgressService.getReadProgress(gallery.gid);

  /// 已完成的画廊只按需加载图片行，而阅读页构造时是同步读的，所以先把图片列表拉齐。
  await galleryDownloadService.ensureGalleryImagesLoaded(gallery.gid);

  /// page_count 在库里可能是 0（旧数据/元数据重建留下的），此时阅读页的
  /// Slider 会因 min(1) > max(0) 断言红屏。用实际图片数兜底。
  final int downloadedImageCount = galleryDownloadService.galleryDownloadInfos[gallery.gid]?.images.length ?? 0;
  final int effectivePageCount = gallery.pageCount > 0 ? gallery.pageCount : downloadedImageCount;

  return ReadPageInfo(
    mode: ReadMode.downloaded,
    gid: gallery.gid,
    token: gallery.token,
    galleryTitle: gallery.title,
    galleryUrl: gallery.galleryUrl,
    initialIndex: initialIndex,
    readProgressRecordStorageKey: gallery.gid.toString(),
    pageCount: effectivePageCount,
    useSuperResolution: superResolutionService.get(gallery.gid, SuperResolutionType.gallery) != null,
    readDirection: isWebtoonGalleryFromTagString(gallery.tags) ? ReadDirection.top2bottomList : null,
    adjacentGalleryFinder: (bool next) => findAdjacentDownloadedGallery(gallery.gid, next),
  );
}

Future<ReadPageInfo> buildArchiveReadPageInfo(ArchiveDownloadedData archive, {int? initialIndex}) async {
  initialIndex ??= await readProgressService.getReadProgress(archive.gid);

  List<GalleryImage> images = await archiveDownloadService.getUnpackedImages(archive.gid);

  return ReadPageInfo(
    mode: ReadMode.archive,
    gid: archive.gid,
    galleryTitle: archive.title,
    galleryUrl: archive.galleryUrl,
    initialIndex: initialIndex,
    pageCount: images.length,
    isOriginal: archive.isOriginal,
    readProgressRecordStorageKey: archive.gid.toString(),
    images: images,
    useSuperResolution: superResolutionService.get(archive.gid, SuperResolutionType.archive) != null,
    readDirection: isWebtoonGalleryFromTagString(archive.tags) ? ReadDirection.top2bottomList : null,
    adjacentGalleryFinder: (bool next) => findAdjacentArchive(archive.gid, next),
  );
}

Future<ReadPageInfo> buildLocalGalleryReadPageInfo(LocalGallery gallery, {int? initialIndex}) async {
  if (initialIndex == null) {
    String? string = await localConfigService.read(configKey: ConfigEnum.readIndexRecord, subConfigKey: gallery.cover.path!);
    initialIndex = string == null ? 0 : (int.tryParse(string) ?? 0);
  }

  List<GalleryImage> images = localGalleryService.getGalleryImages(gallery);

  return ReadPageInfo(
    mode: ReadMode.local,
    galleryTitle: gallery.title,
    initialIndex: initialIndex,
    pageCount: images.length,
    readProgressRecordStorageKey: gallery.cover.path!,
    images: images,
    useSuperResolution: false,
    adjacentGalleryFinder: (bool next) => findAdjacentLocalGallery(gallery.path, next),
  );
}

/// Builds [ReadPageInfo] for an online gallery opened from a list (home/search/
/// favorite/popular/watched/stats). The list provider is read at call time so
/// galleries loaded later by loadMore are reachable too.
Future<ReadPageInfo> buildOnlineGalleryReadPageInfo(
  Gallery gallery, {
  List<Gallery> Function()? onlineGalleryListProvider,
  int initialIndex = 0,
}) async {
  int? pageCount = gallery.pageCount;
  if (pageCount == null || pageCount <= 0) {
    pageCount = await _requestOnlineGalleryPageCount(gallery.galleryUrl);
  }

  return ReadPageInfo(
    mode: ReadMode.online,
    gid: gallery.gid,
    token: gallery.token,
    galleryTitle: gallery.title,
    galleryUrl: gallery.galleryUrl.url,
    initialIndex: initialIndex,
    readProgressRecordStorageKey: gallery.gid.toString(),
    pageCount: pageCount,
    useSuperResolution: false,
    readDirection: isWebtoonGallery(gallery.tags) ? ReadDirection.top2bottomList : null,
    adjacentGalleryFinder: buildOnlineGalleryListFinder(onlineGalleryListProvider, gallery.gid),
    onlineGalleryListProvider: onlineGalleryListProvider,
  );
}

Future<int> _requestOnlineGalleryPageCount(GalleryUrl galleryUrl) async {
  Future<int> request(GalleryUrl url) async {
    final ({GalleryDetail galleryDetails, String apikey}) detailPageInfo =
        await ehRequest.requestDetailPage<({GalleryDetail galleryDetails, String apikey})>(
      galleryUrl: url.url,
      parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
    );
    return detailPageInfo.galleryDetails.pageCount;
  }

  try {
    return await request(galleryUrl);
  } on EHSiteException catch (e) {
    if (e.message.startsWith('Mirror unavailable')) {
      rethrow;
    }
    return request(galleryUrl.copyWith(isEH: !galleryUrl.isEH));
  }
}

/// Finder for online reading: the previous/next gallery is the one next to
/// [currentGid] in the live list returned by [onlineGalleryListProvider].
AdjacentGalleryFinder? buildOnlineGalleryListFinder(
  List<Gallery> Function()? onlineGalleryListProvider,
  int currentGid,
) {
  if (onlineGalleryListProvider == null) {
    return null;
  }
  return (bool next) => _findNextOnlineGallery(onlineGalleryListProvider, currentGid, next);
}

AdjacentGallery? _findNextOnlineGallery(
  List<Gallery> Function() onlineGalleryListProvider,
  int currentGid,
  bool next,
) {
  final List<Gallery> galleries = onlineGalleryListProvider();
  final int index = galleries.indexWhere((Gallery gallery) => gallery.gid == currentGid);
  if (index == -1) {
    return null;
  }
  return _findOnlineCandidateFromIndex(
    onlineGalleryListProvider,
    galleries,
    index + (next ? 1 : -1),
    next,
    visited: <int>{currentGid},
  );
}

AdjacentGallery? _findOnlineCandidateFromIndex(
  List<Gallery> Function() onlineGalleryListProvider,
  List<Gallery> galleries,
  int startIndex,
  bool next, {
  required Set<int> visited,
}) {
  for (int i = startIndex; i >= 0 && i < galleries.length; i += next ? 1 : -1) {
    final Gallery candidate = galleries[i];
    if (!visited.add(candidate.gid) || candidate.isExpunged) {
      continue;
    }
    return AdjacentGallery(
      title: candidate.title,
      loadReadPageInfo: () async {
        ReadPageInfo? readPageInfo;
        try {
          readPageInfo = await buildOnlineGalleryReadPageInfo(
            candidate,
            onlineGalleryListProvider: onlineGalleryListProvider,
            initialIndex: 0,
          );
        } catch (e) {
          log.info('Load online adjacent gallery failed: gid=${candidate.gid} title=${candidate.title} error=$e');
        }
        if (readPageInfo != null && readPageInfo.pageCount > 0) {
          return readPageInfo;
        }
        return _findOnlineCandidateFromIndex(
          onlineGalleryListProvider,
          galleries,
          i + (next ? 1 : -1),
          next,
          visited: visited,
        )?.loadReadPageInfo();
      },
    );
  }
  return null;
}

/// Galleries are ordered as they are displayed in download page: group by group, and continue with the adjacent group at
/// the first or last gallery of a group.
///
/// NeeView `NextValidBook` parity: candidates that were never downloaded are
/// skipped immediately, and a candidate whose files are missing / has fewer
/// valid images than `min(10, pageCount)` is skipped asynchronously when it is
/// loaded, continuing to the next candidate in the same direction.
AdjacentGallery? findAdjacentDownloadedGallery(int gid, bool next) {
  Map<String, List<GalleryDownloadedData>> group2Galleries = galleryDownloadService.galleries
      .groupListsBy((gallery) => galleryDownloadService.galleryDownloadInfos[gallery.gid]?.group ?? gallery.groupName);
  List<GalleryDownloadedData> galleries = [
    for (String group in galleryDownloadService.allGroups) ...?group2Galleries.remove(group),
    ...group2Galleries.values.flattened,
  ];

  int index = galleries.indexWhere((gallery) => gallery.gid == gid);
  if (index == -1) {
    return null;
  }
  return _findNextReadableDownloadedGallery(galleries, index + (next ? 1 : -1), next);
}

AdjacentGallery? _findNextReadableDownloadedGallery(List<GalleryDownloadedData> galleries, int startIndex, bool next) {
  for (int i = startIndex; i >= 0 && i < galleries.length; i += next ? 1 : -1) {
    final GalleryDownloadedData candidate = galleries[i];
    final GalleryDownloadInfo? info = galleryDownloadService.galleryDownloadInfos[candidate.gid];
    if (info == null || info.downloadProgress.curCount <= 0) {
      continue;
    }
    return AdjacentGallery(
      title: candidate.title,
      loadReadPageInfo: () async {
        final ReadPageInfo readPageInfo = await buildDownloadedGalleryReadPageInfo(candidate, initialIndex: 0);
        final bool readable = await _isDownloadedGalleryReadable(candidate, readPageInfo);
        if (readable) {
          return readPageInfo;
        }
        log.info('Skip unreadable downloaded gallery: gid=${candidate.gid} pageCount=${readPageInfo.pageCount} title=${candidate.title}');
        final AdjacentGallery? skip = _findNextReadableDownloadedGallery(galleries, i + (next ? 1 : -1), next);
        return skip?.loadReadPageInfo();
      },
    );
  }
  return null;
}

/// NeeView readability rule for a downloaded gallery: at least
/// `min(10, pageCount)` valid images exist. Cloud-direct images (`gdrive:`)
/// count as valid; the rest must exist on disk with size > 2048 bytes.
Future<bool> _isDownloadedGalleryReadable(GalleryDownloadedData gallery, ReadPageInfo readPageInfo) async {
  if (readPageInfo.pageCount <= 0) {
    return false;
  }
  final int required = min(neeViewMinValidPages, readPageInfo.pageCount);
  final List<GalleryImage?> images = galleryDownloadService.galleryDownloadInfos[gallery.gid]?.images ?? const <GalleryImage?>[];
  final int cloudCount = images.where((image) => image?.path != null && image!.path!.startsWith('gdrive:')).length;
  if (cloudCount >= required) {
    return true;
  }
  final int diskCount = await countValidImagesInDirectory(
    DownloadPathResolver.computeGalleryDownloadAbsolutePath(gallery),
    stopAt: required - cloudCount,
  );
  return cloudCount + diskCount >= required;
}

/// Same order as [findAdjacentDownloadedGallery], archives which haven't been unpacked are skipped because they can't be read.
AdjacentGallery? findAdjacentArchive(int gid, bool next) {
  Map<String, List<ArchiveDownloadedData>> group2Archives = archiveDownloadService.archives
      .where((archive) => archive.gid == gid || archiveDownloadService.archiveDownloadInfos[archive.gid]?.archiveStatus == ArchiveStatus.completed)
      .groupListsBy((archive) => archiveDownloadService.archiveDownloadInfos[archive.gid]?.group ?? archive.groupName);
  List<ArchiveDownloadedData> archives = [
    for (String group in archiveDownloadService.allGroups) ...?group2Archives.remove(group),
    ...group2Archives.values.flattened,
  ];

  ArchiveDownloadedData? adjacent = _findAdjacent(archives, (archive) => archive.gid == gid, next);
  if (adjacent == null) {
    return null;
  }

  return AdjacentGallery(
    title: adjacent.title,
    loadReadPageInfo: () async {
      ArchiveDownloadedData? archive = archiveDownloadService.archives.firstWhereOrNull((archive) => archive.gid == adjacent.gid);
      if (archive == null || archiveDownloadService.archiveDownloadInfos[archive.gid]?.archiveStatus != ArchiveStatus.completed) {
        return null;
      }
      return buildArchiveReadPageInfo(archive, initialIndex: 0);
    },
  );
}

/// Galleries are ordered as they are displayed in download page: sub directories first, then galleries in the directory itself.
AdjacentGallery? findAdjacentLocalGallery(String galleryPath, bool next) {
  List<LocalGallery> galleries = [];
  Set<String> visitedDirectories = {};

  void visit(String directory) {
    if (!visitedDirectories.add(directory)) {
      return;
    }
    for (String subDirectory in localGalleryService.path2SubDir[directory] ?? const <String>[]) {
      visit(subDirectory);
    }
    galleries.addAll(localGalleryService.path2GalleryDir[directory] ?? const <LocalGallery>[]);
  }

  visit(LocalGalleryService.rootPath);

  final int index = galleries.indexWhere((gallery) => gallery.path == galleryPath);
  if (index == -1) {
    return null;
  }

  /// NeeView NextValidBook parity: skip folders without any readable image.
  for (int i = index + (next ? 1 : -1); i >= 0 && i < galleries.length; i += next ? 1 : -1) {
    final LocalGallery candidate = galleries[i];
    if (localGalleryService.getGalleryImages(candidate).isEmpty) {
      continue;
    }
    return AdjacentGallery(
      title: candidate.title,
      loadReadPageInfo: () async {
        ReadPageInfo readPageInfo = await buildLocalGalleryReadPageInfo(candidate, initialIndex: 0);
        return readPageInfo.pageCount == 0 ? null : readPageInfo;
      },
    );
  }
  return null;
}

T? _findAdjacent<T>(List<T> items, bool Function(T) isCurrent, bool next) {
  int index = items.indexWhere(isCurrent);
  if (index == -1) {
    return null;
  }

  int adjacentIndex = next ? index + 1 : index - 1;
  return adjacentIndex < 0 || adjacentIndex >= items.length ? null : items[adjacentIndex];
}
