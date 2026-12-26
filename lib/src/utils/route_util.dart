import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/list_extension.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/routes/eh_page.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/style_setting.dart';

import '../model/jh_layout.dart';
import '../pages/layout/desktop/desktop_layout_page_logic.dart';

bool _isNestedNavigatorReady(int navigatorId) {
  return Get.keys[navigatorId]?.currentContext != null;
}

int _preferredRightNavigatorId() => styleSetting.isInV2Layout ? rightV2 : right;

int _preferredLeftNavigatorId() => styleSetting.isInV2Layout ? leftV2 : left;

int? _resolveNestedNavigatorId(int preferredId) {
  return _isNestedNavigatorReady(preferredId) ? preferredId : null;
}

/// When the desktop right column is hidden (full-width left tab), nested id=2
/// is unmounted — push on the root navigator instead of throwing.
Future<T?>? _toNamedWithNestedFallback<T>({
  required String routeName,
  required int preferredNestedId,
  dynamic arguments,
  bool preventDuplicates = true,
  Map<String, String>? parameters,
}) {
  final int? nestedId = _resolveNestedNavigatorId(preferredNestedId);
  if (nestedId == null) {
    return Get.toNamed(
      routeName,
      arguments: arguments,
      preventDuplicates: preventDuplicates,
      parameters: parameters,
    );
  }

  return Get.toNamed(
    routeName,
    arguments: arguments,
    id: nestedId,
    preventDuplicates: preventDuplicates,
    parameters: parameters,
  );
}

/// adaptive to different layout
Future<T?>? toRoute<T>(
  String routeName, {
  dynamic arguments,
  bool preventDuplicates = true,
  bool? offAllBefore,
  Map<String, String>? parameters,
  int? id,
}) {
  EHPage page = Routes.pages.firstWhere((page) => page.name == routeName);

  /// only one [Route]
  if (styleSetting.isInMobileLayout || page.side == Side.fullScreen || id == fullScreen) {
    return Get.toNamed(
      routeName,
      arguments: arguments,
      preventDuplicates: preventDuplicates,
      parameters: parameters,
    );
  }

  if (page.side == Side.left) {
    if (styleSetting.layout.value == LayoutMode.desktop) {
      DesktopLayoutPageLogic logic = Get.find<DesktopLayoutPageLogic>();

      int? tabIndex = logic.state.icons.firstIndexWhereOrNull((icon) => icon.routeName == routeName);
      if (tabIndex != null) {
        logic.handleTapTabBarButton(tabIndex);
        return Future.value(null);
      } else {
        return _toNamedWithNestedFallback(
          routeName: routeName,
          preferredNestedId: left,
          arguments: arguments,
          parameters: parameters,
          preventDuplicates: preventDuplicates,
        );
      }
    }

    /// left [Route]
    return _toNamedWithNestedFallback(
      routeName: routeName,
      preferredNestedId: _preferredLeftNavigatorId(),
      arguments: arguments,
      preventDuplicates: preventDuplicates,
      parameters: parameters,
    );
  }

  final int preferredRightId = _preferredRightNavigatorId();
  final int? nestedRightId = _resolveNestedNavigatorId(preferredRightId);

  if (offAllBefore ?? page.offAllBefore) {
    if (nestedRightId != null) {
      Get.until(
        (route) => route.settings.name == Routes.blank,
        id: nestedRightId,
      );

      Get.engine.addPostFrameCallback((_) {
        Get.toNamed(
          routeName,
          arguments: arguments,
          id: nestedRightId,
          parameters: parameters,
          preventDuplicates: preventDuplicates,
        );
      });
    } else {
      return Get.toNamed(
        routeName,
        arguments: arguments,
        preventDuplicates: preventDuplicates,
        parameters: parameters,
      );
    }

    return null;
  }

  /// right [Route]
  if (preventDuplicates && isRouteAtTop(routeName)) {
    return null;
  }

  return _toNamedWithNestedFallback(
    routeName: routeName,
    preferredNestedId: preferredRightId,
    arguments: arguments,
    preventDuplicates: preventDuplicates,
    parameters: parameters,
  );
}

