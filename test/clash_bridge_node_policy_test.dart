import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mihomo_proxy_pool.dart';
import 'package:jhentai/src/setting/network_setting.dart';

class _FakePoolController implements MihomoPoolController {
  _FakePoolController(this.nodes);

  final List<ProxyNodeSpec> nodes;
  bool alive = true;
  int ensureCalls = 0;

  @override
  int? get pid => 12345;

  @override
  String? get configPath => 'fake/config.yaml';

  @override
  String? get profileName => '测试机场';

  @override
  Future<MihomoPoolStartResult> ensureStarted({
    String? vergeDirPath,
    int basePort = 27901,
  }) async {
    ensureCalls++;
    alive = true;
    return MihomoPoolStartResult(
      ok: true,
      profileName: profileName,
      configPath: configPath,
      pid: pid,
      nodes: nodes,
    );
  }

  @override
  Future<bool> isAlive() async => alive;

  @override
  Future<void> stop() async {
    alive = false;
  }
}

List<ProxyNodeSpec> _makeNodes(List<String> names, {int basePort = 27901}) {
  return List<ProxyNodeSpec>.generate(
    names.length,
    (int i) => ProxyNodeSpec(
      name: names[i],
      type: 'vless',
      server: 'server-$i.example.com',
      port: 443,
      localPort: basePort + i,
      rawProxy: <String, dynamic>{'name': names[i], 'type': 'vless'},
    ),
  );
}

