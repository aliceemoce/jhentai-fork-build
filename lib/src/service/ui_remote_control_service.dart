import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/daily_auto_download_profile.dart';
import 'package:jhentai/src/model/gallery_engagement_stats.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/model/tag_set.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/details/details_page_logic.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/download/grid/archive/archive_grid_download_page_logic.dart';
import 'package:jhentai/src/pages/download/grid/gallery/gallery_grid_download_page_logic.dart';
import 'package:jhentai/src/pages/download/list/archive/archive_list_download_page_logic.dart';
import 'package:jhentai/src/pages/download/list/gallery/gallery_list_download_page_logic.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/pages/layout/desktop/desktop_layout_page_logic.dart';
import 'package:jhentai/src/pages/setting/eh/tagsets/tag_sets_page.dart';
import 'package:jhentai/src/pages/setting/eh/tagsets/tag_sets_page_logic.dart';
import 'package:jhentai/src/pages/setting/download/daily_auto_download/daily_auto_download_page.dart';
import 'package:jhentai/src/pages/setting/download/setting_download_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop/desktop_search_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop_thumbnail/desktop_thumbnail_search_page_logic.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_state_mixin.dart';
import 'package:jhentai/src/pages/popular/popular_page_logic.dart';
import 'package:jhentai/src/pages/stats_search/stats_search_page_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/blocked_gallery_guard.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/service/daily_auto_download_service.dart';
import 'package:jhentai/src/service/deleted_download_record_service.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/gallery_stats_rank_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/my_tags_block_sync.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/session_lifecycle_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/recent_auto_download_cleanup_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/ui_remote_action.dart';
import 'package:jhentai/src/network/eh_request_meter.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/daily_auto_download_setting.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/gallery_cover_attach_util.dart';
import 'package:jhentai/src/utils/screen_size_util.dart';
import 'package:jhentai/src/utils/download_favorite_sync.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/keyword_auto_download_util.dart';
import 'package:jhentai/src/utils/language_search_guard.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/search_util.dart';
import 'package:jhentai/src/utils/shared_search_filter_util.dart';
import 'package:jhentai/src/utils/speed_computer.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:jhentai/src/widget/eh_tag_edit_dialog.dart';
import 'package:jhentai/src/database/database.dart';

List<String> _hiddenTagExpressionsSnapshot() {
  final List<String> hidden = <String>[];
  myTagsSetting.onlineTags.forEach((int tagSetNo, tagSetInfo) {
    if (!tagSetInfo.enable) {
      return;
    }
    for (final WatchedTag tag in tagSetInfo.tags) {
      if (!tag.hidden) {
        continue;
      }
      hidden.add('${tag.tagData.namespace}:${tag.tagData.key}');
    }
  });
  hidden.sort();
  return hidden;
}

List<String> _watchedTagExpressionsSnapshot() {
  final List<String> watched = <String>[];
  myTagsSetting.onlineTags.forEach((int tagSetNo, tagSetInfo) {
    if (!tagSetInfo.enable) {
      return;
    }
    for (final WatchedTag tag in tagSetInfo.tags) {
      if (!tag.watched) {
        continue;
      }
      watched.add('${tag.tagData.namespace}:${tag.tagData.key}');
    }
  });
  watched.sort();
  return watched;
}

Map<String, dynamic> _tagSetsSnapshotMap() {
  if (!Get.isRegistered<TagSetsLogic>()) {
    return <String, dynamic>{
      'ok': false,
      'error': 'tag_sets_logic_not_registered',
      'loadingState': 'LoadingState.idle',
      'tagsCount': 0,
      'watchedOnPage': 0,
      'coloredWatchedOnPage': 0,
    };
  }
  final TagSetsLogic logic = Get.find<TagSetsLogic>();
  final state = logic.state;
  final Color defaultWatched = UIConfig.ehWatchedTagDefaultBackGroundColor;
  final Color? setColor = state.currentTagSetBackgroundColor;
  int watchedOnPage = 0;
  int coloredWatched = 0;
  int hiddenOnPage = 0;
  for (final WatchedTag tag in state.tags) {
    if (tag.watched) {
      watchedOnPage++;
      Color effective = tag.backgroundColor ?? setColor ?? defaultWatched;
      if (effective.alpha == 0) {
        effective = defaultWatched;
      }
      if (effective.alpha > 0) {
        coloredWatched++;
      }
    } else if (tag.hidden) {
      hiddenOnPage++;
    }
  }
  return <String, dynamic>{
    'ok': true,
    'loadingState': state.loadingState.toString(),
    'tagsCount': state.tags.length,
    'watchedOnPage': watchedOnPage,
    'coloredWatchedOnPage': coloredWatched,
    'hiddenOnPage': hiddenOnPage,
    'tagSetNo': state.currentTagSetNo,
    'tagSetBackgroundColor': state.currentTagSetBackgroundColor?.value,
    'rightRoute': rightRouting.current,
  };
}

/// Local-only HTTP remote for desktop UI automation (no CDP / no Flutter Debug).
/// Bind: 127.0.0.1:17891
///
/// Preferred:
/// GET  /actions
/// POST /actions/invoke   body: {"name":"gallery.download","args":{"index":0}}
///
/// Legacy paths remain and share the same registered handlers.
class UiRemoteControlService extends GetxService {
  /// Preferred port. Windows Hyper-V often reserves 17857–17956 (errno 10013 on 17891).
  static const int port = 18891;
  static const List<int> _bindPortCandidates = <int>[18891, 27891, 37891, 19891];

  HttpServer? _server;
  int? boundPort;
  final UiRemoteActionRegistry registry = UiRemoteActionRegistry();
  bool _actionsRegistered = false;

  Future<UiRemoteControlService> init() async {
    if (!GetPlatform.isDesktop) {
      return this;
    }
    _ensureActionsRegistered();
    Object? lastError;
    StackTrace? lastStack;
    for (final int candidate in _bindPortCandidates) {
      try {
        _server = await HttpServer.bind(InternetAddress.loopbackIPv4, candidate,
            shared: true);
        boundPort = candidate;
        _server!.listen(_onRequest);
        log.info(
            'UiRemoteControlService listening on http://127.0.0.1:$candidate actions=${registry.count}');
        lastError = null;
        break;
      } catch (e, s) {
        lastError = e;
        lastStack = s;
        log.warning('UiRemoteControlService bind failed on $candidate: $e');
      }
    }
    if (_server == null && lastError != null) {
      log.error('UiRemoteControlService bind failed all candidates', lastError, lastStack);
    }
    return this;
  }

  @override
  void onClose() {
    _server?.close(force: true);
    super.onClose();
  }

  Future<void> _onRequest(HttpRequest request) async {
    request.response.headers.set('Access-Control-Allow-Origin', '*');
    request.response.headers.contentType = ContentType.json;

    try {
      if (request.method == 'OPTIONS') {
        request.response.statusCode = 204;
        await request.response.close();
        return;
      }

      final path = request.uri.path;
      _ensureActionsRegistered();

      if (request.method == 'GET' && path == '/health') {
        await _writeJson(request, {
          'ok': true,
          'port': port,
          'actionsCount': registry.count,
          'actionsPath': '/actions',
          'invokePath': '/actions/invoke',
        });
        return;
      }

      if (request.method == 'GET' && path == '/actions') {
        await _writeJson(request,
            {'ok': true, 'count': registry.count, 'actions': registry.list()});
        return;
      }

      if (request.method == 'POST' && path == '/actions/invoke') {
        final body = await _readJson(request);
        final name = body['name']?.toString();
        if (name == null || name.isEmpty) {
          await _writeJson(request, {'ok': false, 'error': 'need_name'},
              status: 400);
          return;
        }
        final rawArgs = body['args'];
        final Map<String, dynamic> args;
        if (rawArgs is Map<String, dynamic>) {
          args = rawArgs;
        } else if (rawArgs is Map) {
          args = rawArgs.map((k, v) => MapEntry(k.toString(), v));
        } else {
          args = <String, dynamic>{};
          for (final e in body.entries) {
            if (e.key != 'name') {
              args[e.key] = e.value;
            }
          }
        }
        final reply = await _runWithFramePump(() => registry.invoke(name, args));
        await _writeJson(request, reply.body, status: reply.status);
        return;
      }

      // Legacy path → same registered handler
      final legacy = registry.byHttp(request.method, path);
      if (legacy != null) {
        final Map<String, dynamic> args;
        if (request.method == 'GET') {
          args = <String, dynamic>{
            for (final e in request.uri.queryParameters.entries) e.key: e.value
          };
        } else {
          args = await _readJson(request);
        }
        final reply = await _runWithFramePump(() => legacy.run(args));
        await _writeJson(request, reply.body, status: reply.status);
        return;
      }

      await _writeJson(
          request, {'ok': false, 'error': 'not_found', 'path': path},
          status: 404);
    } catch (e, s) {
      log.error('UiRemoteControlService request failed', e, s);
      try {
        await _writeJson(request, {'ok': false, 'error': e.toString()},
            status: 500);
      } catch (_) {}
    }
  }

  /// Most actions await [SchedulerBinding.addPostFrameCallback] to touch the UI.
  /// An idle window schedules no frames, so those awaits would hang forever and
  /// the request would never answer. Keep pumping frames for the action duration.
  Future<UiRemoteReply> _runWithFramePump(
      Future<UiRemoteReply> Function() run) async {
    SchedulerBinding.instance.scheduleFrame();
    final Timer pump = Timer.periodic(const Duration(milliseconds: 16), (_) {
      SchedulerBinding.instance.scheduleFrame();
    });
    try {
      return await run();
    } finally {
      pump.cancel();
    }
  }

  void _ensureActionsRegistered() {
    if (_actionsRegistered) {
      return;
    }
    _actionsRegistered = true;
    registry.clear();
    _registerBuiltinActions();
  }