/// 解析 [backRoute] 该在哪个 navigator 上弹栈。
///
/// 侧栏页面正常应压在嵌套 navigator（left/right）里；但启动参数深链等场景下，
/// 首帧时嵌套 navigator 还没构建，[toRoute] 会退回根 navigator 压页。
/// 此时若仍按侧别对未挂载的嵌套 key 调 `Get.back`，GetX 会抛
/// `You are trying to use contextless navigation without a GetMaterialApp or Get.key.`
/// 并中断调用方后续跳转（例如图片页深链卡在加载态）。
/// 所以：首选嵌套 navigator 未挂载时退回根 navigator；根 navigator 也不能弹时跳过本次返回。
@visibleForTesting
({bool shouldPop, int? id}) resolveBackRouteTarget({
  required String? currentRoute,
  required bool isInMobileLayout,
  required bool isInV2Layout,
  required bool Function(int id) isNestedNavigatorReady,
  required bool isRootNavigatorReady,
  required bool canRootPop,
}) {
  Side side = Routes.pages.firstWhereOrNull((page) => page.name == currentRoute)?.side ?? Side.fullScreen;

  int? preferredId;
  if (!isInMobileLayout) {
    if (side == Side.left) {
      preferredId = isInV2Layout ? leftV2 : left;
    } else if (side == Side.right) {
      preferredId = isInV2Layout ? rightV2 : right;
    }
  }

  if (preferredId != null && isNestedNavigatorReady(preferredId)) {
    return (shouldPop: true, id: preferredId);
  }

  if (!isRootNavigatorReady || !canRootPop) {
    return (shouldPop: false, id: null);
  }

  return (shouldPop: true, id: null);
}

/// pop current route
void backRoute<T>({
  String? currentRoute,
  T? result,
  bool closeOverlays = false,
  bool canPop = true,
}) {
  final target = resolveBackRouteTarget(
    currentRoute: currentRoute,
    isInMobileLayout: styleSetting.isInMobileLayout,
    isInV2Layout: styleSetting.isInV2Layout,
    isNestedNavigatorReady: _isNestedNavigatorReady,
    isRootNavigatorReady: Get.key.currentContext != null,
    canRootPop: Get.key.currentState?.canPop() ?? false,
  );

  if (!target.shouldPop) {
    log.warning('backRoute skipped: no mounted poppable navigator, currentRoute=$currentRoute');
    return;
  }

  return Get.back(
    result: result,
    closeOverlays: closeOverlays,
    canPop: canPop,
    id: target.id,
  );
}

/// pop current active route triggered by esc or fifth button or system back button
void popLeftRoute<T>({
  T? result,
  bool closeOverlays = false,
  bool canPop = true,
}) {
  return Get.back(
    result: result,
    closeOverlays: closeOverlays,
    canPop: canPop,
    id: styleSetting.isInMobileLayout
        ? null
        : styleSetting.isInV2Layout
            ? leftV2
            : left,
  );
}

/// pop current active right route triggered by esc or fifth button or system back button

void popRightRoute<T>({
  T? result,
  bool closeOverlays = false,
  bool canPop = true,
}) {
  return Get.back(
    result: result,
    closeOverlays: closeOverlays,
    canPop: canPop,
    id: styleSetting.isInMobileLayout
        ? null
        : styleSetting.isInV2Layout
            ? rightV2
            : right,
  );
}

/// pop current route and push a new route
Future<T?>? offRoute<T>(
  String routeName, {
  dynamic arguments,
  bool preventDuplicates = true,
  Map<String, String>? parameters,
}) {
  Side side = Routes.pages.firstWhereOrNull((page) => page.name == routeName)?.side ?? Side.fullScreen;

  return Get.offNamed(
    routeName,
    arguments: arguments,
    id: styleSetting.isInMobileLayout
        ? null
        : side == Side.left
            ? styleSetting.isInV2Layout
                ? leftV2
                : left
            : side == Side.right
                ? styleSetting.isInV2Layout
                    ? rightV2
                    : right
                : null,
    preventDuplicates: preventDuplicates,
    parameters: parameters,
  );
}

