import 'dart:convert';
import 'dart:io' as io;

import 'package:jhentai/src/utils/proxy_util.dart';

/// aria2 JSON-RPC 调用失败。
class Aria2RpcException implements Exception {
  final String message;
  final int? code;

  Aria2RpcException(this.message, {this.code});

  @override
  String toString() => 'Aria2RpcException(code=$code): $message';
}

/// aria2 官方 JSON-RPC 客户端（纯 Dart，`dart:io` HttpClient，显式 DIRECT 绕过系统代理）。
///
/// 引擎来自 GitHub 完整开源仓库 aria2/aria2（见 assets/bt/README.md），
/// 这里只做 JSON-RPC 协议封装，不实现任何 BT 协议逻辑。
class Aria2Client {
  static const String _tokenPrefix = 'token:';

  final String host;
  final int port;
  final String secret;
  final io.HttpClient _http = createRawHttpClient();
  int _nextId = 0;

  Aria2Client({this.host = '127.0.0.1', required this.port, required this.secret}) {
    _http.findProxy = (Uri uri) => 'DIRECT';
    _http.connectionTimeout = const Duration(seconds: 5);
  }

  Uri get endpoint => Uri(scheme: 'http', host: host, port: port, path: '/jsonrpc');

  /// 解析 aria2 JSON-RPC 响应：有 error 抛 [Aria2RpcException]，否则返回 result。
  static dynamic decodeRpcResponse(String body) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (e) {
      throw Aria2RpcException('invalid JSON response: $e');
    }
    if (decoded is! Map) {
      throw Aria2RpcException('unexpected RPC response: $body');
    }
    final dynamic error = decoded['error'];
    if (error != null) {
      if (error is Map) {
        throw Aria2RpcException(
          error['message']?.toString() ?? '$error',
          code: (error['code'] as num?)?.toInt(),
        );
      }
      throw Aria2RpcException('$error');
    }
    return decoded['result'];
  }

  Future<dynamic> call(String method, [List<dynamic> params = const <dynamic>[]]) async {
    final io.HttpClientRequest request = await _http.postUrl(endpoint);
    final List<int> payload = utf8.encode(jsonEncode(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 'jhentai-${_nextId++}',
      'method': method,
      'params': <dynamic>['$_tokenPrefix$secret', ...params],
    }));
    request.headers.contentType = io.ContentType.json;
    // aria2 的 RPC HTTP 服务不解析 Transfer-Encoding: chunked，Dart 不设 contentLength
    // 会发 chunked 请求，aria2 收到空 body 后直接回 -32700 Parse error。
    request.contentLength = payload.length;
    request.add(payload);
    final io.HttpClientResponse response = await request.close();
    final String text = await utf8.decoder.bind(response).join();
    return decodeRpcResponse(text);
  }

  Future<String> getVersion() async {
    final dynamic result = await call('aria2.getVersion');
    return (result is Map ? result['version']?.toString() : null) ?? '';
  }

  Future<String> addUri(List<String> uris, {Map<String, String>? options}) async {
    return (await call('aria2.addUri', <dynamic>[uris, options ?? <String, String>{}])).toString();
  }

  Future<String> addTorrent(String base64Torrent, {Map<String, String>? options}) async {
    return (await call('aria2.addTorrent', <dynamic>[base64Torrent, <String>[], options ?? <String, String>{}])).toString();
  }

  Future<Map<String, dynamic>> tellStatus(String gid, {List<String>? keys}) async {
    final dynamic result = await call('aria2.tellStatus', keys == null ? <dynamic>[gid] : <dynamic>[gid, keys]);
    if (result is Map) {
      return Map<String, dynamic>.from(result);
    }
    throw Aria2RpcException('tellStatus returned $result');
  }

  Future<void> forceRemove(String gid) async {
    await call('aria2.forceRemove', <dynamic>[gid]);
  }

  Future<void> remove(String gid) async {
    await call('aria2.remove', <dynamic>[gid]);
  }

  Future<void> pause(String gid) async {
    await call('aria2.pause', <dynamic>[gid]);
  }

  Future<void> unpause(String gid) async {
    await call('aria2.unpause', <dynamic>[gid]);
  }

  Future<void> forceShutdown() async {
    await call('aria2.forceShutdown');
  }

  /// 让 aria2 把当前未完成任务写入 `--save-session` 指定的会话文件。
  Future<String> saveSession() async {
    return (await call('aria2.saveSession')).toString();
  }

  /// 优雅退出：aria2 会保存会话并写完 `.aria2` 控制文件后自行结束进程。
  Future<void> shutdown() async {
    await call('aria2.shutdown');
  }

  /// 聚合轮询：aria2 自身维护 active / waiting / stopped 三张表，
  /// 一次 RPC 取回全部任务状态，避免逐任务串行 `tellStatus` 造成数百次往返。
  Future<List<Map<String, dynamic>>> tellActive({List<String>? keys}) async {
    final dynamic result = await call('aria2.tellActive', keys == null ? <dynamic>[] : <dynamic>[keys]);
    return _asStatusList(result);
  }

  Future<List<Map<String, dynamic>>> tellWaiting(int offset, int num, {List<String>? keys}) async {
    final dynamic result = await call(
      'aria2.tellWaiting',
      keys == null ? <dynamic>[offset, num] : <dynamic>[offset, num, keys],
    );
    return _asStatusList(result);
  }

  Future<List<Map<String, dynamic>>> tellStopped(int offset, int num, {List<String>? keys}) async {
    final dynamic result = await call(
      'aria2.tellStopped',
      keys == null ? <dynamic>[offset, num] : <dynamic>[offset, num, keys],
    );
    return _asStatusList(result);
  }

  static List<Map<String, dynamic>> _asStatusList(dynamic result) {
    if (result is! List) {
      throw Aria2RpcException('expected list result, got $result');
    }
    return result.whereType<Map>().map<Map<String, dynamic>>(Map<String, dynamic>.from).toList();
  }

  void close() {
    _http.close(force: true);
  }
}