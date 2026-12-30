import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:get/get.dart' hide Response;
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mirror_browse_router.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/proxy_util.dart';
import 'package:jhentai/src/utils/cookie_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

class MirrorProbeResult {
  const MirrorProbeResult({
    required this.status,
    required this.detail,
    this.latencyMs,
  });

  final MirrorProbeStatus status;
  final String detail;
  final int? latencyMs;
}

MirrorDownloadService mirrorDownloadService = MirrorDownloadService();

/// 全局镜像优先下载服务：仅接管画廊下载链路的三步请求，不改动正常浏览/搜索/收藏。
class MirrorDownloadService {
  static const String browserUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const String browserHtmlAccept =
      'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8';
  static const String browserImageAccept =
      'image/avif,image/webp,image/apng,image/*,*/*;q=0.8';
  static const String browserAcceptLanguage = 'zh-CN,zh;q=0.9,en;q=0.8';
  static const String defaultProbeSampleGalleryUrl =
      'https://exhentai.org/g/4138070/39a91f6be8/';

  final RxInt mirrorHits = 0.obs;
  final RxInt mirrorFallbacks = 0.obs;
  final RxnString lastUsedMirrorName = RxnString();
  final RxnString lastError = RxnString();

  final Map<int, String> _lastGalleryMirrorId = <int, String>{};

  /// 运行时镜像冷却：详情页 / 图页请求遇到整站故障（5xx、接收超时）后短期内
  /// 直接跳过该镜像。源站 521/522 期间 Cloudflare 会挂到客户端超时，没有冷却的
  /// 话 12 个下载 worker 每 12s 会对两个镜像重新各等一轮超时，既卡住下载也把
  /// 浏览详情页拖慢。冷却结束自动重试，成功即清除。
  static const Duration _mirrorOutageRuntimeCooldown = Duration(seconds: 30);
  static const Duration _mirrorFailureRuntimeCooldown = Duration(seconds: 8);

  /// 镜像出口 IP 被源站限流封禁（ban 页）时的整站冷却：短冷却内重试仍会被 ban，
  /// 按 8s 单次失败冷却会让 12 个下载 worker 反复撞限流页。
  static const Duration _mirrorOriginBanRuntimeCooldown = Duration(minutes: 5);
  final Map<String, DateTime> _mirrorRuntimeCooldownUntil =
      <String, DateTime>{};

  bool _isMirrorRuntimeCoolingDown(String baseUrl) {
    final String key = MirrorSiteConfig.normalizeBaseUrl(baseUrl);
    final DateTime? until = _mirrorRuntimeCooldownUntil[key];
    if (until == null) {
      return false;
    }
    if (DateTime.now().isAfter(until)) {
      _mirrorRuntimeCooldownUntil.remove(key);
      return false;
    }
    return true;
  }

  void _markMirrorRuntimeFailure(String baseUrl, {Duration? cooldown}) {
    final String key = MirrorSiteConfig.normalizeBaseUrl(baseUrl);
    _mirrorRuntimeCooldownUntil[key] =
        DateTime.now().add(cooldown ?? _mirrorFailureRuntimeCooldown);
  }

  void _clearMirrorRuntimeFailure(String baseUrl) {
    _mirrorRuntimeCooldownUntil
        .remove(MirrorSiteConfig.normalizeBaseUrl(baseUrl));
  }

  static Map<String, String> buildHtmlHeaders({String? referer}) =>
      <String, String>{
        HttpHeaders.userAgentHeader: browserUserAgent,
        HttpHeaders.acceptHeader: browserHtmlAccept,
        HttpHeaders.acceptLanguageHeader: browserAcceptLanguage,
        if (referer != null && referer.isNotEmpty)
          HttpHeaders.refererHeader: referer,
      };

  /// 镜像 HTML 请求头。通用反代访问 `exhentai.org` 时附带 App 已有的 EX Cookie：
  /// 反代本身不登录 EX，缺 Cookie 会被 ExHentai 302 到 `/?poni=no`；专有镜像域
  /// 仍不带 E 站 Cookie，避免把登录凭据发给非反代第三方。
  static Map<String, String> buildHtmlHeadersForMirror({
    String? referer,
    required String mirrorBaseUrl,
    required String originUrl,
  }) {
    final Map<String, String> headers = buildHtmlHeaders(referer: referer);
    final Uri? origin = Uri.tryParse(originUrl.trim());
    final String targetHost = origin?.queryParameters['proxy_host']
            ?.toLowerCase() ??
        origin?.host.toLowerCase() ??
        '';
    if (MirrorSiteConfig.isKnownReverseProxyBaseUrl(mirrorBaseUrl) &&
        (targetHost == 'exhentai.org' || targetHost.endsWith('.exhentai.org'))) {
      try {
        final String cookie = CookieUtil.parse2String(ehRequest.cookies);
        if (cookie.isNotEmpty) {
          headers[HttpHeaders.cookieHeader] = cookie;
        }
      } catch (_) {
        // 测试或 cookie 管理器尚未初始化：不带 Cookie 发出，由调用方按失败处理。
      }
    }
    return headers;
  }

  /// 按基址里的 `proxy_host` 查询参数判断本次反代目标站并动态改写。
  static void applyReverseProxyTarget(Map<String, String> query, Uri origin) {
    if (!query.containsKey('proxy_host')) {
      return;
    }
    if (origin.host != 'exhentai.org' && origin.host != 'e-hentai.org') {
      return;
    }
    query['proxy_host'] = origin.host;
    query['proxy_scheme'] = origin.scheme;
  }

  static Map<String, String> buildImageHeaders({String? referer}) =>
      <String, String>{
        HttpHeaders.userAgentHeader: browserUserAgent,
        HttpHeaders.acceptHeader: browserImageAccept,
        HttpHeaders.acceptLanguageHeader: browserAcceptLanguage,
        if (referer != null && referer.isNotEmpty)
          HttpHeaders.refererHeader: referer,
      };