/// pop routes until [predicate] match
void untilRoute({String? currentRoute, required RoutePredicate predicate}) {
  Side side = Routes.pages.firstWhereOrNull((page) => page.name == currentRoute)?.side ?? Side.fullScreen;

  return Get.until(
    predicate,
    id: styleSetting.isInMobileLayout
        ? null
        : side == Side.left
            ? styleSetting.isInV2Layout
                ? leftV2
                : left
            : side == Side.right
                ? styleSetting.isInV2Layout
                    ? rightV2
                    : right
                : null,
  );
}

/// pop all pages in right screen if exists
///
/// 本地保留：把左右两个右侧屏（V1/V2）都退回空白页。上游只保留了
/// [untilRoute2DesktopHomePage]，桌面双栏之外的分支仍需要这一条。
void untilRoute2BlankPage() {
  if (Get.keys.containsKey(right) && Get.keys[right]?.currentContext != null) {
    Get.until((route) => route.settings.name == Routes.blank, id: right);
  }

  if (Get.keys.containsKey(rightV2) && Get.keys[rightV2]?.currentContext != null) {
    Get.until((route) => route.settings.name == Routes.blank, id: rightV2);
  }
}

/// pop all pages in right screen if exists
void untilRoute2DesktopHomePage() {
  Get.until((route) => route.settings.name == Routes.desktopHome, id: left);
}

/// check if route with [routeName] is at top
bool isRouteAtTop(String routeName) {
  Side side = Routes.pages.firstWhereOrNull((page) => page.name == routeName)?.side ?? Side.fullScreen;

  if (styleSetting.isInMobileLayout || side == Side.fullScreen) {
    return Get.currentRoute == routeName;
  }

  if (side == Side.left) {
    if (styleSetting.actualLayout == LayoutMode.desktop) {
      DesktopLayoutPageLogic logic = Get.find<DesktopLayoutPageLogic>();
      return logic.state.icons[logic.state.selectedTabIndex].routeName == routeName || leftRouting.current == routeName;
    }
    return leftRouting.current == routeName;
  }

  return rightRouting.current == routeName;
}

/// Switch layout mode, and move the pages opened in the old layout into the navigators of the new layout.
///
/// Pages live in different navigators in different layouts: the root navigator in mobile layout, [leftV2] & [rightV2] in tablet
/// layout, [left] & [right] in desktop layout. Switching layout only replaces the layout widget in [HomePage], so pages opened
/// before would stay where they are, e.g. setting pages opened in mobile layout would keep covering the new tablet layout in full
/// screen until they are popped. So pop them from the old navigators and push them again into the new ones, they will be rebuilt.
Future<void> switchLayoutMode(LayoutMode layoutMode) => _saveLayoutSetting(() => styleSetting.saveLayoutMode(layoutMode));

Future<void> switchLayoutFollowOrientation(bool followOrientation) =>
    _saveLayoutSetting(() => styleSetting.saveLayoutFollowOrientation(followOrientation));

Future<void> switchPortraitLayoutMode(LayoutMode layoutMode) => _saveLayoutSetting(() => styleSetting.savePortraitLayout(layoutMode));

Future<void> switchLandscapeLayoutMode(LayoutMode layoutMode) => _saveLayoutSetting(() => styleSetting.saveLandscapeLayout(layoutMode));

/// [save] updates the setting value synchronously before persisting it, so the new layout can be resolved right after it's called.
Future<void> _saveLayoutSetting(Future<void> Function() save) async {
  Future<void> saveFuture = save();
  relayout();
  await saveFuture;
}

/// Re-resolve the layout to apply, e.g. after layout settings changed or the window was resized or rotated, and move the opened
/// pages into the new layout if it changes.
///
/// Must be called before [HomePage] rebuilds, because nested navigators of the old layout are disposed then.
void relayout() {
  LayoutMode oldLayout = styleSetting.actualLayout;
  LayoutMode newLayout = resolveLayoutToApply();
  if (oldLayout == newLayout) {
    return;
  }

  log.info('Relayout from ${oldLayout.name} to ${newLayout.name}');

  List<RouteSettings> openedRoutes = _popOpenedRoutes(oldLayout);
  styleSetting.actualLayout = newLayout;
  if (openedRoutes.isNotEmpty) {
    _pushOpenedRoutesAfterLayoutBuilt(openedRoutes, newLayout);
  }
}

