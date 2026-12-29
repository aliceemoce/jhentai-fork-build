import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mihomo_proxy_pool.dart';

class _CircuitFakePoolController implements MihomoPoolController {
  _CircuitFakePoolController(this.nodes);

  final List<ProxyNodeSpec> nodes;

  @override
  int? get pid => 54321;

  @override
  String? get configPath => 'fake/circuit.yaml';

  @override
  String? get profileName => '熔断测试订阅';

  @override
  Future<MihomoPoolStartResult> ensureStarted({
    String? vergeDirPath,
    int basePort = 27901,
  }) async {
    return MihomoPoolStartResult(
      ok: true,
      profileName: profileName,
      configPath: configPath,
      pid: pid,
      nodes: nodes,
    );
  }

  @override
  Future<bool> isAlive() async => true;

  @override
  Future<void> stop() async {}
}

ClashBridgeService _createService({required bool allError}) {
  final List<ProxyNodeSpec> specs = List<ProxyNodeSpec>.generate(
    5,
    (int i) => ProxyNodeSpec(
      name: 'node$i',
      type: 'vless',
      server: 's$i.example.com',
      port: 443,
      localPort: 27901 + i,
      rawProxy: <String, dynamic>{'name': 'node$i', 'type': 'vless'},
    ),
  );
  final ClashBridgeService service = ClashBridgeService(
    poolController: _CircuitFakePoolController(specs),
  );
  service.networkFailureThrottleOverride = Duration.zero;
  service.portExitIpProbe = (int port) async => '192.0.2.${port - 27900}';
  return service;
}

void main() {
  setUpAll(() async {
    final Directory dir = await Directory.systemTemp.createTemp('jhentai_circuit_logs_');
    log.logDirPath = dir.path;
  });

  test('连续断链时熔断，退避窗口内不再反复探测与切端口', () async {
    int siteProbeCalls = 0;
    int switchCallbacks = 0;
    final ClashBridgeService service = _createService(allError: true);
    service.portSiteUsabilityProbe = (int port) async {
      siteProbeCalls++;
      return SiteUsabilityResult(
        status: SiteUsabilityStatus.error,
        latencyMs: 0,
        siteUrl: ClashBridgeService.defaultSiteProbeUrl,
        checkedAt: DateTime.now(),
        detail: 'connection refused',
      );
    };
    service.onActivePortChanged = (_) => switchCallbacks++;

    for (int i = 0; i < 4; i++) {
      await service.handleNetworkFailure();
    }

    expect(service.linkCircuit.isOpen, isTrue, reason: '连续 3 次未找到可用出口应触发熔断');
    expect(switchCallbacks, 0, reason: '全 error 时严禁盲切任何端口');
    final int probesAtOpen = siteProbeCalls;
    expect(probesAtOpen, greaterThan(0));

    for (int i = 0; i < 15; i++) {
      await service.handleNetworkFailure();
    }
    expect(siteProbeCalls, probesAtOpen, reason: '熔断窗口内应完全静默');
    expect(service.linkCircuit.consecutiveFailures, 3);
  });

  test('有真可用节点时 handleNetworkFailure 每轮只切换 1 次并清零熔断', () async {
    int switchCallbacks = 0;
    final ClashBridgeService service = _createService(allError: false);
    service.portSiteUsabilityProbe = (int port) async => SiteUsabilityResult(
          status: SiteUsabilityStatus.usable,
          latencyMs: 120,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
        );
    service.onActivePortChanged = (_) => switchCallbacks++;

    await service.handleNetworkFailure();

    expect(switchCallbacks, 1);
    expect(service.linkCircuit.isOpen, isFalse);
    expect(service.configured, isTrue);
  });

  test('复位熔断后重新允许探测', () async {
    int siteProbeCalls = 0;
    final ClashBridgeService service = _createService(allError: true);
    service.portSiteUsabilityProbe = (int port) async {
      siteProbeCalls++;
      return SiteUsabilityResult(
        status: SiteUsabilityStatus.error,
        latencyMs: 0,
        siteUrl: ClashBridgeService.defaultSiteProbeUrl,
        checkedAt: DateTime.now(),
      );
    };

    for (int i = 0; i < 4; i++) {
      await service.handleNetworkFailure();
    }
    expect(service.linkCircuit.isOpen, isTrue);
    final int callsBeforeReset = siteProbeCalls;

    service.resetLinkCircuit();
    expect(service.linkCircuit.isOpen, isFalse);

    await service.handleNetworkFailure();
    expect(siteProbeCalls, greaterThan(callsBeforeReset));
  });

  test('status 暴露熔断状态与独立出口 IP 统计', () async {
    final ClashBridgeService service = _createService(allError: true);
    service.portSiteUsabilityProbe = (int port) async => SiteUsabilityResult(
          status: SiteUsabilityStatus.error,
          latencyMs: 0,
          siteUrl: ClashBridgeService.defaultSiteProbeUrl,
          checkedAt: DateTime.now(),
        );

    final Map<String, dynamic> before = await service.status();
    expect((before['linkCircuit'] as Map)['open'], isFalse);

    for (int i = 0; i < 4; i++) {
      await service.handleNetworkFailure();
    }

    final Map<String, dynamic> after = await service.status();
    final Map circuit = after['linkCircuit'] as Map;
    expect(circuit['open'], isTrue);
    expect(circuit['consecutiveFailures'], 3);
    expect(after['uniqueExitIpCount'], 5);
  });
}
