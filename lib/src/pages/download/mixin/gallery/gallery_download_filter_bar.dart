import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';

enum GalleryDownloadStatusFilter {
  all('全部'),
  active('进行中'),
  paused('已暂停'),
  downloaded('已完成');

  final String label;

  const GalleryDownloadStatusFilter(this.label);
}

class GalleryDownloadStatusCounts {
  final int all;
  final int active;
  final int paused;
  final int downloaded;

  const GalleryDownloadStatusCounts({
    required this.all,
    required this.active,
    required this.paused,
    required this.downloaded,
  });
}

/// Manages status filtering and per-view pagination for large download lists/grids.
class GalleryDownloadViewFilterController {
  static const List<int> pageSizeOptions = <int>[40, 80, 120, 200];
  static const int defaultPageSize = 80;

  GalleryDownloadStatusFilter statusFilter = GalleryDownloadStatusFilter.all;
  int pageSize;
  final Map<String, int> _pageByKey = <String, int>{};

  GalleryDownloadViewFilterController({this.pageSize = defaultPageSize});

  int pageIndexFor(String pageKey) => _pageByKey[pageKey] ?? 0;

  void setPageIndex(String pageKey, int pageIndex) {
    _pageByKey[pageKey] = math.max(0, pageIndex);
  }

  void setStatusFilter(GalleryDownloadStatusFilter filter) {
    if (statusFilter == filter) {
      return;
    }
    statusFilter = filter;
    _pageByKey.clear();
  }

  void setPageSize(int newSize) {
    if (newSize <= 0 || pageSize == newSize) {
      return;
    }
    pageSize = newSize;
    _pageByKey.clear();
  }

  int totalPagesFor(int totalItems) => totalItems <= 0 ? 1 : ((totalItems - 1) ~/ pageSize) + 1;

  bool matchesStatus(DownloadStatus? status, [GalleryDownloadStatusFilter? filter]) {
    final GalleryDownloadStatusFilter target = filter ?? statusFilter;
    switch (target) {
      case GalleryDownloadStatusFilter.all:
        return true;
      case GalleryDownloadStatusFilter.active:
        return status == DownloadStatus.downloading ||
            status == DownloadStatus.switching ||
            status == DownloadStatus.none ||
            status == DownloadStatus.downloadFailed;
      case GalleryDownloadStatusFilter.paused:
        return status == DownloadStatus.paused;
      case GalleryDownloadStatusFilter.downloaded:
        return status == DownloadStatus.downloaded;
    }
  }

  GalleryDownloadStatusCounts computeStatusCounts(
    Iterable<GalleryDownloadedData> galleries,
    Map<int, GalleryDownloadInfo> infos,
  ) {
    int all = 0;
    int active = 0;
    int paused = 0;
    int downloaded = 0;

    for (final GalleryDownloadedData gallery in galleries) {
      all++;
      final DownloadStatus? status = infos[gallery.gid]?.downloadProgress.downloadStatus;
      if (status == DownloadStatus.paused) {
        paused++;
      } else if (status == DownloadStatus.downloaded) {
        downloaded++;
      } else {
        active++;
      }
    }

    return GalleryDownloadStatusCounts(
      all: all,
      active: active,
      paused: paused,
      downloaded: downloaded,
    );
  }

  List<GalleryDownloadedData> filterGalleries(
    Iterable<GalleryDownloadedData> galleries,
    Map<int, GalleryDownloadInfo> infos,
  ) {
    if (statusFilter == GalleryDownloadStatusFilter.all) {
      return galleries is List<GalleryDownloadedData> ? galleries : galleries.toList(growable: false);
    }
    return galleries
        .where((GalleryDownloadedData g) => matchesStatus(infos[g.gid]?.downloadProgress.downloadStatus))
        .toList(growable: false);
  }

  List<GalleryDownloadedData> slicePage(
    List<GalleryDownloadedData> filtered, {
    required String pageKey,
  }) {
    final int totalPages = totalPagesFor(filtered.length);
    final int safePage = pageIndexFor(pageKey).clamp(0, totalPages - 1);
    _pageByKey[pageKey] = safePage;
    if (filtered.isEmpty) {
      return const <GalleryDownloadedData>[];
    }
    final int start = safePage * pageSize;
    final int end = math.min(start + pageSize, filtered.length);
    return filtered.sublist(start, end);
  }

