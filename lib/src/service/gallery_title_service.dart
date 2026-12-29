import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_metadata.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart' as path;

GalleryTitleService galleryTitleService = GalleryTitleService();

/// Keeps both the Japanese and the English title of every gallery the app has
/// seen, so the UI can default to Japanese while still being able to switch.
///
/// E-Hentai list pages only carry one display title (English on the mirror),
/// while `title_jpn` lives in the detail page and in the batched `gdata`
/// metadata API. Titles learned from either source are cached to
/// `<visible dir>/gallery_titles.json` and survive restarts.
class GalleryTitleService extends GetxController with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String fileName = 'gallery_titles.json';
  static const String coverFileName = 'gallery_covers.json';

  /// Bumped whenever a title is learned or the preference flips; title widgets
  /// wrap their text in `Obx` and read this to rebuild.
  final RxInt revision = 0.obs;

  /// Reads [revision] so an enclosing [Obx] subscribes to it even when the
  /// builder takes a branch that touches no other observable. Without this the
  /// Obx throws "improper use of the GetX" for cards that already have a local
  /// cover, and the whole card renders as an empty grey box.
  int observeRevision() => revision.value;

  final Map<int, String> _japaneseTitles = <int, String>{};
  final Map<int, String> _englishTitles = <int, String>{};
  final Map<int, String> _coverUrls = <int, String>{};

  final Set<int> _requestedGids = <int>{};
  final List<({int gid, String token})> _backfillQueue = <({int gid, String token})>[];
  bool _backfillRunning = false;
  DateTime? _backfillCooldownUntil;

  io.File? _file;
  io.File? _coverFile;
  Timer? _flushTimer;
  bool _dirty = false;
  bool _coverDirty = false;
  bool _loaded = false;

  bool get preferJapanese => preferenceSetting.preferJapaneseTitle.isTrue;

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService, log];

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);

    try {
      _file = io.File(path.join(pathService.getVisibleDir().path, fileName));
      _coverFile = io.File(path.join(pathService.getVisibleDir().path, coverFileName));
      unawaited(_loadFromDisk());
    } catch (e) {
      log.warning('GalleryTitleService init failed', e, false);
    }
  }

  @override
  Future<void> doAfterBeanReady() async {}

  bool get loaded => _loaded;

  Future<void> _loadFromDisk() async {
    final io.File? file = _file;
    final io.File? coverFile = _coverFile;

    if (file != null && await file.exists()) {
      try {
        final String content = await file.readAsString();
        if (content.isNotEmpty) {
          final Map<String, dynamic> raw = jsonDecode(content) as Map<String, dynamic>;
          raw.forEach((String key, dynamic value) {
            final int? gid = int.tryParse(key);
            if (gid != null && value is String && value.isNotEmpty) {
              _japaneseTitles[gid] = value;
            }
          });
          log.info('GalleryTitleService loaded ${_japaneseTitles.length} Japanese titles');
        }
      } catch (e) {
        log.warning('GalleryTitleService load failed', e, false);
      }
    }

    if (coverFile != null && await coverFile.exists()) {
      try {
        final String content = await coverFile.readAsString();
        if (content.isNotEmpty) {
          final Map<String, dynamic> raw = jsonDecode(content) as Map<String, dynamic>;
          raw.forEach((String key, dynamic value) {
            final int? gid = int.tryParse(key);
            if (gid != null && value is String && value.isNotEmpty) {
              _coverUrls[gid] = value;
            }
          });
          log.info('GalleryTitleService loaded ${_coverUrls.length} remote covers');
        }
      } catch (e) {
        log.warning('GalleryTitleService cover load failed', e, false);
      }
    }

    _loaded = true;
    revision.value++;
  }

  /// Title to render for [gid]; [fallback] is what the caller already has.
  String display(int gid, String fallback) {
    final String? japanese = _japaneseTitles[gid];
    if (preferJapanese) {
      return japanese ?? _englishTitles[gid] ?? fallback;
    }
    return _englishTitles[gid] ?? fallback;
  }

  String? japaneseOf(int gid) => _japaneseTitles[gid];

  String? englishOf(int gid) => _englishTitles[gid];

  /// The title in the language that is *not* currently displayed, used by the
  /// details page as the subtitle (so both versions are always available).
  String? secondaryOf(int gid, {String? fallbackEnglish}) {
    final String? japanese = _japaneseTitles[gid];
    final String? english = _englishTitles[gid] ?? fallbackEnglish;
    if (preferJapanese) {
      return english;
    }
    return japanese;
  }

  void remember({required int gid, String? japanese, String? english}) {
    if (gid <= 0) {
      return;
    }
    bool changed = false;
    if (japanese != null && japanese.trim().isNotEmpty && _japaneseTitles[gid] != japanese) {
      _japaneseTitles[gid] = japanese;
      changed = true;
    }
    if (english != null && english.trim().isNotEmpty && _englishTitles[gid] != english) {
      _englishTitles[gid] = english;
      changed = true;
    }
    if (!changed) {
      return;
    }
    revision.value++;
    _scheduleFlush();
  }

  void rememberFromDetail(GalleryDetail detail) {
    remember(
      gid: detail.galleryUrl.gid,
      japanese: detail.japaneseTitle,
      english: detail.rawTitle,
    );
    rememberCover(detail.galleryUrl.gid, detail.cover.url);
  }

  void rememberFromMetadata(GalleryMetadata metadata) {
    remember(
      gid: metadata.galleryUrl.gid,
      japanese: metadata.japaneseTitle,
      english: metadata.title,
    );
  }

  /// Remote cover url learned from the `gdata` metadata API. Used by the
  /// download page for galleries that never downloaded page 0, so every card
  /// still has a cover instead of a grey placeholder.
  String? coverOf(int gid) => _coverUrls[gid];

  /// A network-backed [GalleryImage] for [gid]'s cover when the gallery has no
  /// local image row (never downloaded page 0). Null until `gdata` answered.
  GalleryImage? remoteCoverFor(int gid) {
    final String? url = _coverUrls[gid];
    if (url == null || url.isEmpty) {
      return null;
    }
    return GalleryImage(url: url);
  }

  void rememberCover(int gid, String? url) {
    if (gid <= 0 || url == null || url.trim().isEmpty) {
      return;
    }
    if (_coverUrls[gid] == url) {
      return;
    }
    _coverUrls[gid] = url;
    _coverDirty = true;
    revision.value++;
    _scheduleFlush();
  }

  /// Queue a batched `gdata` lookup for list pages whose titles are still
  /// unknown. Runs in the background after the list has been painted; results
  /// arrive through [revision] and the cards flip to Japanese in place.
  void requestBackfill(List<Gallery> galleries) {
    if (!preferJapanese || galleries.isEmpty) {
      return;
    }
    requestBackfillForGids(
      galleries.map((gallery) => (gid: gallery.galleryUrl.gid, token: gallery.galleryUrl.token)),
    );
  }

  /// 镜像浏览模式下不走 `gdata`（那是原站接口，会拉起代理池换节点、消耗 E 站出口 IP
  /// 并刷 ban 日志），改用**镜像详情页**补：镜像页本身就带日文标题和封面 URL，
  /// 请求由 `ehRequest` 的镜像路由自动改写到镜像域。
  void requestBackfillForGids(Iterable<({int gid, String token})> gids) {
    final DateTime? cooldown = _backfillCooldownUntil;
    if (cooldown != null && DateTime.now().isBefore(cooldown)) {
      return;
    }

    bool added = false;
    for (({int gid, String token}) entry in gids) {
      final int gid = entry.gid;
      if (gid <= 0 || entry.token.isEmpty) {
        continue;
      }
      if (_japaneseTitles.containsKey(gid) && _coverUrls.containsKey(gid)) {
        continue;
      }
      if (_requestedGids.contains(gid)) {
        continue;
      }
      _requestedGids.add(gid);
      _backfillQueue.add(entry);
      added = true;
    }

    /// A fast scroller can queue more pages than we can reasonably fetch;
    /// keep the newest 100 (4 batches of 25).
    if (_backfillQueue.length > 100) {
      final List<({int gid, String token})> dropped =
          _backfillQueue.sublist(0, _backfillQueue.length - 100);
      _backfillQueue.removeRange(0, _backfillQueue.length - 100);
      for (({int gid, String token}) entry in dropped) {
        _requestedGids.remove(entry.gid);
      }
    }

    if (added) {
      unawaited(_pumpBackfill());
    }
  }

  Future<void> _pumpBackfill() async {
    if (_backfillRunning) {
      return;
    }
    _backfillRunning = true;
    try {
      while (_backfillQueue.isNotEmpty) {
        final List<({int gid, String token})> batch = _backfillQueue.take(25).toList();
        _backfillQueue.removeRange(0, batch.length);

        /// 镜像模式下不再回填详情标题：列表页本身已带标题，而这一步会对镜像
        /// 连发 25 个详情页请求，既容易把镜像打到 5xx（502/521），又和下载 worker
        /// 抢同一条镜像连接池，直接把下载吞吐压下去。镜像模式只认列表页数据。
        if (mirrorDownloadSetting.enableMirrorBrowse.isTrue) {
          for (({int gid, String token}) entry in batch) {
            _requestedGids.remove(entry.gid);
          }
          break;
        }

        try {
          final List<GalleryMetadata> metadatas = await ehRequest.requestGalleryMetadatas<List<GalleryMetadata>>(
            list: batch.map((entry) => (gid: entry.gid, token: entry.token)).toList(),
            parser: EHSpiderParser.galleryMetadataJson2GalleryMetadatas,
          );
          for (GalleryMetadata metadata in metadatas) {
            rememberFromMetadata(metadata);
            rememberCover(metadata.galleryUrl.gid, metadata.cover.url);
          }
          _backfillCooldownUntil = null;
          final Set<int> returned = metadatas.map((m) => m.galleryUrl.gid).toSet();
          for (({int gid, String token}) entry in batch) {
            if (!returned.contains(entry.gid)) {
              _requestedGids.remove(entry.gid);
            }
          }
        } catch (e) {
          log.warning('GalleryTitleService backfill failed, size=${batch.length}', e, false);
          for (({int gid, String token}) entry in batch) {
            _requestedGids.remove(entry.gid);
          }
          /// Back off instead of hammering a banned/blocked API.
          _backfillCooldownUntil = DateTime.now().add(const Duration(seconds: 90));
          break;
        }

        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    } finally {
      _backfillRunning = false;
    }
  }

  /// 用镜像详情页补日文标题 + 封面 URL。返回 false 表示整批失败（镜像不可用），
  /// 交给调用方退避，避免对挂掉的镜像反复请求。
  Future<bool> _backfillBatchViaMirrorDetail(List<({int gid, String token})> batch) async {
    bool anySuccess = false;
    for (({int gid, String token}) entry in batch) {
      try {
        final ({GalleryDetail galleryDetails, String apikey}) info =
            await ehRequest.requestDetailPage<({GalleryDetail galleryDetails, String apikey})>(
          galleryUrl: 'https://exhentai.org/g/${entry.gid}/${entry.token}/',
          parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
        );
        rememberFromDetail(info.galleryDetails);
        anySuccess = true;
      } catch (e) {
        log.warning('GalleryTitleService mirror detail backfill failed gid=${entry.gid}', e, false);
        _requestedGids.remove(entry.gid);
      }
    }
    return anySuccess;
  }

  void _scheduleFlush() {
    _dirty = true;
    _flushTimer?.cancel();
    _flushTimer = Timer(const Duration(seconds: 2), () {
      unawaited(flush());
    });
  }

  Future<void> flush() async {
    if (_dirty) {
      await _flushTo(_file, () => {
            for (MapEntry<int, String> entry in _japaneseTitles.entries) '${entry.key}': entry.value,
          }, () => _dirty = false, onError: () => _dirty = true, label: 'GalleryTitleService flush failed');
    }
    if (_coverDirty) {
      await _flushTo(_coverFile, () => {
            for (MapEntry<int, String> entry in _coverUrls.entries) '${entry.key}': entry.value,
          }, () => _coverDirty = false, onError: () => _coverDirty = true, label: 'GalleryTitleService cover flush failed');
    }
  }

  Future<void> _flushTo(
    io.File? file,
    Map<String, String> Function() payload,
    void Function() clearDirty, {
    required void Function() onError,
    required String label,
  }) async {
    if (file == null) {
      return;
    }
    try {
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      await file.writeAsString(jsonEncode(payload()), flush: true);
      clearDirty();
    } catch (e) {
      onError();
      log.warning(label, e, false);
    }
  }

  /// Forgets everything (used by the "clear cache" debug action).
  Future<void> clear() async {
    _japaneseTitles.clear();
    _englishTitles.clear();
    _coverUrls.clear();
    _requestedGids.clear();
    _backfillQueue.clear();
    revision.value++;
    _dirty = true;
    _coverDirty = true;
    await flush();
  }
}

/// Convenience for callers that only have a gid and a fallback string.
extension GalleryTitleServiceX on GalleryTitleService {
  String titleOrFallback(int gid, String fallback) => display(gid, fallback);
}