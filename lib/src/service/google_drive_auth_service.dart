import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:get/get.dart' hide Response;
import 'package:jhentai/src/consts/google_oauth_consts.dart';
import 'package:jhentai/src/service/google_drive_api.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/proxy_util.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import 'jh_service.dart';
import 'log.dart';

GoogleDriveAuthService googleDriveAuthService = GoogleDriveAuthService();

/// Google OAuth 登录服务。
///
/// - 授权方式：OAuth 2.0 Authorization Code + PKCE + 本机 loopback 回调（127.0.0.1 随机端口），
///   用户在系统浏览器完成同意后自动拿到 code 并换取 refresh_token。
/// - token 持久化在 `visibleDir/google_drive_auth.json`。
/// - 支持导入本机已有的 Google Workspace MCP 授权文件（同一 installed client）。
class GoogleDriveAuthService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String _authFileName = 'google_drive_auth.json';

  late File _authFile;

  String? _accessToken;
  String? _refreshToken;
  DateTime? _expiry;
  String? _systemProxyAddress;
  int? _fallbackSystemProxyPort;
  bool _fallbackDirect = false;
  Dio? _dio;

  /// 是否已持有可用的 Google 授权（refresh_token 存在）。
  RxBool isAuthorized = false.obs;

  /// 已授权账号邮箱（仅用于界面展示）。
  RxString email = ''.obs;

  /// 是否正在等待浏览器授权回调。
  RxBool signingIn = false.obs;

  /// 最近一次登录的授权链接（浏览器打不开时可手动复制）。
  RxnString pendingAuthUrl = RxnString();

  /// 最近一次错误信息。
  RxnString lastError = RxnString();

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService, log, networkSetting];

  @override
  Future<void> doInitBean() async {
    _authFile = File(p.join(pathService.getVisibleDir().path, _authFileName));
    try {
      _systemProxyAddress = await getSystemProxyAddress();
    } catch (e) {
      log.error('GoogleDriveAuth: read system proxy failed', e);
    }
    await _resolveFallbackProxy();
    await _load();
  }

  /// 纯镜像直连模式不会启动内置 MihomoPool，但网络设置里可能残留上次写入的
  /// 本机代理端口。这里不再每次启动都探测这个失效端口，而是直接修正配置：
  /// 1. 优先切回系统代理（本机 Clash Verge 使用的官方 MetaCubeX/mihomo 内核）；
  /// 2. 系统代理不可用时探测 DIRECT；
  /// 3. 两者都不可用也清掉失效端口，避免每次启动重复等待和失败。
  Future<void> _resolveFallbackProxy() async {
    final JProxyType type = networkSetting.proxyType.value;
    if (type != JProxyType.http && type != JProxyType.socks5 && type != JProxyType.socks4) {
      return;
    }
    final String configuredAddress = networkSetting.proxyAddress.value.trim();
    final int? configuredPort = loopbackProxyPort(configuredAddress);
    if (configuredPort == null) {
      return;
    }
    if (await _isLoopbackPortReachable(configuredPort)) {
      return;
    }

    final String systemAddress = (_systemProxyAddress ?? '').trim();
    final int? systemPort = loopbackProxyPort(systemAddress);
    if (systemPort != null &&
        systemPort != configuredPort &&
        await _isLoopbackPortReachable(systemPort)) {
      await _replaceLoopbackProxy(
        JProxyType.system,
        logMessage: 'GoogleDriveAuth: cleared stale local proxy $configuredAddress, use system proxy $systemAddress (mihomo)',
      );
      return;
    }

    if (await _isDirectGoogleReachable()) {
      await _replaceLoopbackProxy(
        JProxyType.direct,
        logMessage: 'GoogleDriveAuth: cleared stale local proxy $configuredAddress, use DIRECT',
      );
      return;
    }

    // 网络暂时不可用时也要清掉失效端口，不能让旧的 28101 一直留在配置里反复探测。
    await _replaceLoopbackProxy(
      systemPort != null ? JProxyType.system : JProxyType.direct,
      logMessage: 'GoogleDriveAuth: cleared stale local proxy $configuredAddress (network unavailable, fallback ${systemPort != null ? 'system' : 'DIRECT'})',
    );
  }

  Future<void> _replaceLoopbackProxy(JProxyType targetType, {required String logMessage}) async {
    _fallbackDirect = false;
    _fallbackSystemProxyPort = null;
    try {
      await networkSetting.saveProxy(targetType, '', null, null);
    } catch (_) {
      networkSetting.proxyType.value = targetType;
      networkSetting.proxyAddress.value = '';
      networkSetting.proxyUsername.value = null;
      networkSetting.proxyPassword.value = null;
      if (targetType == JProxyType.direct) {
        _fallbackDirect = true;
      } else if (targetType == JProxyType.system) {
        final int? port = loopbackProxyPort(_systemProxyAddress ?? '');
        if (port != null) {
          _fallbackSystemProxyPort = port;
        }
      }
    }
    log.warning(logMessage);
  }

  Future<bool> _isDirectGoogleReachable() async {
    final HttpClient client = createRawHttpClient();
    client.connectionTimeout = const Duration(seconds: 4);
    client.findProxy = (_) => 'DIRECT';
    try {
      final HttpClientRequest request = await client
          .getUrl(Uri.parse(googleOAuthTokenEndpoint))
          .timeout(const Duration(seconds: 5));
      final HttpClientResponse response = await request.close().timeout(const Duration(seconds: 5));
      await response.drain<void>();
      return response.statusCode > 0;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _isLoopbackPortReachable(int port) async {
    for (final InternetAddress address in <InternetAddress>[InternetAddress.loopbackIPv4, InternetAddress.loopbackIPv6]) {
      try {
        final Socket socket = await Socket.connect(address, port, timeout: const Duration(milliseconds: 500));
        socket.destroy();
        return true;
      } catch (_) {
        // try next loopback family
      }
    }
    return false;
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> _load() async {
    try {
      if (!await _authFile.exists()) {
        return;
      }
      final dynamic decoded = jsonDecode(await _authFile.readAsString());
      if (decoded is! Map) {
        return;
      }
      _accessToken = decoded['access_token'] as String?;
      _refreshToken = decoded['refresh_token'] as String?;
      final int? expiryMillis = (decoded['expiryMillis'] as num?)?.toInt();
      _expiry = expiryMillis == null ? null : DateTime.fromMillisecondsSinceEpoch(expiryMillis);
      email.value = (decoded['email'] as String?) ?? '';
      isAuthorized.value = _refreshToken?.isNotEmpty == true;
    } catch (e, s) {
      log.error('GoogleDriveAuth: load auth file failed', e, s);
    }
  }

  Future<void> _persist() async {
    try {
      await _authFile.parent.create(recursive: true);
      await _authFile.writeAsString(jsonEncode({
        'access_token': _accessToken,
        'refresh_token': _refreshToken,
        'expiryMillis': _expiry?.millisecondsSinceEpoch,
        'email': email.value,
        'savedAt': DateTime.now().toIso8601String(),
      }));
    } catch (e, s) {
      log.error('GoogleDriveAuth: persist auth file failed', e, s);
    }
  }

  /// 解析当前应使用的代理指令（与 Google Drive OAuth/上传同一套代理判定）。
  ///
  /// 其它需要访问外网的应用服务（如 F90 GitHub BT 中转）复用这里，避免在
  /// 本机只能经系统代理出网的环境里默认直连超时。
  String get resolvedProxyDirective {
    if (_fallbackDirect) {
      return 'DIRECT';
    }
    final int? fallbackPort = _fallbackSystemProxyPort;
    if (fallbackPort != null && fallbackPort > 0) {
      return localLoopbackProxyDirective(fallbackPort);
    }
    String configuredAddress;
    if ((networkSetting.proxyUsername.value ?? '').trim().isEmpty && (networkSetting.proxyPassword.value ?? '').trim().isEmpty) {
      configuredAddress = networkSetting.proxyAddress.value;
    } else {
      configuredAddress =
          '${networkSetting.proxyUsername.value ?? ''}:${networkSetting.proxyPassword.value ?? ''}@${networkSetting.proxyAddress.value}';
    }
    return buildProxyDirective(
      type: networkSetting.proxyType.value,
      systemProxyAddress: _systemProxyAddress ?? '',
      configuredProxyAddress: configuredAddress,
    );
  }

  /// 构造走应用代理设置的 Dio（Google 在部分网络环境下需要经 Clash 代理访问）。
  Dio get dio {
    if (_dio != null) {
      return _dio!;
    }
    final Dio client = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(minutes: 3),
        receiveTimeout: const Duration(minutes: 3),
      ),
    );
    client.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final HttpClient httpClient = createRawHttpClient();
        httpClient.connectionTimeout = const Duration(seconds: 20);
        /// 每张图下载+上传之间有几秒间隔，默认 15 秒 idleTimeout 会让连接刚好冷掉，
        /// 下一张图又要重新走机场代理做 TLS 握手；保持 30 秒复用热连接。
        httpClient.idleTimeout = const Duration(seconds: 30);
        httpClient.findProxy = (_) => resolvedProxyDirective;
        return httpClient;
      },
    );
    _dio = client;
    return client;
  }

  /// 拉起系统浏览器进行 Google OAuth 授权，等待回调并保存 token。
  Future<void> signIn({String? loginHint}) async {
    if (signingIn.value) {
      return;
    }
    signingIn.value = true;
    lastError.value = null;
    pendingAuthUrl.value = null;

    HttpServer? server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final String redirectUri = 'http://127.0.0.1:${server.port}';
      final String state = _randomUrlSafe(24);
      final String verifier = _randomUrlSafe(64);
      final String challenge = base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');

      final Uri authUri = Uri.parse(googleOAuthAuthEndpoint).replace(queryParameters: {
        'client_id': googleOAuthClientId,
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': googleOAuthScopes,
        'access_type': 'offline',
        'prompt': 'consent',
        'include_granted_scopes': 'true',
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        if (loginHint != null && loginHint.isNotEmpty) 'login_hint': loginHint,
      });

      pendingAuthUrl.value = authUri.toString();
      final bool launched = await launchUrl(authUri, mode: LaunchMode.externalApplication);
      if (!launched) {
        throw Exception('无法打开系统浏览器，请手动复制授权链接');
      }

      log.info('GoogleDriveAuth: waiting for OAuth callback on $redirectUri');
      HttpRequest? callback;
      await for (final HttpRequest request in server.timeout(const Duration(minutes: 5))) {
        final Map<String, String> params = request.uri.queryParameters;
        if (params.containsKey('code') || params.containsKey('error')) {
          callback = request;
          break;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
      if (callback == null) {
        throw Exception('等待 Google 授权回调超时');
      }

      final Map<String, String> params = callback.uri.queryParameters;
      final HttpResponse browserResponse = callback.response;
      browserResponse.headers.contentType = ContentType.html;
      browserResponse.write(params.containsKey('error')
          ? '<html><body><h3>Google 授权失败</h3><p>请回到 JHenTai 查看错误信息。</p></body></html>'
          : '<html><body><h3>Google 授权完成</h3><p>可以关闭本页面并返回 JHenTai。</p></body></html>');
      await browserResponse.close();

      if (params['error'] != null) {
        throw Exception(params['error_description'] ?? params['error']);
      }
      if (params['state'] != state) {
        throw Exception('OAuth state 校验失败');
      }
      final String code = params['code'] ?? '';
      if (code.isEmpty) {
        throw Exception('Google 授权回调缺少 code');
      }

      await _exchangeCode(code: code, redirectUri: redirectUri, verifier: verifier);
      log.info('GoogleDriveAuth: sign in success, email=${email.value}');
    } catch (e, s) {
      lastError.value = e.toString();
      log.error('GoogleDriveAuth: sign in failed', e, s);
      rethrow;
    } finally {
      signingIn.value = false;
      pendingAuthUrl.value = null;
      try {
        await server?.close(force: true);
      } catch (_) {}
    }
  }

  /// 导入本机已有的 Google Workspace MCP 授权文件，免去重新走浏览器同意。
  Future<void> importExistingCredential() async {
    lastError.value = null;
    try {
      final String home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
      if (home.isEmpty) {
        throw Exception('无法确定用户目录');
      }
      final Directory dir = Directory(p.join(home, '.google_workspace_mcp', 'credentials'));
      if (!await dir.exists()) {
        throw Exception('未找到本机 Google 授权目录：${dir.path}');
      }

      Map<String, dynamic>? chosen;
      await for (final FileSystemEntity entity in dir.list()) {
        if (entity is! File || !entity.path.toLowerCase().endsWith('.json')) {
          continue;
        }
        try {
          final dynamic decoded = jsonDecode(await entity.readAsString());
          if (decoded is Map && decoded['refresh_token'] is String && (decoded['refresh_token'] as String).isNotEmpty) {
            final Map<String, dynamic> map = Map<String, dynamic>.from(decoded);
            if (map['client_id'] == googleOAuthClientId) {
              chosen = map;
              break;
            }
            chosen ??= map;
          }
        } catch (_) {
          // 跳过非授权 JSON
        }
      }
      if (chosen == null) {
        throw Exception('本机授权目录里没有可用的 refresh_token JSON');
      }

      _accessToken = chosen['token'] as String? ?? chosen['access_token'] as String?;
      _refreshToken = chosen['refresh_token'] as String?;
      _expiry = null;

      // 立即强制刷新一次，验证 refresh_token 仍然有效。
      await accessToken(forceRefresh: true);
      await _fetchAndSaveEmail();
      await _persist();
      isAuthorized.value = _refreshToken?.isNotEmpty == true;
      log.info('GoogleDriveAuth: imported local credential success, email=${email.value}');
    } catch (e, s) {
      lastError.value = e.toString();
      log.error('GoogleDriveAuth: import local credential failed', e, s);
      rethrow;
    }
  }

  Future<void> _exchangeCode({required String code, required String redirectUri, required String verifier}) async {
    final Map<String, dynamic> data = await _tokenRequest({
      'code': code,
      'client_id': googleOAuthClientId,
      'client_secret': googleOAuthClientSecret,
      'redirect_uri': redirectUri,
      'grant_type': 'authorization_code',
      'code_verifier': verifier,
    });
    _applyTokenResponse(data);
    await _fetchAndSaveEmail();
    await _persist();
    isAuthorized.value = _refreshToken?.isNotEmpty == true;
  }

  /// 取可用 access token；过期前 60 秒内或 [forceRefresh] 时用 refresh_token 刷新。
  Future<String> accessToken({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        _accessToken != null &&
        _accessToken!.isNotEmpty &&
        _expiry != null &&
        DateTime.now().isBefore(_expiry!.subtract(const Duration(seconds: 60)))) {
      return _accessToken!;
    }
    if (_refreshToken == null || _refreshToken!.isEmpty) {
      throw GoogleDriveApiException(401, '尚未登录 Google 账号');
    }

    try {
      final Map<String, dynamic> data = await _tokenRequest({
        'client_id': googleOAuthClientId,
        'client_secret': googleOAuthClientSecret,
        'refresh_token': _refreshToken!,
        'grant_type': 'refresh_token',
      });
      _applyTokenResponse(data);
      await _persist();
      isAuthorized.value = true;
      return _accessToken!;
    } on DioException catch (e) {
      final int? status = e.response?.statusCode;
      final String body = e.response?.data?.toString() ?? '';
      if (status == 400 && body.contains('invalid_grant')) {
        await signOut();
        throw GoogleDriveApiException(400, 'Google 授权已过期或被撤销，请重新登录');
      }
      final String detail = e.message ?? e.toString();
      throw GoogleDriveApiException(status, '刷新 Google access token 失败: $detail');
    }
  }

  Future<void> signOut() async {
    _accessToken = null;
    _refreshToken = null;
    _expiry = null;
    email.value = '';
    isAuthorized.value = false;
    try {
      if (await _authFile.exists()) {
        await _authFile.delete();
      }
    } catch (e, s) {
      log.error('GoogleDriveAuth: delete auth file failed', e, s);
    }
    log.info('GoogleDriveAuth: signed out');
  }

  Future<Map<String, dynamic>> _tokenRequest(Map<String, String> body) async {
    try {
      final Response<dynamic> response = await dio.post(
        googleOAuthTokenEndpoint,
        data: body,
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      final dynamic data = response.data;
      if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
      throw GoogleDriveApiException(null, 'token 接口返回异常: $data');
    } on DioException catch (e) {
      final int? status = e.response?.statusCode;
      final dynamic data = e.response?.data;
      String detail = e.message ?? e.toString();
      if (data is Map && data['error'] is String) {
        detail = '${data['error']}: ${data['error_description'] ?? ''}';
      }
      throw GoogleDriveApiException(status, 'Google token 请求失败($detail)');
    }
  }

  void _applyTokenResponse(Map<String, dynamic> data) {
    if (data['access_token'] is String && (data['access_token'] as String).isNotEmpty) {
      _accessToken = data['access_token'] as String;
    } else {
      throw GoogleDriveApiException(null, 'token 响应缺少 access_token');
    }
    if (data['refresh_token'] is String && (data['refresh_token'] as String).isNotEmpty) {
      _refreshToken = data['refresh_token'] as String;
    }
    final int expiresIn = (data['expires_in'] as num?)?.toInt() ?? 3600;
    _expiry = DateTime.now().add(Duration(seconds: expiresIn));
  }

  Future<void> _fetchAndSaveEmail() async {
    if (_accessToken == null) {
      return;
    }
    try {
      final Response<dynamic> response = await dio.get(
        googleOAuthUserInfoEndpoint,
        options: Options(headers: {HttpHeaders.authorizationHeader: 'Bearer $_accessToken'}),
      );
      final dynamic data = response.data;
      if (data is Map && data['email'] is String) {
        email.value = data['email'] as String;
      }
    } catch (e, s) {
      log.error('GoogleDriveAuth: fetch userinfo failed', e, s);
    }
  }

  static String _randomUrlSafe(int byteLength) {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(byteLength, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }
}