  void _registerBuiltinActions() {
    registry.register(UiRemoteAction(
      name: 'download.speed_summary',
      description: 'Active download counts and measured total B/s',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/download/speed_summary',
      run: (_) async {
        final int activeGallery = galleryDownloadService.activeDownloadingCount;
        final int activeArchive = archiveDownloadService.activeDownloadingCount;
        final int totalBps = galleryDownloadService.totalBytesPerSecond +
            archiveDownloadService.totalBytesPerSecond;
        return UiRemoteReply({
          'ok': true,
          'activeGalleryCount': activeGallery,
          'activeArchiveCount': activeArchive,
          'totalBytesPerSecond': totalBps,
          'totalSpeed': SpeedComputer.formatBytesPerSecond(totalBps),
          'allIdle': activeGallery + activeArchive == 0,
          'galleryGidsWithTraffic': galleryDownloadService.gidsWithTraffic,
          'archiveGidsWithTraffic': archiveDownloadService.gidsWithTraffic,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'network.request_summary',
      description:
          'Outbound EH/EX request counters by category (list/gdata/image/…)',
      params: const {'reset': 'bool, clear counters after snapshot'},
      httpMethod: 'GET',
      httpPath: '/network/request_summary',
      run: (body) async {
        final reset =
            body['reset'] == true || body['reset']?.toString() == 'true';
        final meter = EHRequestMeter.instance.snapshot(resetAfter: reset);
        final int activeGallery = galleryDownloadService.activeDownloadingCount;
        final int activeArchive = archiveDownloadService.activeDownloadingCount;
        return UiRemoteReply({
          ...meter,
          'preference': {
            'statsListConcurrency':
                preferenceSetting.statsListConcurrency.value,
            'statsDetailConcurrency':
                preferenceSetting.statsDetailConcurrency.value,
            'includeWeakTagSearch':
                preferenceSetting.includeWeakTagSearch.value,
            'onlySingleParody': preferenceSetting.onlySingleParody.value,
            'preloadGalleryCover': preferenceSetting.preloadGalleryCover.value,
            'downloadTaskConcurrency':
                downloadSetting.downloadTaskConcurrency.value,
            'downloadMaximum': downloadSetting.maximum.value,
            'downloadPeriodMs': downloadSetting.period.value.inMilliseconds,
          },
          'download': {
            'activeGalleryCount': activeGallery,
            'activeArchiveCount': activeArchive,
            'totalBytesPerSecond': galleryDownloadService.totalBytesPerSecond +
                archiveDownloadService.totalBytesPerSecond,
            'galleryGidsWithTraffic': galleryDownloadService.gidsWithTraffic,
            'archiveGidsWithTraffic': archiveDownloadService.gidsWithTraffic,
          },
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'account.image_quota',
      description:
          'Fetch home.php image quota: currentConsumption / totalLimit / resetCost',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/account/image_quota',
      run: (_) async {
        final int prevConnect = networkSetting.connectTimeout.value;
        final int prevReceive = networkSetting.receiveTimeout.value;
        try {
          ehRequest.setConnectTimeout(30000);
          ehRequest.setReceiveTimeout(30000);
          final result = await ehRequest.requestHomePage(
            parser: EHSpiderParser.homePage2ImageLimit,
            options: Options(
              sendTimeout: const Duration(seconds: 30),
              receiveTimeout: const Duration(seconds: 30),
            ),
          );
          return UiRemoteReply({
            'ok': true,
            'isDonator': result.isDonator,
            'currentConsumption': result.currentConsumption,
            'totalLimit': result.totalLimit,
            'resetCost': result.resetCost,
            'display': result.isDonator &&
                    result.currentConsumption != null &&
                    result.totalLimit != null
                ? '${result.currentConsumption} / ${result.totalLimit}'
                : null,
            'note': result.isDonator ? null : 'non_donator_image_quota_hidden',
          });
        } on DioException catch (e) {
          return UiRemoteReply({
            'ok': false,
            'error': 'dio',
            'message': e.errorMsg ?? e.message ?? e.toString(),
          }, status: 502);
        } on EHSiteException catch (e) {
          return UiRemoteReply({
            'ok': false,
            'error': 'site',
            'type': e.type.name,
            'message': e.message,
          }, status: 502);
        } catch (e) {
          return UiRemoteReply({
            'ok': false,
            'error': 'unknown',
            'message': e.toString(),
          }, status: 500);
        } finally {
          ehRequest.setConnectTimeout(prevConnect);
          ehRequest.setReceiveTimeout(prevReceive);
        }
      },
    ));

    registry.register(UiRemoteAction(
      name: 'account.assets',
      description: 'Fetch exchange-page GP/Credits and Hath balances',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/account/assets',
      run: (_) async {
        final int prevConnect = networkSetting.connectTimeout.value;
        final int prevReceive = networkSetting.receiveTimeout.value;
        try {
          ehRequest.setConnectTimeout(30000);
          ehRequest.setReceiveTimeout(30000);
          final Map<String, String> assets = await ehRequest
              .requestExchangePage(parser: EHSpiderParser.exchangePage2Assets);
          String? hath;
          try {
            hath = await ehRequest.requestHathPage(
                parser: EHSpiderParser.hathPage2Hath);
          } catch (_) {
            hath = null;
          }
          return UiRemoteReply({
            'ok': true,
            'gp': assets['gp'],
            'credit': assets['credit'],
            'hath': hath,
          });
        } on DioException catch (e) {
          return UiRemoteReply({
            'ok': false,
            'error': 'dio',
            'message': e.errorMsg ?? e.message ?? e.toString(),
          }, status: 502);
        } on EHSiteException catch (e) {
          return UiRemoteReply({
            'ok': false,
            'error': 'site',
            'type': e.type.name,
            'message': e.message,
          }, status: 502);
        } catch (e) {
          return UiRemoteReply({
            'ok': false,
            'error': 'unknown',
            'message': e.toString(),
          }, status: 500);
        } finally {
          ehRequest.setConnectTimeout(prevConnect);
          ehRequest.setReceiveTimeout(prevReceive);
        }
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.pause_all',
      description: 'Pause all gallery and archive downloads',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/download/pause_all',
      run: (_) async {
        await galleryDownloadService.pauseAllDownloadGallery();
        await archiveDownloadService.pauseAllDownloadArchive();
        return UiRemoteReply({
          'ok': true,
          'activeGalleryCount': galleryDownloadService.activeDownloadingCount,
          'activeArchiveCount': archiveDownloadService.activeDownloadingCount,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.resume_all',
      description: 'Resume all paused gallery and archive downloads',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/download/resume_all',
      run: (_) async {
        await galleryDownloadService.resumeAllDownloadGallery();
        await archiveDownloadService.resumeAllDownloadArchive();
        return UiRemoteReply({
          'ok': true,
          'activeGalleryCount': galleryDownloadService.activeDownloadingCount,
          'activeArchiveCount': archiveDownloadService.activeDownloadingCount,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.jump_next_with_traffic',
      description:
          'Same as tapping AppBar speed label: scroll to next task with B/s > 0',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/download/jump_next_with_traffic',
      run: (_) async {
        final List<int> galleryTraffic = galleryDownloadService.gidsWithTraffic;
        final List<int> archiveTraffic = archiveDownloadService.gidsWithTraffic;
        if (galleryTraffic.isEmpty && archiveTraffic.isEmpty) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'no_traffic', 'allIdle': true});
        }

        final layout = _requireLayout();
        if (layout != null) {
          final int downloadIndex = layout.state.icons
              .indexWhere((icon) => icon.routeName == Routes.download);
          if (downloadIndex >= 0 &&
              layout.state.selectedTabIndex != downloadIndex) {
            layout.handleTapTabBarButton(downloadIndex);
            await Future<void>.delayed(const Duration(milliseconds: 600));
            for (int i = 0; i < 3; i++) {
              await WidgetsBinding.instance.endOfFrame;
            }
          }
        }

        Future<UiRemoteReply> runJump() async {
          // Prefer whichever page logic is registered (list first, then grid).
          if (Get.isRegistered<GalleryListDownloadPageLogic>() &&
              galleryTraffic.isNotEmpty) {
            final logic = Get.find<GalleryListDownloadPageLogic>();
            await logic.jumpToNextWithTraffic();
            return UiRemoteReply({
              'ok': true,
              'page': 'gallery_list',
              'highlightedGid': logic.state.highlightedTrafficGid,
              'gidsWithTraffic': galleryTraffic,
            });
          }
          if (Get.isRegistered<GalleryGridDownloadPageLogic>() &&
              galleryTraffic.isNotEmpty) {
            final logic = Get.find<GalleryGridDownloadPageLogic>();
            await logic.jumpToNextWithTraffic();
            return UiRemoteReply({
              'ok': true,
              'page': 'gallery_grid',
              'highlightedGid': logic.state.highlightedTrafficGid,
              'gidsWithTraffic': galleryTraffic,
            });
          }
          if (Get.isRegistered<ArchiveListDownloadPageLogic>() &&
              archiveTraffic.isNotEmpty) {
            final logic = Get.find<ArchiveListDownloadPageLogic>();
            await logic.jumpToNextWithTraffic();
            return UiRemoteReply({
              'ok': true,
              'page': 'archive_list',
              'highlightedGid': logic.state.highlightedTrafficGid,
              'gidsWithTraffic': archiveTraffic,
            });
          }
          if (Get.isRegistered<ArchiveGridDownloadPageLogic>() &&
              archiveTraffic.isNotEmpty) {
            final logic = Get.find<ArchiveGridDownloadPageLogic>();
            await logic.jumpToNextWithTraffic();
            return UiRemoteReply({
              'ok': true,
              'page': 'archive_grid',
              'highlightedGid': logic.state.highlightedTrafficGid,
              'gidsWithTraffic': archiveTraffic,
            });
          }

          // Logics not mounted yet: still report traffic gids for verification.
          return UiRemoteReply({
            'ok': false,
            'error': 'download_page_not_ready',
            'galleryGidsWithTraffic': galleryTraffic,
            'archiveGidsWithTraffic': archiveTraffic,
          }, status: 503);
        }

        try {
          return await runJump().timeout(const Duration(seconds: 20));
        } on TimeoutException {
          return UiRemoteReply({
            'ok': false,
            'error': 'jump_timeout',
            'galleryGidsWithTraffic': galleryTraffic,
            'archiveGidsWithTraffic': archiveTraffic,
          }, status: 504);
        }
      },
    ));

    registry.register(UiRemoteAction(
      name: 'tabs.list',
      description: 'List desktop side tabs',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/tabs',
      run: (_) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        return UiRemoteReply({
          'ok': true,
          'selectedIndex': layout.state.selectedTabIndex,
          'forceShowRightColumn': layout.state.forceShowRightColumn,
          'tabs': layout.state.icons
              .asMap()
              .entries
              .map((e) => {
                    'index': e.key,
                    'name': e.value.name.name,
                    'routeName': e.value.routeName,
                    'fullWidth': e.value.fullWidth,
                    'shouldRender': e.value.shouldRender,
                    'selected': e.key == layout.state.selectedTabIndex,
                  })
              .toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'tabs.select',
      description: 'Select a desktop side tab by name or index',
      params: const {
        'name': 'tab name e.g. thumbnailSearch',
        'index': 'tab index'
      },
      httpMethod: 'POST',
      httpPath: '/tabs/select',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        int? index = body['index'] is int
            ? body['index'] as int
            : int.tryParse('${body['index'] ?? ''}');
        final name = body['name']?.toString();
        if (index == null && name != null) {
          index = layout.state.icons
              .indexWhere((i) => i.name.name == name || i.name.name.tr == name);
          if (index < 0) {
            index = null;
          }
        }
        if (index == null || index < 0 || index >= layout.state.icons.length) {
          return const UiRemoteReply({'ok': false, 'error': 'bad_tab'},
              status: 400);
        }
        final selectedIndex = index;
        _selectDesktopTabNow(layout, selectedIndex);
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return UiRemoteReply({
          'ok': true,
          'selectedIndex': layout.state.selectedTabIndex,
          'name': layout.state.icons[layout.state.selectedTabIndex].name.name,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'navigation.pop',
      description:
          'Pop one route on the active navigator (fullscreen overlay or right column)',
      params: const {'closeOverlays': 'bool, default true'},
      httpMethod: 'POST',
      httpPath: '/navigation/pop',
      run: (body) async {
        final bool closeOverlays = body['closeOverlays'] != false;
        final String beforeRight = rightRouting.current;
        final String beforeCurrent = Get.currentRoute;
        final bool beforeDetails = DetailsPageLogic.current != null;
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          try {
            if (closeOverlays) {
              closeQuickSearchOverlayIfOpen();
              if (Get.isDialogOpen ?? false) {
                Get.back<void>();
              }
            }
            if (Get.currentRoute == Routes.comment ||
                Get.currentRoute == Routes.details ||
                Get.currentRoute == Routes.read) {
              Get.back<void>();
            } else if (rightRouting.current == Routes.comment ||
                rightRouting.current == Routes.details ||
                rightRouting.current == Routes.read) {
              popRightRoute();
            } else if (beforeDetails && DetailsPageLogic.current != null) {
              popRightRoute();
              if (Get.currentRoute == Routes.details) {
                Get.back<void>();
              }
            } else if (rightRouting.current != Routes.blank &&
                rightRouting.current.isNotEmpty) {
              popRightRoute();
            } else if (Get.context != null &&
                Navigator.of(Get.context!).canPop()) {
              Get.back<void>();
            }
          } finally {
            if (!done.isCompleted) {
              done.complete();
            }
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return UiRemoteReply({
          'ok': true,
          'beforeRightRoute': beforeRight,
          'beforeCurrentRoute': beforeCurrent,
          'beforeDetailsOpen': beforeDetails,
          'rightRoute': rightRouting.current,
          'currentRoute': Get.currentRoute,
          'detailsOpen': DetailsPageLogic.current != null,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'navigation.clear_overlays',
      description:
          'Close quick-search UI and pop comment/details/read routes until details snapshot is empty',
      params: const {'maxRounds': 'int, default 12'},
      httpMethod: 'POST',
      httpPath: '/navigation/clear_overlays',
      run: (body) async {
        final int maxRounds = body['maxRounds'] is int
            ? body['maxRounds'] as int
            : int.tryParse('${body['maxRounds'] ?? 12}') ?? 12;
        final List<Map<String, dynamic>> rounds = [];
        for (int i = 0; i < maxRounds; i++) {
          final Map<String, dynamic> before = {
            'rightRoute': rightRouting.current,
            'currentRoute': Get.currentRoute,
            'detailsOpen': DetailsPageLogic.current != null,
          };
          await closeQuickSearchOverlayIfOpen();
          if (Get.isDialogOpen ?? false) {
            Get.back<void>();
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          final done = Completer<void>();
          SchedulerBinding.instance.addPostFrameCallback((_) {
            try {
              untilRoute2BlankPage();
              if (Get.currentRoute == Routes.comment ||
                  Get.currentRoute == Routes.details ||
                  Get.currentRoute == Routes.read) {
                Get.back<void>();
              } else if (DetailsPageLogic.current != null) {
                if (rightRouting.current == Routes.details ||
                    rightRouting.current == Routes.comment) {
                  popRightRoute();
                } else {
                  Get.back<void>();
                }
              }
            } finally {
              if (!done.isCompleted) {
                done.complete();
              }
            }
          });
          await done.future;
          await Future<void>.delayed(const Duration(milliseconds: 450));
          final Map<String, dynamic> after = {
            'rightRoute': rightRouting.current,
            'currentRoute': Get.currentRoute,
            'detailsOpen': DetailsPageLogic.current != null,
          };
          rounds.add({'round': i, 'before': before, 'after': after});
          final bool cleared = DetailsPageLogic.current == null &&
              Get.currentRoute != Routes.comment &&
              Get.currentRoute != Routes.details &&
              rightRouting.current != Routes.comment &&
              rightRouting.current != Routes.details;
          if (cleared) {
            break;
          }
        }
        final bool ok = DetailsPageLogic.current == null;
        return UiRemoteReply({
          'ok': ok,
          'rounds': rounds.length,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
          'currentRoute': Get.currentRoute,
          'detailsOpen': DetailsPageLogic.current != null,
          'log': rounds,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'search',
      description:
          'Same as tag click newSearch (desktop opens thumbnail search)',
      params: const {
        'keyword': 'search keyword',
        'forceNewRoute': 'bool, default true'
      },
      httpMethod: 'POST',
      httpPath: '/search',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final keyword = body['keyword']?.toString();
        if (keyword == null || keyword.isEmpty) {
          return const UiRemoteReply({'ok': false, 'error': 'need_keyword'},
              status: 400);
        }
        final forceNewRoute = body['forceNewRoute'] != false;
        SearchConfig? rewriteSearchConfig;
        final bool skipOnlineHidden = body['skipOnlineHidden'] == true ||
            body['skipOnlineHidden'] == 'true';
        final bool disableLang = body['disableFilterForLanguage'] == true ||
            body['disableFilterForLanguage'] == 'true' ||
            skipOnlineHidden;
        final bool disableUp = body['disableFilterForUploader'] == true ||
            body['disableFilterForUploader'] == 'true' ||
            skipOnlineHidden;
        final bool disableTag = body['disableFilterForTags'] == true ||
            body['disableFilterForTags'] == 'true' ||
            skipOnlineHidden;
        if (disableLang || disableUp || disableTag) {
          /// Stack disable flags on shared funnel base — never replace with a bare
          /// SearchConfig that wipes pageAtLeast / categories and desyncs stats.
          final SearchConfig base = SearchConfig();
          final SearchConfig? persisted = await readSharedSearchFilter();
          if (persisted != null) {
            base.applySharedFiltersFrom(persisted);
          } else if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
            final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
            if (thumb.state.tabLogics.isNotEmpty) {
              base.applySharedFiltersFrom(
                  thumb.currentTabLogic.state.searchConfig);
            }
          } else if (Get.isRegistered<DesktopSearchPageLogic>()) {
            final desk = Get.find<DesktopSearchPageLogic>();
            if (desk.state.tabLogics.isNotEmpty) {
              base.applySharedFiltersFrom(
                  desk.currentTabLogic.state.searchConfig);
            }
          }
          base.keyword = keyword;
          if (disableLang) {
            base.disableFilterForLanguage = true;
          }
          if (disableUp) {
            base.disableFilterForUploader = true;
          }
          if (disableTag) {
            base.disableFilterForTags = true;
          }
          rewriteSearchConfig = base;
          await persistAndBroadcastSharedSearchFilter(base);
        }
        /// Do not await post-frame Completer: HTTP handler runs on the UI
        /// isolate; waiting for the next frame while holding it deadlocks and
        /// leaves callers reading the previous search tab.
        final int thumbIndex = layout.state.icons
            .indexWhere((i) => i.name.name == 'thumbnailSearch');
        if (thumbIndex >= 0) {
          _selectDesktopTabNow(layout, thumbIndex);
        }
        await newSearch(
            keyword: keyword,
            forceNewRoute: forceNewRoute,
            rewriteSearchConfig: rewriteSearchConfig);
        SchedulerBinding.instance.ensureVisualUpdate();
        SchedulerBinding.instance.scheduleFrame();

        /// Short wait for first page; callers should poll gallery.list.
        if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
          for (int i = 0; i < 16; i++) {
            final st = thumb.currentTabLogic.state;
            final loading = st.loadingState;
            if (st.galleries.isNotEmpty && loading != LoadingState.loading) {
              break;
            }
            if (st.hasSearched &&
                i >= 2 &&
                (loading == LoadingState.idle ||
                    loading == LoadingState.noData ||
                    loading == LoadingState.noMore ||
                    loading == LoadingState.error ||
                    loading == LoadingState.success)) {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        String? keywordNow;
        int tabCount = 0;
        int galleryCount = 0;
        String? loadingState;
        if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
          keywordNow = thumb.currentTabLogic.state.searchConfig.keyword;
          tabCount = thumb.state.tabLogics.length;
          galleryCount = thumb.currentTabLogic.state.galleries.length;
          loadingState = thumb.currentTabLogic.state.loadingState.name;
        }
        bool? skipHiddenNow;
        if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          final cfg =
              Get.find<DesktopThumbnailSearchPageLogic>().currentTabLogic.state.searchConfig;
          skipHiddenNow = cfg.skipsOnlineHiddenRules;
        }
        return UiRemoteReply({
          'ok': true,
          'selectedIndex': layout.state.selectedTabIndex,
          'selectedName':
              layout.state.icons[layout.state.selectedTabIndex].name.name,
          'selectedRoute':
              layout.state.icons[layout.state.selectedTabIndex].routeName,
          'thumbnailKeyword': keywordNow,
          'thumbnailTabCount': tabCount,
          'galleryCount': galleryCount,
          'disableFilterForLanguage': disableLang,
          'disableFilterForUploader': disableUp,
          'disableFilterForTags': disableTag,
          'skipOnlineHiddenRequested': skipOnlineHidden,
          'skipsOnlineHiddenRules': skipHiddenNow,
          'loadingState': loadingState,
          'leftRoute': leftRouting.current,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'gallery.list',
      description: 'List galleries on current thumbnail-search tab',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/gallery/list',
      run: (_) async {
        if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'thumbnail_search_not_open'},
              status: 404);
        }
        final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
        final tabs = <Map<String, dynamic>>[];
        for (int i = 0; i < thumb.state.tabLogics.length; i++) {
          final tabLogic = thumb.state.tabLogics[i];
          tabs.add({
            'index': i,
            'count': tabLogic.state.galleries.length,
            'keyword': tabLogic.state.searchConfig.keyword,
            'hasSearched': tabLogic.state.hasSearched,
            'loadingState': tabLogic.state.loadingState.name,
          });
        }

        /// Only current tab — never borrow another tab's list (would fake content change).
        final useLogic = thumb.currentTabLogic;
        final galleries = useLogic.state.galleries;
        final totalCount = useLogic.state.totalCount;
        return UiRemoteReply({
          'ok': true,
          'count': galleries.length,
          'tabCount': thumb.state.tabLogics.length,
          'currentTabIndex': thumb.state.currentTabIndex,
          'itemsFromTabIndex': thumb.state.currentTabIndex,
          'tabs': tabs,
          'bodyType': useLogic.state.bodyType.name,
          'hasSearched': useLogic.state.hasSearched,
          'loadingState': useLogic.state.loadingState.name,
          'keyword': useLogic.state.searchConfig.keyword,
          'disableFilterForLanguage':
              useLogic.state.searchConfig.disableFilterForLanguage,
          'disableFilterForUploader':
              useLogic.state.searchConfig.disableFilterForUploader,
          'disableFilterForTags':
              useLogic.state.searchConfig.disableFilterForTags,
          'skipsOnlineHiddenRules':
              useLogic.state.searchConfig.skipsOnlineHiddenRules,
          'totalCountType': totalCount?.type.name,
          'totalCountValue': totalCount?.count,
          'totalCountPrint': totalCount?.toPrintString(),
          'items': galleries
              .take(40)
              .toList()
              .asMap()
              .entries
              .map((e) => {
                    'index': e.key,
                    'title': e.value.title,
                    'gid': e.value.galleryUrl.gid,
                    'url': e.value.galleryUrl.url,
                    'parodyCount': e.value.tags['parody']?.length ?? 0,
                    'tagsEmpty': e.value.tags.isEmpty,
                    'blockedByLocalRules': e.value.blockedByLocalRules,
                    'filtered': e.value.blockedByLocalRules,
                  })
              .toList(),
          'onlySingleParody': preferenceSetting.onlySingleParody.value,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'popular.list',
      description: 'List galleries on the popular side tab (after tabs.select popular)',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/popular/list',
      run: (_) async {
        if (!Get.isRegistered<PopularPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'popular_not_open'}, status: 404);
        }
        final logic = Get.find<PopularPageLogic>();
        final galleries = logic.state.galleries;
        return UiRemoteReply({
          'ok': true,
          'count': galleries.length,
          'loadingState': logic.state.loadingState.name,
          'items': galleries
              .take(40)
              .toList()
              .asMap()
              .entries
              .map((e) {
            final g = e.value;
            final artists = (g.tags['artist'] ?? [])
                .map((t) => t.tagData.key)
                .toList();
            final circles = (g.tags['group'] ?? [])
                .map((t) => t.tagData.key)
                .toList();
            return {
              'index': e.key,
              'title': g.title,
              'gid': g.galleryUrl.gid,
              'url': g.galleryUrl.url,
              'uploader': g.uploader,
              'artists': artists,
              'circles': circles,
              'tagsEmpty': g.tags.isEmpty,
            };
          }).toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'gallery.cover_debug',
      description:
          'Dump current thumbnail-search cover path and inferred load chain',
      params: const {
        'gids': 'optional int list, comma string, or array to filter current tab'
      },
      httpMethod: 'POST',
      httpPath: '/gallery/cover_debug',
      run: (body) async {
        if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'thumbnail_search_not_open'},
              status: 404);
        }

        final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
        final galleries = thumb.currentTabLogic.state.galleries;

        final Set<int>? filterGids = _parseGidFilter(body['gids']);
        final Iterable<Gallery> useGallerys = filterGids == null
            ? galleries
            : galleries.where((gallery) => filterGids.contains(gallery.gid));

        return UiRemoteReply({
          'ok': true,
          'currentTabIndex': thumb.state.currentTabIndex,
          'keyword': thumb.currentTabLogic.state.searchConfig.keyword,
          'count': useGallerys.length,
          'items': useGallerys.map((gallery) {
            final String? coverPath = gallery.cover.path;
            final bool usesFileChain = shouldLoadGalleryImageFromFile(gallery.cover);
            final String? resolvedPath =
                coverPath == null || coverPath.isEmpty ? null : resolveGalleryImageAbsolutePath(coverPath);
            final bool? fileExists =
                resolvedPath == null ? null : File(resolvedPath).existsSync();

            return {
              'gid': gallery.gid,
              'title': gallery.title,
              'coverUrl': gallery.cover.url,
              'coverPath': coverPath,
              'downloadStatus': gallery.cover.downloadStatus.name,
              'loadChain': usesFileChain ? 'file' : 'network',
              'resolvedPath': resolvedPath,
              'fileExists': fileExists,
              'tagsEmpty': gallery.tags.isEmpty,
            };
          }).toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'downloads.gallery_list',
      description: 'List galleries already present in the download library',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/downloads/gallery_list',
      run: (_) async {
        final galleries = galleryDownloadService.galleries;
        return UiRemoteReply({
          'ok': true,
          'count': galleries.length,
          'items': galleries
              .take(40)
              .toList()
              .asMap()
              .entries
              .map((e) => {
                    'index': e.key,
                    'gid': e.value.gid,
                    'title': e.value.title,
                    'uploader': e.value.uploader,
                    'url': e.value.galleryUrl,
                  })
              .toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'downloads.open_details',
      description: 'Open gallery details from the download library by index',
      params: const {'index': '0-based index in current download library'},
      httpMethod: 'POST',
      httpPath: '/downloads/open_details',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final index = body['index'] is int
            ? body['index'] as int
            : int.tryParse('${body['index'] ?? ''}');
        if (index == null) {
          return const UiRemoteReply({'ok': false, 'error': 'need_index'},
              status: 400);
        }
        final galleries = galleryDownloadService.galleries;
        if (index < 0 || index >= galleries.length) {
          return UiRemoteReply({
            'ok': false,
            'error': 'index_out_of_range',
            'count': galleries.length
          }, status: 400);
        }
        final GalleryDownloadedData row = galleries[index];
        final Gallery? gallery = blockedGalleryGuard.toGalleryFromDownloaded(row);
        if (gallery == null) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'invalid_gallery_url'},
              status: 500);
        }
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          toRoute(
            Routes.details,
            arguments: DetailsPageArgument(
              galleryUrl: gallery.galleryUrl,
              gallery: gallery,
            ),
          );
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;

        String detailsLoadingState = 'none';
        int? detailsGid;
        bool hasGalleryDetails = false;
        for (int i = 0; i < 40; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          final details = DetailsPageLogic.current;
          if (details == null) {
            continue;
          }
          detailsLoadingState = details.state.loadingState.name;
          try {
            detailsGid = details.state.galleryUrl.gid;
          } catch (_) {
            detailsGid = null;
          }
          hasGalleryDetails = details.state.galleryDetails != null;
          if (details.state.loadingState == LoadingState.success ||
              details.state.loadingState == LoadingState.error) {
            break;
          }
        }

        return UiRemoteReply({
          'ok': true,
          'opened': {
            'title': gallery.title,
            'gid': gallery.gid,
            'uploader': gallery.uploader,
            'url': gallery.galleryUrl.url,
          },
          'detailsLoadingState': detailsLoadingState,
          'detailsGid': detailsGid,
          'hasGalleryDetails': hasGalleryDetails,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'downloads.gallery_secondary_tap',
      description: 'Show download library card right-click menu (list bodyType=list opens bottom sheet with delete actions; grid follows Y-080 opens details)',
      params: const {'index': '0-based index in galleryDownloadService.galleries'},
      httpMethod: 'POST',
      httpPath: '/downloads/gallery_secondary_tap',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'}, status: 503);
        }
        final index = body['index'] is int ? body['index'] as int : int.tryParse('${body['index'] ?? ''}');
        if (index == null) {
          return const UiRemoteReply({'ok': false, 'error': 'need_index'}, status: 400);
        }
        final galleries = galleryDownloadService.galleries;
        if (index < 0 || index >= galleries.length) {
          return UiRemoteReply({'ok': false, 'error': 'index_out_of_range', 'count': galleries.length}, status: 400);
        }
        final BuildContext? context = Get.context;
        if (context == null) {
          return const UiRemoteReply({'ok': false, 'error': 'no_context'}, status: 503);
        }
        final GalleryDownloadedData row = galleries[index];
        final List<String> menuActions = <String>[
          if (superResolutionService.get(row.gid, SuperResolutionType.gallery) == null ||
              superResolutionService.get(row.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.paused)
            'superResolution',
          if (superResolutionService.get(row.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.running)
            'stopSuperResolution',
          if (superResolutionService.get(row.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.paused ||
              superResolutionService.get(row.gid, SuperResolutionType.gallery)?.status == SuperResolutionStatus.success)
            'deleteSuperResolvedImage',
          'changeGroup',
          'changePriority',
          'reDownload',
          'deleteTask',
          'deleteTaskAndImages',
        ];
        final bool listRegistered = Get.isRegistered<GalleryListDownloadPageLogic>();
        final bool gridRegistered = Get.isRegistered<GalleryGridDownloadPageLogic>();
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (listRegistered) {
            Get.find<GalleryListDownloadPageLogic>().handleLongPressOrSecondaryTapItem(row, context);
          } else if (gridRegistered) {
            Get.find<GalleryGridDownloadPageLogic>().handleLongPressOrSecondaryTapItem(row, context);
          }
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return UiRemoteReply({
          'ok': true,
          'menuActions': menuActions,
          'hasDelete': menuActions.contains('deleteTask'),
          'hasDeleteAndImages': menuActions.contains('deleteTaskAndImages'),
          'listLogicRegistered': listRegistered,
          'gridLogicRegistered': gridRegistered,
          'gallery': {
            'index': index,
            'gid': row.gid,
            'title': row.title,
            'uploader': row.uploader,
          },
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'downloads.gallery_card_action',
      description: 'Apply a download-library card menu action by index (deleteTask, deleteTaskAndImages, reDownload, changeGroup, changePriority, superResolution, stopSuperResolution, deleteSuperResolvedImage)',
      params: const {'index': '0-based index', 'action': 'menu action id'},
      httpMethod: 'POST',
      httpPath: '/downloads/gallery_card_action',
      run: (body) async {
        final index = body['index'] is int ? body['index'] as int : int.tryParse('${body['index'] ?? ''}');
        final action = body['action']?.toString();
        if (index == null || action == null || action.isEmpty) {
          return const UiRemoteReply({'ok': false, 'error': 'need_index_and_action'}, status: 400);
        }
        final galleries = galleryDownloadService.galleries;
        if (index < 0 || index >= galleries.length) {
          return UiRemoteReply({'ok': false, 'error': 'index_out_of_range', 'count': galleries.length}, status: 400);
        }
        final BuildContext? context = Get.context;
        if (context == null) {
          return const UiRemoteReply({'ok': false, 'error': 'no_context'}, status: 503);
        }
        final GalleryDownloadedData row = galleries[index];
        final bool listRegistered = Get.isRegistered<GalleryListDownloadPageLogic>();
        final bool gridRegistered = Get.isRegistered<GalleryGridDownloadPageLogic>();
        dynamic logic;
        if (listRegistered) {
          logic = Get.find<GalleryListDownloadPageLogic>();
        } else if (gridRegistered) {
          logic = Get.find<GalleryGridDownloadPageLogic>();
        } else {
          return const UiRemoteReply({'ok': false, 'error': 'no_download_logic'}, status: 404);
        }
        final beforeCount = galleryDownloadService.galleries.length;
        switch (action) {
          case 'deleteTask':
            final done = Completer<void>();
            SchedulerBinding.instance.addPostFrameCallback((_) async {
              try {
                logic.handleRemoveItem(row, false, context);
              } finally {
                if (!done.isCompleted) {
                  done.complete();
                }
              }
            });
            await done.future;
            await Future<void>.delayed(const Duration(milliseconds: 500));
            return UiRemoteReply({
              'ok': true,
              'action': 'deleteTask',
              'deleteImages': false,
              'beforeCount': beforeCount,
              'afterCount': galleryDownloadService.galleries.length,
              'gid': row.gid,
              'stillPresent': galleryDownloadService.containGallery(row.gid),
            });
          case 'deleteTaskAndImages':
            final done2 = Completer<void>();
            SchedulerBinding.instance.addPostFrameCallback((_) async {
              try {
                logic.handleRemoveItem(row, true, context);
              } finally {
                if (!done2.isCompleted) {
                  done2.complete();
                }
              }
            });
            await done2.future;
            await Future<void>.delayed(const Duration(milliseconds: 500));
            return UiRemoteReply({
              'ok': true,
              'action': 'deleteTaskAndImages',
              'deleteImages': true,
              'beforeCount': beforeCount,
              'afterCount': galleryDownloadService.galleries.length,
              'gid': row.gid,
              'stillPresent': galleryDownloadService.containGallery(row.gid),
            });
          case 'reDownload':
            logic.handleReDownloadItem(row);
            return UiRemoteReply({'ok': true, 'action': action, 'gid': row.gid});
          case 'changeGroup':
            logic.handleChangeGroup(row);
            return UiRemoteReply({'ok': true, 'action': action, 'gid': row.gid});
          case 'changePriority':
            logic.showPrioritySheet(row, context);
            return UiRemoteReply({'ok': true, 'action': action, 'gid': row.gid});
          case 'superResolution':
            if (superResolutionService.get(row.gid, SuperResolutionType.gallery) == null && row.downloadOriginalImage) {
            }
            superResolutionService.superResolve(row.gid, SuperResolutionType.gallery);
            return UiRemoteReply({'ok': true, 'action': action, 'gid': row.gid});
          case 'stopSuperResolution':
            await superResolutionService.pauseSuperResolve(row.gid, SuperResolutionType.gallery);
            return UiRemoteReply({'ok': true, 'action': action, 'gid': row.gid});
          case 'deleteSuperResolvedImage':
            await superResolutionService.deleteSuperResolve(row.gid, SuperResolutionType.gallery);
            return UiRemoteReply({'ok': true, 'action': action, 'gid': row.gid});
          default:
            return UiRemoteReply({'ok': false, 'error': 'unknown_action', 'action': action, 'available': [
              'deleteTask', 'deleteTaskAndImages', 'reDownload', 'changeGroup', 'changePriority',
              'superResolution', 'stopSuperResolution', 'deleteSuperResolvedImage',
            ]}, status: 400);
        }
      },
    ));

    registry.register(UiRemoteAction(
      name: 'downloads.gallery_remove',
      description: 'Remove a download library gallery by index without opening the menu (shortcut for verification)',
      params: const {'index': '0-based index', 'deleteImages': 'bool (default true = delete task only)'},
      httpMethod: 'POST',
      httpPath: '/downloads/gallery_remove',
      run: (body) async {
        final index = body['index'] is int ? body['index'] as int : int.tryParse('${body['index'] ?? ''}');
        if (index == null) {
          return const UiRemoteReply({'ok': false, 'error': 'need_index'}, status: 400);
        }
        final galleries = galleryDownloadService.galleries;
        if (index < 0 || index >= galleries.length) {
          return UiRemoteReply({'ok': false, 'error': 'index_out_of_range', 'count': galleries.length}, status: 400);
        }
        final bool deleteImages = body['deleteImages'] == true;
        final BuildContext? context = Get.context;
        if (context == null) {
          return const UiRemoteReply({'ok': false, 'error': 'no_context'}, status: 503);
        }
        final GalleryDownloadedData row = galleries[index];
        final bool listRegistered = Get.isRegistered<GalleryListDownloadPageLogic>();
        final bool gridRegistered = Get.isRegistered<GalleryGridDownloadPageLogic>();
        dynamic logic;
        if (listRegistered) {
          logic = Get.find<GalleryListDownloadPageLogic>();
        } else if (gridRegistered) {
          logic = Get.find<GalleryGridDownloadPageLogic>();
        } else {
          return const UiRemoteReply({'ok': false, 'error': 'no_download_logic'}, status: 404);
        }
        final beforeCount = galleries.length;
        final int gid = row.gid;
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) async {
          try {
            logic.handleRemoveItem(row, deleteImages, context);
          } finally {
            if (!done.isCompleted) {
              done.complete();
            }
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        return UiRemoteReply({
          'ok': true,
          'deleteImages': deleteImages,
          'beforeCount': beforeCount,
          'afterCount': galleryDownloadService.galleries.length,
          'gid': gid,
          'stillPresent': galleryDownloadService.containGallery(gid),
          'listLogicRegistered': listRegistered,
          'gridLogicRegistered': gridRegistered,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.grid_secondary_open_details',
      description:
          'Invoke gallery/archive grid secondary-tap path (must open details, not bottom sheet)',
      params: const {'gid': 'optional gallery id; default first in current grid group'},
      httpMethod: 'POST',
      httpPath: '/download/grid_secondary_open_details',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final BuildContext? context = Get.context;
        if (context == null) {
          return const UiRemoteReply({'ok': false, 'error': 'no_context'},
              status: 503);
        }
        final int? wantGid = body['gid'] is int
            ? body['gid'] as int
            : int.tryParse('${body['gid'] ?? ''}');

        if (Get.isRegistered<GalleryGridDownloadPageLogic>()) {
          final logic = Get.find<GalleryGridDownloadPageLogic>();
          // Grid root shows group cards; enter a group so currentGalleryObjects are books.
          if (logic.state.isAtRoot ||
              logic.state.currentGalleryObjects.whereType<GalleryDownloadedData>().isEmpty) {
            final List<String> groups = logic.state.allRootGroups;
            String group = groups.isNotEmpty ? groups.first : 'default'.tr;
            if (wantGid != null) {
              for (final String gName in groups) {
                final bool hit = logic.state
                    .galleryObjectsWithGroup(gName)
                    .any((GalleryDownloadedData g) => g.gid == wantGid);
                if (hit) {
                  group = gName;
                  break;
                }
              }
            }
            logic.enterGroup(group);
            await Future<void>.delayed(const Duration(milliseconds: 450));
          }
          final List<GalleryDownloadedData> items =
              logic.state.currentGalleryObjects.whereType<GalleryDownloadedData>().toList();
          if (items.isEmpty) {
            return UiRemoteReply(
                {
                  'ok': false,
                  'error': 'grid_empty',
                  'page': 'gallery_grid',
                  'currentGroup': logic.state.currentGroup,
                  'rootGroups': logic.state.allRootGroups,
                },
                status: 404);
          }
          GalleryDownloadedData? row;
          if (wantGid != null) {
            for (final g in items) {
              if (g.gid == wantGid) {
                row = g;
                break;
              }
            }
          }
          row ??= items.first;
          final done = Completer<void>();
          SchedulerBinding.instance.addPostFrameCallback((_) {
            logic.goToDetailPage(row!);
            if (!done.isCompleted) {
              done.complete();
            }
          });
          await done.future;
          await Future<void>.delayed(const Duration(milliseconds: 500));
          final details = DetailsPageLogic.current;
          return UiRemoteReply({
            'ok': true,
            'page': 'gallery_grid',
            'via': 'goToDetailPage_direct',
            'gid': row.gid,
            'title': row.title,
            'currentGroup': logic.state.currentGroup,
            'rightRoute': rightRouting.current,
            'detailsGid': details?.state.galleryUrl.gid,
            'detailsOpen': details != null,
          });
        }

        if (Get.isRegistered<ArchiveGridDownloadPageLogic>()) {
          final logic = Get.find<ArchiveGridDownloadPageLogic>();
          final List<ArchiveDownloadedData> items =
              logic.state.currentGalleryObjects.whereType<ArchiveDownloadedData>().toList();
          if (items.isEmpty) {
            return const UiRemoteReply(
                {'ok': false, 'error': 'grid_empty', 'page': 'archive_grid'},
                status: 404);
          }
          ArchiveDownloadedData? row;
          if (wantGid != null) {
            for (final a in items) {
              if (a.gid == wantGid) {
                row = a;
                break;
              }
            }
          }
          row ??= items.first;
          final done = Completer<void>();
          SchedulerBinding.instance.addPostFrameCallback((_) {
            logic.goToDetailPage(row!);
            if (!done.isCompleted) {
              done.complete();
            }
          });
          await done.future;
          await Future<void>.delayed(const Duration(milliseconds: 500));
          final details = DetailsPageLogic.current;
          return UiRemoteReply({
            'ok': true,
            'page': 'archive_grid',
            'via': 'goToDetailPage_direct',
            'gid': row.gid,
            'title': row.title,
            'rightRoute': rightRouting.current,
            'detailsGid': details?.state.galleryUrl.gid,
            'detailsOpen': details != null,
          });
        }

        return const UiRemoteReply(
            {'ok': false, 'error': 'grid_page_not_open'},
            status: 404);
      },
    ));

    registry.register(UiRemoteAction(
      name: 'search.filter_snapshot',
      description:
          'Read shared filter fields from detailed, thumbnail, stats search',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/search/filter_snapshot',
      run: (_) async {
        Map<String, dynamic>? detailed;
        if (Get.isRegistered<DesktopSearchPageLogic>()) {
          final logic = Get.find<DesktopSearchPageLogic>();
          detailed = {
            'keyword': logic.currentTabLogic.state.searchConfig.keyword,
            ...sharedSearchFilterSnapshot(
                logic.currentTabLogic.state.searchConfig),
          };
        }

        Map<String, dynamic>? thumbnail;
        if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          final logic = Get.find<DesktopThumbnailSearchPageLogic>();
          thumbnail = {
            'keyword': logic.currentTabLogic.state.searchConfig.keyword,
            ...sharedSearchFilterSnapshot(
                logic.currentTabLogic.state.searchConfig),
          };
        }

        Map<String, dynamic>? stats;
        if (Get.isRegistered<StatsSearchPageLogic>()) {
          final logic = Get.find<StatsSearchPageLogic>();
          stats = {
            'keyword': logic.state.searchConfig.keyword,
            ...sharedSearchFilterSnapshot(logic.state.searchConfig),
          };
        }

        final SearchConfig? persisted = await readSharedSearchFilter();

        return UiRemoteReply({
          'ok': true,
          'persisted':
              persisted == null ? null : sharedSearchFilterSnapshot(persisted),
          'detailedOpen': detailed != null,
          'thumbnailOpen': thumbnail != null,
          'statsOpen': stats != null,
          'detailed': detailed,
          'thumbnail': thumbnail,
          'stats': stats,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'my_tags.refresh',
      description: 'Refresh online My Tags from EH and pull Hidden into local site_hidden_sync block rules',
      params: const {'timeoutMs': 'optional int, default 60000'},
      httpMethod: 'POST',
      httpPath: '/my_tags/refresh',
      run: (body) async {
        final int? timeoutMs = body['timeoutMs'] is int
            ? body['timeoutMs'] as int
            : int.tryParse(body['timeoutMs']?.toString() ?? '');
        final result = await myTagsSetting.refreshAllOnlineTagSets(
          timeoutMs: timeoutMs ?? 60000,
        );
        final hiddenExpressions = _hiddenTagExpressionsSnapshot();
        // pull already runs inside refreshAllOnlineTagSets via afterMyTagsRefresh
        final syncRules = (await localBlockRuleService.getBlockRules())
            .where((r) => MyTagsBlockSync.isSyncGroupId(r.groupId))
            .map((r) => r.expression)
            .toList();
        final watchedExpressions = _watchedTagExpressionsSnapshot();
        return UiRemoteReply({
          ...result.toJson(),
          'hiddenExpressions': hiddenExpressions,
          'hiddenTagCount': hiddenExpressions.length,
          'watchedExpressions': watchedExpressions,
          'watchedTagCount': watchedExpressions.length,
          'localSyncGroupCount': syncRules.length,
          'localSyncExpressions': syncRules,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'my_tags.snapshot',
      description:
          'Read in-memory online watched/hidden tag expressions (no network)',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/my_tags/snapshot',
      run: (_) async {
        final hiddenExpressions = _hiddenTagExpressionsSnapshot();
        final watchedExpressions = _watchedTagExpressionsSnapshot();
        final refresh = myTagsSetting.snapshotRefreshState();
        final localTagRules = (await localBlockRuleService.getBlockRules())
            .where(MyTagsBlockSync.isSyncableTagRule)
            .map((r) => {'groupId': r.groupId, 'expression': r.expression})
            .toList();
        return UiRemoteReply({
          ...refresh.toJson(),
          'hiddenExpressions': hiddenExpressions,
          'hiddenTagCount': hiddenExpressions.length,
          'watchedExpressions': watchedExpressions,
          'watchedTagCount': watchedExpressions.length,
          'localTagBlockRules': localTagRules,
          'localTagBlockCount': localTagRules.length,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'block.sync_my_tags_now',
      description: 'Pull website Hidden tags into local site_hidden_sync rules (no ExtraBlock)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/block/sync_my_tags_now',
      run: (_) async {
        final refresh = await myTagsSetting.refreshAllOnlineTagSets(timeoutMs: 60000);
        final syncRules = (await localBlockRuleService.getBlockRules())
            .where((r) => MyTagsBlockSync.isSyncGroupId(r.groupId))
            .map((r) => r.expression)
            .toList();
        return UiRemoteReply({
          'refresh': refresh.toJson(),
          'pull': {
            'ok': true,
            'count': syncRules.length,
            'expressions': syncRules,
          },
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'block.upsert_tag_rule',
      description: 'Upsert one local gallery tag-equal block rule and push Hidden to website',
      params: const {'expression': 'namespace:key', 'groupId': 'optional'},
      httpMethod: 'POST',
      httpPath: '/block/upsert_tag_rule',
      run: (body) async {
        final String? expression = body['expression']?.toString();
        if (expression == null || !expression.contains(':')) {
          return const UiRemoteReply({'ok': false, 'error': 'need_expression_namespace_key'}, status: 400);
        }
        final String? groupId = body['groupId']?.toString();
        final result = await MyTagsBlockSync.upsertLocalTagEqual(expression, groupId: groupId);
        return UiRemoteReply(result);
      },
    ));

    registry.register(UiRemoteAction(
      name: 'block.remove_group',
      description: 'Remove local block rule group; syncable tag rules also delete matching Hidden on site',
      params: const {'groupId': 'required'},
      httpMethod: 'POST',
      httpPath: '/block/remove_group',
      run: (body) async {
        final String? groupId = body['groupId']?.toString();
        if (groupId == null || groupId.isEmpty) {
          return const UiRemoteReply({'ok': false, 'error': 'need_groupId'}, status: 400);
        }
        final result = await localBlockRuleService.removeLocalBlockRulesByGroupId(groupId);
        return UiRemoteReply({'ok': result.success, 'groupId': groupId, 'error': result.msg});
      },
    ));

    registry.register(UiRemoteAction(
      name: 'quick_search.open',
      description: 'Same as search-bar more_vert: open quick search drawer or overlay without shrinking full-width tabs',
      params: const {'preferOverlay': 'bool, skip endDrawer and use overlay dialog'},
      httpMethod: 'POST',
      httpPath: '/quick_search/open',
      run: (body) async {
        final bool preferOverlay = body['preferOverlay'] == true ||
            body['preferOverlay'] == 'true';
        try {
          final layout = _requireLayout();
          if (layout == null) {
            return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
                status: 503);
          }
          final beforeForce = layout.state.forceShowRightColumn;
          final icons = layout.state.icons;
          final selectedIndex = layout.state.selectedTabIndex;
          if (icons.isEmpty || selectedIndex < 0 || selectedIndex >= icons.length) {
            return UiRemoteReply({
              'ok': false,
              'error': 'invalid_tab_index',
              'iconsLength': icons.length,
              'selectedIndex': selectedIndex,
            }, status: 500);
          }
          final tab = icons[selectedIndex];
          final savedCount = quickSearchService.quickSearchConfigs.length;
          final actualLayout = styleSetting.actualLayout;
          final layoutRegistered = Get.isRegistered<DesktopLayoutPageLogic>();
          /// Do not await post-frame Completer on HTTP handler (UI isolate deadlock).
          SchedulerBinding.instance.addPostFrameCallback((_) async {
            try {
              await openQuickSearchPage(preferOverlay: preferOverlay);
            } catch (e, st) {
              log.error('quick_search.open openQuickSearchPage error', e, st);
            }
          });
          SchedulerBinding.instance.ensureVisualUpdate();
          SchedulerBinding.instance.scheduleFrame();
          await Future<void>.delayed(const Duration(milliseconds: 300));
          const Duration pollStep = Duration(milliseconds: 200);
          const int maxPolls = 25;
          bool endDrawerOpen = false;
          bool dialogOpen = false;
          GlobalKey<ScaffoldState>? scaffoldKey;
          for (int i = 0; i < maxPolls; i++) {
            if (Get.isRegistered<DesktopThumbnailSearchPageLogic>() &&
                isRouteAtTop(Routes.desktopThumbnailSearch)) {
              scaffoldKey = Get.find<DesktopThumbnailSearchPageLogic>()
                  .state
                  .quickSearchScaffoldKey;
            }
            endDrawerOpen = scaffoldKey?.currentState?.isEndDrawerOpen ?? false;
            dialogOpen = Get.isDialogOpen ?? false;
            if (endDrawerOpen || dialogOpen) {
              break;
            }
            await Future<void>.delayed(pollStep);
            SchedulerBinding.instance.scheduleFrame();
          }
          final afterForce = layout.state.forceShowRightColumn;
          final scaffoldState = scaffoldKey?.currentState;
          final tabNameStr = tab.name.toString().split('.').last;
          return UiRemoteReply({
            'ok': true,
            'selectedTab': tabNameStr,
            'fullWidth': tab.fullWidth,
            'forceShowRightColumnBefore': beforeForce,
            'forceShowRightColumnAfter': afterForce,
            'endDrawerOpen': endDrawerOpen,
            'dialogOpen': dialogOpen,
            'quickSearchVisible': endDrawerOpen || dialogOpen,
            'preferOverlay': preferOverlay,
            'savedQuickSearchCount': savedCount,
            'diagnostics': {
              'actualLayout': actualLayout.toString().split('.').last,
              'desktopLayoutRegistered': layoutRegistered,
              'iconsLength': icons.length,
              'selectedIndex': selectedIndex,
              'scaffoldHasEndDrawer': scaffoldState?.hasEndDrawer ?? false,
              'currentRoute': Get.currentRoute,
            },
          });
        } catch (e, st) {
          log.error('quick_search.open handler fatal', e, st);
          return UiRemoteReply({
            'ok': false,
            'error': 'handler_throw',
            'type': e.runtimeType.toString(),
            'msg': e.toString(),
            'stack': st.toString().split('\n').take(6).join(' | '),
          }, status: 500);
        }
      },
    ));

    registry.register(UiRemoteAction(
      name: 'quick_search.close',
      description: 'Close quick search end drawer or overlay dialog if open',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/quick_search/close',
      run: (_) async {
        await closeQuickSearchOverlayIfOpen();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        GlobalKey<ScaffoldState>? scaffoldKey;
        if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          scaffoldKey =
              Get.find<DesktopThumbnailSearchPageLogic>().state.quickSearchScaffoldKey;
        }
        final endDrawerOpen = scaffoldKey?.currentState?.isEndDrawerOpen ?? false;
        return UiRemoteReply({
          'ok': true,
          'endDrawerOpen': endDrawerOpen,
          'dialogOpen': Get.isDialogOpen ?? false,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'thumbnail.new_tab',
      description:
          'Thumbnail search + button; args.loadImmediately default true; false = empty tab with history chips',
      params: const {
        'loadImmediately': 'bool, default true; false shows suggestionAndHistory'
      },
      httpMethod: 'POST',
      httpPath: '/thumbnail/new_tab',
      run: (body) async {
        if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'thumbnail_search_not_open'},
              status: 404);
        }
        final rawLoad = body['loadImmediately'];
        final bool loadImmediately = rawLoad == null
            ? true
            : rawLoad == true ||
                rawLoad.toString().toLowerCase() == 'true' ||
                rawLoad.toString() == '1';
        final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
        final before = thumb.state.tabLogics.length;
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          thumb.addNewTab(keyword: '', loadImmediately: loadImmediately);
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(Duration(
            milliseconds: loadImmediately ? 2500 : 600));
        final tab = thumb.currentTabLogic;
        return UiRemoteReply({
          'ok': true,
          'tabCountBefore': before,
          'tabCount': thumb.state.tabLogics.length,
          'currentTabIndex': thumb.state.currentTabIndex,
          'bodyType': tab.state.bodyType.name,
          'hasSearched': tab.state.hasSearched,
          'loadingState': tab.state.loadingState.name,
          'galleryCount': tab.state.galleries.length,
          'loadImmediately': loadImmediately,
          'hideSearchHistory': tab.state.hideSearchHistory,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'thumbnail.toggle_body',
      description:
          'Toggle current thumbnail tab between galleries and suggestionAndHistory (history chips)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/thumbnail/toggle_body',
      run: (_) async {
        if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'thumbnail_search_not_open'},
              status: 404);
        }
        final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
        final tab = thumb.currentTabLogic;
        final before = tab.state.bodyType.name;
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          tab.toggleBodyType();
          if (tab.state.bodyType == SearchPageBodyType.suggestionAndHistory) {
            tab.state.hideSearchHistory = false;
          }
          tab.update();
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return UiRemoteReply({
          'ok': true,
          'bodyTypeBefore': before,
          'bodyType': tab.state.bodyType.name,
          'hasSearched': tab.state.hasSearched,
          'hideSearchHistory': tab.state.hideSearchHistory,
          'galleryCount': tab.state.galleries.length,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'gallery.tap',
      description: 'Open gallery details from thumbnail-search list index',
      params: const {'index': '0-based index in current thumbnail list'},
      httpMethod: 'POST',
      httpPath: '/gallery/tap',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final index = body['index'] is int
            ? body['index'] as int
            : int.tryParse('${body['index'] ?? ''}');
        if (index == null) {
          return const UiRemoteReply({'ok': false, 'error': 'need_index'},
              status: 400);
        }
        if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'thumbnail_search_not_open'},
              status: 404);
        }
        final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
        final galleries = thumb.currentTabLogic.state.galleries;
        if (index < 0 || index >= galleries.length) {
          return UiRemoteReply({
            'ok': false,
            'error': 'index_out_of_range',
            'count': galleries.length
          }, status: 400);
        }
        final Gallery gallery = galleries[index];
        /// Same deadlock as remote search: do not await post-frame Completer.
        final int thumbIndex = layout.state.icons
            .indexWhere((i) => i.name.name == 'thumbnailSearch');
        if (thumbIndex >= 0) {
          _selectDesktopTabNow(layout, thumbIndex);
        }
        layout.revealRightColumnForDetails();
        thumb.currentTabLogic.handleTapGalleryCard(gallery);
        SchedulerBinding.instance.ensureVisualUpdate();
        SchedulerBinding.instance.scheduleFrame();

        String detailsLoadingState = 'none';
        int? detailsGid;
        bool hasGalleryDetails = false;
        for (int i = 0; i < 40; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          final details = DetailsPageLogic.current;
          if (details == null) {
            detailsLoadingState = 'none';
            continue;
          }
          detailsLoadingState = details.state.loadingState.name;
          try {
            detailsGid = details.state.galleryUrl.gid;
          } catch (_) {
            detailsGid = null;
          }
          hasGalleryDetails = details.state.galleryDetails != null;
          if (details.state.loadingState == LoadingState.success ||
              details.state.loadingState == LoadingState.error) {
            break;
          }
        }

        return UiRemoteReply({
          'ok': true,
          'opened': {
            'title': gallery.title,
            'gid': gallery.galleryUrl.gid,
            'url': gallery.galleryUrl.url
          },
          'forceShowRightColumn': layout.state.forceShowRightColumn,
          'fullWidth':
              layout.state.icons[layout.state.selectedTabIndex].fullWidth &&
                  !layout.state.forceShowRightColumn,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
          'detailsLoadingState': detailsLoadingState,
          'detailsGid': detailsGid,
          'hasGalleryDetails': hasGalleryDetails,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'details.snapshot',
      description: 'Current in-app details page snapshot including uploader',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/details/snapshot',
      run: (_) async {
        final details = DetailsPageLogic.current;
        if (details == null) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'details_not_open'},
              status: 404);
        }
        int? gid;
        try {
          gid = details.state.galleryUrl.gid;
        } catch (_) {
          gid = null;
        }
        final uploader = details.uploader.trim();
        final keyword = uploader.isEmpty
            ? ''
            : KeywordAutoDownloadUtil.buildUploaderSearchKeyword(uploader);
        final matchingProfiles = dailyAutoDownloadSetting.profiles
            .where((p) =>
                KeywordAutoDownloadUtil.profileKeyword(p).trim().toLowerCase() ==
                keyword.toLowerCase())
            .toList();
        final List<Map<String, dynamic>> tagRows = <Map<String, dynamic>>[];
        final galleryDetails = details.state.galleryDetails;
        if (galleryDetails != null) {
          galleryDetails.tags.forEach((ns, list) {
            for (final GalleryTag t in list) {
              tagRows.add({
                'namespace': t.tagData.namespace,
                'key': t.tagData.key,
                'tagName': t.tagData.tagName,
                'watched':
                    myTagsSetting.containWatchedOnlineTag(t.tagData),
                'hidden': myTagsSetting.containHiddenOnlineTag(t.tagData),
              });
            }
          });
        }
        return UiRemoteReply({
          'ok': true,
          'gid': gid,
          'loadingState': details.state.loadingState.name,
          'hasGalleryDetails': details.state.galleryDetails != null,
          'uploader': uploader,
          'uploaderKeyword': keyword,
          'dailyProfiles': matchingProfiles
              .map((p) => {
                    'name': p.name,
                    'keyword': KeywordAutoDownloadUtil.profileKeyword(p),
                    'disableFilterForUploader':
                        p.filters.disableFilterForUploader,
                    'disableFilterForTags': p.filters.disableFilterForTags,
                  })
              .toList(),
          'tagsCount': tagRows.length,
          'tags': tagRows,
          'watchedTagsOnPage': tagRows
              .where((r) => r['watched'] == true)
              .map((r) => '${r['namespace']}:${r['key']}')
              .toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'details.open_comments',
      description:
          'Open comment page from current details (same as allComments button)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/details/open_comments',
      run: (_) async {
        final details = DetailsPageLogic.current;
        if (details == null) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'details_not_open'},
              status: 404);
        }
        if (details.state.galleryDetails == null) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'gallery_details_not_ready'},
              status: 503);
        }
        final comments = details.state.galleryDetails!.comments;
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          toRoute(Routes.comment, arguments: comments);
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 600));
        final layout = _requireLayout();
        return UiRemoteReply({
          'ok': true,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
          'currentRoute': Get.currentRoute,
          'commentAtTop': rightRouting.current == Routes.comment ||
              Get.currentRoute == Routes.comment,
          'rightColumnMounted': Get.nestedKey(right)?.currentContext != null,
          'fullWidthTab': layout?.state.icons[layout.state.selectedTabIndex].fullWidth ?? false,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'details.open_tag_dialog',
      description:
          'Open EHTagDialog for a tag on current details (same as secondary-tap / long-press tag)',
      params: const {
        'namespace': 'optional; with key, or use expression',
        'key': 'optional tag key',
        'expression': 'optional namespace:key (e.g. female:ahegao)',
      },
      httpMethod: 'POST',
      httpPath: '/details/open_tag_dialog',
      run: (args) async {
        final details = DetailsPageLogic.current;
        if (details == null) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'details_not_open'},
              status: 404);
        }
        if (details.state.galleryDetails == null || details.state.apikey == null) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'gallery_details_not_ready'},
              status: 503);
        }
        String namespace =
            (args['namespace']?.toString() ?? '').trim().toLowerCase();
        String key = (args['key']?.toString() ?? '').trim().toLowerCase();
        final String expression =
            (args['expression']?.toString() ?? '').trim().toLowerCase();
        if ((namespace.isEmpty || key.isEmpty) && expression.isNotEmpty) {
          final int colon = expression.indexOf(':');
          if (colon > 0 && colon < expression.length - 1) {
            namespace = expression.substring(0, colon).trim();
            key = expression.substring(colon + 1).trim();
          }
        }
        if (namespace.isEmpty || key.isEmpty) {
          return const UiRemoteReply(
            {'ok': false, 'error': 'need_namespace_key_or_expression'},
            status: 400,
          );
        }
        GalleryTag? matched;
        for (final List<GalleryTag> group
            in details.state.galleryDetails!.tags.values) {
          for (final GalleryTag tag in group) {
            if (tag.tagData.namespace.toLowerCase() == namespace &&
                tag.tagData.key.toLowerCase() == key) {
              matched = tag;
              break;
            }
          }
          if (matched != null) {
            break;
          }
        }
        if (matched == null) {
          final List<String> available = <String>[];
          details.state.galleryDetails!.tags.forEach((ns, list) {
            for (final GalleryTag t in list) {
              available.add('${t.tagData.namespace}:${t.tagData.key}');
            }
          });
          return UiRemoteReply(
            {
              'ok': false,
              'error': 'tag_not_on_gallery',
              'wanted': '$namespace:$key',
              'availableCount': available.length,
              'availableSample': available.take(40).toList(),
            },
            status: 404,
          );
        }
        final GalleryTag tag = matched;
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          details.showTagDialog(tag);
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final bool watched =
            myTagsSetting.containWatchedOnlineTag(tag.tagData);
        return UiRemoteReply({
          'ok': true,
          'namespace': tag.tagData.namespace,
          'key': tag.tagData.key,
          'tagName': tag.tagData.tagName,
          'watched': watched,
          'likedButtonUsesErrorColorWhenWatched': true,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.set_body_type',
      description:
          'Switch download page between list and grid (persists + reloads tab)',
      params: const {'bodyType': 'list or grid'},
      httpMethod: 'POST',
      httpPath: '/download/set_body_type',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final raw = '${body['bodyType'] ?? 'list'}'.toLowerCase();
        final DownloadPageBodyType target = raw == 'grid'
            ? DownloadPageBodyType.grid
            : DownloadPageBodyType.list;
        await localConfigService.write(
          configKey: ConfigEnum.downloadPageBodyType,
          value: target.index.toString(),
        );
        final int downloadIndex = layout.state.icons
            .indexWhere((icon) => icon.routeName == Routes.download);
        if (downloadIndex < 0) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'download_tab_missing'},
              status: 500);
        }
        // Prefer in-place switch: kept-alive DownloadPage ignores config rewrite alone.
        final bool appliedInPlace = await DownloadPageBodySwitcher.apply(target);
        if (appliedInPlace) {
          if (layout.state.selectedTabIndex != downloadIndex) {
            layout.handleTapTabBarButton(downloadIndex);
          }
          await Future<void>.delayed(const Duration(milliseconds: 500));
        } else {
          final int prevIndex = layout.state.selectedTabIndex;
          if (prevIndex == downloadIndex) {
            final int fallback = prevIndex == 0 ? 1 : 0;
            layout.handleTapTabBarButton(fallback);
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
          layout.handleTapTabBarButton(downloadIndex);
          await Future<void>.delayed(const Duration(milliseconds: 600));
          await DownloadPageBodySwitcher.apply(target);
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        return UiRemoteReply({
          'ok': true,
          'bodyType': target.name,
          'appliedInPlace': appliedInPlace,
          'listLogicRegistered':
              Get.isRegistered<GalleryListDownloadPageLogic>(),
          'gridLogicRegistered':
              Get.isRegistered<GalleryGridDownloadPageLogic>(),
          'selectedTab': layout.state.icons[layout.state.selectedTabIndex].name.name,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.expand_group',
      description: 'Expand a gallery download group in list view',
      params: const {'group': 'group name, default if omitted'},
      httpMethod: 'POST',
      httpPath: '/download/expand_group',
      run: (body) async {
        if (!Get.isRegistered<GalleryListDownloadPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'gallery_list_not_open'},
              status: 404);
        }
        final logic = Get.find<GalleryListDownloadPageLogic>();
        await logic.state.displayGroupsCompleter.future;
        String group = body['group']?.toString() ?? '';
        if (group.isEmpty) {
          group = 'default'.tr;
        }
        await logic.ensureDisplayGroup(group);
        if (logic.state.groupedListController.isAttached) {
          logic.state.groupedListController.expandGroup(group);
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
        final bool expanded = logic.state.groupedListController.isAttached
            ? logic.state.groupedListController.isGroupExpanded(group)
            : false;
        return UiRemoteReply({
          'ok': true,
          'group': group,
          'expanded': expanded,
          'displayGroups': logic.state.displayGroups.toList(),
          'countInGroup': logic.downloadService.galleriesWithGroup(group).length,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'daily.profiles',
      description: 'List daily auto-download keyword profiles',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/daily/profiles',
      run: (_) async {
        return UiRemoteReply({
          'ok': true,
          'count': dailyAutoDownloadSetting.profiles.length,
          'keywords': dailyAutoDownloadSetting.profiles
              .map(KeywordAutoDownloadUtil.profileKeyword)
              .toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'daily.filters_snapshot',
      description:
          'Daily auto-download default template filters and per-profile filters (incl. onlySingleParody)',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/daily/filters_snapshot',
      run: (_) async {
        final defaultFilters = dailyAutoDownloadSetting.getDefaultFilters();
        return UiRemoteReply({
          'ok': true,
          'defaultOnlySingleParody': defaultFilters.onlySingleParody,
          'defaultFilters': defaultFilters.toJson(),
          'profiles': dailyAutoDownloadSetting.profiles
              .map(
                (DailyAutoDownloadProfile p) => {
                  'name': p.name,
                  'keyword': p.keyword,
                  'onlySingleParody': p.filters.onlySingleParody,
                  'filters': p.filters.toJson(),
                },
              )
              .toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'daily.open_profile_edit',
      description: 'Open daily auto-download keyword profile edit dialog',
      params: const {
        'index': 'profile index (default 0)',
      },
      httpMethod: 'POST',
      httpPath: '/daily/open_profile_edit',
      run: (args) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final dynamic rawIndex = args['index'];
        final int index = rawIndex is int
            ? rawIndex
            : int.tryParse(rawIndex?.toString() ?? '') ?? 0;
        if (index < 0 ||
            index >= dailyAutoDownloadSetting.profiles.length) {
          return UiRemoteReply(
            {
              'ok': false,
              'error': 'index_out_of_range',
              'count': dailyAutoDownloadSetting.profiles.length,
            },
            status: 400,
          );
        }
        final settingIndex = layout.state.icons
            .indexWhere((i) => i.routeName == Routes.setting);
        /// Do not await post-frame Completer on HTTP handler (UI isolate deadlock).
        SchedulerBinding.instance.addPostFrameCallback((_) {
          layout.revealRightColumnForDetails();
          if (settingIndex >= 0 &&
              layout.state.selectedTabIndex != settingIndex) {
            layout.handleTapTabBarButton(settingIndex);
          }
          toRoute(Routes.dailyAutoDownload);
        });
        SchedulerBinding.instance.ensureVisualUpdate();
        SchedulerBinding.instance.scheduleFrame();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final open = DailyAutoDownloadPageBridge.openProfileEdit;
        if (open == null) {
          return const UiRemoteReply(
            {'ok': false, 'error': 'daily_page_not_mounted'},
            status: 503,
          );
        }
        // Do not await dialog close — remote callers need the open dialog for screenshot.
        open(index);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        final profile = dailyAutoDownloadSetting.profiles[index];
        return UiRemoteReply({
          'ok': true,
          'index': index,
          'route': Routes.dailyAutoDownload,
          'profileName': profile.name,
          'onlySingleParody': profile.filters.onlySingleParody,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'daily.toggle_keyword',
      description:
          'Same as tag/uploader daily button: add if missing, remove if already there',
      params: const {
        'keyword': 'search keyword',
        'displayName': 'optional display name',
      },
      httpMethod: 'POST',
      httpPath: '/daily/toggle_keyword',
      run: (args) async {
        final keyword = args['keyword']?.toString().trim() ?? '';
        if (keyword.isEmpty) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'need_keyword'},
              status: 400);
        }
        final displayName = args['displayName']?.toString().trim();
        final containedBefore =
            KeywordAutoDownloadUtil.containsKeyword(keyword);
        final added =
            await KeywordAutoDownloadUtil.toggleKeywordInDailyAutoDownload(
          keyword: keyword,
          displayName:
              (displayName == null || displayName.isEmpty) ? keyword : displayName,
        );
        return UiRemoteReply({
          'ok': true,
          'keyword': keyword,
          'containedBefore': containedBefore,
          'added': added,
          'inDaily': KeywordAutoDownloadUtil.containsKeyword(keyword),
          'count': dailyAutoDownloadSetting.profiles.length,
          'keywords': dailyAutoDownloadSetting.profiles
              .map(KeywordAutoDownloadUtil.profileKeyword)
              .toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'details.add_uploader_to_daily',
      description:
          'Toggle current details uploader in daily auto download (same as the button)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/details/add_uploader_to_daily',
      run: (_) async {
        final details = DetailsPageLogic.current;
        if (details == null) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'details_not_open'},
              status: 404);
        }
        final uploader = details.uploader.trim();
        if (uploader.isEmpty) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'empty_uploader'},
              status: 400);
        }
        final keyword = KeywordAutoDownloadUtil.buildUploaderSearchKeyword(
          uploader,
        );
        final containedBefore =
            KeywordAutoDownloadUtil.containsKeyword(keyword);
        final added =
            await KeywordAutoDownloadUtil.toggleKeywordInDailyAutoDownload(
          keyword: keyword,
          displayName: uploader,
        );
        details.update([DetailsPageLogic.uploaderId]);
        DailyAutoDownloadProfile? profile;
        for (final item in dailyAutoDownloadSetting.profiles.reversed) {
          if (KeywordAutoDownloadUtil.profileKeyword(item)
                  .trim()
                  .toLowerCase() ==
              keyword.toLowerCase()) {
            profile = item;
            break;
          }
        }
        return UiRemoteReply({
          'ok': true,
          'added': added,
          'containedBefore': containedBefore,
          'inDaily': KeywordAutoDownloadUtil.containsKeyword(keyword),
          'uploader': uploader,
          'keyword': keyword,
          'profile': profile == null
              ? null
              : {
                  'name': profile.name,
                  'keyword': KeywordAutoDownloadUtil.profileKeyword(profile),
                  'disableFilterForUploader':
                      profile.filters.disableFilterForUploader,
                  'disableFilterForTags': profile.filters.disableFilterForTags,
                },
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'details.download_all_for_uploader',
      description:
          'Queue downloads for current details uploader via UI progress dialog',
      params: const {
        'autoConfirm': 'skip confirm dialog (default true for remote)',
        'cancelAfterMs': 'optional; request cancel after N ms',
        'showResultSnack': 'optional; default true',
      },
      httpMethod: 'POST',
      httpPath: '/details/download_all_for_uploader',
      run: (body) async {
        final details = DetailsPageLogic.current;
        if (details == null) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'details_not_open'},
              status: 404);
        }
        final uploader = details.uploader.trim();
        if (uploader.isEmpty) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'empty_uploader'},
              status: 400);
        }
        final keyword = KeywordAutoDownloadUtil.buildUploaderSearchKeyword(
          uploader,
        );
        final filters = KeywordAutoDownloadUtil.filtersForKeyword(keyword);
        final autoConfirm = body['autoConfirm'] == null
            ? true
            : body['autoConfirm'] == true || '${body['autoConfirm']}' == 'true';
        final showResultSnack = body['showResultSnack'] == null
            ? true
            : body['showResultSnack'] == true ||
                '${body['showResultSnack']}' == 'true';
        final cancelAfterMs = body['cancelAfterMs'] is int
            ? body['cancelAfterMs'] as int
            : int.tryParse('${body['cancelAfterMs'] ?? ''}') ?? 0;
        // Must go through KeywordAutoDownloadUtil so progress close uses Get.back(),
        // not a bare service call that skips the dialog path.
        final result = await KeywordAutoDownloadUtil.downloadAllMatchingKeyword(
          keyword: keyword,
          displayName: uploader,
          filters: filters,
          confirmTitleKey: 'downloadAllForUploader',
          runningTitleKey: 'downloadAllForUploaderRunning',
          cancelledTitleKey: 'downloadAllForUploaderCancelled',
          autoConfirm: autoConfirm,
          cancelAfterMs: cancelAfterMs,
          showResultSnack: showResultSnack,
        );
        if (result == null) {
          return UiRemoteReply({
            'ok': false,
            'error': 'cancelled_or_empty',
            'uploader': uploader,
            'keyword': keyword,
            'viaUiDialog': true,
          }, status: 409);
        }
        return UiRemoteReply({
          'ok': result.success,
          'uploader': uploader,
          'keyword': keyword,
          'viaUiDialog': true,
          'filters': {
            'disableFilterForUploader': filters.disableFilterForUploader,
            'disableFilterForTags': filters.disableFilterForTags,
          },
          'result': result.toJson(),
        }, status: result.success ? 200 : 409);
      },
    ));

    registry.register(UiRemoteAction(
      name: 'gallery.secondary_tap',
      description: 'Show card right-click menu (download actions)',
      params: const {'index': '0-based index'},
      httpMethod: 'POST',
      httpPath: '/gallery/secondary_tap',
      run: (body) async {
        final index = body['index'] is int
            ? body['index'] as int
            : int.tryParse('${body['index'] ?? ''}');
        if (index == null) {
          return const UiRemoteReply({'ok': false, 'error': 'need_index'},
              status: 400);
        }
        if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'thumbnail_search_not_open'},
              status: 404);
        }
        final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
        final galleries = thumb.currentTabLogic.state.galleries;
        if (index < 0 || index >= galleries.length) {
          return UiRemoteReply({
            'ok': false,
            'error': 'index_out_of_range',
            'count': galleries.length
          }, status: 400);
        }
        final Gallery gallery = galleries[index];
        final BuildContext? context = Get.context;
        if (context == null) {
          return const UiRemoteReply({'ok': false, 'error': 'no_context'},
              status: 503);
        }
        final String status =
            thumb.currentTabLogic.cardDownloadStatusName(gallery);
        final List<String> menuActions =
            thumb.currentTabLogic.cardDownloadMenuActions(gallery);
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          thumb.currentTabLogic.handleSecondaryTapCard(context, gallery);
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return UiRemoteReply({
          'ok': true,
          'status': status,
          'menuActions': menuActions,
          'menu': menuActions.isNotEmpty ? menuActions.first : null,
          'gallery': {
            'title': gallery.title,
            'gid': gallery.galleryUrl.gid,
            'url': gallery.galleryUrl.url
          },
          'alreadyDownloaded':
              galleryDownloadService.containGallery(gallery.gid),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'gallery.card_action',
      description: 'Apply a card download menu action',
      params: const {'index': '0-based index', 'action': 'menu action id'},
      httpMethod: 'POST',
      httpPath: '/gallery/card_action',
      run: (body) async {
        final index = body['index'] is int
            ? body['index'] as int
            : int.tryParse('${body['index'] ?? ''}');
        final action = body['action']?.toString();
        if (index == null || action == null || action.isEmpty) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'need_index_and_action'},
              status: 400);
        }
        if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'thumbnail_search_not_open'},
              status: 404);
        }
        final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
        final galleries = thumb.currentTabLogic.state.galleries;
        if (index < 0 || index >= galleries.length) {
          return UiRemoteReply({
            'ok': false,
            'error': 'index_out_of_range',
            'count': galleries.length
          }, status: 400);
        }
        final Gallery gallery = galleries[index];
        final BuildContext? context = Get.context;
        if (context == null) {
          return const UiRemoteReply({'ok': false, 'error': 'no_context'},
              status: 503);
        }
        final statusBefore =
            thumb.currentTabLogic.cardDownloadStatusName(gallery);
        final Map<String, dynamic> result = await thumb.currentTabLogic
            .applyCardDownloadAction(context, gallery, action);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        result['statusBefore'] = statusBefore;
        result['gid'] = gallery.gid;
        result['title'] = gallery.title;
        return UiRemoteReply(result, status: result['ok'] == true ? 200 : 400);
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.manual_delete',
      description: 'Manual delete download item and mark blocked',
      params: const {'gid': 'gallery id', 'deleteImages': 'bool'},
      httpMethod: 'POST',
      httpPath: '/download/manual_delete',
      run: (body) async {
        final gid = body['gid'] is int
            ? body['gid'] as int
            : int.tryParse('${body['gid'] ?? ''}');
        if (gid == null) {
          return const UiRemoteReply({'ok': false, 'error': 'need_gid'},
              status: 400);
        }
        final deleteImages = body['deleteImages'] == true;
        final beforeGallery = galleryDownloadService.containGallery(gid);
        final beforeArchive = archiveDownloadService.containArchive(gid);
        if (!beforeGallery && !beforeArchive) {
          return UiRemoteReply(
              {'ok': false, 'error': 'not_in_download_list', 'gid': gid},
              status: 404);
        }
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) async {
          try {
            if (beforeGallery) {
              await galleryDownloadService.deleteGalleryByGid(gid,
                  deleteImages: deleteImages, isManual: true);
            }
            if (beforeArchive) {
              await archiveDownloadService.deleteArchive(gid,
                  deleteFiles: deleteImages, isManual: true);
            }
          } finally {
            if (!done.isCompleted) {
              done.complete();
            }
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return UiRemoteReply({
          'ok': true,
          'gid': gid,
          'wasGallery': beforeGallery,
          'wasArchive': beforeArchive,
          'stillInGallery': galleryDownloadService.containGallery(gid),
          'stillInArchive': archiveDownloadService.containArchive(gid),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.prune_recent_auto_blocked',
      description: 'Delete downloaded galleries only if daily-auto proven, within N days, and hit blocked tags',
      params: const {'days': 'int, default 10', 'deleteImages': 'bool'},
      httpMethod: 'POST',
      httpPath: '/download/prune_recent_auto_blocked',
      run: (body) async {
        final int days = body['days'] is int ? body['days'] as int : int.tryParse('${body['days'] ?? ''}') ?? 10;
        final bool deleteImages = body['deleteImages'] != false;
        final result = await recentAutoDownloadCleanupService.pruneBlockedRecentAutoDownloads(
          recent: Duration(days: days),
          deleteImages: deleteImages,
        );
        return UiRemoteReply(result.toJson());
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.prune_blocked_by_tags',
      description: 'Delete downloaded galleries that hit blocked tag rules (no daily-auto proof required)',
      params: const {
        'days': 'int, default 10, 0=all time',
        'onlyIncomplete': 'bool, default false',
        'deleteImages': 'bool, default true',
        'dryRun': 'bool, default false',
      },
      httpMethod: 'POST',
      httpPath: '/download/prune_blocked_by_tags',
      run: (body) async {
        final int days = body['days'] is int ? body['days'] as int : int.tryParse('${body['days'] ?? ''}') ?? 10;
        final bool onlyIncomplete = body['onlyIncomplete'] == true;
        final bool deleteImages = body['deleteImages'] != false;
        final bool dryRun = body['dryRun'] == true;
        final result = await recentAutoDownloadCleanupService.pruneBlockedDownloads(
          recentDays: days,
          onlyIncomplete: onlyIncomplete,
          deleteImages: deleteImages,
          dryRun: dryRun,
        );
        return UiRemoteReply(result.toJson());
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.prune_short_pages',
      description:
          'Program capability: list/delete local gallery downloads whose pageCount is strictly below minPageCount (default 15). Default dryRun only; set apply=true to delete.',
      params: const {
        'minPageCount': 'int, default 15',
        'deleteImages': 'bool, default true',
        'dryRun': 'bool, default true when apply is not true',
        'apply': 'bool, must be true to actually delete; otherwise dryRun',
      },
      httpMethod: 'POST',
      httpPath: '/download/prune_short_pages',
      run: (body) async {
        final int minPageCount = body['minPageCount'] is int
            ? body['minPageCount'] as int
            : int.tryParse('${body['minPageCount'] ?? ''}') ?? 15;
        final bool deleteImages = body['deleteImages'] != false;
        final bool apply = body['apply'] == true;
        final bool dryRun = apply ? (body['dryRun'] == true) : true;
        final result = await recentAutoDownloadCleanupService.pruneShortPageDownloads(
          minPageCount: minPageCount,
          deleteImages: deleteImages,
          dryRun: dryRun,
        );
        return UiRemoteReply({
          ...result.toJson(),
          'apply': apply,
          'note': apply && !dryRun
              ? 'deleted'
              : 'dry_run_only_set_apply_true_to_delete',
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'block.remove_gallery_gid',
      description:
          'Unblock gallery by gid — single blocking source is block_rule table (gallery gid=equal); also cleans DeletedDownloadRecord metadata and manual_delete_records ledger so search/auto-download/restore all see it again.',
      params: const {
        'gid': 'int, required, gallery id to unblock',
      },
      httpMethod: 'POST',
      httpPath: '/block/remove_gallery_gid',
      run: (body) async {
        final int? gid = body['gid'] is int
            ? body['gid'] as int
            : int.tryParse('${body['gid'] ?? ''}');
        if (gid == null) {
          return const UiRemoteReply({'ok': false, 'error': 'need_gid_int'}, status: 400);
        }
        final result = await localBlockRuleService.removeGalleryGidBlockRule(gid);
        return UiRemoteReply({
          'ok': true,
          'gid': gid,
          'deletedFromBlockDb': result.deletedFromBlockDb,
          'deletedFromDeletedRecords': result.deletedFromDeletedRecords,
          'clearedManualDeleteRecord': result.clearedManualDeleteRecord,
          'note': result.deletedFromBlockDb || result.deletedFromDeletedRecords || result.clearedManualDeleteRecord
              ? 'unblocked_search_will_show_again'
              : 'no_rule_or_record_found_for_this_gid',
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.favorite_sync_status',
      description: 'Inspect pending download favorite/unfavorite retry queue (no network request).',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/download/favorite_sync_status',
      run: (_) async {
        final Map<String, dynamic> status = await DownloadFavoriteSync.queueStatus();
        return UiRemoteReply(<String, dynamic>{'ok': true, ...status});
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.flush_favorite_queue',
      description: 'Retry pending download favorite/unfavorite operations now (serial, rate-limited).',
      params: const {
        'maxOps': 'int, optional, default 20',
      },
      httpMethod: 'POST',
      httpPath: '/download/flush_favorite_queue',
      run: (body) async {
        final int maxOps = body['maxOps'] is int ? body['maxOps'] as int : int.tryParse('${body['maxOps'] ?? ''}') ?? 20;
        final int succeeded = await DownloadFavoriteSync.flushPendingQueue(maxOps: maxOps);
        final Map<String, dynamic> status = await DownloadFavoriteSync.queueStatus();
        return UiRemoteReply(<String, dynamic>{'ok': true, 'succeeded': succeeded, ...status});
      },
    ));

    registry.register(UiRemoteAction(
      name: 'gallery.download',
      description:
          'Enqueue gallery download from thumbnail list without dialog',
      params: const {'index': '0-based index'},
      httpMethod: 'POST',
      httpPath: '/gallery/download',
      run: (body) async {
        final index = body['index'] is int
            ? body['index'] as int
            : int.tryParse('${body['index'] ?? ''}');
        if (index == null) {
          return const UiRemoteReply({'ok': false, 'error': 'need_index'},
              status: 400);
        }
        if (!Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'thumbnail_search_not_open'},
              status: 404);
        }
        final thumb = Get.find<DesktopThumbnailSearchPageLogic>();
        final galleries = thumb.currentTabLogic.state.galleries;
        if (index < 0 || index >= galleries.length) {
          return UiRemoteReply({
            'ok': false,
            'error': 'index_out_of_range',
            'count': galleries.length
          }, status: 400);
        }
        final Gallery gallery = galleries[index];
        final bool before = galleryDownloadService.containGallery(gallery.gid);
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          thumb.currentTabLogic.downloadGalleryFromCard(gallery);
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final bool after = galleryDownloadService.containGallery(gallery.gid);
        return UiRemoteReply({
          'ok': true,
          'gid': gallery.gid,
          'title': gallery.title,
          'alreadyDownloadedBefore': before,
          'inQueueAfter': after,
          'enqueued': !before && after,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.last_run',
      description: 'Last stats-search probe / running flag',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/stats_search/last_run',
      run: (_) async {
        final svc = GalleryStatsRankService.to;
        final probe = svc.lastProbe;
        if (probe == null && !svc.rankRunning) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'no_run', 'running': false},
              status: 404);
        }
        return UiRemoteReply({
          'ok': true,
          'running': svc.rankRunning,
          'probe': probe?.toJson(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'preference.only_single_parody',
      description:
          'Get or set only-single-parody client filter (args.enabled optional)',
      params: const {'enabled': 'bool optional; omit to read'},
      httpMethod: 'POST',
      httpPath: '/preference/only_single_parody',
      run: (args) async {
        final raw = args['enabled'];
        if (raw != null) {
          final bool enabled =
              raw == true || raw == 'true' || raw == 1 || raw == '1';
          await preferenceSetting.saveOnlySingleParody(enabled);
        }
        return UiRemoteReply({
          'ok': true,
          'onlySingleParody': preferenceSetting.onlySingleParody.value,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'preference.include_weak_tag_search',
      description:
          'Get or set include-weak-tag dual-channel search (args.enabled optional)',
      params: const {'enabled': 'bool optional; omit to read'},
      httpMethod: 'POST',
      httpPath: '/preference/include_weak_tag_search',
      run: (args) async {
        final raw = args['enabled'];
        if (raw != null) {
          final bool enabled =
              raw == true || raw == 'true' || raw == 1 || raw == '1';
          await preferenceSetting.saveIncludeWeakTagSearch(enabled);
        }
        return UiRemoteReply({
          'ok': true,
          'includeWeakTagSearch':
              preferenceSetting.includeWeakTagSearch.value,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'preference.open',
      description: 'Open preference settings page (desktop right column)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/preference/open',
      run: (_) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final settingIndex = layout.state.icons
            .indexWhere((i) => i.routeName == Routes.setting);
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          layout.revealRightColumnForDetails();
          if (settingIndex >= 0 &&
              layout.state.selectedTabIndex != settingIndex) {
            layout.handleTapTabBarButton(settingIndex);
          }
          toRoute(Routes.settingPreference);
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return UiRemoteReply({
          'ok': true,
          'route': Routes.settingPreference,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
          'forceShowRightColumn': layout.state.forceShowRightColumn,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'setting.open_download',
      description: 'Open download settings page (desktop right column)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/setting/open_download',
      run: (_) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final settingIndex = layout.state.icons
            .indexWhere((i) => i.routeName == Routes.setting);
        SchedulerBinding.instance.addPostFrameCallback((_) {
          layout.revealRightColumnForDetails();
          if (settingIndex >= 0 &&
              layout.state.selectedTabIndex != settingIndex) {
            layout.handleTapTabBarButton(settingIndex);
          }
          toRoute(Routes.settingDownload);
        });
        return UiRemoteReply({
          'ok': true,
          'scheduled': true,
          'route': Routes.settingDownload,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'setting.open_daily_auto_download',
      description: 'Open daily auto-download settings page (desktop right column)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/setting/open_daily_auto_download',
      run: (_) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final settingIndex = layout.state.icons
            .indexWhere((i) => i.routeName == Routes.setting);
        SchedulerBinding.instance.addPostFrameCallback((_) {
          layout.revealRightColumnForDetails();
          if (settingIndex >= 0 &&
              layout.state.selectedTabIndex != settingIndex) {
            layout.handleTapTabBarButton(settingIndex);
          }
          toRoute(Routes.dailyAutoDownload);
        });
        await Future<void>.delayed(const Duration(milliseconds: 500));
        return UiRemoteReply({
          'ok': true,
          'scheduled': true,
          'route': Routes.dailyAutoDownload,
          'rightRoute': rightRouting.current,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'setting.open_tag_sets',
      description: 'Open EH tag sets page (desktop right column)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/setting/open_tag_sets',
      run: (_) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final settingIndex = layout.state.icons
            .indexWhere((i) => i.routeName == Routes.setting);
        /// Do not await post-frame Completer on HTTP handler (UI isolate deadlock).
        SchedulerBinding.instance.addPostFrameCallback((_) {
          layout.revealRightColumnForDetails();
          if (settingIndex >= 0 &&
              layout.state.selectedTabIndex != settingIndex) {
            layout.handleTapTabBarButton(settingIndex);
          }
          toRoute(Routes.tagSets);
        });
        SchedulerBinding.instance.ensureVisualUpdate();
        SchedulerBinding.instance.scheduleFrame();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        const Duration pollStep = Duration(milliseconds: 400);
        const int maxPolls = 40;
        Map<String, dynamic> lastSnap = <String, dynamic>{
          'ok': false,
          'error': 'tag_sets_not_ready',
        };
        for (int i = 0; i < maxPolls; i++) {
          lastSnap = _tagSetsSnapshotMap();
          final String? loading = lastSnap['loadingState'] as String?;
          final int tagsCount = lastSnap['tagsCount'] as int? ?? 0;
          if (lastSnap['ok'] == true &&
              loading == 'LoadingState.success' &&
              tagsCount > 0) {
            break;
          }
          await Future<void>.delayed(pollStep);
        }
        return UiRemoteReply({
          'ok': true,
          'route': Routes.tagSets,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
          'forceShowRightColumn': layout.state.forceShowRightColumn,
          'tagSetsSnapshot': lastSnap,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'setting.tag_sets_snapshot',
      description: 'Read current EH tag sets page state (tags count, watched, loading)',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/setting/tag_sets_snapshot',
      run: (_) async {
        return UiRemoteReply(_tagSetsSnapshotMap());
      },
    ));

    registry.register(UiRemoteAction(
      name: 'setting.tag_sets_set_status',
      description:
          'Set tag status on EH tag sets page (same as context menu hidden/watched/nope)',
      params: const {
        'index': 'tag row index (0-based)',
        'status': 'hidden | watched | nope',
      },
      httpMethod: 'POST',
      httpPath: '/setting/tag_sets_set_status',
      run: (args) async {
        if (!Get.isRegistered<TagSetsLogic>()) {
          return const UiRemoteReply(
            {'ok': false, 'error': 'tag_sets_not_open'},
            status: 503,
          );
        }
        final dynamic rawIndex = args['index'];
        final int? index = rawIndex is int
            ? rawIndex
            : int.tryParse(rawIndex?.toString() ?? '');
        final String statusStr =
            (args['status']?.toString() ?? '').trim().toLowerCase();
        TagSetStatus? status;
        switch (statusStr) {
          case 'hidden':
            status = TagSetStatus.hidden;
            break;
          case 'watched':
            status = TagSetStatus.watched;
            break;
          case 'nope':
            status = TagSetStatus.nope;
            break;
        }
        if (index == null || status == null) {
          return const UiRemoteReply(
            {'ok': false, 'error': 'need_index_and_status'},
            status: 400,
          );
        }
        final TagSetsLogic logic = Get.find<TagSetsLogic>();
        if (index < 0 || index >= logic.state.tags.length) {
          return UiRemoteReply(
            {
              'ok': false,
              'error': 'index_out_of_range',
              'tagsCount': logic.state.tags.length,
            },
            status: 400,
          );
        }
        final Map<String, dynamic> before = _tagSetsSnapshotMap();
        final WatchedTag tagBefore = logic.state.tags[index];
        await logic.handleUpdateTagStatus(index, status);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        final Map<String, dynamic> after = _tagSetsSnapshotMap();
        return UiRemoteReply({
          'ok': after['ok'] == true,
          'index': index,
          'status': statusStr,
          'tagId': tagBefore.tagId,
          'namespace': tagBefore.tagData.namespace,
          'key': tagBefore.tagData.key,
          'before': before,
          'after': after,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'setting.sync_removed_downloads_now',
      description:
          'Same as download-setting tile Sync Local Deletions Now: prune disk-missing items',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/setting/sync_removed_downloads_now',
      run: (_) async {
        final int galleryCount =
            await galleryDownloadService.pruneGalleriesRemovedFromDisk();
        final int archiveCount =
            await archiveDownloadService.pruneArchivesRemovedFromDisk();
        return UiRemoteReply({
          'ok': true,
          'prunedGalleryCount': galleryCount,
          'prunedArchiveCount': archiveCount,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'setting.download_settings_scroll_end',
      description: 'Scroll download settings list to bottom (UI verification)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/setting/download_settings_scroll_end',
      run: (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final controller =
            SettingDownloadPageScrollBridge.activeScrollController;
        final syncCtx =
            SettingDownloadPageScrollBridge.syncRemovedTileKey?.currentContext;
        final removeCtx = SettingDownloadPageScrollBridge.removeMissingTileKey
            ?.currentContext;
        if (controller == null || !controller.hasClients) {
          if (syncCtx == null && removeCtx == null) {
            return const UiRemoteReply({
              'ok': false,
              'error': 'download_settings_not_open',
              'syncTileMounted': false,
              'removeTileMounted': false,
            });
          }
        } else {
          final maxExtent = controller.position.maxScrollExtent;
          if (maxExtent > 0) {
            await controller.animateTo(
              maxExtent,
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeOut,
            );
          }
        }
        if (removeCtx != null) {
          await Scrollable.ensureVisible(
            removeCtx,
            duration: const Duration(milliseconds: 400),
            alignment: 0.5,
          );
        }
        if (syncCtx != null) {
          await Scrollable.ensureVisible(
            syncCtx,
            duration: const Duration(milliseconds: 400),
            alignment: 0.85,
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final position = controller?.hasClients == true
            ? controller!.position
            : null;
        return UiRemoteReply({
          'ok': true,
          'syncTileMounted': syncCtx != null,
          'removeTileMounted': removeCtx != null,
          'layoutMaxHeight': SettingDownloadPageScrollBridge.lastLayoutMaxHeight,
          'maxScrollExtent': position?.maxScrollExtent,
          'pixels': position?.pixels,
          'viewportDimension': position?.viewportDimension,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'preference.open_deleted_download_records',
      description: 'Open deleted download records page under preference',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/preference/open_deleted_download_records',
      run: (_) async {
        // Never Completer+postFrameCallback await: HTTP/UI deadlock.
        // Startup default is fullWidth thumbnail → right nested unmounted.
        // handleTapTabBarButton clears forceShowRightColumn. Two-phase:
        // 1) switch Setting + wait right nested context
        // 2) reveal + preference parent + deleted route; poll onPage
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final settingIndex = layout.state.icons
            .indexWhere((i) => i.routeName == Routes.setting);
        if (settingIndex < 0) {
          return const UiRemoteReply({'ok': false, 'error': 'setting_tab_missing'},
              status: 500);
        }

        bool onDeleted() =>
            rightRouting.current == Routes.deletedDownloadRecords ||
            rightRouting.current.contains('deletedDownloadRecords') ||
            Get.currentRoute.contains('deletedDownloadRecords');
        bool rightNestedReady() => Get.nestedKey(right)?.currentContext != null;

        Map<String, dynamic> snap({String? error}) {
          final onPage = onDeleted();
          return <String, dynamic>{
            'ok': onPage,
            'onPage': onPage,
            'route': Routes.deletedDownloadRecords,
            'leftRoute': leftRouting.current,
            'rightRoute': rightRouting.current,
            'currentRoute': Get.currentRoute,
            'forceShowRightColumn': layout.state.forceShowRightColumn,
            'rightNestedReady': rightNestedReady(),
            'selectedTabIndex': layout.state.selectedTabIndex,
            'recordCount': deletedDownloadRecordService.records.length,
            if (!onPage) 'error': error ?? 'deleted_download_records_not_ready',
          };
        }

        void schedule(VoidCallback fn) {
          final binding = SchedulerBinding.instance;
          if (binding.schedulerPhase == SchedulerPhase.idle) {
            fn();
          } else {
            binding.addPostFrameCallback((_) => fn());
            binding.ensureVisualUpdate();
            binding.scheduleFrame();
          }
        }

        final deadline = DateTime.now().add(const Duration(seconds: 15));

        // Phase 1: leave fullWidth tab → Setting so right column remounts.
        schedule(() {
          final l = _requireLayout();
          if (l == null) {
            return;
          }
          if (l.state.selectedTabIndex != settingIndex) {
            l.handleTapTabBarButton(settingIndex);
          }
          SchedulerBinding.instance.scheduleFrame();
        });

        while (DateTime.now().isBefore(deadline)) {
          final onSetting = layout.state.selectedTabIndex == settingIndex;
          if (onSetting && rightNestedReady()) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }

        if (!rightNestedReady()) {
          schedule(() {
            final l = _requireLayout();
            if (l == null) {
              return;
            }
            l.revealRightColumnForDetails();
            if (l.state.selectedTabIndex != settingIndex) {
              l.handleTapTabBarButton(settingIndex);
            }
            // Tab switch clears forceShow; re-reveal after switch.
            l.revealRightColumnForDetails();
            SchedulerBinding.instance.scheduleFrame();
          });
          while (DateTime.now().isBefore(deadline)) {
            if (rightNestedReady()) {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 80));
          }
        }

        if (!rightNestedReady()) {
          return UiRemoteReply(snap(error: 'right_nested_navigator_not_ready'));
        }

        // Phase 2: push preference then deleted onto right nested navigator.
        schedule(() {
          final l = _requireLayout();
          if (l == null) {
            return;
          }
          l.revealRightColumnForDetails();
          toRoute(Routes.settingPreference, preventDuplicates: false);
          SchedulerBinding.instance.scheduleFrame();
        });
        while (DateTime.now().isBefore(deadline)) {
          final prefOpen = rightRouting.current == Routes.settingPreference ||
              rightRouting.current.contains('setting_preference');
          if (prefOpen && rightNestedReady()) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }

        schedule(() {
          final l = _requireLayout();
          if (l == null) {
            return;
          }
          l.revealRightColumnForDetails();
          toRoute(Routes.deletedDownloadRecords, preventDuplicates: false);
          SchedulerBinding.instance.scheduleFrame();
        });

        while (DateTime.now().isBefore(deadline)) {
          if (onDeleted()) {
            return UiRemoteReply(snap());
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        return UiRemoteReply(snap());
      },
    ));

    registry.register(UiRemoteAction(
      name: 'preference.deleted_download_records_state',
      description: 'Read whether deleted-download-records route is on right column',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/preference/deleted_download_records_state',
      run: (_) async {
        final layout = _requireLayout();
        final onPage = rightRouting.current == Routes.deletedDownloadRecords ||
            rightRouting.current.contains('deletedDownloadRecords');
        return UiRemoteReply({
          'ok': true,
          'onPage': onPage,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
          'forceShowRightColumn': layout?.state.forceShowRightColumn,
          'recordCount': deletedDownloadRecordService.records.length,
          'gids': deletedDownloadRecordService.records.map((e) => e.gid).toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.concurrency',
      description: 'Read stats-search concurrency settings',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/stats_search/concurrency',
      run: (_) async {
        return UiRemoteReply({
          'ok': true,
          'list': preferenceSetting.statsListConcurrency.value,
          'detail': preferenceSetting.statsDetailConcurrency.value,
          'seekFanOut': preferenceSetting.statsSeekFanOut.value,
          'dialogOpen': Get.isDialogOpen == true,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.open_concurrency',
      description: 'Open stats-search concurrency dialog',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/stats_search/open_concurrency',
      run: (_) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final statsIndex =
            layout.state.icons.indexWhere((i) => i.name.name == 'statsSearch');
        if (statsIndex >= 0 && layout.state.selectedTabIndex != statsIndex) {
          _selectDesktopTabNow(layout, statsIndex);
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        if (!Get.isRegistered<StatsSearchPageLogic>()) {
          Get.put(StatsSearchPageLogic(), permanent: true);
        }
        final statsLogic = Get.find<StatsSearchPageLogic>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          unawaited(statsLogic.handleTapConcurrencySettings());
        });
        await Future<void>.delayed(const Duration(milliseconds: 600));
        return UiRemoteReply({
          'ok': true,
          'dialogOpen': Get.isDialogOpen == true,
          'list': preferenceSetting.statsListConcurrency.value,
          'detail': preferenceSetting.statsDetailConcurrency.value,
          'seekFanOut': preferenceSetting.statsSeekFanOut.value,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.close_concurrency',
      description: 'Close concurrency dialog if open',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/stats_search/close_concurrency',
      run: (_) async {
        if (Get.isDialogOpen == true) {
          Get.back();
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        return UiRemoteReply(
            {'ok': true, 'dialogOpen': Get.isDialogOpen == true});
      },
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.set_concurrency',
      description: 'Set stats-search concurrency prefs',
      params: const {
        'list': 'int',
        'detail': 'int',
        'seekFanOut': 'ignored, persisted as 0'
      },
      httpMethod: 'POST',
      httpPath: '/stats_search/set_concurrency',
      run: (body) async {
        if (body.containsKey('list')) {
          final v = body['list'] is int
              ? body['list'] as int
              : int.tryParse('${body['list']}');
          if (v != null) {
            await preferenceSetting.saveStatsListConcurrency(v);
          }
        }
        if (body.containsKey('detail')) {
          final v = body['detail'] is int
              ? body['detail'] as int
              : int.tryParse('${body['detail']}');
          if (v != null) {
            await preferenceSetting.saveStatsDetailConcurrency(v);
          }
        }
        if (body.containsKey('seekFanOut')) {
          await preferenceSetting.saveStatsSeekFanOut(0);
        }
        return UiRemoteReply({
          'ok': true,
          'list': preferenceSetting.statsListConcurrency.value,
          'detail': preferenceSetting.statsDetailConcurrency.value,
          'seekFanOut': preferenceSetting.statsSeekFanOut.value,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.results',
      description: 'Current ranked stats-search results on page',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/stats_search/results',
      run: (_) async {
        if (!Get.isRegistered<StatsSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'stats_search_not_open'},
              status: 404);
        }
        final statsLogic = Get.find<StatsSearchPageLogic>();
        final ranked = statsLogic.state.rankedGallerys;
        return UiRemoteReply({
          'ok': true,
          'keywordInBar': statsLogic.state.searchConfig.keyword,
          'keyword': statsLogic.state.searchConfig.keyword,
          'timePreset': statsLogic.state.timePreset.name,
          'loadingState': statsLogic.state.loadingState.name,
          'bodyType': statsLogic.state.bodyType.name,
          'coverage': statsLogic.state.coverage.name,
          'error': statsLogic.state.error,
          'progress': statsLogic.state.progress == null
              ? null
              : {
                  'counted': statsLogic.state.progress!.counted,
                  'scannedPages': statsLogic.state.progress!.scannedPages,
                  'detailInFlight': statsLogic.state.progress!.detailInFlight,
                  'failed': statsLogic.state.progress!.failed,
                  'phase': statsLogic.state.progress!.phase,
                },
          'count': ranked.length,
          'items': ranked
              .take(30)
              .toList()
              .asMap()
              .entries
              .map((e) => {
                    'index': e.key,
                    'rank': e.value.rank,
                    'title': e.value.gallery.title,
                    'gid': e.value.gallery.gid,
                    'favoriteCount': e.value.stats?.favoriteCount ?? 0,
                    'ratingCount': e.value.stats?.ratingCount ?? 0,
                  })
              .toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.history',
      description: 'Search history and quick-search keys',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/stats_search/history',
      run: (_) async {
        return UiRemoteReply({
          'ok': true,
          'count': searchHistoryService.histories.length,
          'items': searchHistoryService.histories
              .take(30)
              .map((h) => {
                    'rawKeyword': h.rawKeyword,
                    'translatedKeyword': h.translatedKeyword
                  })
              .toList(),
          'quickSearchKeys':
              quickSearchService.quickSearchConfigs.keys.take(30).toList(),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.ui_search',
      description: 'Real stats-search handleSearch (no fake caps)',
      params: const {
        'keyword': 'required unless history/quick available',
        'metric': 'favoriteCount|ratingCount',
        'timePreset': 'e.g. last7Days',
        'wait': 'bool default true',
      },
      httpMethod: 'POST',
      httpPath: '/stats_search/ui_search',
      httpAliases: const ['/stats_search/run'],
      run: (body) => _runStatsUiSearch(body),
    ));

    registry.register(UiRemoteAction(
      name: 'stats_search.cancel',
      description: 'Cancel running stats search',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/stats_search/cancel',
      run: (_) async {
        if (!Get.isRegistered<StatsSearchPageLogic>()) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'stats_search_not_open'},
              status: 404);
        }
        Get.find<StatsSearchPageLogic>().handleCancel();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final statsLogic = Get.find<StatsSearchPageLogic>();
        return UiRemoteReply({
          'ok': true,
          'keywordInBar': statsLogic.state.searchConfig.keyword,
          'count': statsLogic.state.rankedGallerys.length,
          'loadingState': statsLogic.state.loadingState.name,
          'coverage': statsLogic.state.coverage.name,
          'progress': statsLogic.state.progress == null
              ? null
              : {
                  'counted': statsLogic.state.progress!.counted,
                  'scannedPages': statsLogic.state.progress!.scannedPages,
                  'detailInFlight': statsLogic.state.progress!.detailInFlight,
                  'failed': statsLogic.state.progress!.failed,
                  'phase': statsLogic.state.progress!.phase,
                },
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.open_read',
      description:
          'Open a downloaded gallery in the in-app reader (by gid or first item)',
      params: const {'gid': 'optional gallery id'},
      httpMethod: 'POST',
      httpPath: '/download/open_read',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }

        final downloadIndex = layout.state.icons
            .indexWhere((icon) => icon.routeName == Routes.download);
        if (downloadIndex >= 0 &&
            layout.state.selectedTabIndex != downloadIndex) {
          final doneTab = Completer<void>();
          SchedulerBinding.instance.addPostFrameCallback((_) {
            layout.handleTapTabBarButton(downloadIndex);
            if (!doneTab.isCompleted) {
              doneTab.complete();
            }
          });
          await doneTab.future;
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }

        final int? gid = body['gid'] is int
            ? body['gid'] as int
            : int.tryParse('${body['gid'] ?? ''}');
        final galleries = galleryDownloadService.galleries;
        GalleryDownloadedData? target;
        if (gid != null) {
          for (final g in galleries) {
            if (g.gid == gid) {
              target = g;
              break;
            }
          }
        } else if (galleries.isNotEmpty) {
          target = galleries.first;
        }

        if (target == null) {
          return UiRemoteReply({
            'ok': false,
            'error': 'gallery_not_found',
            'count': galleries.length
          }, status: 404);
        }

        final GalleryDownloadedData opened = target;
        await galleryDownloadService.ensureGalleryImagesLoaded(opened.gid);
        // page_count 可能为 0（旧数据），用实际图片数兜底，避免阅读页 Slider 断言。
        final int openedPageCount = opened.pageCount > 0
            ? opened.pageCount
            : (galleryDownloadService.galleryDownloadInfos[opened.gid]?.images.length ?? 0);
        // Force in-app reader (do not open third-party viewer) so read hotkeys can be tested.
        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          toRoute(
            Routes.read,
            arguments: ReadPageInfo(
              mode: ReadMode.downloaded,
              gid: opened.gid,
              token: opened.token,
              galleryTitle: opened.title,
              galleryUrl: opened.galleryUrl,
              initialIndex: 0,
              readProgressRecordStorageKey: opened.gid.toString(),
              pageCount: openedPageCount,
              useSuperResolution: false,
            ),
          );
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;

        bool readReady = false;
        int? readGid;
        String? galleryUrl;
        for (int i = 0; i < 40; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          if (!Get.isRegistered<ReadPageLogic>()) {
            continue;
          }
          final read = Get.find<ReadPageLogic>();
          readGid = read.state.readPageInfo.gid;
          galleryUrl = read.state.readPageInfo.galleryUrl;
          if (read.inited && readGid == opened.gid) {
            readReady = true;
            break;
          }
        }

        return UiRemoteReply({
          'ok': readReady,
          'gid': opened.gid,
          'title': opened.title,
          'galleryUrl': opened.galleryUrl,
          'readReady': readReady,
          'readGid': readGid,
          'readGalleryUrl': galleryUrl,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'read.open_gallery_detail',
      description:
          'Same as reading-page hotkey G: leave reader and open in-app gallery details',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/read/open_gallery_detail',
      run: (_) async {
        if (!Get.isRegistered<ReadPageLogic>()) {
          return const UiRemoteReply({'ok': false, 'error': 'not_in_read_page'},
              status: 404);
        }
        final read = Get.find<ReadPageLogic>();
        final beforeRight = rightRouting.current;
        final beforeLeft = leftRouting.current;
        final info = read.state.readPageInfo;
        final int? expectedGid = info.gid;

        final done = Completer<void>();
        SchedulerBinding.instance.addPostFrameCallback((_) {
          read.handleG();
          if (!done.isCompleted) {
            done.complete();
          }
        });
        await done.future;
        // handleG pops read then opens details on next microtask
        await Future<void>.delayed(const Duration(milliseconds: 100));

        String? detailsLoadingState;
        int? detailsGid;
        bool hasGalleryDetails = false;
        for (int i = 0; i < 40; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          final details = DetailsPageLogic.current;
          if (details == null) {
            continue;
          }
          detailsLoadingState = details.state.loadingState.name;
          try {
            detailsGid = details.state.galleryUrl.gid;
          } catch (_) {
            detailsGid = null;
          }
          hasGalleryDetails = details.state.galleryDetails != null;
          if (details.state.loadingState == LoadingState.success ||
              details.state.loadingState == LoadingState.error) {
            break;
          }
        }

        final bool detailsVisibleRoute =
            rightRouting.current == Routes.details ||
                Get.currentRoute == Routes.details;
        return UiRemoteReply({
          'ok': detailsGid != null &&
              detailsGid == expectedGid &&
              detailsVisibleRoute,
          'readGid': expectedGid,
          'readToken': info.token,
          'readGalleryUrl': info.galleryUrl,
          'detailsGid': detailsGid,
          'detailsLoadingState': detailsLoadingState,
          'hasGalleryDetails': hasGalleryDetails,
          'currentRoute': Get.currentRoute,
          'beforeLeftRoute': beforeLeft,
          'beforeRightRoute': beforeRight,
          'leftRoute': leftRouting.current,
          'rightRoute': rightRouting.current,
          'forceShowRightColumn': Get.isRegistered<DesktopLayoutPageLogic>()
              ? Get.find<DesktopLayoutPageLogic>().state.forceShowRightColumn
              : null,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'session.last_exit',
      description:
          'Last classified session end reason (not a guess from log tail)',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/session/last_exit',
      run: (_) async {
        final last = await sessionLifecycleService.readLastEndedSummary();
        return UiRemoteReply({'ok': true, 'lastExit': last});
      },
    ));

    registry.register(UiRemoteAction(
      name: 'session.current',
      description: 'Current session snapshot (pid, logStem, heartbeat)',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/session/current',
      run: (_) async {
        final current = await sessionLifecycleService.readCurrentSnapshot();
        return UiRemoteReply({'ok': true, 'current': current});
      },
    ));

    registry.register(UiRemoteAction(
      name: 'clash.setup_jhentai_only',
      description:
          'Configure local Clash so only this app process is proxied',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/clash/setup_jhentai_only',
      run: (_) async {
        final Map<String, dynamic> result =
            await clashBridgeService.setupJhentaiOnly();
        final bool ok = result['ok'] == true;
        return UiRemoteReply(result, status: ok ? 200 : 502);
      },
    ));

    registry.register(UiRemoteAction(
      name: 'clash.status',
      description: 'Clash bridge status snapshot',
      params: const {},
      httpMethod: 'GET',
      httpPath: '/clash/status',
      run: (_) async {
        final Map<String, dynamic> result = await clashBridgeService.status();
        final bool ok = result['ok'] == true;
        return UiRemoteReply(result, status: ok ? 200 : 502);
      },
    ));

    registry.register(UiRemoteAction(
      name: 'clash.switch_node',
      description:
          'Switch the dedicated jhentai proxy group to the next node',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/clash/switch_node',
      run: (_) async {
        final Map<String, dynamic> result =
            await clashBridgeService.switchToNextNode();
        final bool ok = result['ok'] == true;
        return UiRemoteReply(result, status: ok ? 200 : 502);
      },
    ));

    registry.register(UiRemoteAction(
      name: 'clash.reset_circuit',
      description:
          'Reset the link-repair circuit breaker so the next network failure '
          'will try node rotation again (use after fixing the proxy/subscription)',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/clash/reset_circuit',
      run: (_) async {
        clashBridgeService.resetLinkCircuit();
        return UiRemoteReply(<String, dynamic>{
          'ok': true,
          'linkCircuit':
              clashBridgeService.linkCircuit.toJson(DateTime.now()),
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'ui.widget_probe',
      description:
          'Walk the live element tree: count widgets by runtimeType and dump visible Text data. '
          'Verifies which overlay actually rendered (PopupMenuItem vs CupertinoActionSheet) '
          'without relying on pixels.',
      params: const {
        'type': 'optional runtimeType name, e.g. PopupMenuItem',
        'types': 'optional comma separated runtimeType names',
        'texts': 'bool, default true; include Text widget data',
        'limit': 'int, default 400; max texts returned',
      },
      httpMethod: 'POST',
      httpPath: '/ui/widget_probe',
      run: (body) async {
        final List<String> wanted = <String>[
          if (body['type'] != null && body['type'].toString().isNotEmpty)
            body['type'].toString(),
          if (body['types'] != null)
            for (final String part in body['types'].toString().split(','))
              if (part.trim().isNotEmpty) part.trim(),
        ];
        final bool withTexts = body['texts'] != false;
        final int limit = body['limit'] is int
            ? body['limit'] as int
            : int.tryParse('${body['limit'] ?? ''}') ?? 400;

        final Map<String, int> counts = <String, int>{
          for (final String name in wanted) name: 0
        };
        final List<String> texts = <String>[];
        final List<Map<String, dynamic>> errors = <Map<String, dynamic>>[];
        void visit(Element element) {
          final String name = element.widget.runtimeType.toString();
          for (final String target in counts.keys.toList()) {
            /// runtimeType keeps generic args (`PopupMenuItem<int>`), so match the
            /// bare class name as well as its generic form.
            if (name == target || name.startsWith('$target<')) {
              counts[target] = counts[target]! + 1;
            }
          }
          final Widget widget = element.widget;
          if (widget is ErrorWidget) {
            final List<String> ancestors = <String>[];
            element.visitAncestorElements((Element ancestor) {
              final String ancestorName =
                  ancestor.widget.runtimeType.toString();
              if (!ancestorName.startsWith('_')) {
                ancestors.add(ancestorName);
              }
              return ancestors.length < 8;
            });
            errors.add(<String, dynamic>{
              'message': widget.message,
              'ancestors': ancestors,
            });
          }
          if (withTexts && texts.length < limit) {
            if (widget is Text && (widget.data?.trim().isNotEmpty ?? false)) {
              texts.add(widget.data!.trim());
            }
          }
          element.visitChildren(visit);
        }

        final Element? root = WidgetsBinding.instance.rootElement;
        if (root != null) {
          visit(root);
        }
        return UiRemoteReply(<String, dynamic>{
          'ok': true,
          'counts': counts,
          'texts': texts,
          'errors': errors,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'setting.open_route',
      description:
          'Open any setting sub page by route. Works with or without the desktop '
          'layout: uses the right column when available, otherwise a normal push.',
      params: const {
        'route':
            'account|eh|style|read|preference|network|download|advanced|performance|'
                'security|about|cloud|mouseWheel|keyboardShortcuts|frameRate|'
                'tapZoneStyle|dailyAutoDownload|tagSets',
      },
      httpMethod: 'POST',
      httpPath: '/setting/open_route',
      run: (body) async {
        final String key = '${body['route'] ?? ''}';
        final String? route = _settingRoutes[key];
        if (route == null) {
          return UiRemoteReply(<String, dynamic>{
            'ok': false,
            'error': 'unknown_route',
            'allowed': _settingRoutes.keys.toList(),
          }, status: 400);
        }

        final DesktopLayoutPageLogic? layout = _requireLayout();
        if (layout == null) {
          toRoute(route);
          await Future<void>.delayed(const Duration(milliseconds: 600));
          return UiRemoteReply(<String, dynamic>{
            'ok': true,
            'route': route,
            'column': 'push',
          });
        }

        final int settingIndex =
            layout.state.icons.indexWhere((i) => i.routeName == Routes.setting);
        SchedulerBinding.instance.addPostFrameCallback((_) {
          layout.revealRightColumnForDetails();
          if (settingIndex >= 0 &&
              layout.state.selectedTabIndex != settingIndex) {
            layout.handleTapTabBarButton(settingIndex);
          }
          toRoute(route);
        });
        await Future<void>.delayed(const Duration(milliseconds: 600));
        return UiRemoteReply(<String, dynamic>{
          'ok': true,
          'route': route,
          'column': 'right',
          'rightRoute': rightRouting.current,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'download.set_gallery_type',
      description:
          'Switch the download page segment: download (任务) / archive (归档) / local (本地).',
      params: const {'type': 'download | archive | local'},
      httpMethod: 'POST',
      httpPath: '/download/set_gallery_type',
      run: (body) async {
        final layout = _requireLayout();
        if (layout == null) {
          return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
              status: 503);
        }
        final String raw = '${body['type'] ?? ''}';
        DownloadPageGalleryType? target;
        for (final DownloadPageGalleryType candidate
            in DownloadPageGalleryType.values) {
          if (candidate.name == raw) {
            target = candidate;
            break;
          }
        }
        if (target == null) {
          return UiRemoteReply(<String, dynamic>{
            'ok': false,
            'error': 'unknown_type',
            'allowed': DownloadPageGalleryType.values
                .map((DownloadPageGalleryType t) => t.name)
                .toList(),
          }, status: 400);
        }
        final int downloadIndex =
            layout.state.icons.indexWhere((i) => i.routeName == Routes.download);
        if (downloadIndex < 0) {
          return const UiRemoteReply(
              {'ok': false, 'error': 'download_tab_missing'},
              status: 500);
        }
        if (layout.state.selectedTabIndex != downloadIndex) {
          layout.handleTapTabBarButton(downloadIndex);
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        final bool applied = await DownloadPageGalleryTypeSwitcher.apply(target);
        SchedulerBinding.instance.scheduleFrame();
        await Future<void>.delayed(const Duration(milliseconds: 900));
        return UiRemoteReply(<String, dynamic>{
          'ok': true,
          'type': target.name,
          'applied': applied,
          'current': DownloadPageGalleryTypeSwitcher.current?.name,
        });
      },
    ));

    registry.register(UiRemoteAction(
      name: 'style.layout_state',
      description: 'Read the configured layout and the one actually in use.',
      params: const {},
      httpMethod: 'POST',
      httpPath: '/style/layout_state',
      run: (_) async => UiRemoteReply(<String, dynamic>{
        'ok': true,
        'layout': styleSetting.layout.value.name,
        'actualLayout': styleSetting.actualLayout.name,
        'desktopLayoutAlive': Get.isRegistered<DesktopLayoutPageLogic>(),
        'width': fullScreenWidth,
      }),
    ));

    registry.register(UiRemoteAction(
      name: 'style.set_layout',
      description:
          'Switch layout mode (desktop / tabletV2 / mobileV2). Does not need the '
          'desktop layout to be alive, so it can be used to come back.',
      params: const {
        'mode': 'desktop | tabletV2 | mobileV2',
      },
      httpMethod: 'POST',
      httpPath: '/style/set_layout',
      run: (body) async {
        final String raw = '${body['mode'] ?? ''}';
        LayoutMode? mode;
        for (final LayoutMode candidate in LayoutMode.values) {
          if (candidate.name == raw) {
            mode = candidate;
            break;
          }
        }
        if (mode == null) {
          return UiRemoteReply(<String, dynamic>{
            'ok': false,
            'error': 'unknown_mode',
            'allowed': LayoutMode.values.map((LayoutMode m) => m.name).toList(),
          }, status: 400);
        }
        styleSetting.saveLayoutMode(mode);
        styleSetting.layout.refresh();
        SchedulerBinding.instance.scheduleFrame();
        await Future<void>.delayed(const Duration(milliseconds: 900));
        return UiRemoteReply(<String, dynamic>{
          'ok': true,
          'layout': styleSetting.layout.value.name,
          'actualLayout': styleSetting.actualLayout.name,
          'desktopLayoutAlive': Get.isRegistered<DesktopLayoutPageLogic>(),
        });
      },
    ));
  }

  static const Map<String, String> _settingRoutes = <String, String>{
    'account': Routes.settingAccount,
    'eh': Routes.settingEH,
    'style': Routes.settingStyle,
    'read': Routes.settingRead,
    'preference': Routes.settingPreference,
    'network': Routes.settingNetwork,
    'download': Routes.settingDownload,
    'advanced': Routes.settingAdvanced,
    'performance': Routes.settingPerformance,
    'security': Routes.settingSecurity,
    'about': Routes.settingAbout,
    'cloud': Routes.settingCloud,
    'mouseWheel': Routes.settingMouseWheel,
    'keyboardShortcuts': Routes.settingKeyboardShortcuts,
    'frameRate': Routes.settingFrameRate,
    'tapZoneStyle': Routes.settingTapZoneStyle,
    'dailyAutoDownload': Routes.dailyAutoDownload,
    'tagSets': Routes.tagSets,
  };

  void _selectDesktopTabNow(DesktopLayoutPageLogic layout, int index) {
    layout.handleTapTabBarButton(index);
    SchedulerBinding.instance.ensureVisualUpdate();
    SchedulerBinding.instance.scheduleFrame();
  }

  DesktopLayoutPageLogic? _requireLayout() {
    if (!Get.isRegistered<DesktopLayoutPageLogic>()) {
      return null;
    }
    return Get.find<DesktopLayoutPageLogic>();
  }

  Future<UiRemoteReply> _runStatsUiSearch(Map<String, dynamic> body) async {
    final layout = _requireLayout();
    if (layout == null) {
      return const UiRemoteReply({'ok': false, 'error': 'layout_not_ready'},
          status: 503);
    }
    String keyword = body['keyword']?.toString() ?? '';
    final metricName = body['metric']?.toString() ?? 'favoriteCount';
    final metric = metricName == 'ratingCount'
        ? StatsRankMetric.ratingCount
        : StatsRankMetric.favoriteCount;
    final timePresetName = body['timePreset']?.toString();
    final wait = body['wait'] != false;
    if (body.containsKey('maxCandidates') || body.containsKey('maxPages')) {
      return const UiRemoteReply(
        {
          'ok': false,
          'error': 'fake_cap_rejected',
          'hint':
              'use /stats_search/ui_search with keyword (+ optional timePreset). No maxCandidates/maxPages.',
        },
        status: 400,
      );
    }

    final statsIndex =
        layout.state.icons.indexWhere((i) => i.name.name == 'statsSearch');
    if (statsIndex >= 0 && layout.state.selectedTabIndex != statsIndex) {
      _selectDesktopTabNow(layout, statsIndex);
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }

    if (!Get.isRegistered<StatsSearchPageLogic>()) {
      Get.put(StatsSearchPageLogic(), permanent: true);
    }
    final statsLogic = Get.find<StatsSearchPageLogic>();

    if (keyword.isEmpty) {
      keyword =
          searchHistoryService.histories.map((h) => h.rawKeyword).firstWhere(
                (k) =>
                    k.trim().isNotEmpty &&
                    !LanguageSearchGuard.keywordContainsLanguageTag(k),
                orElse: () => '',
              );
      if (keyword.isEmpty) {
        keyword = quickSearchService.quickSearchConfigs.keys.firstWhere(
          (k) =>
              k.trim().isNotEmpty &&
              !LanguageSearchGuard.keywordContainsLanguageTag(k),
          orElse: () => '',
        );
      }
    }
    if (keyword.isEmpty) {
      return const UiRemoteReply(
          {'ok': false, 'error': 'need_keyword_or_history'},
          status: 400);
    }
    if (LanguageSearchGuard.keywordContainsLanguageTag(keyword)) {
      return UiRemoteReply(
        {
          'ok': false,
          'error': 'language_tag_banned',
          'hint':
              'Do not search with language: / 语言: tags. Use a non-language keyword.',
          'keyword': keyword,
        },
        status: 400,
      );
    }

    statsLogic.state.searchConfig.keyword = keyword;
    statsLogic.state.searchConfig.language = null;
    statsLogic.state.metric = metric;
    if (timePresetName != null) {
      for (final StatsRankTimePreset p in StatsRankTimePreset.values) {
        if (p.name == timePresetName) {
          statsLogic.state.timePreset = p;
          break;
        }
      }
    }
    statsLogic.update([
      StatsSearchPageLogic.searchFieldId,
      StatsSearchPageLogic.headerId,
      StatsSearchPageLogic.bodyId,
      StatsSearchPageLogic.suggestionBodyId,
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    if (GalleryStatsRankService.to.rankRunning) {
      return const UiRemoteReply(
          {'ok': false, 'error': 'already_running', 'running': true},
          status: 409);
    }

    Future<void> job() => statsLogic.handleSearch();

    if (wait) {
      Object? runError;
      try {
        await job();
      } catch (e) {
        runError = e;
      }
      final ranked = statsLogic.state.rankedGallerys;
      return UiRemoteReply(
        {
          'ok': runError == null &&
              ranked.isNotEmpty &&
              (statsLogic.state.searchConfig.keyword?.isNotEmpty ?? false),
          'error': runError?.toString() ?? statsLogic.state.error,
          'via': 'handleSearch',
          'keywordInBar': statsLogic.state.searchConfig.keyword,
          'timePreset': statsLogic.state.timePreset.name,
          'resultCount': ranked.length,
          'loadingState': statsLogic.state.loadingState.name,
          'bodyType': statsLogic.state.bodyType.name,
          'titles': ranked.take(15).map((e) => e.gallery.title).toList(),
          'probe': GalleryStatsRankService.to.lastProbe?.toJson(),
        },
        status: (runError == null && ranked.isNotEmpty) ? 200 : 500,
      );
    }

    unawaited(() async {
      try {
        await job();
      } catch (e, s) {
        log.error('stats_search/ui_search async failed', e, s);
      }
    }());
    await Future<void>.delayed(const Duration(milliseconds: 80));
    return UiRemoteReply({
      'ok': true,
      'started': true,
      'via': 'handleSearch',
      'keywordInBar': statsLogic.state.searchConfig.keyword,
      'timePreset': statsLogic.state.timePreset.name,
      'running': GalleryStatsRankService.to.rankRunning ||
          statsLogic.state.loadingState == LoadingState.loading,
    });
  }

  Set<int>? _parseGidFilter(dynamic raw) {
    if (raw == null) {
      return null;
    }

    final Set<int> gids = <int>{};

    void collectOne(dynamic value) {
      if (value == null) {
        return;
      }
      final int? parsed = switch (value) {
        int v => v,
        String v => int.tryParse(v.trim()),
        _ => int.tryParse(value.toString().trim()),
      };
      if (parsed != null) {
        gids.add(parsed);
      }
    }

    if (raw is List) {
      for (final dynamic value in raw) {
        collectOne(value);
      }
      return gids.isEmpty ? <int>{} : gids;
    }

    if (raw is String) {
      for (final String part in raw.split(',')) {
        collectOne(part);
      }
      return gids.isEmpty ? <int>{} : gids;
    }

    collectOne(raw);
    return gids.isEmpty ? <int>{} : gids;
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async {
    final raw = await utf8.decoder.bind(request).join();
    if (raw.trim().isEmpty) {
      return {};
    }
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    if (decoded is Map) {
      return decoded.map((k, v) => MapEntry(k.toString(), v));
    }
    return {};
  }

  Future<void> _writeJson(HttpRequest request, Map<String, dynamic> body,
      {int status = 200}) async {
    request.response.statusCode = status;
    request.response.write(jsonEncode(body));
    await request.response.close();
  }
}