  static String rewriteDetailUrl(
    String galleryUrl,
    String mirrorBaseUrl, {
    int? thumbnailsPageIndex,
  }) {
    final String base = MirrorSiteConfig.normalizeBaseUrl(mirrorBaseUrl);
    final Uri mirrorUri = Uri.parse(base);
    final Uri src = Uri.parse(galleryUrl.trim());
    final String cleanPath =
        src.path.startsWith('/') ? src.path : '/${src.path}';

    final Map<String, String> qp =
        Map<String, String>.from(mirrorUri.queryParameters)
          ..addAll(src.queryParameters);
    applyReverseProxyTarget(qp, src);
    if (thumbnailsPageIndex != null && thumbnailsPageIndex > 0) {
      qp['p'] = thumbnailsPageIndex.toString();
    } else if (thumbnailsPageIndex == 0) {
      qp.remove('p');
    }

    return Uri(
      scheme: mirrorUri.scheme,
      host: mirrorUri.host,
      port: mirrorUri.hasPort ? mirrorUri.port : null,
      path: cleanPath,
      queryParameters: qp.isEmpty ? null : qp,
    ).toString();
  }

  static String rewriteImagePageUrl(
    String imagePageHref,
    String mirrorBaseUrl, {
    String? reloadKey,
  }) {
    final String base = MirrorSiteConfig.normalizeBaseUrl(mirrorBaseUrl);
    final Uri mirrorUri = Uri.parse(base);
    final String raw = imagePageHref.trim();
    final Uri src = raw.startsWith('/')
        ? Uri.parse('https://exhentai.org$raw')
        : Uri.parse(raw);
    final String cleanPath =
        src.path.startsWith('/') ? src.path : '/${src.path}';

    final Map<String, String> qp =
        Map<String, String>.from(mirrorUri.queryParameters)
          ..addAll(src.queryParameters);
    applyReverseProxyTarget(qp, src);
    if (reloadKey != null && reloadKey.isNotEmpty) {
      qp['nl'] = reloadKey;
    }

    return Uri(
      scheme: mirrorUri.scheme,
      host: mirrorUri.host,
      port: mirrorUri.hasPort ? mirrorUri.port : null,
      path: cleanPath,
      queryParameters: qp.isEmpty ? null : qp,
    ).toString();
  }

  /// 镜像站群的图片代理。站点的 service worker 用
  /// `https://proxy.<镜像域>/<path>?proxy_host=<host:端口>&proxy_scheme=https` 取图。
  /// 这里以「谁给的图页，就用谁的图」为准：每个镜像优先用它自己的 proxy 子域，
  /// 没有可用代理域的镜像才退回 [imageProxyBaseUrl]。
  static const String imageProxyBaseUrl = 'https://proxy.moonchan.xyz';

  /// 各镜像自己的图片代理域，见 `knownMirrorImageProxyBases`。
  static const Map<String, String> knownImageProxyBases =
      knownMirrorImageProxyBases;

  /// 该镜像自己的图片代理域；没有可用代理时返回 null。
  static String? imageProxyBaseForMirror(MirrorSiteConfig mirror) =>
      imageProxyBaseForMirrorBaseUrl(mirror.baseUrl);

  /// 把镜像图页给出的 H@H 图源改写为该镜像自己的图片代理地址。
  /// 本地直连高端口节点会在 TLS 握手阶段被断开，镜像服务器自己取得到。
  static String? buildMirrorImageProxyUrl(
      String imageUrl, MirrorSiteConfig mirror) {
    final String proxyBase =
        imageProxyBaseForMirror(mirror) ?? imageProxyBaseUrl;
    return buildImageProxyUrlForBase(imageUrl, proxyBase);
  }

  /// 用任意图片代理基址（`https://proxy.<镜像域>`）包装图片地址：
  /// 路径原样，目标域与协议放进 `proxy_host` / `proxy_scheme`。
  static String? buildImageProxyUrlForBase(String imageUrl, String proxyBase) {
    final Uri? img = Uri.tryParse(imageUrl.trim());
    if (img == null || img.host.isEmpty || proxyBase.isEmpty) {
      return null;
    }
    final String hostWithPort =
        img.hasPort ? '${img.host}:${img.port}' : img.host;
    final StringBuffer url = StringBuffer(proxyBase)
      ..write(img.path)
      ..write('?proxy_host=')
      ..write(Uri.encodeComponent(hostWithPort))
      ..write('&proxy_scheme=')
      ..write(img.scheme);
    if (img.query.isNotEmpty) {
      url.write('&');
      url.write(img.query);
    }
    return url.toString();
  }

  static String resolveImageUrl(String rawImageUrl, String mirrorBaseUrl) {
    final String trimmed = rawImageUrl.trim();
    if (trimmed.isEmpty) {
      return trimmed;
    }
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    final String base = MirrorSiteConfig.normalizeBaseUrl(mirrorBaseUrl);
    if (trimmed.startsWith('/')) {
      return '$base$trimmed';
    }
    return '$base/$trimmed';
  }

  /// 图片 URL 是否由镜像域名自身托管（如代理图床）；`*.hath.network` 等源站/H@H CDN 节点返回 false。
  static bool isMirrorHostedImageUrl(String imageUrl, String mirrorBaseUrl) {
    final Uri? imgUri = Uri.tryParse(imageUrl.trim());
    final Uri? mirrorUri =
        Uri.tryParse(MirrorSiteConfig.normalizeBaseUrl(mirrorBaseUrl));
    if (imgUri == null ||
        mirrorUri == null ||
        imgUri.host.isEmpty ||
        mirrorUri.host.isEmpty) {
      return false;
    }
    return imgUri.host.toLowerCase() == mirrorUri.host.toLowerCase();
  }

  static Future<T> _runParser<T>(
    T Function(Headers headers, dynamic data) parser,
    Headers headers,
    dynamic data,
  ) async {
    try {
      return await isolateService.run(
          (List<dynamic> list) => parser(list[0] as Headers, list[1]),
          <dynamic>[headers, data]);
    } on Error catch (e) {
      if (e.toString().contains('LateInitializationError')) {
        return parser(headers, data);
      }
      rethrow;
    }
  }

