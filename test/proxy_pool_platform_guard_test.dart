import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mihomo_proxy_pool.dart';

class _FakePoolController implements MihomoPoolController {
  _FakePoolController(this.nodes);

  final List<ProxyNodeSpec> nodes;
  int ensureCalls = 0;

  @override
  int? get pid => 12345;

  @override
  String? get configPath => 'fake/config.yaml';

  @override
  String? get profileName => '测试订阅';

  @override
  Future<MihomoPoolStartResult> ensureStarted({
    String? vergeDirPath,
    int basePort = 27901,
  }) async {
    ensureCalls++;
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

List<ProxyNodeSpec> _nodes() => <ProxyNodeSpec>[
      ProxyNodeSpec(
        name: 'node-A',
        type: 'vless',
        server: 'a.example.com',
        port: 443,
        localPort: 28101,
        rawProxy: <String, dynamic>{'name': 'node-A', 'type': 'vless'},
      ),
    ];

void main() {
  setUpAll(() async {
    final Directory dir = await Directory.systemTemp.createTemp('jhentai_platform_guard_test_');
    log.logDirPath = dir.path;
  });

  tearDown(() {
    ClashBridgeService.proxyPoolSupportedOverride = null;
  });

  test('非 Windows 平台：formatFailureDiagnosis 恒为空串，不出现代理池 / 无可用节点文案', () async {
    ClashBridgeService.proxyPoolSupportedOverride = false;
    final _FakePoolController controller = _FakePoolController(_nodes());
    final ClashBridgeService service = ClashBridgeService(poolController: controller);

    expect(await service.formatFailureDiagnosis(), '');
    expect(await service.formatFailureDiagnosis(refreshIfEmpty: true), '');
    expect(controller.ensureCalls, 0, reason: '非 Windows 平台不应尝试拉起 mihomo 代理池');

    expect(await service.failureDiagnosisSuffix('Mirror unavailable: all enabled mirrors failed for /g/1/'), '');
    expect(await service.failureDiagnosisSuffix('This IP address has been temporarily banned'), '');
    expect(await service.failureDiagnosisSuffix(null), '');
  });

  test('非 Windows 平台：forceSwitchNode / handleNetworkFailure 直接 no-op，不写入仅支持 Windows 错误', () async {
    ClashBridgeService.proxyPoolSupportedOverride = false;
    final _FakePoolController controller = _FakePoolController(_nodes());
    final ClashBridgeService service = ClashBridgeService(poolController: controller);

    final bool switched = await service.forceSwitchNode(
      cooldown: const Duration(minutes: 10),
    );
    expect(switched, false);
    expect(service.lastError, isNull);
    expect(controller.ensureCalls, 0);
    expect('${service.lastError ?? ''}', isNot(contains('Windows')));

    await service.handleNetworkFailure();
    expect(controller.ensureCalls, 0);

    await service.reportBanFromOrigin(
      exitIp: '1.2.3.4',
      cooldown: const Duration(minutes: 5),
    );
    expect(controller.ensureCalls, 0);
  });

  test('Windows 平台：代理池诊断保留，但镜像链路错误仍不拼接原站节点诊断', () async {
    ClashBridgeService.proxyPoolSupportedOverride = true;
    final _FakePoolController controller = _FakePoolController(_nodes());
    final ClashBridgeService service = ClashBridgeService(poolController: controller);

    final String diag = await service.formatFailureDiagnosis();
    expect(diag, isNotEmpty);
    expect(diag, contains('代理池'));

    expect(await service.failureDiagnosisSuffix('Mirror unavailable: all enabled mirrors failed for /g/1/'), '');
    expect(await service.failureDiagnosisSuffix('镜像连接超时（月岛镜像）'), '');
    expect(await service.failureDiagnosisSuffix('This IP address has been temporarily banned'), isNotEmpty);
  });
}