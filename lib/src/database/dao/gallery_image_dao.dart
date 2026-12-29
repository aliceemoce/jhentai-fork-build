import 'package:drift/drift.dart';

import '../../model/gallery_image.dart';
import '../database.dart';

class GalleryImageDao {
  static Future<List<ImageData>> selectImages() {
    return appDb.select(appDb.image).get();
  }

  /// 按 (gid, serialNo) 顺序分页读取图片记录。
  ///
  /// 全表一次读在本机是二十八万行，单次查询会把界面主线程占满三到五秒，
  /// 窗口出来了却排不出帧。分页后每页只占几十毫秒，页与页之间可以让出
  /// 事件循环。排序固定为 (gid, serialNo)，保证 offset 分页不重不漏。
  static Future<List<ImageData>> selectImagesPage({required int limit, required int offset}) {
    return (appDb.select(appDb.image)
          ..orderBy([
            (tbl) => OrderingTerm(expression: tbl.gid),
            (tbl) => OrderingTerm(expression: tbl.serialNo),
          ])
          ..limit(limit, offset: offset))
        .get();
  }

  static Future<List<ImageData>> selectImagesByGalleryId(int gid) {
    return (appDb.select(appDb.image)
          ..where((tbl) => tbl.gid.equals(gid))
          ..orderBy([(image) => OrderingTerm(expression: image.serialNo)]))
        .get();
  }

  /// Load the image rows of the given galleries in one pass, ordered by
  /// `(gid, serialNo)`. Used at startup to materialise only the galleries that
  /// are still in progress; completed galleries are loaded on demand by
  /// `GalleryDownloadService.ensureGalleryImagesLoaded`.
  static Future<List<ImageData>> selectImagesByGalleryIds(Iterable<int> gids) async {
    final List<int> gidList = gids.toList();
    if (gidList.isEmpty) {
      return const <ImageData>[];
    }

    /// SQLite's variable limit is 999 by default; 500 keeps headroom.
    const int chunkSize = 500;
    final List<ImageData> rows = <ImageData>[];
    for (int start = 0; start < gidList.length; start += chunkSize) {
      final List<int> chunk = gidList.sublist(start, (start + chunkSize).clamp(0, gidList.length));
      rows.addAll(
        await (appDb.select(appDb.image)
              ..where((tbl) => tbl.gid.isIn(chunk))
              ..orderBy([
                (tbl) => OrderingTerm(expression: tbl.gid),
                (tbl) => OrderingTerm(expression: tbl.serialNo),
              ]))
            .get(),
      );
    }
    return rows;
  }

  /// Returns cover images (serialNo == 0) for all galleries, keyed by gid.
  /// Used at startup to populate [GalleryDownloadInfo.coverImage] without
  /// loading every image into memory.
  static Future<Map<int, GalleryImage>> selectCoverImages() async {
    final List<ImageData> rows = await (appDb.select(appDb.image)..where((tbl) => tbl.serialNo.equals(0))).get();
    return {for (final d in rows) d.gid: GalleryImage.fromImageData(d)};
  }

  /// Returns downloaded-image counts per gid, **only for galleries whose own
  /// status is not `downloaded`**. Fully-downloaded galleries are skipped
  /// because [_instantiateFromDB] uses [GalleryDownloadedData.pageCount]
  /// directly for them — counting their image rows would be wasted work.
  /// For a library where most galleries are downloaded, this can cut the
  /// scanned row count by an order of magnitude at startup.
  static Future<Map<int, int>> selectDownloadedCountsByGid() async {
    final Expression<int> countExp = appDb.image.serialNo.count();
    final query = appDb.selectOnly(appDb.image)
      ..join([
        innerJoin(appDb.galleryDownloaded, appDb.galleryDownloaded.gid.equalsExp(appDb.image.gid)),
      ])
      ..addColumns([appDb.image.gid, countExp])
      ..where(
        appDb.image.downloadStatusIndex.equals(4) & appDb.galleryDownloaded.downloadStatusIndex.isNotIn([4]),
      )
      ..groupBy([appDb.image.gid]);
    final List<TypedResult> rows = await query.get();
    return {
      for (final row in rows) row.read(appDb.image.gid)!: row.read(countExp)!,
    };
  }