  static MirrorProbeResult classifyMirrorResponse({
    required int statusCode,
    required Map<String, List<String>> headers,
    required String body,
    required int latencyMs,
  }) {
    final String cfMitigated =
        (headers['cf-mitigated'] ?? const <String>[]).join(',').toLowerCase();
    final String serverHeader =
        (headers['server'] ?? const <String>[]).join(',').toLowerCase();
    final String lower = body.toLowerCase();

    if (cfMitigated.contains('challenge') ||
        ((statusCode == 403 || statusCode == 503) &&
            (serverHeader.contains('cloudflare') ||
                lower.contains('just a moment') ||
                lower.contains('cf-browser-verification') ||
                lower.contains('_cf_chl_opt') ||
                lower.contains('attention required! | cloudflare')))) {
      return MirrorProbeResult(
        status: MirrorProbeStatus.challenge,
        latencyMs: latencyMs,
        detail: 'Cloudflare 验证拦截 (HTTP $statusCode)',
      );
    }

    if (body.isEmpty) {
      return MirrorProbeResult(
        status: MirrorProbeStatus.error,
        latencyMs: latencyMs,
        detail: '空响应 / Sad Panda (HTTP $statusCode)',
      );
    }

    if (body.startsWith('Your IP address') ||
        body.startsWith('This IP address')) {
      return MirrorProbeResult(
        status: MirrorProbeStatus.error,
        latencyMs: latencyMs,
        detail: '镜像出口 IP 被源站限流: ${body.split('\n').first}',
      );
    }

    if (statusCode == 200) {
      final bool hasDetailDom = body.contains('id="gdt"') ||
          body.contains("id='gdt'") ||
          body.contains('class="gpc"');
      final bool hasImageDom =
          body.contains('id="img"') || body.contains("id='img'");
      final bool hasListDom =
          (body.contains('id="nb"') || body.contains("id='nb'")) &&
              (body.contains('class="itg"') ||
                  body.contains('class="gl1t"') ||
                  body.contains('class="gltc"') ||
                  body.contains('class="glink"'));
      if (hasDetailDom || hasImageDom || hasListDom) {
        return MirrorProbeResult(
          status: MirrorProbeStatus.available,
          latencyMs: latencyMs,
          detail: '真可用（HTTP 200，已识别 ExHentai 画廊 DOM，耗时 ${latencyMs}ms）',
        );
      }

      return MirrorProbeResult(
        status: MirrorProbeStatus.invalid,
        latencyMs: latencyMs,
        detail: '非 ExHentai 镜像页面（HTTP 200 但未检测到画廊结构，疑似停服或停放页）',
      );
    }

    return MirrorProbeResult(
      status: MirrorProbeStatus.error,
      latencyMs: latencyMs,
      detail: 'HTTP $statusCode',
    );
  }

  static String _safeSystemProxyAddress() {
    try {
      return ehRequest.systemProxyAddress;
    } catch (_) {
      return '';
    }
  }

  Dio _buildDio({
    required bool useProxy,
    bool forceDirect = false,
    int? explicitLocalProxyPort,
    String? explicitProxyAddress,
    // 与上游 EHRequest 一致：超时一律取用户设置，不在镜像代码里硬编码。
    Duration? connectTimeout,
    Duration? receiveTimeout,
  }) {
    final Dio dio = Dio(
      BaseOptions(
        connectTimeout: connectTimeout ??
            Duration(milliseconds: networkSetting.connectTimeout.value),
        receiveTimeout: receiveTimeout ??
            Duration(milliseconds: networkSetting.receiveTimeout.value),
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final HttpClient client;
        if (explicitProxyAddress != null && explicitProxyAddress.isNotEmpty ||
            explicitLocalProxyPort != null && explicitLocalProxyPort > 0) {
          client = createRawHttpClient();
          if (explicitProxyAddress != null && explicitProxyAddress.isNotEmpty) {
            client.findProxy = (_) => 'PROXY $explicitProxyAddress';
          } else {
            final int localPort = explicitLocalProxyPort!;
            client.findProxy = (_) => localLoopbackProxyDirective(localPort);
          }
        } else if (!useProxy) {
          // 镜像直连：不用 MihomoPool 节点，也不依赖代理设置；如果系统代理是本机
          // 回环端口，交给它按 Clash 的 DIRECT 规则出站，避开 TUN 直连 TLS 卡死。
          // 不用自定义 connectionFactory：自己 Socket.connect + SecureSocket 会
          // 让连接无法回收，实测跑几分钟就报 errno 10055（系统缓冲区空间不足）。
          client = createRawHttpClient();
          client.findProxy = (_) => mirrorDirectProxyDirective(
                systemProxyAddress: _safeSystemProxyAddress(),
                useSystemProxy:
                    networkSetting.proxyType.value == JProxyType.system,
              );
        } else {
          client = HttpClient();
          final List<int> hathPorts =
              clashBridgeService.getReachableProxyPortsForHath();
          final int? poolPort = hathPorts.isNotEmpty
              ? hathPorts.first
              : clashBridgeService.activePort;
          final String sysAddr = _safeSystemProxyAddress();
          if (poolPort != null && poolPort > 0) {
            final int localPoolPort = poolPort;
            client.findProxy =
                (_) => localLoopbackProxyDirective(localPoolPort);
          } else if (networkSetting.proxyType.value == JProxyType.http &&
              networkSetting.proxyAddress.value.isNotEmpty) {
            client.findProxy =
                (_) => 'PROXY ${networkSetting.proxyAddress.value}';
          } else if ((networkSetting.proxyType.value == JProxyType.socks5 ||
                  networkSetting.proxyType.value == JProxyType.socks4) &&
              networkSetting.proxyAddress.value.isNotEmpty) {
            client.findProxy =
                (_) => 'SOCKS5 ${networkSetting.proxyAddress.value}';
          } else if (sysAddr.isNotEmpty) {
            client.findProxy = (_) => 'PROXY $sysAddr';
          } else {
            client.findProxy = (_) => 'DIRECT';
          }
        }
        return client;
      },
    );
    return dio;
  }

  /// 真实 IP 缓存：本机 TUN 会把所有域名解析成 198.18.x.x（Fake-IP），
  /// 直接用系统解析等于把镜像请求又交回 Clash。这里走 DNS-over-HTTPS 拿真实地址。
  final Map<String, List<InternetAddress>> _realIpCache =
      <String, List<InternetAddress>>{};

  Future<List<InternetAddress>> resolveRealIp(String host) async {
    final List<InternetAddress>? cached = _realIpCache[host];
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }

    /// host 本身就是 IP（H@H 节点常见）：直接返回，不需要解析。
    final InternetAddress? literal = InternetAddress.tryParse(host);
    if (literal != null) {
      _realIpCache[host] = <InternetAddress>[literal];
      return <InternetAddress>[literal];
    }

