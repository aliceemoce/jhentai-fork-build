import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/proxy_util.dart';

void main() {
  group('findProxy 指令', () {
    test('HTTP 代理不能带 DIRECT 兜底', () {
      final String directive = buildProxyDirective(
        type: JProxyType.http,
        systemProxyAddress: '',
        configuredProxyAddress: '127.0.0.1:7898',
      );

      expect(directive, 'PROXY [::1]:7898; PROXY 127.0.0.1:7898');
      expect(directive.contains('DIRECT'), isFalse);
    });

    test('非回环 HTTP 代理保持原地址且不带 DIRECT 兜底', () {
      final String directive = buildProxyDirective(
        type: JProxyType.http,
        systemProxyAddress: '',
        configuredProxyAddress: 'proxy.example.com:8080',
      );

      expect(directive, 'PROXY proxy.example.com:8080');
      expect(directive.contains('DIRECT'), isFalse);
    });

    test('SOCKS5 / SOCKS4 同样不能带 DIRECT 兜底', () {
      expect(
        buildProxyDirective(
          type: JProxyType.socks5,
          systemProxyAddress: '',
          configuredProxyAddress: '127.0.0.1:7891',
        ),
        'SOCKS5 127.0.0.1:7891',
      );
      expect(
        buildProxyDirective(
          type: JProxyType.socks4,
          systemProxyAddress: '',
          configuredProxyAddress: '127.0.0.1:7891',
        ),
        'SOCKS4 127.0.0.1:7891',
      );
    });

    test('系统代理模式：有代理就用代理，没有才直连', () {
      expect(
        buildProxyDirective(
          type: JProxyType.system,
          systemProxyAddress: '127.0.0.1:7898',
          configuredProxyAddress: '127.0.0.1:7898',
        ),
        'PROXY [::1]:7898; PROXY 127.0.0.1:7898',
      );
      expect(
        buildProxyDirective(
          type: JProxyType.system,
          systemProxyAddress: '',
          configuredProxyAddress: '127.0.0.1:7898',
        ),
        'DIRECT',
      );
      expect(
        buildProxyDirective(
          type: JProxyType.system,
          systemProxyAddress: '10.0.0.2:7890',
          configuredProxyAddress: '',
        ),
        'PROXY 10.0.0.2:7890',
      );
    });

    test('纯镜像直连模式在本机回环系统代理下走 IPv6-first 回环代理，不直连 fake-IP', () {
      expect(
        mirrorDirectProxyDirective(
          systemProxyAddress: '127.0.0.1:7898',
          useSystemProxy: true,
        ),
        'PROXY [::1]:7898; PROXY 127.0.0.1:7898',
      );
      expect(
        mirrorDirectProxyDirective(
          systemProxyAddress: '10.0.0.2:7890',
          useSystemProxy: true,
        ),
        'DIRECT',
      );
      expect(
        mirrorDirectProxyDirective(
          systemProxyAddress: '127.0.0.1:7898',
          useSystemProxy: false,
        ),
        'DIRECT',
      );
    });

    test('用户明确选直连时才是 DIRECT', () {
      expect(
        buildProxyDirective(
          type: JProxyType.direct,
          systemProxyAddress: '127.0.0.1:7898',
          configuredProxyAddress: '127.0.0.1:7898',
        ),
        'DIRECT',
      );
    });
  });
}