  /// 找出「画廊状态标为 downloaded(4)，但图片行不完整」的 gid。
  ///
  /// 完整性口径：图片行数必须达到 `page_count`，且全部行的
  /// `downloadStatusIndex` 都是 4(downloaded)。用于启动时纠正历史脏状态，
  /// 防止本地图库把没下完的画廊显示成 100% 完成。
  static Future<Set<int>> selectInconsistentCompletedGalleryGids() async {
    final List<QueryRow> rows = await appDb.customSelect(
      '''
SELECT g.gid AS gid
FROM gallery_downloaded_v2 AS g
WHERE g.download_status_index = 4
  AND (
    (SELECT COUNT(*) FROM image AS i WHERE i.gid = g.gid) < g.page_count
    OR EXISTS (
      SELECT 1 FROM image AS i
      WHERE i.gid = g.gid AND i.downloadStatusIndex <> 4
    )
  )
''',
      readsFrom: {appDb.galleryDownloaded, appDb.image},
    ).get();
    return rows.map((QueryRow row) => row.read<int>('gid')).toSet();
  }

  static Future<int> insertImage(ImageData image) {
    /// Upsert 而不是纯 insert：下载重试/断点续传时同一 (gid, serialNo) 会再次写入，
    /// 纯 insert 直接抛 UNIQUE 约束错误，日志被刷爆、UI 也跟着卡。
    return appDb.into(appDb.image).insertOnConflictUpdate(image);
  }

  /// Batch-insert all images for a gallery in a single transaction. Used by
  /// `restoreTasks` to persist hundreds of image rows without N round-trips.
  static Future<void> batchInsertImages(List<ImageData> images) async {
    if (images.isEmpty) {
      return;
    }
    await appDb.batch((b) => b.insertAll(appDb.image, images, mode: InsertMode.insertOrReplace));
  }

  static Future<int> updateImage(ImageCompanion image) {
    return (appDb.update(appDb.image)..where((tbl) => tbl.gid.equals(image.gid.value) & tbl.serialNo.equals(image.serialNo.value))).write(image);
  }

  /// Batch-update image status for a gallery: all images whose status matches
  /// [from] are updated to [to]. Used by pause/resume to persist per-image
  /// status so a restart doesn't leave stale `downloading` rows on a paused
  /// gallery.
  static Future<int> updateImageStatusByGallery(int gid, int fromStatusIndex, int toStatusIndex) {
    return (appDb.update(appDb.image)..where((tbl) => tbl.gid.equals(gid) & tbl.downloadStatusIndex.equals(fromStatusIndex)))
        .write(ImageCompanion(downloadStatusIndex: Value(toStatusIndex)));
  }

  /// Batch-update image status across multiple galleries: all images whose
  /// status matches [from] AND whose gid is in [gids] are updated to [to].
  /// Used by pauseAll/resumeAll to avoid N per-gallery DB round-trips.
  static Future<int> updateImageStatusByGids(Iterable<int> gids, int fromStatusIndex, int toStatusIndex) {
    final List<int> gidList = gids.toList();
    if (gidList.isEmpty) return Future.value(0);
    return (appDb.update(appDb.image)..where((tbl) => tbl.downloadStatusIndex.equals(fromStatusIndex) & tbl.gid.isIn(gidList)))
        .write(ImageCompanion(downloadStatusIndex: Value(toStatusIndex)));
  }

  static Future<int> resetImageUrl(int gid, int imageIndex) {
    return (appDb.update(appDb.image)..where((tbl) => tbl.gid.equals(gid) & tbl.serialNo.equals(imageIndex))).write(const ImageCompanion(url: Value.absent()));
  }

  static Future<int> deleteImage(int gid, int serialNo) {
    return (appDb.delete(appDb.image)..where((tbl) => tbl.gid.equals(gid) & tbl.serialNo.equals(serialNo))).go();
  }

  static Future<int> deleteImagesWithGid(int gid) {
    return (appDb.delete(appDb.image)..where((tbl) => tbl.gid.equals(gid))).go();
  }
}