    /// 用 dart:io 的 HttpClient 直接发 DoH（Dio 在这里会抛 DioException [unknown]），
    /// 多个公共 DoH 端点依次尝试。DoH 的 content-type 是 application/dns-json，
    /// 所以自己读字符串再 jsonDecode。
    ///
    /// 本机 TUN 会把 jhentai.exe 的 TLS 打到 223.5.5.5 时直接中断握手，
    /// 所以第二次改为走 Clash 的 DIRECT 出站端口再解析一次。
    const List<String> endpoints = <String>[
      'https://223.5.5.5/resolve',
      'https://1.12.12.12/resolve',
      'https://dns.alidns.com/resolve',
    ];
    for (int attempt = 0; attempt < 2; attempt++) {
      if (attempt == 1) {
        final int? directPort = clashBridgeService.directPort;
        if (directPort == null || directPort <= 0) {
          break;
        }
      }
      for (final String endpoint in endpoints) {
        final HttpClient client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 6)
          ..idleTimeout = const Duration(seconds: 2);
        if (attempt == 1) {
          final int directPort = clashBridgeService.directPort!;
          client.findProxy = (_) => localLoopbackProxyDirective(directPort);
        }
        try {
          final HttpClientRequest request = await client.getUrl(
            Uri.parse(
                '$endpoint?name=${Uri.encodeQueryComponent(host)}&type=A'),
          );
          request.headers.set('accept', 'application/dns-json');
          final HttpClientResponse response = await request.close();
          final String body = await response.transform(utf8.decoder).join();
          final dynamic data = jsonDecode(body);
          if (data is Map && data['Answer'] is List) {
            final List<InternetAddress> ips = (data['Answer'] as List)
                .where((dynamic e) => e is Map && e['type'] == 1)
                .map((dynamic e) =>
                    InternetAddress.tryParse('${(e as Map)['data']}'))
                .whereType<InternetAddress>()
                .toList();
            if (ips.isNotEmpty) {
              log.info(
                  'Mirror DoH $host -> ${ips.map((InternetAddress e) => e.address).join(',')}');
              _realIpCache[host] = ips;
              return ips;
            }
          }
          log.info('Mirror DoH $host via $endpoint empty answer');
        } catch (e) {
          log.info(
              'Mirror DoH $host via $endpoint failed(attempt=$attempt): $e');
        } finally {
          client.close(force: false);
        }
      }
    }

    final List<InternetAddress> fallback = await InternetAddress.lookup(host);
    _realIpCache[host] = fallback;
    return fallback;
  }

  /// 图页请求复用同一个客户端：镜像单连接只有 3 KB/s，每次新建 HttpClient
  /// 都要重新走一遍 TLS 握手（境外 RTT 高，一次 1–2 秒），几十张图累积起来很可观。
  final Map<bool, Dio> _htmlDioCache = <bool, Dio>{};

  /// 镜像 HTML 页（详情页/图页）的时限兜底与重试（F47）。
  ///
  /// 实测空载单次 TLS 握手就要 1–2s；下载高峰走 TUN 时，用户设置的 6s
  /// connectTimeout 会被偶发填满，于是每个镜像各超时一次就被包装成
  /// 「所有已启用镜像站均不可用」——可同一会话里图页仍成功命中 219 次，
  /// 镜像本身是好的。所以：HTML 页时限不低于 12s；连接阶段失败再给一次机会；
  /// 只有出现非连接类失败时才说「均不可用」。
  static const int _htmlMinTimeoutMs = 12000;
  static const int _htmlConnectAttempts = 2;
  static const Duration _htmlRetryDelay = Duration(milliseconds: 400);

  static Duration htmlPageTimeout(int configuredMs) => Duration(
      milliseconds:
          configuredMs < _htmlMinTimeoutMs ? _htmlMinTimeoutMs : configuredMs);

  static bool isConnectionStageFailure(DioException e) =>
      e.type == DioExceptionType.connectionTimeout ||
      e.type == DioExceptionType.connectionError ||
      e.type == DioExceptionType.receiveTimeout ||
      e.type == DioExceptionType.badCertificate ||
      _isTlsHandshakeFailure(e);

  /// 镜像在 TLS 握手阶段被对端掐断（dio 归为 unknown + HandshakeException，
  /// 实测 ex.4545810.xyz 会间歇出现）：本质是连接级失败，应重试并冷却镜像。
  static bool _isTlsHandshakeFailure(DioException e) {
    final Object? err = e.error;
    if (err is TlsException) {
      return true;
    }
    final String text = '${e.message} $err';
    return text.contains('HandshakeException') ||
        text.contains('Connection terminated during handshake') ||
        text.contains('TlsException');
  }

  /// 全部镜像都在连接阶段超时、没有任何一个给出确定性的失败时，
  /// 这是瞬时网络/排队问题，不是「镜像不可用」。
  static String mirrorFailureMessage(
      String? lastFailure, bool sawNonConnectFailure) {
    if (sawNonConnectFailure) {
      return '所有已启用镜像站均不可用（${lastFailure ?? '未知错误'}）';
    }
    return '镜像连接超时（每个已启用镜像已重试 ${_htmlConnectAttempts - 1} 次仍未建连，稍后重试；${lastFailure ?? '未知错误'}）';
  }

  Dio _htmlDioFor(bool useProxy) => _htmlDioCache.putIfAbsent(
        useProxy,
        () => _buildDio(
          useProxy: useProxy,
          connectTimeout: htmlPageTimeout(networkSetting.connectTimeout.value),
          receiveTimeout: htmlPageTimeout(networkSetting.receiveTimeout.value),
        ),
      );

  List<MirrorSiteConfig> _orderedEnabledMirrorsForGallery(int gid) {
    final List<MirrorSiteConfig> enabled = mirrorDownloadSetting.enabledMirrors;
    if (enabled.length <= 1) {
      return enabled;
    }
    final String? preferredId = _lastGalleryMirrorId[gid];
    if (preferredId == null) {
      return enabled;
    }
    final int idx =
        enabled.indexWhere((MirrorSiteConfig m) => m.id == preferredId);
    if (idx <= 0) {
      return enabled;
    }
    return <MirrorSiteConfig>[
      enabled[idx],
      ...enabled.where((MirrorSiteConfig m) => m.id != preferredId),
    ];
  }

  Future<MirrorProbeResult> probeMirror(
    MirrorSiteConfig mirror, {
    String? sampleGalleryUrl,
  }) async {
    mirrorDownloadSetting.setMirrorProbing(mirror.id);

    /// 2026-12-14 实测（同一详情页 12,736 字节）：直连 2.25s、走活跃代理 6.75s。
    /// HTML 页面小、耗时全在 RTT，所以**页面固定直连**；图片才按 `useProxy` 走代理。
    final Dio dio = _htmlDioFor(false);
    final Stopwatch sw = Stopwatch()..start();
    final String probeUrl = rewriteDetailUrl(
      sampleGalleryUrl ?? defaultProbeSampleGalleryUrl,
      mirror.baseUrl,
    );
    try {
      final Response<String> resp = await dio.get<String>(
        probeUrl,
        options: Options(
          headers: buildHtmlHeadersForMirror(
            referer: '${mirror.baseUrl}/',
            mirrorBaseUrl: mirror.baseUrl,
            originUrl: probeUrl,
          ),
          responseType: ResponseType.plain,
          validateStatus: (int? s) => s != null && s < 600,
        ),
      );
      sw.stop();
      final MirrorProbeResult res = classifyMirrorResponse(
        statusCode: resp.statusCode ?? 0,
        headers: resp.headers.map,
        body: resp.data ?? '',
        latencyMs: sw.elapsedMilliseconds,
      );
      await mirrorDownloadSetting.updateMirrorProbeResult(
        mirror.id,
        status: res.status,
        latencyMs: res.latencyMs,
        detail: res.detail,
      );
      log.info(
        'MirrorProbe [${mirror.name}] direct=${!mirror.useProxy} status=${res.status.name} '
        'latency=${res.latencyMs}ms detail=${res.detail}',
      );
      return res;
    } catch (e) {
      sw.stop();
      final MirrorProbeResult res = MirrorProbeResult(
        status: MirrorProbeStatus.error,
        latencyMs: sw.elapsedMilliseconds,
        detail: '连接失败: $e',
      );
      await mirrorDownloadSetting.updateMirrorProbeResult(
        mirror.id,
        status: res.status,
        latencyMs: res.latencyMs,
        detail: res.detail,
      );
      log.warning('MirrorProbe [${mirror.name}] error: $e');
      return res;
    } finally {
      // 缓存实例不能关闭：adapter 一旦 closed，后续请求全失败；连接交给 idleTimeout 回收
    }
  }

  Future<void> probeAllMirrors({String? sampleGalleryUrl}) async {
    final List<MirrorSiteConfig> list = mirrorDownloadSetting.mirrors.toList();
    await Future.wait(
      list.map((MirrorSiteConfig m) =>
          probeMirror(m, sampleGalleryUrl: sampleGalleryUrl)),
    );
  }

  Future<DetailPageInfo?> tryFetchDetailPage({
    required int gid,
    required String galleryUrl,
    required int thumbnailsPageIndex,
    required CancelToken cancelToken,
  }) async {
    if (mirrorDownloadSetting.enableMirrorDownload.isFalse) {
      return null;
    }
    final List<MirrorSiteConfig> candidates =
        _orderedEnabledMirrorsForGallery(gid);
    if (candidates.isEmpty) {
      return null;
    }

    String? lastFailure;
    bool sawNonConnectFailure = false;
    for (final MirrorSiteConfig mirror in candidates) {
      if (cancelToken.isCancelled) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: galleryUrl),
          reason: null,
        );
      }
      if (_isMirrorRuntimeCoolingDown(mirror.baseUrl)) {
        log.download(
            'Mirror detail skip [${mirror.name}]: outage cooling down, gid=$gid page=$thumbnailsPageIndex');
        continue;
      }
      final String targetUrl = rewriteDetailUrl(
        galleryUrl,
        mirror.baseUrl,
        thumbnailsPageIndex: thumbnailsPageIndex,
      );

      /// HTML 页面固定直连：页面小、纯 RTT，走代理反而慢 3 倍（实测 2.25s → 6.75s）。
      final Dio dio = _htmlDioFor(false);
      for (int attempt = 1; attempt <= _htmlConnectAttempts; attempt++) {
        try {
          final Response<String> resp = await dio.get<String>(
            targetUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: buildHtmlHeadersForMirror(
                referer: '${mirror.baseUrl}/',
                mirrorBaseUrl: mirror.baseUrl,
                originUrl: galleryUrl,
              ),
              responseType: ResponseType.plain,
              validateStatus: (int? s) => s != null && s < 600,
            ),
          );
          final MirrorProbeResult check = classifyMirrorResponse(
            statusCode: resp.statusCode ?? 0,
            headers: resp.headers.map,
            body: resp.data ?? '',
            latencyMs: 0,
          );
          if (check.status != MirrorProbeStatus.available) {
            sawNonConnectFailure = true;
            lastFailure = '${mirror.name}: ${check.detail}';
            if (MirrorBrowseRouter.isOriginBanPage(resp.data ?? '')) {
              _markMirrorRuntimeFailure(mirror.baseUrl,
                  cooldown: _mirrorOriginBanRuntimeCooldown);
            } else if ((resp.statusCode ?? 0) >= 500) {
              _markMirrorRuntimeFailure(mirror.baseUrl,
                  cooldown: _mirrorOutageRuntimeCooldown);
            } else {
              _markMirrorRuntimeFailure(mirror.baseUrl);
            }

            /// 诊断：把真实请求 URI、跳转链、响应体开头一起打出来，
            /// 否则只看到 "HTTP 400" 无法判断是镜像拒了还是客户端发歪了。
            final String body =
                (resp.data ?? '').toString().replaceAll(RegExp(r'\s+'), ' ');
            log.download(
              'Mirror detail skip ($lastFailure) status=${resp.statusCode} '
              'uri=${resp.requestOptions.uri} redirects=${resp.redirects.map((RedirectRecord r) => r.location).join('->')} '
              'body=${body.length > 220 ? body.substring(0, 220) : body}',
            );
            break;
          }
          final DetailPageInfo info = await _runParser(
            EHSpiderParser.detailPage2RangeAndThumbnails,
            resp.headers,
            resp.data,
          );
          _lastGalleryMirrorId[gid] = mirror.id;
          _clearMirrorRuntimeFailure(mirror.baseUrl);
          MirrorBrowseRouter.noteMirrorSuccess(mirror.baseUrl);
          mirrorHits.value++;
          lastUsedMirrorName.value = mirror.name;
          lastError.value = null;
          log.download(
              'Mirror detail hit [${mirror.name}] gid=$gid page=$thumbnailsPageIndex');
          return info;
        } on DioException catch (e) {
          if (e.type == DioExceptionType.cancel) {
            rethrow;
          }
          final bool transient = isConnectionStageFailure(e);
          if (transient && attempt < _htmlConnectAttempts) {
            log.download(
              'Mirror detail retry [${mirror.name}] attempt=$attempt/$_htmlConnectAttempts '
              'url=$targetUrl reason=${e.message ?? e.type.name}',
            );
            await Future<void>.delayed(_htmlRetryDelay);
            continue;
          }
          if (!transient) {
            sawNonConnectFailure = true;
          }
          if (transient) {
            _markMirrorRuntimeFailure(mirror.baseUrl,
                cooldown: _mirrorOutageRuntimeCooldown);
          } else {
            _markMirrorRuntimeFailure(mirror.baseUrl);
          }
          lastFailure = '${mirror.name}: ${e.message ?? e.type.name}';
          log.download('Mirror detail error ($lastFailure), url=$targetUrl');
          break;
        } catch (e) {
          sawNonConnectFailure = true;
          lastFailure = '${mirror.name}: $e';
          log.download(
              'Mirror detail parse error ($lastFailure), url=$targetUrl');
          break;
        }
      }
    }

    if (lastFailure == null &&
        candidates.every(
            (MirrorSiteConfig m) => _isMirrorRuntimeCoolingDown(m.baseUrl))) {
      lastFailure = '故障冷却中';
      sawNonConnectFailure = true;
    }
    if (lastFailure != null) {
      lastError.value = lastFailure;
    }
    if (mirrorDownloadSetting.fallbackToOriginOnFailure.isTrue) {
      mirrorFallbacks.value++;
      log.download(
          'All mirrors failed for detail gid=$gid ($lastFailure), fallback to origin');
      return null;
    }
    throw EHSiteException(
      type: EHSiteExceptionType.blankBody,
      message: mirrorFailureMessage(lastFailure, sawNonConnectFailure),
      shouldPauseAllDownloadTasks: false,
    );
  }

  Future<GalleryImage?> tryFetchImagePage({
    required int gid,
    required String imagePageHref,
    String? reloadKey,
    required bool downloadOriginal,
    required CancelToken cancelToken,
  }) async {
    if (mirrorDownloadSetting.enableMirrorDownload.isFalse) {
      return null;
    }
    final List<MirrorSiteConfig> candidates =
        _orderedEnabledMirrorsForGallery(gid);
    if (candidates.isEmpty) {
      return null;
    }

    String? lastFailure;
    bool sawNonConnectFailure = false;
    for (final MirrorSiteConfig mirror in candidates) {
      if (cancelToken.isCancelled) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: imagePageHref),
          reason: null,
        );
      }
      if (_isMirrorRuntimeCoolingDown(mirror.baseUrl)) {
        log.download(
            'Mirror imagePage skip [${mirror.name}]: outage cooling down, gid=$gid page=$imagePageHref');
        continue;
      }
      final String targetUrl = rewriteImagePageUrl(
        imagePageHref,
        mirror.baseUrl,
        reloadKey: reloadKey,
      );

      /// 图页同样固定直连（理由同详情页）。
      final Dio dio = _htmlDioFor(false);
      for (int attempt = 1; attempt <= _htmlConnectAttempts; attempt++) {
        try {
          final Response<String> resp = await dio.get<String>(
            targetUrl,
            cancelToken: cancelToken,
            options: Options(
              headers: buildHtmlHeadersForMirror(
                referer: '${mirror.baseUrl}/',
                mirrorBaseUrl: mirror.baseUrl,
                originUrl: imagePageHref,
              ),
              responseType: ResponseType.plain,
              validateStatus: (int? s) => s != null && s < 600,
            ),
          );
          final MirrorProbeResult check = classifyMirrorResponse(
            statusCode: resp.statusCode ?? 0,
            headers: resp.headers.map,
            body: resp.data ?? '',
            latencyMs: 0,
          );
          if (check.status != MirrorProbeStatus.available) {
            sawNonConnectFailure = true;
            lastFailure = '${mirror.name}: ${check.detail}';
            if (MirrorBrowseRouter.isOriginBanPage(resp.data ?? '')) {
              _markMirrorRuntimeFailure(mirror.baseUrl,
                  cooldown: _mirrorOriginBanRuntimeCooldown);
            } else if ((resp.statusCode ?? 0) >= 500) {
              _markMirrorRuntimeFailure(mirror.baseUrl,
                  cooldown: _mirrorOutageRuntimeCooldown);
            } else {
              _markMirrorRuntimeFailure(mirror.baseUrl);
            }
            log.download(
                'Mirror imagePage skip ($lastFailure), url=$targetUrl');
            break;
          }
          final GalleryImage parsed = await _runParser(
            downloadOriginal
                ? EHSpiderParser.imagePage2OriginalGalleryImage
                : EHSpiderParser.imagePage2GalleryImage,
            resp.headers,
            resp.data,
          );
          final GalleryImage resolved = parsed.copyWith(
            url: resolveImageUrl(parsed.url, mirror.baseUrl),
          );
          _lastGalleryMirrorId[gid] = mirror.id;
          _clearMirrorRuntimeFailure(mirror.baseUrl);
          MirrorBrowseRouter.noteMirrorSuccess(mirror.baseUrl);
          mirrorHits.value++;
          lastUsedMirrorName.value = mirror.name;
          lastError.value = null;
          log.download(
            'Mirror imagePage hit [${mirror.name}] gid=$gid nl=${reloadKey ?? "-"} '
            'page=$targetUrl image=${resolved.url}',
          );
          return resolved;
        } on DioException catch (e) {
          if (e.type == DioExceptionType.cancel) {
            rethrow;
          }
          final bool transient = isConnectionStageFailure(e);
          if (transient && attempt < _htmlConnectAttempts) {
            log.download(
              'Mirror imagePage retry [${mirror.name}] attempt=$attempt/$_htmlConnectAttempts '
              'url=$targetUrl reason=${e.message ?? e.type.name}',
            );
            await Future<void>.delayed(_htmlRetryDelay);
            continue;
          }
          if (!transient) {
            sawNonConnectFailure = true;
          }
          if (transient) {
            _markMirrorRuntimeFailure(mirror.baseUrl,
                cooldown: _mirrorOutageRuntimeCooldown);
          } else {
            _markMirrorRuntimeFailure(mirror.baseUrl);
          }
          lastFailure = '${mirror.name}: ${e.message ?? e.type.name}';
          log.download('Mirror imagePage error ($lastFailure), url=$targetUrl');
          break;
        } catch (e) {
          sawNonConnectFailure = true;
          lastFailure = '${mirror.name}: $e';
          log.download(
              'Mirror imagePage parse error ($lastFailure), url=$targetUrl');
          break;
        }
      }
    }

    if (lastFailure == null &&
        candidates.every(
            (MirrorSiteConfig m) => _isMirrorRuntimeCoolingDown(m.baseUrl))) {
      lastFailure = '故障冷却中';
      sawNonConnectFailure = true;
    }
    if (lastFailure != null) {
      lastError.value = lastFailure;
    }
    if (mirrorDownloadSetting.fallbackToOriginOnFailure.isTrue) {
      mirrorFallbacks.value++;
      log.download(
          'All mirrors failed for imagePage gid=$gid ($lastFailure), fallback to origin');
      return null;
    }
    throw EHSiteException(
      type: EHSiteExceptionType.blankBody,
      message: mirrorFailureMessage(lastFailure, sawNonConnectFailure),
      shouldPauseAllDownloadTasks: false,
    );
  }

  /// 记录「这本画廊的页面是哪个镜像给的」，阅读链路据此挑同一个镜像的图片代理。
  void noteServingMirror(int gid, String mirrorId) {
    _lastGalleryMirrorId[gid] = mirrorId;
  }

  /// 阅读链路专用：把图页直链改写到「给这页的那个镜像」的图片代理。
  ///
  /// 与 [rewriteToMirrorImageUrl] 同一口径，但**不看「镜像下载」开关**：
  /// 在线阅读只需要浏览开关，不能因为用户没开镜像下载就让图片回落到 `*.hath.network` 直连。
  String rewriteToMirrorImageUrlForReading(int gid, String imageUrl) =>
      _rewriteToMirrorImageUrl(gid, imageUrl);

  /// 把图页解析出的图片直链换成「这页是哪个镜像给的，就用哪个镜像的图」。
  ///
  /// 图页里已经落在镜像自己域上的地址（相对 `/h/...` 经 [resolveImageUrl] 补全）原样使用；
  /// 落在 `*.hath.network` 之类源站节点的，改写到**同一镜像**自己的图片代理
  /// （`proxy.<镜像域>`），只有该镜像没有可用代理域时才退回 [imageProxyBaseUrl]。
  String rewriteToMirrorImageUrl(int gid, String imageUrl) {
    if (mirrorDownloadSetting.enableMirrorDownload.isFalse) {
      return imageUrl;
    }
    return _rewriteToMirrorImageUrl(gid, imageUrl);
  }

  /// 展示链路（详情页缩略图/封面、列表封面、缩略图页）把源站图片地址改写到
  /// **真正允许代理该目标域**的镜像图片代理。
  ///
  /// 与阅读链路 [rewriteToMirrorImageUrl] 的差别：展示链路拿不到每张图的图页上下文，
  /// 不能假定「任意代理都能代理任意图床」。`proxy.moonchan.xyz` 就只放行 E 站图床，
  /// 对 `*.hath.network` 直接 403（EX small 缩略图全在这个域上），此前无条件偏好它
  /// 导致详情页缩略图整片裂图。[gid] 有值时优先用这本画廊的给页镜像，与阅读页同源。
  String resolveDisplayImageUrl(String imageUrl, {int? gid}) {
    if (mirrorDownloadSetting.enableMirrorBrowse.isFalse) {
      return imageUrl;
    }
    final Uri? img = Uri.tryParse(imageUrl.trim());
    if (img == null || img.host.isEmpty) {
      return imageUrl;
    }
    final String host = img.host.toLowerCase();

    /// 镜像自己托管的图或已是图片代理地址：不二次包装。
    for (final MirrorSiteConfig mirror in mirrorDownloadSetting.enabledMirrors) {
      final String mirrorHost =
          Uri.tryParse(mirror.baseUrl)?.host.toLowerCase() ?? '';
      if (mirrorHost.isNotEmpty && host == mirrorHost) {
        return imageUrl;
      }
    }
    final bool alreadyProxied = knownMirrorImageProxyBases.values.any(
      (String base) =>
          Uri.tryParse(base)?.host.toLowerCase() == host,
    );
    if (alreadyProxied) {
      return imageUrl;
    }

    /// 只改写 E 站自己的图床/节点域；第三方图床（freeimage.host 等）原样直连，
    /// 镜像反代未必放行，改写只会换来 403。
    final bool isOriginImageHost = host == 'ehgt.org' ||
        host.endsWith('.ehgt.org') ||
        host == 'exhentai.org' ||
        host.endsWith('.exhentai.org') ||
        host == 'e-hentai.org' ||
        host.endsWith('.e-hentai.org') ||
        host == 'hath.network' ||
        host.endsWith('.hath.network');
    if (!isOriginImageHost) {
      return imageUrl;
    }

    for (final String proxyBase in _displayImageProxyCandidates(host, gid)) {
      final String? rewritten = buildImageProxyUrlForBase(imageUrl, proxyBase);
      if (rewritten != null) {
        return rewritten;
      }
    }
    return imageUrl;
  }

  /// 展示链路可用的图片代理基址，按优先级去重后只保留放行 [targetHost] 的。
  ///
  /// 顺序：默认代理 [imageProxyBaseUrl]（历史验证过的入口，`ehgt.org` /
  /// `s.exhentai.org` 等需要带 Cookie 的缩略图保持原有行为）→ 该画廊给页镜像
  /// → 其它已启用镜像。全部不放行时返回空表，调用方保持原始地址（改写只会换来必然的 403）。
  List<String> _displayImageProxyCandidates(String targetHost, int? gid) {
    final List<String> ordered = <String>[imageProxyBaseUrl];
    final List<MirrorSiteConfig> mirrors = gid == null
        ? mirrorDownloadSetting.enabledMirrors
        : _orderedEnabledMirrorsForGallery(gid);
    for (final MirrorSiteConfig mirror in mirrors) {
      final String? base = imageProxyBaseForMirror(mirror);
      if (base != null) {
        ordered.add(base);
      }
    }

    final List<String> allowed = <String>[];
    for (final String base in ordered) {
      if (!imageProxyAllowsTargetHost(base, targetHost)) {
        continue;
      }
      if (allowed.contains(base)) {
        continue;
      }
      allowed.add(base);
    }
    return allowed;
  }

  String _rewriteToMirrorImageUrl(int gid, String imageUrl) {
    final List<MirrorSiteConfig> candidates =
        _orderedEnabledMirrorsForGallery(gid);
    if (candidates.isEmpty) {
      return imageUrl;
    }

    /// candidates.first 就是给这本画廊图页的那个镜像（见 _lastGalleryMirrorId）。
    final MirrorSiteConfig servingMirror = candidates.first;

    /// 镜像已自托管该图（任意已启用镜像的域名）：不做任何改写。
    for (final MirrorSiteConfig mirror in candidates) {
      if (isMirrorHostedImageUrl(imageUrl, mirror.baseUrl)) {
        return imageUrl;
      }
    }

    final Uri? img = Uri.tryParse(imageUrl);
    final String host = img?.host.toLowerCase() ?? '';

    /// 已经是某个镜像的图片代理地址：保持原样，避免二次包装。
    if (host.isNotEmpty) {
      final bool alreadyProxied = knownMirrorImageProxyBases.values.any(
        (String base) => Uri.tryParse(base)?.host.toLowerCase() == host,
      );
      if (alreadyProxied) {
        return imageUrl;
      }
    }

    /// 给页镜像自带的图片代理不放行这张图的目标域时（如 proxy.moonchan.xyz 对
    /// `*.hath.network` 必 403），改用其它放行该域的已启用镜像代理；都不放行则
    /// 保持原地址，不改写成必然 403 的断图地址。
    if (host.isNotEmpty) {
      final List<String> ordered = <String>[
        if (imageProxyBaseForMirror(servingMirror) != null)
          imageProxyBaseForMirror(servingMirror)!,
        for (final MirrorSiteConfig mirror in candidates)
          if (imageProxyBaseForMirror(mirror) != null)
            imageProxyBaseForMirror(mirror)!,
        imageProxyBaseUrl,
      ];
      for (final String base in ordered) {
        if (!imageProxyAllowsTargetHost(base, host)) {
          continue;
        }
        final String? rewritten = buildImageProxyUrlForBase(imageUrl, base);
        if (rewritten != null) {
          return rewritten;
        }
      }
      return imageUrl;
    }

    return buildMirrorImageProxyUrl(imageUrl, servingMirror) ?? imageUrl;
  }

  /// F127：把镜像图片代理地址反解回原始 H@H/源站直链。
  ///
  /// 历史版本把 `*.hath.network` 直链统一改写成
  /// `https://proxy.<镜像域>/h/...?proxy_host=<host:port>&proxy_scheme=https`
  /// 并写入数据库；单点代理一旦 flow 中断，旧图片行就永远失败。下载/阅读
  /// 前先反解出原始直链作为首选候选，镜像代理只作为失败回退。
  static String? unwrapMirrorImageProxyUrl(String imageUrl) {
    final Uri? uri = Uri.tryParse(imageUrl.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return null;
    }
    final String? target = uri.queryParameters['proxy_host'];
    if (target == null || target.isEmpty) {
      return null;
    }
    final String targetScheme = (uri.queryParameters['proxy_scheme'] ?? '').isEmpty
        ? 'https'
        : uri.queryParameters['proxy_scheme']!;
    final List<String> keptRaw = <String>[];
    for (final String part in uri.query.split('&')) {
      if (part.isEmpty) {
        continue;
      }
      final int eq = part.indexOf('=');
      final String rawKey = eq < 0 ? part : part.substring(0, eq);
      String key;
      try {
        key = Uri.decodeQueryComponent(rawKey);
      } catch (_) {
        key = rawKey;
      }
      if (key == 'proxy_host' || key == 'proxy_scheme') {
        continue;
      }
      keptRaw.add(part);
    }
    final String base = '$targetScheme://$target${uri.path}';
    return keptRaw.isEmpty ? base : '$base?${keptRaw.join('&')}';
  }

  /// F127：图片下载/阅读候选地址。原始直链优先，随后是放行该目标域的
  /// 已启用镜像图片代理，最后保留库中旧代理地址兜底；去重且保持顺序。
  static List<String> imageDownloadCandidateUrls(
    int gid,
    String imageUrl, {
    bool allowProxy = true,
  }) {
    final String trimmed = imageUrl.trim();
    if (trimmed.isEmpty) {
      return const <String>[];
    }
    final String? unwrapped = unwrapMirrorImageProxyUrl(trimmed);
    final String origin =
        (unwrapped != null && unwrapped.isNotEmpty) ? unwrapped : trimmed;
    final List<String> candidates = <String>[origin];
    if (!allowProxy) {
      return candidates;
    }
    final Uri? originUri = Uri.tryParse(origin);
    final String host = originUri?.host.toLowerCase() ?? '';
    if (originUri == null || host.isEmpty) {
      return candidates;
    }
    for (final MirrorSiteConfig mirror in mirrorDownloadSetting.enabledMirrors) {
      if (isMirrorHostedImageUrl(origin, mirror.baseUrl)) {
        return candidates;
      }
    }
    final List<String> bases = <String>[];
    for (final MirrorSiteConfig mirror
        in _orderedEnabledMirrorsForGallery(gid)) {
      final String? base = imageProxyBaseForMirror(mirror);
      if (base != null && !bases.contains(base)) {
        bases.add(base);
      }
    }
    if (!bases.contains(imageProxyBaseUrl)) {
      bases.add(imageProxyBaseUrl);
    }
    for (final String base in bases) {
      if (!imageProxyAllowsTargetHost(base, host)) {
        continue;
      }
      final String? proxied = buildImageProxyUrlForBase(origin, base);
      if (proxied != null && !candidates.contains(proxied)) {
        candidates.add(proxied);
      }
    }
    if (unwrapped != null && trimmed != origin && !candidates.contains(trimmed)) {
      candidates.add(trimmed);
    }
    return candidates;
  }

  static void _safeDeleteFile(String path) {
    try {
      final File f = File(path);
      if (f.existsSync()) {
        f.deleteSync();
      }
    } catch (_) {}
  }
}