  bool ensureGidVisibleInFilterAndPage({
    required int gid,
    required List<GalleryDownloadedData> sourceGalleries,
    required Map<int, GalleryDownloadInfo> infos,
    required String pageKey,
  }) {
    final DownloadStatus? status = infos[gid]?.downloadProgress.downloadStatus;
    if (status == null) {
      return false;
    }

    if (!matchesStatus(status)) {
      statusFilter = GalleryDownloadStatusFilter.all;
      _pageByKey.clear();
    }

    final List<GalleryDownloadedData> filtered = filterGalleries(sourceGalleries, infos);
    final int index = filtered.indexWhere((GalleryDownloadedData g) => g.gid == gid);
    if (index < 0) {
      return false;
    }

    _pageByKey[pageKey] = index ~/ pageSize;
    return true;
  }
}

class GalleryDownloadFilterBar extends StatelessWidget {
  final GalleryDownloadViewFilterController controller;
  final GalleryDownloadStatusCounts counts;
  final int filteredCount;
  final String pageKey;
  final VoidCallback onChanged;
  final Widget? leading;

  const GalleryDownloadFilterBar({
    super.key,
    required this.controller,
    required this.counts,
    required this.filteredCount,
    required this.pageKey,
    required this.onChanged,
    this.leading,
  });

  int _countForFilter(GalleryDownloadStatusFilter filter) {
    switch (filter) {
      case GalleryDownloadStatusFilter.all:
        return counts.all;
      case GalleryDownloadStatusFilter.active:
        return counts.active;
      case GalleryDownloadStatusFilter.paused:
        return counts.paused;
      case GalleryDownloadStatusFilter.downloaded:
        return counts.downloaded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final int totalPages = controller.totalPagesFor(filteredCount);
    final int currentPage = controller.pageIndexFor(pageKey).clamp(0, totalPages - 1);
    final int startIndex = filteredCount == 0 ? 0 : currentPage * controller.pageSize + 1;
    final int endIndex = filteredCount == 0 ? 0 : math.min((currentPage + 1) * controller.pageSize, filteredCount);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLowest,
        border: Border(
          bottom: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
        ),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: <Widget>[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              if (leading != null) leading!,
              for (final GalleryDownloadStatusFilter filter in GalleryDownloadStatusFilter.values)
                ChoiceChip(
                  label: Text('${filter.label} (${_countForFilter(filter)})'),
                  selected: controller.statusFilter == filter,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onSelected: (bool selected) {
                    if (!selected || controller.statusFilter == filter) {
                      return;
                    }
                    controller.setStatusFilter(filter);
                    onChanged();
                  },
                ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                filteredCount == 0 ? '0 项' : '$startIndex-$endIndex / $filteredCount',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(width: 8),
              PopupMenuButton<int>(
                tooltip: '每页数量',
                initialValue: controller.pageSize,
                onSelected: (int size) {
                  controller.setPageSize(size);
                  onChanged();
                },
                itemBuilder: (BuildContext context) => GalleryDownloadViewFilterController.pageSizeOptions
                    .map(
                      (int size) => PopupMenuItem<int>(
                        value: size,
                        child: Text('每页 $size 项'),
                      ),
                    )
                    .toList(growable: false),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text('${controller.pageSize}/页', style: theme.textTheme.bodySmall),
                      const Icon(Icons.arrow_drop_down, size: 16),
                    ],
                  ),
                ),
              ),
              if (totalPages > 1) ...<Widget>[
                IconButton(
                  icon: const Icon(Icons.first_page, size: 18),
                  tooltip: '第一页',
                  visualDensity: VisualDensity.compact,
                  onPressed: currentPage > 0
                      ? () {
                          controller.setPageIndex(pageKey, 0);
                          onChanged();
                        }
                      : null,
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_left, size: 18),
                  tooltip: '上一页',
                  visualDensity: VisualDensity.compact,
                  onPressed: currentPage > 0
                      ? () {
                          controller.setPageIndex(pageKey, currentPage - 1);
                          onChanged();
                        }
                      : null,
                ),
                Text('第 ${currentPage + 1} / $totalPages 页', style: theme.textTheme.bodySmall),
                IconButton(
                  icon: const Icon(Icons.chevron_right, size: 18),
                  tooltip: '下一页',
                  visualDensity: VisualDensity.compact,
                  onPressed: currentPage < totalPages - 1
                      ? () {
                          controller.setPageIndex(pageKey, currentPage + 1);
                          onChanged();
                        }
                      : null,
                ),
                IconButton(
                  icon: const Icon(Icons.last_page, size: 18),
                  tooltip: '最后一页',
                  visualDensity: VisualDensity.compact,
                  onPressed: currentPage < totalPages - 1
                      ? () {
                          controller.setPageIndex(pageKey, totalPages - 1);
                          onChanged();
                        }
                      : null,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
