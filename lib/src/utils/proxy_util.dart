import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/cupertino.dart';
import 'package:get/get_utils/src/platform/platform.dart';
import 'package:http_proxy/http_proxy.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:system_network_proxy/system_network_proxy.dart';

import '../setting/network_setting.dart';

// ---------------------------------------------------------------------------
// Windows 系统代理：直接读注册表，不启动外部进程。
//
// 原先走的是第三方封装，它在 Windows 上的实现是去启动一个外部命令读注册表。
// 这种写法没有超时，一旦创建子进程被拖住，整个事件循环会同步停转——
// 连定时器都不会触发，加超时也救不回来，表现就是「启动后界面一直不出来」。
// 读系统代理本身只是个本地查询，改成直接调系统接口即可，实测三毫秒。
// ---------------------------------------------------------------------------

const int _hkeyCurrentUser = 0x80000001;
const int _keyRead = 0x20019;
const int _errorSuccess = 0;
const int _regDword = 4;

final DynamicLibrary _advapi32 = DynamicLibrary.open('advapi32.dll');

final int Function(int, Pointer<Utf16>, int, int, Pointer<IntPtr>) _regOpenKeyExW =
    _advapi32.lookupFunction<Int32 Function(IntPtr, Pointer<Utf16>, Uint32, Uint32, Pointer<IntPtr>),
        int Function(int, Pointer<Utf16>, int, int, Pointer<IntPtr>)>('RegOpenKeyExW');

final int Function(int, Pointer<Utf16>, Pointer, Pointer<Uint32>, Pointer<Uint8>, Pointer<Uint32>) _regQueryValueExW =
    _advapi32.lookupFunction<
        Int32 Function(IntPtr, Pointer<Utf16>, Pointer, Pointer<Uint32>, Pointer<Uint8>, Pointer<Uint32>),
        int Function(int, Pointer<Utf16>, Pointer, Pointer<Uint32>, Pointer<Uint8>,
            Pointer<Uint32>)>('RegQueryValueExW');

final int Function(int) _regCloseKey =
    _advapi32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('RegCloseKey');

/// 读一个双字节整数项；项不存在或类型不符时返回 null。
int? _readRegistryDword(int hKey, String name) {
  final Pointer<Utf16> namePtr = name.toNativeUtf16();
  final Pointer<Uint32> type = calloc<Uint32>();
  final Pointer<Uint32> size = calloc<Uint32>();
  final Pointer<Uint32> value = calloc<Uint32>();
  try {
    size.value = 4;
    final int rc = _regQueryValueExW(hKey, namePtr, nullptr, type, value.cast<Uint8>(), size);
    if (rc != _errorSuccess || type.value != _regDword) {
      return null;
    }
    return value.value;
  } catch (_) {
    return null;
  } finally {
    calloc.free(namePtr);
    calloc.free(type);
    calloc.free(size);
    calloc.free(value);
  }
}

/// 读一个字符串项；项不存在时返回空串。
String _readRegistryString(int hKey, String name) {
  final Pointer<Utf16> namePtr = name.toNativeUtf16();
  final Pointer<Uint32> type = calloc<Uint32>();
  final Pointer<Uint32> size = calloc<Uint32>();
  final int capacity = 4096;
  final Pointer<Uint8> buffer = calloc<Uint8>(capacity);
  try {
    size.value = capacity;
    final int rc = _regQueryValueExW(hKey, namePtr, nullptr, type, buffer, size);
    if (rc != _errorSuccess) {
      return '';
    }
    return buffer.cast<Utf16>().toDartString();
  } catch (_) {
    return '';
  } finally {
    calloc.free(namePtr);
    calloc.free(type);
    calloc.free(size);
    calloc.free(buffer);
  }
}

