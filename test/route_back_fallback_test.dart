import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/pages/home_page.dart' show right, rightV2;
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/utils/route_util.dart';

void main() {
  group('resolveBackRouteTarget', () {
    test('移动布局：走根 navigator', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.imagePage,
        isInMobileLayout: true,
        isInV2Layout: false,
        isNestedNavigatorReady: (_) => true,
        isRootNavigatorReady: true,
        canRootPop: true,
      );
      expect(target.shouldPop, isTrue);
      expect(target.id, isNull);
    });

    test('桌面 V1：右侧嵌套 navigator 已挂载时在 right 上弹栈', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.imagePage,
        isInMobileLayout: false,
        isInV2Layout: false,
        isNestedNavigatorReady: (id) => id == right,
        isRootNavigatorReady: true,
        canRootPop: true,
      );
      expect(target.shouldPop, isTrue);
      expect(target.id, right);
    });

    test('桌面 V2：右侧嵌套 navigator 已挂载时在 rightV2 上弹栈', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.imagePage,
        isInMobileLayout: false,
        isInV2Layout: true,
        isNestedNavigatorReady: (id) => id == rightV2,
        isRootNavigatorReady: true,
        canRootPop: true,
      );
      expect(target.shouldPop, isTrue);
      expect(target.id, rightV2);
    });

    test('启动深链：嵌套 right 未挂载时不向未挂载 key 弹栈，退回根 navigator', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.imagePage,
        isInMobileLayout: false,
        isInV2Layout: false,
        isNestedNavigatorReady: (_) => false,
        isRootNavigatorReady: true,
        canRootPop: true,
      );
      expect(target.shouldPop, isTrue);
      expect(target.id, isNull);
    });

    test('嵌套与根 navigator 都不可弹栈时跳过，不抛 contextless 异常', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.imagePage,
        isInMobileLayout: false,
        isInV2Layout: false,
        isNestedNavigatorReady: (_) => false,
        isRootNavigatorReady: true,
        canRootPop: false,
      );
      expect(target.shouldPop, isFalse);
    });

    test('根 navigator 未就绪时跳过', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.imagePage,
        isInMobileLayout: true,
        isInV2Layout: false,
        isNestedNavigatorReady: (_) => false,
        isRootNavigatorReady: false,
        canRootPop: true,
      );
      expect(target.shouldPop, isFalse);
    });

    test('左侧页面嵌套未挂载时退回根 navigator', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.gallery,
        isInMobileLayout: false,
        isInV2Layout: false,
        isNestedNavigatorReady: (id) => id == right,
        isRootNavigatorReady: true,
        canRootPop: true,
      );
      expect(target.shouldPop, isTrue);
      expect(target.id, isNull);
    });

    test('全屏页面始终在根 navigator 弹栈', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.read,
        isInMobileLayout: false,
        isInV2Layout: false,
        isNestedNavigatorReady: (_) => true,
        isRootNavigatorReady: true,
        canRootPop: true,
      );
      expect(target.shouldPop, isTrue);
      expect(target.id, isNull);
    });

    test('未知路由按全屏处理走根 navigator', () {
      final target = resolveBackRouteTarget(
        currentRoute: '/not-exist-route',
        isInMobileLayout: false,
        isInV2Layout: false,
        isNestedNavigatorReady: (_) => true,
        isRootNavigatorReady: true,
        canRootPop: true,
      );
      expect(target.shouldPop, isTrue);
      expect(target.id, isNull);
    });

    test('V1 布局即使 V2 嵌套就绪也不应选 rightV2', () {
      final target = resolveBackRouteTarget(
        currentRoute: Routes.imagePage,
        isInMobileLayout: false,
        isInV2Layout: false,
        isNestedNavigatorReady: (id) => id == rightV2,
        isRootNavigatorReady: true,
        canRootPop: true,
      );
      expect(target.shouldPop, isTrue);
      expect(target.id, isNull);
    });
  });
}