import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_metadata.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/single_parody_filter_util.dart';

/// 镜像接管列表页后 HTML 里没有标签（镜像不提供 Extended 排版），
/// 客户端仍需要 parody / language / uploader 等标签做过滤。
/// 这里对缺少标签的画廊走一次 gdata 批量补齐，保证过滤规则与原站行为一致。
///
/// 只补当前这页（最多 [maxGalleries] 条），gdata 失败时保持原样——
/// 宁可让这批画廊少一层过滤，也不要让整页列表变空。
Future<int> backfillMissingGalleryTags(
  List<Gallery> galleries, {
  int maxGalleries = 50,
  int batchSize = 25,
}) async {
  final List<Gallery> targets = galleries
      .where((Gallery gallery) => gallery.tags.isEmpty && gallery.galleryUrl.gid > 0)
      .take(maxGalleries)
      .toList();
  if (targets.isEmpty) {
    return 0;
  }

  int filled = 0;
  for (int start = 0; start < targets.length; start += batchSize) {
    final List<Gallery> chunk = targets.skip(start).take(batchSize).toList();
    try {
      final List<GalleryMetadata> metadatas = await ehRequest.requestGalleryMetadatas<List<GalleryMetadata>>(
        list: chunk.map((Gallery gallery) => (gid: gallery.galleryUrl.gid, token: gallery.galleryUrl.token)).toList(),
        parser: EHSpiderParser.galleryMetadataJson2GalleryMetadatas,
      );
      for (final GalleryMetadata metadata in metadatas) {
        final Gallery? target = chunk.firstWhereOrNull(
          (Gallery gallery) => gallery.galleryUrl.gid == metadata.galleryUrl.gid,
        );
        if (target != null && metadata.tags.isNotEmpty) {
          target.tags = metadata.tags;
          filled++;
        }
      }
    } catch (e) {
      log.warning('backfillMissingGalleryTags failed, size=${chunk.length}', e, false);
      break;
    }
  }

  if (filled > 0) {
    log.info('backfillMissingGalleryTags filled=$filled of ${targets.length}');
  }
  return filled;
}

/// 镜像浏览模式：gdata（原站 `api.php`）在镜像模式禁止访问且会漏回原站吃 IP ban，
/// 镜像缩略图列表页又既没有标签也没有上传者；两者只能从镜像详情页一次补齐
/// （标签在 `#taglist`，上传者在 `#gdn > a`），供本地屏蔽规则（tag / uploader）
/// 与「仅单原作」判定使用。
///
/// 单本详情页失败重试一次后放弃，保持空标签 —— 调用方必须放行取不到标签的画廊。
Future<int> backfillMissingGalleryTagsByDetailPages(
  List<Gallery> galleries, {
  int concurrency = 8,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final List<Gallery> targets = galleries
      .where((Gallery gallery) => gallery.galleryUrl.gid > 0 && (gallery.tags.isEmpty || gallery.uploader == null))
      .toList();
  if (targets.isEmpty) {
    return 0;
  }

  int filled = 0;
  int fetched = 0;
  int failed = 0;
  int cursor = 0;

  Future<void> worker() async {
    while (true) {
      final int index = cursor++;
      if (index >= targets.length) {
        return;
      }
      final Gallery gallery = targets[index];

      /// 命中会话缓存（同一本之前已由详情页/gdata 判定过）直接复用，不再重复抓详情页。
      if (gallery.tags.isEmpty) {
        final LinkedHashMap<String, List<GalleryTag>>? cachedTags = singleParodyCachedTags(gallery.galleryUrl.gid);
        if (cachedTags != null) {
          gallery.tags = cachedTags;
          filled++;
          continue;
        }
      }

      ({LinkedHashMap<String, List<GalleryTag>> tags, String? uploader})? parsed;
      Object? lastError;
      for (int attempt = 0; attempt < 2; attempt++) {
        try {
          parsed = await ehRequest.requestDetailPage<({LinkedHashMap<String, List<GalleryTag>> tags, String? uploader})>(
            galleryUrl: gallery.galleryUrl.url,
            parser: EHSpiderParser.detailPage2TagsAndUploader,
          ).timeout(timeout);
          lastError = null;
          break;
        } catch (e) {
          lastError = e;
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
          }
        }
      }

      if (parsed == null) {
        failed++;
        log.warning('backfillGalleryTagsByDetailPages detail failed, gid=${gallery.galleryUrl.gid}', lastError);
        continue;
      }

      fetched++;
      if (parsed.tags.isNotEmpty) {
        gallery.tags = LinkedHashMap<String, List<GalleryTag>>.of(parsed.tags);
        recordSingleParodyTags(gallery.galleryUrl.gid, parsed.tags);
        filled++;
      }
      if (gallery.uploader == null && (parsed.uploader?.isNotEmpty ?? false)) {
        gallery.uploader = parsed.uploader;
      }
    }
  }

  final int workers = concurrency.clamp(1, targets.length);
  await Future.wait(List<Future<void>>.generate(workers, (_) => worker()));
  log.info('backfillGalleryTagsByDetailPages targets=${targets.length} filled=$filled fetched=$fetched failed=$failed');
  return filled;
}
