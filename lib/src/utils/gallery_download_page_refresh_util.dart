import 'package:get/get.dart';

import '../extension/get_logic_extension.dart';
import '../pages/download/grid/gallery/gallery_grid_download_page_logic.dart';
import '../pages/download/list/gallery/gallery_list_download_page_logic.dart';

/// 磁盘 prune 后刷新已打开的下载页列表（获焦路径不会重跑 onInit）。
void refreshGalleryDownloadPagesAfterPrune() {
  const String bodyId = 'bodyId';
  if (Get.isRegistered<GalleryListDownloadPageLogic>()) {
    Get.find<GalleryListDownloadPageLogic>().updateSafely([bodyId]);
  }
  if (Get.isRegistered<GalleryGridDownloadPageLogic>()) {
    Get.find<GalleryGridDownloadPageLogic>().updateSafely([bodyId]);
  }
}
