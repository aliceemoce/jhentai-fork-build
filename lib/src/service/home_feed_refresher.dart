import 'package:get/get.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page_logic.dart';
import 'package:jhentai/src/pages/gallery/dashboard/simple/simple_dashboard_page_logic.dart';
import 'package:jhentai/src/pages/gallery/simple/gallery_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop_thumbnail/desktop_thumbnail_search_page_logic.dart';
import 'package:jhentai/src/pages/search/desktop_thumbnail/desktop_thumbnail_search_page_tab_logic.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

/// 当前是否已经有任意一种首页 logic 注册（桌面缩略图搜索页/仪表盘/普通画廊页）。
bool isHomeLogicRegistered() {
  return Get.isRegistered<DashboardPageLogic>() ||
      Get.isRegistered<SimpleDashboardPageLogic>() ||
      Get.isRegistered<GalleryPageLogic>() ||
      Get.isRegistered<DesktopThumbnailSearchPageLogic>();
}

/// 首页是否已经拿到至少一本画廊（用于判断首屏是否还空着）。
bool homeFeedHasGalleries() {
  if (Get.isRegistered<DashboardPageLogic>() && Get.find<DashboardPageLogic>().state.galleries.isNotEmpty) {
    return true;
  }
  if (Get.isRegistered<SimpleDashboardPageLogic>() && Get.find<SimpleDashboardPageLogic>().state.galleries.isNotEmpty) {
    return true;
  }
  if (Get.isRegistered<GalleryPageLogic>() && Get.find<GalleryPageLogic>().state.galleries.isNotEmpty) {
    return true;
  }
  if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
    final DesktopThumbnailSearchPageLogic logic = Get.find<DesktopThumbnailSearchPageLogic>();
    for (final DesktopThumbnailSearchPageTabLogic tab in logic.state.tabLogics) {
      if (tab.state.galleries.isNotEmpty) {
        return true;
      }
    }
  }
  return false;
}

/// Actively re-pulls the home gallery feed, for use right after the proxy has
/// been (re)configured, so a feed that failed / never loaded while the network
/// was not ready does not stay blank.
///
/// Handles the home logics (only one is registered per layout):
/// - [DashboardPageLogic] -> `handleRefreshTotalPage()` (NOT `handleRefresh()`:
///   the dashboard's ranklist / popular sections keep their own loading state,
///   and `handleRefresh()` does not resync them — see the comment on
///   `handleRefreshTotalPage` in `dashboard_page_logic.dart`).
/// - [SimpleDashboardPageLogic] / [GalleryPageLogic] -> `handleRefresh()`,
///   or `loadMore()` when the logic has never loaded a first page.
/// - [DesktopThumbnailSearchPageLogic] -> each already-searched tab ([BasePageLogic])
///   that is blank / error / noData, same refresh rule.
///
/// [force]: when `false` (default) only logics that look blank are refreshed
/// (no galleries yet, or left in `error` / `noData`), which is exactly the
/// white-screen case. Pass `true` to refresh every registered home logic even
/// when it already has data. Either way, a logic with a request already in
/// flight is skipped.
///
/// Returns whether at least one refresh was actually started. Silently returns
/// false when no home logic is registered yet (e.g. during startup) and never
/// throws — failures are logged.
Future<bool> refreshHomeFeed({bool force = false}) async {
  try {
    final List<String> refreshed = <String>[];

    if (Get.isRegistered<DashboardPageLogic>()) {
      final DashboardPageLogic logic = Get.find<DashboardPageLogic>();
      if (_needsRefresh(logic, force)) {
        /// No `loadMore()` fallback needed here: `handleRefreshTotalPage()`
        /// internally calls `handleRefresh()`, which always re-pulls page 1
        /// (cursors are still null when nothing was loaded yet).
        await logic.handleRefreshTotalPage();
        refreshed.add('DashboardPageLogic(handleRefreshTotalPage)');
      }
    }

    if (Get.isRegistered<SimpleDashboardPageLogic>()) {
      final SimpleDashboardPageLogic logic = Get.find<SimpleDashboardPageLogic>();
      if (_needsRefresh(logic, force)) {
        await _refreshBasePageLogic(logic, 'SimpleDashboardPageLogic');
        refreshed.add('SimpleDashboardPageLogic');
      }
    }

    if (Get.isRegistered<GalleryPageLogic>()) {
      final GalleryPageLogic logic = Get.find<GalleryPageLogic>();
      if (_needsRefresh(logic, force)) {
        await _refreshBasePageLogic(logic, 'GalleryPageLogic');
        refreshed.add('GalleryPageLogic');
      }
    }

    if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
      final DesktopThumbnailSearchPageLogic pageLogic = Get.find<DesktopThumbnailSearchPageLogic>();
      for (final DesktopThumbnailSearchPageTabLogic tab in List<DesktopThumbnailSearchPageTabLogic>.of(pageLogic.state.tabLogics)) {
        /// 还没进入搜索态的标签页由它自己的 onReady 初始化，不能抢跑
        /// （onReady 之前 searchConfig 没准备好，loadMore 会用错筛选条件）。
        if (!tab.state.hasSearched) {
          continue;
        }
        if (_needsRefresh(tab, force)) {
          await _refreshBasePageLogic(tab, 'DesktopThumbnailSearchPageTabLogic');
          refreshed.add('DesktopThumbnailSearchPageTabLogic');
        }
      }
    }

    if (refreshed.isEmpty) {
      if (force) {
        log.info('refreshHomeFeed: no home logic needs refresh (force=$force)');
      }
      return false;
    }

    log.info('refreshHomeFeed: refreshed ${refreshed.join(', ')}');
    return true;
  } catch (e, s) {
    log.error('refreshHomeFeed failed', e, s);
    return false;
  }
}