/// 直接读「Internet 设置」里的系统代理；关闭或读取失败时返回空串（等同直连）。
String _readWindowsSystemProxy() {
  const String subKey = r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';
  final Pointer<Utf16> pathPtr = subKey.toNativeUtf16();
  final Pointer<IntPtr> hKey = calloc<IntPtr>();
  try {
    final int rc = _regOpenKeyExW(_hkeyCurrentUser, pathPtr, 0, _keyRead, hKey);
    if (rc != _errorSuccess) {
      return '';
    }
    final int key = hKey.value;
    try {
      final int? enabled = _readRegistryDword(key, 'ProxyEnable');
      if (enabled == null || enabled == 0) {
        return '';
      }
      final String server = _readRegistryString(key, 'ProxyServer');
      if (isEmptyOrNull(server)) {
        // 只配了自动配置脚本、没配固定服务器时同样当作直连
        return '';
      }
      return server;
    } finally {
      _regCloseKey(key);
    }
  } catch (_) {
    return '';
  } finally {
    calloc.free(pathPtr);
    calloc.free(hKey);
  }
}

Future<String> getSystemProxyAddress() async {
  String systemProxyAddress = '';

  if (GetPlatform.isWindows) {
    systemProxyAddress = _readWindowsSystemProxy();
  } else if (GetPlatform.isDesktop) {
    try {
      SystemNetworkProxy.init();
      // Only pick up the proxy server address when the system proxy is actually enabled,
      // otherwise a stale address (e.g. Windows registry ProxyServer with ProxyEnable=0)
      // would still be used.
      if (await SystemNetworkProxy.getProxyEnable()) {
        systemProxyAddress = await SystemNetworkProxy.getProxyServer();
      }
    } catch (e, s) {
      log.error('get system proxy failed', e, s);
      systemProxyAddress = '';
    }
  }
  if (GetPlatform.isMobile) {
    HttpProxy httpProxy = await HttpProxy.createHttpProxy();
    if (!isEmptyOrNull(httpProxy.host) && !isEmptyOrNull(httpProxy.port)) {
      systemProxyAddress = '${httpProxy.host}:${httpProxy.port}';
    }
  }

  log.info('systemProxyAddress: $systemProxyAddress');
  return systemProxyAddress;
}

class _RawHttpOverrides extends HttpOverrides {}

/// 构造不受全局 `HttpOverrides`（flutter_socks_proxy 分支）影响的原始 HttpClient。
HttpClient createRawHttpClient() =>
    HttpOverrides.runWithHttpOverrides(() => HttpClient(), _RawHttpOverrides());

/// 从代理地址里提取本机回环 HTTP 代理端口（如 `127.0.0.1:7898` 或 `localhost:7898`）。
/// 只接受本机回环地址：镜像直连绝不把流量交给远端代理服务器。
int? loopbackProxyPort(String rawAddress) {
  String value = rawAddress.trim();
  if (value.isEmpty) {
    return null;
  }
  if (value.contains('=')) {
    String? match;
    for (final String part in value.split(';')) {
      final String lower = part.trim().toLowerCase();
      if (lower.startsWith('http=') || lower.startsWith('https=')) {
        match = part.substring(part.indexOf('=') + 1).trim();
        if (lower.startsWith('https=')) {
          break;
        }
      }
    }
    if (match == null || match.isEmpty) {
      return null;
    }
    value = match;
  }
  value = value.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
  final int slash = value.indexOf('/');
  if (slash >= 0) {
    value = value.substring(0, slash);
  }
  final int colon = value.lastIndexOf(':');
  if (colon <= 0 || colon == value.length - 1) {
    return null;
  }
  final String host = value.substring(0, colon).replaceAll('[', '').replaceAll(']', '');
  final int? port = int.tryParse(value.substring(colon + 1));
  if (port == null || port <= 0 || port > 65535) {
    return null;
  }
  if (host != '127.0.0.1' && host != 'localhost' && host != '::1') {
    return null;
  }
  return port;
}

/// 本机回环代理的 findProxy 指令：优先 IPv6 回环 `[::1]`，连不上再退回 IPv4。
///
/// 实测本机 Clash Verge 同时监听 0.0.0.0:7898 与 [::]:7898 时，Dart 连接
/// `127.0.0.1:7898` 会在 CONNECT 阶段报 errno 10057/10055，解析成 `localhost`
/// 也常先得到 IPv4 地址而同样失败；显式 `[::1]:7898` 正常。只在这个本机代理端口
/// 上做 IPv6→IPv4 回退，不包含 DIRECT 兜底（代理不可用宁可明确失败，避免流量误走直连）。
String localLoopbackProxyDirective(int port) =>
    'PROXY [::1]:$port; PROXY 127.0.0.1:$port';

