import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mihomo_proxy_pool.dart';

void main() {
  setUpAll(() async {
    final Directory dir = await Directory.systemTemp.createTemp('jhentai_pool_unit_logs_');
    log.logDirPath = dir.path;
  });

  test('extractRealProxiesFromYaml 过滤订阅提示节点与重复项并按顺序分配本地端口', () {
    const String sampleYaml = '''
port: 7890
proxies:
  - name: "剩余流量：251.62 GB"
    type: hysteria2
    server: 134.195.101.189
    port: 443
  - name: "套餐到期：长期有效"
    type: hysteria2
    server: 134.195.101.189
    port: 443
  - name: "DIRECT"
    type: direct
    server: 127.0.0.1
    port: 1
  - name: "🇺🇸美国圣何塞-0.1倍-hy2"
    type: hysteria2
    server: 134.195.101.189
    port: 443
    password: secret
  - name: "🇺🇸美国圣何塞-0.1倍-hy2"
    type: hysteria2
    server: 134.195.101.189
    port: 443
  - name: "🇹🇼台湾Hinet"
    type: vless
    server: kbgs.hinet.tw1.yydjc.top
    port: 443
    uuid: 11111111-1111-1111-1111-111111111111
  - name: "缺少服务器"
    type: vless
''';

    final List<ProxyNodeSpec> nodes = extractRealProxiesFromYaml(sampleYaml, basePort: 27901);
    expect(nodes.length, 2);

    expect(nodes[0].name, '🇺🇸美国圣何塞-0.1倍-hy2');
    expect(nodes[0].type, 'hysteria2');
    expect(nodes[0].server, '134.195.101.189');
    expect(nodes[0].port, 443);
    expect(nodes[0].localPort, 27901);

    expect(nodes[1].name, '🇹🇼台湾Hinet');
    expect(nodes[1].type, 'vless');
    expect(nodes[1].server, 'kbgs.hinet.tw1.yydjc.top');
    expect(nodes[1].localPort, 27902);
  });

  test('buildMultiPortConfigJson 生成合法 listeners 多端口配置与稳定哈希', () {
    const String sampleYaml = '''
proxies:
  - { name: "node-a", type: vless, server: 1.1.1.1, port: 443, uuid: "abc" }
  - { name: "node-b", type: hysteria2, server: 2.2.2.2, port: 35000, password: "xyz" }
''';

    final List<ProxyNodeSpec> nodes = extractRealProxiesFromYaml(sampleYaml, basePort: 28001);
    final String jsonText = buildMultiPortConfigJson(nodes);
    final Map<String, dynamic> decoded = jsonDecode(jsonText) as Map<String, dynamic>;

    expect(decoded['allow-lan'], isFalse);
    expect(decoded['mode'], 'rule');
    expect(decoded['rules'], <String>['MATCH,DIRECT']);

    final List<dynamic> listeners = decoded['listeners'] as List<dynamic>;
    expect(listeners.length, 2);
    expect(listeners[0]['listen'], '127.0.0.1');
    expect(listeners[0]['type'], 'mixed');
    expect(listeners[0]['port'], 28001);
    expect(listeners[0]['proxy'], 'node-a');
    expect(listeners[1]['port'], 28002);
    expect(listeners[1]['proxy'], 'node-b');

    expect(
      computeMultiPortConfigHash(jsonText),
      computeMultiPortConfigHash(jsonText),
    );
  });

  test('resolveActiveVergeProfile 只读定位 current 对应订阅且绝不修改源文件', () async {
    final Directory tmp = await Directory.systemTemp.createTemp('jhentai_verge_readonly_');
    final Directory profilesDir = Directory('${tmp.path}\\profiles')..createSync();

    final File profilesYaml = File('${tmp.path}\\profiles.yaml');
    final File targetProfile = File('${profilesDir.path}\\RtU7G8XkMJvf.yaml');
    final File otherProfile = File('${profilesDir.path}\\Other.yaml');

    profilesYaml.writeAsStringSync('''
current: RtU7G8XkMJvf
items:
  - uid: Other
    name: 其他订阅
    file: Other.yaml
  - uid: RtU7G8XkMJvf
    name: 亏本机场
    file: RtU7G8XkMJvf.yaml
''');
    otherProfile.writeAsStringSync('''
proxies:
  - { name: "wrong-node", type: vless, server: 9.9.9.9, port: 443 }
''');
    const String expectedYaml = '''
proxies:
  - { name: "right-node", type: vless, server: 8.8.8.8, port: 443 }
''';
    targetProfile.writeAsStringSync(expectedYaml);

    final DateTime beforeProfilesMtime = profilesYaml.lastModifiedSync();
    final DateTime beforeTargetMtime = targetProfile.lastModifiedSync();

    final VergeProfileResolution? resolved = await resolveActiveVergeProfile(vergeDirPath: tmp.path);
    expect(resolved, isNotNull);
    expect(resolved!.profileName, '亏本机场');
    expect(resolved.profilePath, targetProfile.path);
    expect(extractRealProxiesFromYaml(resolved.yamlContent).single.name, 'right-node');

    expect(profilesYaml.lastModifiedSync(), beforeProfilesMtime);
    expect(targetProfile.lastModifiedSync(), beforeTargetMtime);

    tmp.deleteSync(recursive: true);
  });

  test('allocateBindableLocalPorts 返回互不冲突的真实可绑定端口并支持 directLocalPort', () async {
    final List<int> ports = await allocateBindableLocalPorts(4, preferredStart: 28100);
    expect(ports.length, 4);
    expect(ports.toSet().length, 4);
    for (final int p in ports) {
      expect(p, greaterThanOrEqualTo(1024));
    }

    const String sampleYaml = '''
proxies:
  - { name: "node-a", type: vless, server: 1.1.1.1, port: 443, uuid: "abc" }
  - { name: "node-b", type: vless, server: 2.2.2.2, port: 443, uuid: "def" }
''';
    final List<ProxyNodeSpec> specs = extractRealProxiesFromYaml(sampleYaml);
    final List<ProxyNodeSpec> rebound = assignPortsToSpecs(specs, ports.sublist(1, 3));
    expect(rebound[0].localPort, ports[1]);
    expect(rebound[1].localPort, ports[2]);

    final String jsonText = buildMultiPortConfigJson(rebound, directLocalPort: ports[0]);
    final Map<String, dynamic> decoded = jsonDecode(jsonText) as Map<String, dynamic>;
    final List<dynamic> listeners = decoded['listeners'] as List<dynamic>;
    expect(listeners.length, 3);
    expect(listeners[0]['proxy'], 'DIRECT');
    expect(listeners[0]['port'], ports[0]);
    expect(listeners[1]['port'], ports[1]);
    expect(listeners[2]['port'], ports[2]);
    expect(decoded['dns']['enable'], isTrue);
    expect(decoded['dns']['nameserver'], contains('223.5.5.5'));
  });
}