/// The layout [HomePage] should build now.
///
/// It's kept unchanged while full screen pages like read page cover [HomePage], because pages opened below them can't be moved, e.g.
/// details page would be pushed above read page when rotating from tablet layout to mobile layout. [FullScreenPageObserver] calls
/// [relayout] after they are popped.
LayoutMode resolveLayoutToApply() {
  /// always read the observable settings so that [Obx] in [HomePage] can subscribe to them
  LayoutMode layout = styleSetting.resolveActualLayout(styleSetting.preferredLayout);
  return FullScreenPageObserver.hasFullScreenPage ? styleSetting.actualLayout : layout;
}

/// Track full screen pages except [Routes.home] in root navigator, see [resolveLayoutToApply].
class FullScreenPageObserver extends NavigatorObserver {
  static final Set<Route> _fullScreenPages = {};

  /// The last full screen page has been popped but [relayout] hasn't run yet.
  ///
  /// [HomePage] becomes onstage and is laid out again in the frame the page is popped, before the post frame callback calling [relayout].
  /// If the window was resized or rotated while the page was open, [HomePage] would rebuild with the new layout then, disposing the
  /// nested navigators of the old layout together with the pages opened in them, e.g. details page. So keep the old layout until
  /// [relayout] has moved them.
  static bool _relayoutPending = false;

  /// Bumped after [_relayoutPending] is reset to rebuild [HomePage], not changing [_relayoutPending] directly because observer callbacks
  /// may be called while building.
  static final RxInt _relayoutCount = 0.obs;

  static bool get hasFullScreenPage {
    /// let [Obx] in [HomePage] subscribe to it
    _relayoutCount.value;
    return _relayoutPending || _fullScreenPages.isNotEmpty;
  }

  @override
  void didPush(Route route, Route? previousRoute) => _add(route);

  @override
  void didPop(Route route, Route? previousRoute) => _remove(route);

  @override
  void didRemove(Route route, Route? previousRoute) => _remove(route);

  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    if (newRoute != null) {
      _add(newRoute);
    }
    if (oldRoute != null) {
      _remove(oldRoute);
    }
  }

  void _add(Route route) {
    if (route is PageRoute && route.settings.name?.split('?')[0] != Routes.home && _sideOfRoute(route.settings.name) == Side.fullScreen) {
      _fullScreenPages.add(route);
    }
  }

  void _remove(Route route) {
    if (_fullScreenPages.remove(route) && _fullScreenPages.isEmpty && !_relayoutPending) {
      _relayoutPending = true;

      /// navigator is locked in observer callbacks
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _relayoutPending = false;

        /// another full screen page has been pushed in the meantime, it will relayout after that page is popped
        if (_fullScreenPages.isEmpty) {
          relayout();
        }

        /// [relayout] only updates [StyleSetting.actualLayout], rebuild [HomePage] to apply it
        _relayoutCount.value++;
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }
}

/// Pop pages opened in [layout], return their settings in the order they were pushed, left side pages first.
List<RouteSettings> _popOpenedRoutes(LayoutMode layout) {
  if (layout == LayoutMode.mobileV2 || layout == LayoutMode.mobile) {
    return _popRoutesAbove(Routes.home);
  }
  if (layout == LayoutMode.tabletV2 || layout == LayoutMode.tablet) {
    return [..._popRoutesAbove(Routes.mobileLayoutV2, id: leftV2), ..._popRoutesAbove(Routes.blank, id: rightV2)];
  }
  return [..._popRoutesAbove(Routes.desktopHome, id: left), ..._popRoutesAbove(Routes.blank, id: right)];
}

