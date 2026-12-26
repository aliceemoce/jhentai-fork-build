import 'package:dio/dio.dart';
import 'package:executor/executor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/pages/download/mixin/gallery/gallery_download_filter_bar.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';

GalleryDownloadedData _makeGallery(int gid, {String group = '默认'}) {
  return GalleryDownloadedData(
    gid: gid,
    token: 'tok$gid',
    title: 'Gallery $gid',
    category: 'Doujinshi',
    pageCount: 10,
    galleryUrl: 'https://exhentai.org/g/$gid/tok$gid/',
    publishTime: '2026-01-01 00:00',
    downloadStatusIndex: DownloadStatus.paused.index,
    insertTime: '2026-01-01 00:00:00',
    downloadOriginalImage: false,
    priority: 4,
    sortOrder: gid,
    groupName: group,
    tags: '',
  );
}

GalleryDownloadInfo _makeInfo(DownloadStatus status, {String group = '默认'}) {
  return GalleryDownloadInfo(
    thumbnailsCountPerPage: 40,
    tasks: <AsyncTask<void>>[],
    cancelToken: CancelToken(),
    downloadProgress: GalleryDownloadProgress(
      curCount: status == DownloadStatus.downloaded ? 10 : 0,
      totalCount: 10,
      downloadStatus: status,
      hasDownloaded: List<bool>.filled(10, status == DownloadStatus.downloaded),
    ),
    imageHrefs: List.filled(10, null),
    images: List.filled(10, null),
    speedComputer: GalleryDownloadSpeedComputer(10, () {}),
    priority: 4,
    sortOrder: 0,
    group: group,
  );
}

void main() {
  test('computeStatusCounts 与 filterGalleries 准确统计并筛选各状态', () {
    final List<GalleryDownloadedData> galleries = <GalleryDownloadedData>[
      _makeGallery(1),
      _makeGallery(2),
      _makeGallery(3),
      _makeGallery(4),
      _makeGallery(5),
      _makeGallery(6),
    ];
    final Map<int, GalleryDownloadInfo> infos = <int, GalleryDownloadInfo>{
      1: _makeInfo(DownloadStatus.downloading),
      2: _makeInfo(DownloadStatus.switching),
      3: _makeInfo(DownloadStatus.paused),
      4: _makeInfo(DownloadStatus.paused),
      5: _makeInfo(DownloadStatus.downloaded),
      6: _makeInfo(DownloadStatus.downloadFailed),
    };

    final GalleryDownloadViewFilterController ctrl = GalleryDownloadViewFilterController(pageSize: 40);
    final GalleryDownloadStatusCounts counts = ctrl.computeStatusCounts(galleries, infos);
    expect(counts.all, 6);
    expect(counts.active, 3);
    expect(counts.paused, 2);
    expect(counts.downloaded, 1);

    ctrl.setStatusFilter(GalleryDownloadStatusFilter.active);
    expect(ctrl.filterGalleries(galleries, infos).map((g) => g.gid), <int>[1, 2, 6]);

    ctrl.setStatusFilter(GalleryDownloadStatusFilter.paused);
    expect(ctrl.filterGalleries(galleries, infos).map((g) => g.gid), <int>[3, 4]);

    ctrl.setStatusFilter(GalleryDownloadStatusFilter.downloaded);
    expect(ctrl.filterGalleries(galleries, infos).map((g) => g.gid), <int>[5]);
  });

  test('slicePage 正确分页、越界回正并独立保存不同视图页码', () {
    final List<GalleryDownloadedData> galleries = List<GalleryDownloadedData>.generate(95, (int i) => _makeGallery(i + 1));
    final GalleryDownloadViewFilterController ctrl = GalleryDownloadViewFilterController(pageSize: 40);

    expect(ctrl.totalPagesFor(galleries.length), 3);

    ctrl.setPageIndex('grid::默认', 1);
    final List<GalleryDownloadedData> gridPage1 = ctrl.slicePage(galleries, pageKey: 'grid::默认');
    expect(gridPage1.length, 40);
    expect(gridPage1.first.gid, 41);
    expect(gridPage1.last.gid, 80);

    expect(ctrl.pageIndexFor('list'), 0);
    ctrl.setPageIndex('grid::默认', 99);
    final List<GalleryDownloadedData> clampedLast = ctrl.slicePage(galleries, pageKey: 'grid::默认');
    expect(ctrl.pageIndexFor('grid::默认'), 2);
    expect(clampedLast.length, 15);
    expect(clampedLast.first.gid, 81);
    expect(clampedLast.last.gid, 95);
  });

  test('ensureGidVisibleInFilterAndPage 自动切换筛选与页码以定位目标画廊', () {
    final List<GalleryDownloadedData> galleries = List<GalleryDownloadedData>.generate(100, (int i) => _makeGallery(i + 1));
    final Map<int, GalleryDownloadInfo> infos = <int, GalleryDownloadInfo>{
      for (final GalleryDownloadedData g in galleries)
        g.gid: _makeInfo(g.gid == 85 ? DownloadStatus.downloading : DownloadStatus.paused),
    };

    final GalleryDownloadViewFilterController ctrl = GalleryDownloadViewFilterController(pageSize: 40);
    ctrl.setStatusFilter(GalleryDownloadStatusFilter.downloaded);

    final bool found = ctrl.ensureGidVisibleInFilterAndPage(
      gid: 85,
      sourceGalleries: galleries,
      infos: infos,
      pageKey: 'grid::默认',
    );
    expect(found, isTrue);
    expect(ctrl.statusFilter, GalleryDownloadStatusFilter.all);
    expect(ctrl.pageIndexFor('grid::默认'), 2);
    final List<GalleryDownloadedData> visible = ctrl.slicePage(ctrl.filterGalleries(galleries, infos), pageKey: 'grid::默认');
    expect(visible.any((g) => g.gid == 85), isTrue);
  });
}
