import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';

import '../model/gallery_image.dart';
import 'eh_image.dart';

class EHThumbnail extends StatelessWidget {
  final GalleryThumbnail thumbnail;
  final double? containerHeight;
  final double? containerWidth;
  final BorderRadius borderRadius;

  /// 缩略图所属画廊 gid。镜像图片代理按目标主机挑选，带上 gid 时优先用
  /// 「给这本画廊页面的那个镜像」的代理，避免缩略图落到拒绝 H@H 域的代理上。
  final int? galleryGid;

  const EHThumbnail({
    Key? key,
    required this.thumbnail,
    this.containerHeight,
    this.containerWidth,
    this.borderRadius = BorderRadius.zero,
    this.galleryGid,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return thumbnail.isLarge ? _buildLargeThumbnail() : _buildSmallThumbnail();
  }

  Widget _buildLargeThumbnail() {
    /// 单图封面按显示尺寸解码：原图常见 1200×1700，解码后约 8MB/张，
    /// 一屏二十几张大图就是 200MB 级别的图像缓存，GC 一跑就掉帧。
    /// 限制到 2MB 后解码像素降到 1/4，滚动明显顺。
    return EHImage(
      galleryImage: GalleryImage(url: thumbnail.thumbUrl),
      containerHeight: containerHeight,
      containerWidth: containerWidth,
      borderRadius: borderRadius,
      galleryGid: galleryGid,
      maxBytes: 2 * 1024 * 1024,
    );
  }

  Widget _buildSmallThumbnail() {
    return EHImage(
      galleryImage: GalleryImage(url: thumbnail.thumbUrl),
      containerHeight: containerHeight,
      containerWidth: containerWidth,
      borderRadius: borderRadius,
      galleryGid: galleryGid,
      completedWidgetBuilder: (ExtendedImageState state) {
        FittedSizes fittedSizes = applyBoxFit(
          BoxFit.contain,
          Size(thumbnail.thumbWidth!, thumbnail.thumbHeight!),
          Size(containerWidth ?? double.infinity, containerHeight ?? double.infinity),
        );

        /// crop image because raw image consists of 10 thumbnails in row
        return ExtendedRawImage(
          image: state.extendedImageInfo?.image,
          fit: BoxFit.fill,
          height: fittedSizes.destination.height,
          width: fittedSizes.destination.width,
          sourceRect: Rect.fromLTRB(
            thumbnail.offSet!,
            0,
            thumbnail.offSet! + thumbnail.thumbWidth!,
            thumbnail.thumbHeight!,
          ),
        );
      },
    );
  }
}