/// 纯镜像直连模式下的连接指令。
///
/// 不走 app 的代理设置/机场节点；当应用网络设置为「跟随系统」且系统代理是本机
/// 回环端口时，发给本机 Clash 的 HTTP 入口，由 `DOMAIN-SUFFIX,...,DIRECT` 规则
/// 从 DIRECT 出站（Clash TUN 会让 jhentai.exe 直连 fake-IP 的 TLS 握手卡死）。
String mirrorDirectProxyDirective({
  required String systemProxyAddress,
  required bool useSystemProxy,
}) {
  if (!useSystemProxy) {
    return 'DIRECT';
  }
  final int? port = loopbackProxyPort(systemProxyAddress);
  if (port != null) {
    return localLoopbackProxyDirective(port);
  }
  // Android 的系统代理通常是 Wi-Fi/系统设置的 HTTP 代理（非本机回环），
  // 镜像直连若不跟随它就会绕开唯一可用出口，表现为首页/详情一直转圈。
  if (Platform.isAndroid && systemProxyAddress.isNotEmpty) {
    return 'PROXY $systemProxyAddress';
  }
  return 'DIRECT';
}

Future<String Function(Uri)> findProxySettingFunc(ValueGetter<String> systemProxyAddress) async {
  String configProxyAddress() {
    String configAddress;
    if (isEmptyOrNull(networkSetting.proxyUsername.value?.trim()) && isEmptyOrNull(networkSetting.proxyPassword.value?.trim())) {
      configAddress = networkSetting.proxyAddress.value;
    } else {
      configAddress = '${networkSetting.proxyUsername.value ?? ''}:${networkSetting.proxyPassword.value ?? ''}@${networkSetting.proxyAddress.value}';
    }
    return configAddress;
  }

  return (_) => buildProxyDirective(
        type: networkSetting.proxyType.value,
        systemProxyAddress: systemProxyAddress.call(),
        configuredProxyAddress: configProxyAddress(),
      );
}

/// 生成 Dart `HttpClient.findProxy` 的返回值。
///
/// **不要带 `; DIRECT` 兜底。** Dart 对 `findProxy` 的语义是「代理连不上就按顺序
/// 试下一个」，所以代理只要短暂不可用（切换节点、内核重载的那一两秒就会），请求
/// 就静默变成直连；而站点在墙外，直连的 TLS 握手必然被重置，最终报成
/// `HandshakeException: Connection terminated during handshake` —— 看上去像
/// 「这张图的地址坏了」，其实是兜底把「代理没连上」换了个样子，还会被计入
/// 单图重解析次数。实测一轮下载 58 条这种握手错误，全部是这条兜底造成的。
///
/// 代理不可用时宁可让它明确失败（超时/连接错误），也不要退化成直连。
String buildProxyDirective({
  required JProxyType type,
  required String systemProxyAddress,
  required String configuredProxyAddress,
}) {
  switch (type) {
    case JProxyType.system:
      if (isEmptyOrNull(systemProxyAddress)) {
        return 'DIRECT';
      }
      final int? loopbackPort = loopbackProxyPort(systemProxyAddress);
      return loopbackPort == null ? 'PROXY $systemProxyAddress' : localLoopbackProxyDirective(loopbackPort);
    case JProxyType.http:
      final int? loopbackPort = loopbackProxyPort(configuredProxyAddress);
      return loopbackPort == null ? 'PROXY $configuredProxyAddress' : localLoopbackProxyDirective(loopbackPort);
    case JProxyType.socks5:
      return 'SOCKS5 $configuredProxyAddress';
    case JProxyType.socks4:
      return 'SOCKS4 $configuredProxyAddress';
    case JProxyType.direct:
      return 'DIRECT';
  }
}