/// 启动首屏空白守护。
///
/// 之前只等 60 秒：两个镜像各自超时（连接 15s + 接收 30s）时首次首页请求
/// 实测要 63 秒才落成 error，60 秒循环已经先退出，界面就永远停在空白刷新图标。
/// 这里改为持续轮询到首页真正出现画廊（最多 10 分钟）：
/// - 请求在飞时不抢跑；
/// - 请求失败落成 error/noData 后自动重拉，失败重试之间等 5 秒；
/// - 任何时候首页出现画廊就立即结束。
Future<void> recoverHomeFeedUntilLoaded({
  Duration maxWait = const Duration(minutes: 10),
  Duration pollInterval = const Duration(seconds: 1),
  Duration retryDelay = const Duration(seconds: 5),
}) async {
  log.info('home feed recovery: started');
  final Stopwatch watch = Stopwatch()..start();
  int retryCount = 0;
  String lastState = '';
  while (watch.elapsed < maxWait) {
    await Future<void>.delayed(pollInterval);
    if (homeFeedHasGalleries()) {
      if (retryCount > 0) {
        log.info('home feed recovery: loaded after $retryCount retries');
      }
      return;
    }
    final String state = describeHomeFeedState();
    if (state != lastState) {
      log.info('home feed recovery: state=$state elapsed=${watch.elapsed.inSeconds}s');
      lastState = state;
    }
    if (!isHomeLogicRegistered()) {
      continue;
    }
    final bool started = await refreshHomeFeed();
    if (!started) {
      continue;
    }
    retryCount++;
    log.info('home feed recovery: refresh #$retryCount triggered');
    if (homeFeedHasGalleries()) {
      log.info('home feed recovery: loaded after $retryCount retries');
      return;
    }
    // 镜像站故障时浏览请求会快速失败（冷却期内 1s 内返回），固定 5 秒重试会让
    // 首页每隔 6 秒弹一次「刷新画廊失败」并刷日志；逐次拉长到 30 秒上限。
    final int backoffSeconds = (retryDelay.inSeconds * retryCount).clamp(retryDelay.inSeconds, 30);
    await Future<void>.delayed(Duration(seconds: backoffSeconds));
  }
  log.warning('home feed recovery: still blank after ${maxWait.inMinutes}min/${retryCount} retries, stop');
}

/// 给恢复循环日志用的一行状态：注册情况 + 各首页 logic 的 loading/refresh/galleries。
String describeHomeFeedState() {
  final List<String> parts = <String>[];
  if (Get.isRegistered<DesktopThumbnailSearchPageLogic>()) {
    final DesktopThumbnailSearchPageLogic pageLogic = Get.find<DesktopThumbnailSearchPageLogic>();
    for (int i = 0; i < pageLogic.state.tabLogics.length; i++) {
      final DesktopThumbnailSearchPageTabLogic tab = pageLogic.state.tabLogics[i];
      parts.add(
        'desktopTab[$i](searched=${tab.state.hasSearched}, loading=${tab.state.loadingState}, '
        'refresh=${tab.state.refreshState}, galleries=${tab.state.galleries.length})',
      );
    }
  } else {
    parts.add('desktopPage=unregistered');
  }
  if (Get.isRegistered<DashboardPageLogic>()) {
    final DashboardPageLogic logic = Get.find<DashboardPageLogic>();
    parts.add('dashboard(loading=${logic.state.loadingState}, refresh=${logic.state.refreshState}, galleries=${logic.state.galleries.length})');
  }
  if (Get.isRegistered<SimpleDashboardPageLogic>()) {
    final SimpleDashboardPageLogic logic = Get.find<SimpleDashboardPageLogic>();
    parts.add('simpleDashboard(loading=${logic.state.loadingState}, refresh=${logic.state.refreshState}, galleries=${logic.state.galleries.length})');
  }
  if (Get.isRegistered<GalleryPageLogic>()) {
    final GalleryPageLogic logic = Get.find<GalleryPageLogic>();
    parts.add('gallery(loading=${logic.state.loadingState}, refresh=${logic.state.refreshState}, galleries=${logic.state.galleries.length})');
  }
  return parts.isEmpty ? 'none' : parts.join('; ');
}

/// Refresh a plain [BasePageLogic] home feed.
///
/// [handleRefresh] re-pulls page 1 (it also resets the pagination cursors and
/// the total count). When the logic never loaded a first page there is nothing
/// to refresh, so fall back to [loadMore].
Future<void> _refreshBasePageLogic(BasePageLogic logic, String name) async {
  final bool neverLoaded = logic.state.loadingState == LoadingState.idle && logic.state.galleries.isEmpty;
  if (neverLoaded) {
    log.info('refreshHomeFeed: $name has no first page yet, loadMore instead');
    await logic.loadMore(checkLoadingState: false);
    return;
  }
  await logic.handleRefresh();
}

/// True when the feed shows nothing useful and is not already loading.
///
/// The loading guards matter: E-Hentai rate-limits aggressively (509), so we
/// must not pile a second request on top of one that is already in flight.
/// ([force] bypasses the "blank" check but never the loading check.)
bool _needsRefresh(BasePageLogic logic, bool force) {
  final bool busy = logic.state.loadingState == LoadingState.loading ||
      logic.state.refreshState == LoadingState.loading;
  if (busy) {
    return false;
  }
  if (force) {
    return true;
  }
  if (logic.state.galleries.isEmpty) {
    return true;
  }
  final LoadingState state = logic.state.loadingState;
  return state == LoadingState.error || state == LoadingState.noData;
}