void main() {
  setUpAll(() async {
    final Directory dir = await Directory.systemTemp.createTemp('jhentai_policy_test_');
    log.logDirPath = dir.path;
  });

  test('按真实出口 IP 去重与共享封禁冷却，避免在同 IP 节点间反复撞限流', () async {
    final List<ProxyNodeSpec> specs = _makeNodes(<String>['alias-A1', 'alias-A2', 'unique-B']);
    final _FakePoolController controller = _FakePoolController(specs);
    final ClashBridgeService service = ClashBridgeService(poolController: controller);

    final Map<int, String> portToIp = <int, String>{
      27901: '134.195.101.187',
      27902: '134.195.101.187', // 与 alias-A1 同真实出口 IP
      27903: '208.87.242.77',
    };
    final Map<int, SiteUsabilityResult> portResults = <int, SiteUsabilityResult>{
      27901: SiteUsabilityResult(
        status: SiteUsabilityStatus.usable,
        latencyMs: 90,
        siteUrl: ClashBridgeService.defaultSiteProbeUrl,
        checkedAt: DateTime.now(),
      ),
      27902: SiteUsabilityResult(
        status: SiteUsabilityStatus.usable,
        latencyMs: 95,
        siteUrl: ClashBridgeService.defaultSiteProbeUrl,
        checkedAt: DateTime.now(),
      ),
      27903: SiteUsabilityResult(
        status: SiteUsabilityStatus.usable,
        latencyMs: 140,
        siteUrl: ClashBridgeService.defaultSiteProbeUrl,
        checkedAt: DateTime.now(),
      ),
    };

    service.portExitIpProbe = (int port) async => portToIp[port];
    service.portSiteUsabilityProbe = (int port) async => portResults[port]!;

    final Map<String, dynamic> init = await service.setupJhentaiOnly();
    expect(init['ok'], isTrue);
    expect(service.currentNode, 'alias-A1');
    expect(service.activePort, 27901);
    expect(service.uniqueExitIpCount, 2);

    // alias-A1 被封 54 分钟 -> 必须绕过同 IP 的 alias-A2，直接切换到 unique-B (:27903)
    final bool switched = await service.forceSwitchNode(cooldown: const Duration(minutes: 54));
    expect(switched, isTrue);
    expect(service.currentNode, 'unique-B');
    expect(service.activePort, 27903);

    final Map<String, dynamic> ns = await service.buildNodeStates(refreshDelays: false);
    expect(ns['uniqueExitIpCount'], 2);
    expect(ns['bufferingExitIpCount'], 1);
    expect(ns['bufferingCount'], 2, reason: '同 IP 的两个节点应当一起变为缓冲中');
    expect(ns['availableCount'], 1);

    final List<Map<String, dynamic>> nodes = (ns['nodes'] as List).cast<Map<String, dynamic>>();
    final Map<String, dynamic> a2 = nodes.firstWhere((Map<String, dynamic> m) => m['name'] == 'alias-A2');
    expect(a2['state'], 'buffering');
    expect((a2['recoverRemainingSeconds'] as int), greaterThan(53 * 60));
  });

  test('并行探测严格区分真可用、Sad Panda 与 error，且 error 绝不伪装成缓冲冷却', () async {
    final List<ProxyNodeSpec> specs = _makeNodes(<String>['n_error', 'n_sad', 'n_ok']);
    final _FakePoolController controller = _FakePoolController(specs);
    final ClashBridgeService service = ClashBridgeService(poolController: controller);

    final List<int> probedPorts = <int>[];
    service.portExitIpProbe = (int port) async => '10.0.0.$port';
    service.portSiteUsabilityProbe = (int port) async {
      probedPorts.add(port);
      if (port == 27901) {
        return SiteUsabilityResult(
          status: SiteUsabilityStatus.error,
          latencyMs: 0,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
          detail: 'connectTimeout 8000ms',
        );
      }
      if (port == 27902) {
        return SiteUsabilityResult(
          status: SiteUsabilityStatus.sadPanda,
          latencyMs: 210,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
          detail: 'igneous=mystery',
        );
      }
      return SiteUsabilityResult(
        status: SiteUsabilityStatus.usable,
        latencyMs: 320,
        siteUrl: ClashBridgeService.defaultSiteProbeUrl,
        checkedAt: DateTime.now(),
      );
    };

    final Map<String, dynamic> res = await service.setupJhentaiOnly();
    expect(res['ok'], isTrue);
    expect(service.currentNode, 'n_ok');
    expect(service.activePort, 27903);
    expect(probedPorts.toSet(), <int>{27901, 27902, 27903});

    final Map<String, dynamic> ns = await service.buildNodeStates(refreshDelays: false);
    expect(ns['availableCount'], 1);
    expect(ns['sadPandaCount'], 1);
    expect(ns['errorCount'], 1);
    expect(ns['bufferingCount'], 0, reason: 'error 和 Sad Panda 严禁伪造为缓冲冷却');
    expect(service.earliestCooldownRemaining(), isNull);
  });

  test('按来源精准归因：迟到的旧节点封禁响应只冷却旧节点，绝不连坐新节点', () async {
    final List<ProxyNodeSpec> specs = _makeNodes(<String>['n1', 'n2', 'n3']);
    final _FakePoolController controller = _FakePoolController(specs);
    final ClashBridgeService service = ClashBridgeService(poolController: controller);

    int activeCallbackCount = 0;
    int? lastCallbackPort;
    service.onActivePortChanged = (int port) {
      activeCallbackCount++;
      lastCallbackPort = port;
    };
    service.portExitIpProbe = (int port) async => '198.51.100.${port - 27900}';
    service.portSiteUsabilityProbe = (int port) async => SiteUsabilityResult(
          status: SiteUsabilityStatus.usable,
          latencyMs: port == 27901 ? 80 : (port == 27902 ? 100 : 120),
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
        );

    await service.setupJhentaiOnly();
    expect(service.currentNode, 'n1');
    expect(lastCallbackPort, 27901);

    // n1 遇到 509 -> 切换到 n2 (:27902)
    expect(
      await service.forceSwitchNode(
        cooldown: const Duration(hours: 2),
        originNode: 'n1',
        originPort: 27901,
        originExitIp: '198.51.100.1',
      ),
      isTrue,
    );
    expect(service.currentNode, 'n2');
    expect(activeCallbackCount, 2);

    // 同一时刻来自旧端口 27901 (n1) 的另外 3 条迟到限流响应到达
    for (int i = 0; i < 3; i++) {
      await service.reportBanFromOrigin(
        nodeName: 'n1',
        port: 27901,
        exitIp: '198.51.100.1',
        cooldown: const Duration(hours: 3),
      );
      expect(
        await service.forceSwitchNode(
          cooldown: const Duration(hours: 3),
          originNode: 'n1',
          originPort: 27901,
          originExitIp: '198.51.100.1',
        ),
        isTrue,
      );
    }

    // 必须依然停留在健康的 n2 (:27902)，绝不连坐切到 n3 或耗尽节点！
    expect(service.currentNode, 'n2');
    expect(service.activePort, 27902);
    expect(activeCallbackCount, 2);

    final Map<String, dynamic> ns = await service.buildNodeStates(refreshDelays: false);
    expect(ns['availableCount'], 2); // n2, n3
    expect(ns['bufferingCount'], 1); // n1
  });

  test('全部节点均在缓冲或不可用时绝不兜底，并返回包含恢复时间的诊断文案', () async {
    final List<ProxyNodeSpec> specs = _makeNodes(<String>['n1', 'n2']);
    final _FakePoolController controller = _FakePoolController(specs);
    final ClashBridgeService service = ClashBridgeService(poolController: controller);

    service.portExitIpProbe = (int port) async => '203.0.113.${port - 27900}';
    service.portSiteUsabilityProbe = (int port) async => SiteUsabilityResult(
          status: SiteUsabilityStatus.usable,
          latencyMs: port == 27901 ? 80 : 120,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
        );

    await service.setupJhentaiOnly();
    expect(service.currentNode, 'n1');

    // n1 封 2 小时 -> 切到 n2
    expect(await service.forceSwitchNode(cooldown: const Duration(hours: 2)), isTrue);
    expect(service.currentNode, 'n2');

    // n2 封 45 分钟 -> 全部不可用，拒绝再切回 n1，返回 false
    expect(await service.forceSwitchNode(cooldown: const Duration(minutes: 45)), isFalse);
    expect(service.configured, isFalse);

    final Duration? earliest = service.earliestCooldownRemaining();
    expect(earliest, isNotNull);
    expect(earliest!.inMinutes, inInclusiveRange(44, 45));

    final String diag = await service.formatFailureDiagnosis();
    expect(diag, contains('所有 2 节点(2 独立出口IP)均不可用'));
    expect(diag, contains('最早恢复「n2」'));
  });

  test('全部节点探测失败时不得把不可用池端口写入网络设置，应回退系统代理', () async {
    final List<ProxyNodeSpec> specs = _makeNodes(<String>['bad1', 'bad2']);
    final _FakePoolController controller = _FakePoolController(specs);
    final ClashBridgeService service = ClashBridgeService(poolController: controller);
    service.portExitIpProbe = (int port) async => null;
    service.portSiteUsabilityProbe = (int port) async => SiteUsabilityResult(
          status: SiteUsabilityStatus.error,
          latencyMs: 0,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
          detail: 'connectTimeout 8000ms',
        );
    networkSetting.proxyType.value = JProxyType.http;
    networkSetting.proxyAddress.value = '127.0.0.1:27901';

    final Map<String, dynamic> res = await service.setupJhentaiOnly();
    expect(res['ok'], isFalse);
    expect(service.activePort, isNull);
    expect(networkSetting.proxyType.value, JProxyType.system);
    expect(networkSetting.proxyAddress.value, '');
  });

  test('_probeAllLocked 按真出口 IP 去重：5 个端口共享 2 个公网 IP 仅触发 2 次站点探测', () async {
    final List<ProxyNodeSpec> specs = _makeNodes(<String>['p1', 'p2', 'p3', 'p4', 'p5']);
    final _FakePoolController controller = _FakePoolController(specs);
    final ClashBridgeService service = ClashBridgeService(poolController: controller);

    final Map<int, String> portToIp = <int, String>{
      27901: '134.195.101.188',
      27902: '134.195.101.188',
      27903: '134.195.101.188',
      27904: '112.120.24.151',
      27905: '112.120.24.151',
    };
    final List<int> probedSitePorts = <int>[];
    service.portExitIpProbe = (int port) async => portToIp[port];
    service.portSiteUsabilityProbe = (int port) async {
      probedSitePorts.add(port);
      return SiteUsabilityResult(
        status: SiteUsabilityStatus.usable,
        latencyMs: port == 27904 ? 95 : 150,
        siteUrl: ClashBridgeService.defaultSiteProbeUrl,
        checkedAt: DateTime.now(),
      );
    };

    final Map<String, dynamic> init = await service.setupJhentaiOnly();
    expect(init['ok'], isTrue);
    expect(probedSitePorts.length, 2, reason: '每个独立公网出口 IP 仅应探测 1 次目标站点');
    final Map<String, dynamic> ns = await service.buildNodeStates(refreshDelays: false);
    expect(ns['availableCount'], 5);
    expect(ns['uniqueExitIpCount'], 2);
  });

  test('handleNetworkFailure 在当前活跃出口仍可用时不切换端口且不触发连接池重置，且未知来源封禁不误杀健康出口', () async {
    final List<ProxyNodeSpec> specs = _makeNodes(<String>['n1', 'n2']);
    final _FakePoolController controller = _FakePoolController(specs);
    final ClashBridgeService service = ClashBridgeService(poolController: controller);
    service.networkFailureThrottleOverride = Duration.zero;

    int resetCount = 0;
    service.onActivePortChanged = (_) => resetCount++;
    service.portExitIpProbe = (int port) async => '203.0.113.${port - 27900}';
    service.portSiteUsabilityProbe = (int port) async => SiteUsabilityResult(
          status: SiteUsabilityStatus.usable,
          latencyMs: port == 27901 ? 80 : 120,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
        );

    await service.setupJhentaiOnly();
    expect(resetCount, 1);
    expect(service.activePort, 27901);

    // 单个健康出口遇到超时触发 handleNetworkFailure 时，只要探测仍 usable，绝不能重建连接池
    await service.handleNetworkFailure();
    expect(resetCount, 1);
    expect(service.activePort, 27901);

    // 无来源标识的 pre-setup 响应（originNode/Port/ExitIp 全为 null）在 punishActiveWhenOriginUnknown=false 时不误伤 n1
    final bool ok = await service.forceSwitchNode(
      cooldown: const Duration(minutes: 30),
      punishActiveWhenOriginUnknown: false,
    );
    expect(ok, isTrue);
    expect(service.currentNode, 'n1');
    expect(resetCount, 1);
  });

  test('getReachableProxyPortsForHath 忽略 EX 封禁状态仅按网络可达排序，且透传 directPort', () async {
    final List<ProxyNodeSpec> specs = _makeNodes(<String>['banned-fast', 'error-node', 'banned-same-ip', 'sad-panda-mid'], basePort: 28101);
    final _FakePoolController controller = _FakePoolController(specs);
    final ClashBridgeService service = ClashBridgeService(poolController: controller, basePort: 28100);

    service.portExitIpProbe = (int port) async {
      switch (port) {
        case 28101:
          return '134.195.101.188';
        case 28102:
          return null;
        case 28103:
          return '134.195.101.188';
        default:
          return '112.120.24.151';
      }
    };
    service.portSiteUsabilityProbe = (int port) async {
      if (port == 28102) {
        return SiteUsabilityResult(
          status: SiteUsabilityStatus.error,
          latencyMs: 0,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
        );
      }
      if (port == 28104) {
        return SiteUsabilityResult(
          status: SiteUsabilityStatus.sadPanda,
          latencyMs: 180,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
        );
      }
      return SiteUsabilityResult(
        status: SiteUsabilityStatus.banned,
        latencyMs: 70,
        banCooldown: const Duration(hours: 12),
        siteUrl: ClashBridgeService.defaultSiteProbeUrl,
        checkedAt: DateTime.now(),
      );
    };

    final Map<String, dynamic> init = await service.setupJhentaiOnly();
    expect(init['ok'], isFalse);

    final List<int> hathPorts = service.getReachableProxyPortsForHath();
    expect(hathPorts, <int>[28101, 28104]);
  });
}