/// Pop pages above [baseRouteName] in navigator [id], return their settings in the order they were pushed.
List<RouteSettings> _popRoutesAbove(String baseRouteName, {int? id}) {
  if (id != null && Get.keys[id]?.currentState == null) {
    return [];
  }

  List<RouteSettings> routes = [];
  bool reachedBase = false;
  Get.until(
    (route) {
      if (route.isFirst || route.settings.name == baseRouteName) {
        reachedBase = true;
        return true;
      }

      Side? side = _sideOfRoute(route.settings.name);

      /// full screen pages like read page stay in the root navigator in every layout
      if (side == Side.fullScreen) {
        return true;
      }

      /// routes that are not pages, e.g. dialogs, are just popped
      if (side != null) {
        routes.insert(0, route.settings);
      }
      return false;
    },
    id: id,
  );

  /// they were opened above a full screen page which can't be moved, so put them back
  if (!reachedBase) {
    _pushRoutesOneByOne(routes, (route) => Get.toNamed(route.name!, arguments: route.arguments, id: id, preventDuplicates: false));
    return [];
  }

  return routes;
}

/// Push [routes] into the navigators of [layout] after [HomePage] has built it.
void _pushOpenedRoutesAfterLayoutBuilt(List<RouteSettings> routes, LayoutMode layout, {int retry = 0}) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_isLayoutBuilt(layout)) {
      _pushOpenedRoutes(routes, layout);
    } else if (retry < 10) {
      _pushOpenedRoutesAfterLayoutBuilt(routes, layout, retry: retry + 1);
    } else if (_isLayoutBuilt(styleSetting.actualLayout)) {
      /// layout changed again in the meantime, e.g. window resized
      _pushOpenedRoutes(routes, styleSetting.actualLayout);
    }
  });
  WidgetsBinding.instance.ensureVisualUpdate();
}

bool _isLayoutBuilt(LayoutMode layout) {
  if (styleSetting.actualLayout != layout) {
    return false;
  }
  if (layout == LayoutMode.mobileV2 || layout == LayoutMode.mobile) {
    return true;
  }
  if (layout == LayoutMode.tabletV2 || layout == LayoutMode.tablet) {
    return Get.keys[leftV2]?.currentState != null && Get.keys[rightV2]?.currentState != null;
  }
  return Get.keys[left]?.currentState != null && Get.keys[right]?.currentState != null;
}

void _pushOpenedRoutes(List<RouteSettings> routes, LayoutMode layout) {
  bool inMobileLayout = layout == LayoutMode.mobileV2 || layout == LayoutMode.mobile;
  bool inTabletLayout = layout == LayoutMode.tabletV2 || layout == LayoutMode.tablet;

  /// setting list is a tab rather than a page in desktop layout, select it to show it beside setting pages
  if (layout == LayoutMode.desktop && routes.first.name!.startsWith(Routes.settingPrefix)) {
    toRoute(Routes.setting);
  }

  _pushRoutesOneByOne(routes, (route) {
    if (inMobileLayout) {
      Get.toNamed(route.name!, arguments: route.arguments, preventDuplicates: false);
    } else if (_sideOfRoute(route.name) == Side.left) {
      /// left pages may be tabs in desktop layout, which [toRoute] handles
      toRoute(route.name!, arguments: route.arguments, preventDuplicates: false);
    } else {
      /// not [toRoute], which pushes pages with [EHPage.offAllBefore] in the next frame and would break the order
      Get.toNamed(route.name!, arguments: route.arguments, id: inTabletLayout ? rightV2 : right, preventDuplicates: false);
    }
  });
}

/// Pages read global [Get.arguments] when they are built in the next frame, so push them one frame after another.
void _pushRoutesOneByOne(List<RouteSettings> routes, void Function(RouteSettings route) push) {
  if (routes.isEmpty) {
    return;
  }

  push(routes.first);

  if (routes.length > 1) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _pushRoutesOneByOne(routes.sublist(1), push));
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

Side? _sideOfRoute(String? routeName) {
  return Routes.pages.firstWhereOrNull((page) => page.name == routeName?.split('?')[0])?.side;
}
