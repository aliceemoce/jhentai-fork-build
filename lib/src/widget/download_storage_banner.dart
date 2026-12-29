import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/utils/toast_util.dart';

/// 下载根目录不可用（外接盘未连接、设备未就绪）时的常驻提示条。
/// 目的：把真实原因摆到界面上，避免用户把「下载全失败」误判成镜像或网络问题。
class DownloadStorageBanner extends StatelessWidget {
  const DownloadStorageBanner({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final String error = galleryDownloadService.downloadStorageError.value;
      if (error.isEmpty) {
        return const SizedBox.shrink();
      }
      final bool cloudDirect = galleryDownloadService.isCloudDirectDownloadActive;
      final String text = cloudDirect
          ? '本地下载目录不可用：$error；已开启 Google Drive 云端直存，新下载会直接保存到云端'
          : '下载目录不可用：$error';

      final ThemeData theme = Theme.of(context);
      final Color fg = theme.colorScheme.onErrorContainer;

      return Container(
        width: double.infinity,
        color: theme.colorScheme.errorContainer,
        padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16, vertical: compact ? 6 : 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Icon(Icons.sd_card_alert_outlined, size: compact ? 18 : 20, color: fg),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: TextStyle(color: fg, fontSize: compact ? 12 : 13),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: () async {
                final bool ok = await galleryDownloadService.retryDownloadStorage();
                if (ok) {
                  toast('下载目录已恢复，可继续下载');
                }
              },
              style: TextButton.styleFrom(foregroundColor: fg, visualDensity: VisualDensity.compact),
              child: const Text('重新检测'),
            ),
          ],
        ),
      );
    });
  }
}
