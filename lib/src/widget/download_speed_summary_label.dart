import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/bt_download_service.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/utils/speed_computer.dart';

/// Compact AppBar label: active download count + combined speed.
/// Tap jumps to the next task that currently has traffic (wired by parent).
/// Remote control has no UI; this is the only on-screen summary.
/// Rebuilds only via GetBuilder ids from download services (no local Timer).
class DownloadSpeedSummaryLabel extends StatelessWidget {
  final VoidCallback? onTap;

  const DownloadSpeedSummaryLabel({super.key, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      btDownloadService.progressRevision.value;
      return GetBuilder<GalleryDownloadService>(
        id: galleryDownloadService.downloadSpeedSummaryId,
        builder: (_) => GetBuilder<ArchiveDownloadService>(
          id: ArchiveDownloadService.downloadSpeedSummaryId,
          builder: (_) {
            final int active =
                galleryDownloadService.activeDownloadingCount + archiveDownloadService.activeDownloadingCount;
            final int btTotal = btDownloadService.tasks.length;
            final int btActive = btDownloadService.tasks.values
                .where((task) => task.statusText == 'active' || task.statusText == 'waiting')
                .length;
            final int btBps = btDownloadService.totalDownloadSpeed;
            final int totalBps = galleryDownloadService.totalBytesPerSecond +
                archiveDownloadService.totalBytesPerSecond +
                btBps;
            final String btLabel = btTotal == 0
                ? ''
                : ' · BT $btActive/$btTotal${btBps > 0 ? ' ${SpeedComputer.formatBytesPerSecond(btBps)}' : ''}';
            final String text =
                active == 0 && btActive == 0 ? '全停$btLabel' : '活跃 $active$btLabel · ${SpeedComputer.formatBytesPerSecond(totalBps)}';
          final Widget label = Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Center(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).hintColor,
                    ),
              ),
            ),
          );
          if (onTap == null) {
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: label,
            );
          }
          return Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Tooltip(
              message: '跳到正在下载',
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(4),
                child: label,
              ),
            ),
          );
        },
      ),
      );
    });
  }
}
