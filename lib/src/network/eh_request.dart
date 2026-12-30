import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_socks_proxy/socks_proxy.dart';
import 'package:get/get_rx/src/rx_types/rx_types.dart';
import 'package:get/get_rx/src/rx_workers/rx_workers.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:get/get_utils/src/platform/platform.dart';
import 'package:intl/intl.dart';
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/network/eh_ip_provider.dart';
import 'package:jhentai/src/network/eh_timeout_translator.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/mirror_browse_router.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/eh_limit_cooldown_parser.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/proxy_util.dart';
import 'package:jhentai/src/utils/weak_tag_search_util.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:path/path.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewCookieManager;
import '../service/jh_service.dart';
import '../service/local_config_service.dart';
import '../setting/network_setting.dart';
import '../utils/cookie_util.dart';
import 'eh_cache_manager.dart';
import 'eh_cookie_manager.dart';
import 'eh_request_meter.dart';

EHRequest ehRequest = EHRequest();

/// Minimum gap between two [ClashBridgeService.handleNetworkFailure] calls.
///
/// A dead link (Clash not running / subscription empty) makes every single
/// request fail, so without throttling we would hammer the bridge hundreds of
/// times per second while the app is stuck on a blank screen.
const Duration _networkFailureNotifyInterval = Duration(seconds: 15);
const Duration _transientTimeoutWindow = Duration(seconds: 30);
const int _transientTimeoutThreshold = 3;

/// Last time we reported a "link is down" failure to the Clash bridge.
DateTime? _lastNetworkFailureNotifyTime;
int _consecutiveTimeoutCount = 0;
DateTime? _firstTimeoutInWindowAt;

/// 画廊数据获取层（首页 / 搜索 / 详情 / 缩略图）遇到站点按出口 IP 的 ban 或 Sad Panda 时，
/// 自动自愈（ExHentai 自动续签过期 `igneous`）或换到经真实站点验证可用的节点，让调用方重试原请求。
///
/// 判据：
/// - [EHSiteExceptionType.banned]：站点明确返回封禁页，解析真实恢复时间后换到可用节点；
/// - [EHSiteExceptionType.blankBody]（Sad Panda）：EX 站先尝试清旧 `igneous` 自动重取；
///   若重取失败（当前出口 IP 被 EX 拒绝或 `igneous` 无法刷新），则换到经真可用测试通过的节点。
///
/// 返回 true：已续签或已换好真可用节点，调用方应重试原请求；
/// 返回 false：不是可换点错误或所有节点均不可用，调用方按原错误并附带真实诊断展示。
Future<bool> switchNodeOnSiteIpBan(Object error, {String tag = 'galleryData'}) async {
  if (error is! EHSiteException) {
    return false;
  }

  if (error.type == EHSiteExceptionType.blankBody) {
    final String siteUrl = clashBridgeService.currentSiteProbeUrl;
    clashBridgeService.recordNodeUsability(
      SiteUsabilityResult(
        status: SiteUsabilityStatus.sadPanda,
        siteUrl: siteUrl,
        checkedAt: DateTime.now(),
        detail: 'Sad Panda (blankBody)',
        exitIp: error.exitIp,
      ),
      nodeName: error.exitNode,
      port: error.exitPort,
    );
    if (ehSetting.site.value == 'EX') {
      final bool refreshed = await ehRequest.refreshIgneousCookie(viaPort: error.exitPort);
      if (refreshed) {
        log.info('$tag: refreshed igneous cookie after Sad Panda, retry original request');
        return true;
      }
    }
    final bool switched = await clashBridgeService.forceSwitchNode(
      cooldown: const Duration(minutes: 10),
      originNode: error.exitNode,
      originPort: error.exitPort,
      originExitIp: error.exitIp,
    );
    if (switched) {
      log.info('$tag: Sad Panda on exit "${error.exitNode ?? clashBridgeService.currentNode}", switched to verified usable node, retry');
    } else {
      log.warning('$tag: Sad Panda and no verified usable node available');
    }
    return switched;
  }

  if (error.type != EHSiteExceptionType.banned) {
    return false;
  }

  final Duration cooldown = parseEhLimitCooldown(error.message) ?? defaultLimitCooldown;
  final bool switched = await clashBridgeService.forceSwitchNode(
    cooldown: cooldown,
    originNode: error.exitNode,
    originPort: error.exitPort,
    originExitIp: error.exitIp,
  );

  if (switched) {
    log.info(
      '$tag: site IP ban (origin=${error.exitNode ?? 'unknown'}:${error.exitPort ?? '-'}, '
      'cooldown=${cooldown.inSeconds}s, ${error.message}), exit switched/ready, retry',
    );
  } else {
    log.warning('$tag: site IP ban but no available node to switch, keep original error');
  }
  return switched;
}

class EHRequest with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  late final Dio _dio;

  /// 镜像浏览专用连接：独立的超时与无 Cookie 拦截器。
  /// 镜像冷缓存回源常需 8-15s，沿用 6s 的站点连接超时会必然超时；
  /// 同时该连接不挂 [EHCookieManager]，确保任何情况下都不会把 EX/EH 登录凭据发给镜像。
  late final Dio _mirrorDio;

  /// 镜像**图片**连接（直连出口）。页面连接把 `maxConnectionsPerHost` 压到 2
  /// 是为了保护 AFD 缓冲，但图片下载是吞吐型任务：6 个并发下载任务共用 2 条连接
  /// 时，实测总吞吐只有 9–14 KB/s（单连接 ~5 KB/s）。图片单独给 12 条。
  late final Dio _mirrorImageDio;

  /// 镜像图片连接（走活跃代理端口）。
  late final Dio _mirrorImageProxyDio;

  /// 镜像站会话 Cookie（从 Set-Cookie 收集，只在本进程内复用，绝不发给 E 站）。
  /// 镜像在**没有会话 Cookie** 时会把带查询串的请求 302 到 chatto.moonchan.xyz，
  /// 这正是过去「镜像不支持翻页/搜索」误判的根源：浏览器先访问 `/` 拿到 Cookie 后
  /// `?next=` / `?f_search=` 都正常，裸 curl 则被踢去聊天站。
  final Map<String, String> _mirrorCookieJar = <String, String>{};
  late final EHCookieManager _cookieManager;
  late final EHCacheManager _cacheManager;
  late final EHIpProvider _ehIpProvider;
  late final String systemProxyAddress;

  List<Cookie> get cookies => List.unmodifiable(_cookieManager.cookies);

  /// Replaces app startup in tests, so that requests can be captured without a network.
  @visibleForTesting
  set dioForTesting(Dio dio) => _dio = dio;

  static const String domainFrontingExtraKey = 'JHDF';

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([networkSetting, ehSetting]);

  /// 构造镜像专用连接。
  ///
  /// - [useProxy] `false`：直连出口（独立 Mihomo 子内核的 DIRECT 监听口，携带真实 DNS，
  ///   绕开 TUN/Fake-IP；未就绪时退回裸 DIRECT），不选节点、不占 E 站 IP 池；
  ///   `true`：走活跃代理端口。用户家宽直连境外实测 4–7 KB/s，同一张镜像图片走代理
  ///   19.9 KB/s，所以这个开关必须由镜像自己的 `useProxy` 决定，不能写死直连。
  /// - [maxConnectionsPerHost]：页面连接压到 2–4 条保护 Windows AFD 缓冲；图片连接给 12 条，
  ///   否则 6 个并发下载任务只共享 2 条连接，吞吐被死死压在 10 KB/s 上下。
  Dio _newMirrorDio({required bool useProxy, required int maxConnectionsPerHost}) {
    final Dio dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(milliseconds: 15000),
        receiveTimeout: const Duration(milliseconds: 30000),
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        HttpClient client;
        if (!useProxy) {
          /// 镜像直连不受 app 的代理设置影响，但仍要绕开 TUN 直连 TLS 卡死的路径：
          /// 系统代理是本机回环端口时交给它按 DIRECT 规则出站（详见 proxy_util 注释）。
          client = createRawHttpClient();
          client.findProxy = (_) => mirrorDirectProxyDirective(
                systemProxyAddress: systemProxyAddress,
                useSystemProxy: networkSetting.proxyType.value == JProxyType.system,
              );
        } else {
          client = HttpClient();
          client.findProxy = (_) {
            final int? activePort = clashBridgeService.activePort;
            if (activePort != null && activePort > 0) {
              return localLoopbackProxyDirective(activePort);
            }
            final List<int> hathPorts = clashBridgeService.getReachableProxyPortsForHath();
            if (hathPorts.isNotEmpty && hathPorts.first > 0) {
              return localLoopbackProxyDirective(hathPorts.first);
            }
            if (networkSetting.proxyType.value == JProxyType.http && networkSetting.proxyAddress.value.isNotEmpty) {
              return buildProxyDirective(
                type: JProxyType.http,
                systemProxyAddress: systemProxyAddress,
                configuredProxyAddress: networkSetting.proxyAddress.value,
              );
            }
            if ((networkSetting.proxyType.value == JProxyType.socks5 ||
                    networkSetting.proxyType.value == JProxyType.socks4) &&
                networkSetting.proxyAddress.value.isNotEmpty) {
              return networkSetting.proxyType.value == JProxyType.socks5
                  ? 'SOCKS5 ${networkSetting.proxyAddress.value}'
                  : 'SOCKS4 ${networkSetting.proxyAddress.value}';
            }
            final int? systemLoopbackPort = loopbackProxyPort(systemProxyAddress);
            if (systemLoopbackPort != null) {
              return localLoopbackProxyDirective(systemLoopbackPort);
            }
            if (systemProxyAddress.isNotEmpty) {
              return 'PROXY $systemProxyAddress';
            }
            return 'DIRECT';
          };
        }
        client.autoUncompress = true;
        client.connectionTimeout = const Duration(seconds: 15);
        client.maxConnectionsPerHost = maxConnectionsPerHost;
        /// 连接空闲 5 秒就被回收，等于每张图都要重新做一次 TLS 握手（镜像走 Cloudflare，
        /// 握手 1-2 个 RTT 就吃掉几百毫秒），下载吞吐会被握手拖掉一大截。
        client.idleTimeout = const Duration(seconds: 30);
        client.badCertificateCallback = (_, String host, __) => mirrorDownloadSetting.mirrors.any(
              (MirrorSiteConfig site) => Uri.tryParse(site.baseUrl)?.host == host,
            );
        return client;
      },
    );

    // 镜像会话 Cookie 透传：请求把已知 Cookie 拼进 header，响应吸收 Set-Cookie。
    // 注意：通用反代访问 exhentai.org 时调用方会显式填入 App 的 EX Cookie，
    // 这里不能覆盖；只有调用方没给 Cookie 时才用镜像自己的会话 Cookie。
    dio.interceptors.add(InterceptorsWrapper(
      onRequest: (RequestOptions options, RequestInterceptorHandler handler) {
        final Object? existingCookie = options.headers[HttpHeaders.cookieHeader];
        final bool hasExplicitCookie =
            existingCookie is String && existingCookie.trim().isNotEmpty;
        if (_mirrorCookieJar.isNotEmpty && !hasExplicitCookie) {
          options.headers[HttpHeaders.cookieHeader] = _mirrorCookieJar.entries
              .map((MapEntry<String, String> entry) => '${entry.key}=${entry.value}')
              .join('; ');
        }
        handler.next(options);
      },
      onResponse: (Response<dynamic> response, ResponseInterceptorHandler handler) {
        _absorbMirrorCookies(response.headers);
        handler.next(response);
      },
    ));
    return dio;
  }

  @override
  Future<void> doInitBean() async {
    _dio = Dio(BaseOptions(
      connectTimeout: Duration(milliseconds: networkSetting.connectTimeout.value),
      receiveTimeout: Duration(milliseconds: networkSetting.receiveTimeout.value),
    ));

    /// 下载 worker 要「先取图页、再下图片」，连接池只给 2 条时 6 个 worker 会在这里排队，
    /// 吞吐被压到单连接的几分之一。三组镜像连接池上限提到 12，仅增加可复用连接数，
    /// 并发请求数仍由执行器按用户配置决定（不自动放大）。
    _mirrorDio = _newMirrorDio(useProxy: false, maxConnectionsPerHost: 12);
    _mirrorImageDio = _newMirrorDio(useProxy: false, maxConnectionsPerHost: 12);
    _mirrorImageProxyDio = _newMirrorDio(useProxy: true, maxConnectionsPerHost: 12);

    systemProxyAddress = await getSystemProxyAddress();
    await _initProxy();

    await _initCookieManager();

    _initCacheManager();

    _ehIpProvider = RoundRobinIpProvider(NetworkSetting.host2IPs);

    _initRequestMeter();
    _initDomainFronting();
    _initCertificateForAndroidWithOldVersion();

    _initTimeOutTranslator();

    ever(ehSetting.site, (_) {
      _cookieManager.removeCookies(['sp']);
    });
    ever(networkSetting.connectTimeout, (_) {
      setConnectTimeout(networkSetting.connectTimeout.value);
    });
    ever(networkSetting.receiveTimeout, (_) {
      setReceiveTimeout(networkSetting.receiveTimeout.value);
    });

    clashBridgeService.targetSiteUrlProvider =
        () => ehSetting.site.value == 'EX' ? '${EHConsts.EXIndex}/' : '${EHConsts.EHIndex}/';
    clashBridgeService.portSiteUsabilityProbe = probeSiteUsabilityViaPort;
    clashBridgeService.onActivePortChanged = (_) => resetHttpConnections();
  }

  /// 切换活跃本地端口后立即重建 Dio 连接适配器，确保新请求不会复用旧端口的 Keep-Alive 连接。
  void resetHttpConnections() {
    final HttpClientAdapter old = _dio.httpClientAdapter;
    _dio.httpClientAdapter = IOHttpClientAdapter();
    try {
      old.close(force: false);
    } catch (_) {}
  }

  Dio _createPortBoundDio({
    int? viaPort,
    required Duration connectTimeout,
    required Duration receiveTimeout,
  }) {
    final Dio dio = Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
      ),
    );
    if (viaPort != null && viaPort > 0) {
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final HttpClient client = HttpClient();
          client.findProxy = (_) => localLoopbackProxyDirective(viaPort);
          client.badCertificateCallback =
              (_, String host, __) => networkSetting.allIPs.contains(host);
          return client;
        },
      );
    }
    return dio;
  }

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> _initProxy() async {
    final String Function(Uri) defaultFindProxy = await findProxySettingFunc(() => systemProxyAddress);
    SocksProxy.initProxy(
      onCreate: (client) => client.badCertificateCallback = (_, String host, __) {
        return networkSetting.allIPs.contains(host);
      },
      findProxy: (Uri uri) {
        if (_isMirrorImageDirectRequest(uri.host)) {
          return mirrorDirectProxyDirective(
            systemProxyAddress: systemProxyAddress,
            useSystemProxy: networkSetting.proxyType.value == JProxyType.system,
          );
        }
        return defaultFindProxy(uri);
      },
    );
  }

  /// 列表/详情里的封面缩略图由全局 HttpClient（SocksProxy）加载，不走镜像专用 Dio。
  /// 当镜像配置为直连（useProxy=false）时，这些图片也必须走镜像直连出口，不能套用
  /// 已失效的本地代理端口（例如旧代理池遗留的 127.0.0.1:28101），否则桌面端只剩裂图占位。
  bool _isMirrorImageDirectRequest(String host) {
    if (mirrorDownloadSetting.enableMirrorBrowse.isFalse) {
      return false;
    }
    final String lowerHost = host.toLowerCase();
    final List<MirrorSiteConfig> enabled = mirrorDownloadSetting.enabledMirrors;
    for (final MirrorSiteConfig mirror in enabled) {
      final String? mirrorHost = Uri.tryParse(mirror.baseUrl)?.host.toLowerCase();
      if (mirrorHost == lowerHost) {
        return !mirror.useProxy;
      }
    }
    // 月岛系反代图片域名可能作为图片代理出现，不一定等于当前启用镜像的基址域名。
    if (MirrorSiteConfig.knownReverseProxyHosts.contains(lowerHost)) {
      return enabled.isNotEmpty && enabled.every((MirrorSiteConfig m) => !m.useProxy);
    }
    return false;
  }

  Future<void> _initCookieManager() async {
    _cookieManager = EHCookieManager(localConfigService);
    await _cookieManager.initCookies();
    _dio.interceptors.add(_cookieManager);
  }

  void _initCacheManager() {
    _cacheManager = EHCacheManager(
      options: CacheOptions(
        policy: CachePolicy.disable,
        expire: networkSetting.pageCacheMaxAge.value,
        store: SqliteCacheStore(appDb: appDb),
      ),
    );
    _dio.interceptors.add(_cacheManager);
  }

  void _initRequestMeter() {
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (RequestOptions options, RequestInterceptorHandler handler) {
        // Ensure extra is Map<String,dynamic> before writes (cache layers may use dynamic maps).
        if (options.extra is! Map<String, dynamic>) {
          options.extra = Map<String, dynamic>.from(options.extra);
        }
        final forced = options.extra[EHRequestMeter.extraCategoryKey]?.toString();
        final category = EHRequestMeter.instance.classify(
          uri: options.uri,
          method: options.method,
          data: options.data,
          forcedCategory: forced,
          headers: options.headers,
        );
        options.extra[EHRequestMeter.extraCategoryKey] = category;
        options.extra[EHRequestMeter.extraStartedAtKey] = DateTime.now().millisecondsSinceEpoch;
        final hostHeader = options.headers['host']?.toString() ?? options.headers['Host']?.toString();
        final host = (hostHeader ?? options.uri.host).split(':').first;
        // 记下这个请求发出时所使用的出口节点、本地端口和真实出口 IP。
        // 响应回来后按来源归因冷却，并发撞限流或晚到响应绝不连坐刚切换好的新节点。
        options.extra[ehExitNodeExtraKey] = clashBridgeService.currentNode;
        options.extra[ehExitPortExtraKey] = clashBridgeService.activePort;
        options.extra[ehExitIpExtraKey] = clashBridgeService.currentExitIp;
        EHRequestMeter.instance.onRequestStart(category, host, url: options.uri.toString());
        handler.next(options);
      },
      onResponse: (Response response, ResponseInterceptorHandler handler) {
        _consecutiveTimeoutCount = 0;
        _firstTimeoutInWindowAt = null;
        final category = response.requestOptions.extra[EHRequestMeter.extraCategoryKey]?.toString() ?? 'other';
        EHRequestMeter.instance.onRequestEnd(category);
        final data = response.data;
        final String? exitNode = response.requestOptions.extra[ehExitNodeExtraKey]?.toString();
        final int? exitPort = response.requestOptions.extra[ehExitPortExtraKey] as int?;
        final String? exitIp = response.requestOptions.extra[ehExitIpExtraKey]?.toString();
        final bool isSiteHost = networkSetting.allHostAndIPs.contains(response.requestOptions.uri.host);
        final String siteUrl = clashBridgeService.currentSiteProbeUrl;
        bool hasLimitSignal = false;
        if (data is String) {
          if (data.startsWith('Your IP address') || data.startsWith('This IP address')) {
            hasLimitSignal = true;
            EHRequestMeter.instance.onErrorCode('banned', bannedSnippet: data);
            _reportLimitFromRequest(
              response.requestOptions,
              parseEhLimitCooldown(data) ?? defaultLimitCooldown,
            );
          } else if (data.contains('509.gif') || data.contains('You have exceeded your image')) {
            hasLimitSignal = true;
            EHRequestMeter.instance.onErrorCode('image_limit');
            _reportLimitFromRequest(
              response.requestOptions,
              parseEhLimitCooldown(data) ?? defaultLimitCooldown,
            );
          } else if (isSiteHost && data.isEmpty) {
            hasLimitSignal = true;
            clashBridgeService.recordNodeUsability(
              SiteUsabilityResult(
                status: SiteUsabilityStatus.sadPanda,
                siteUrl: siteUrl,
                checkedAt: DateTime.now(),
                detail: 'Sad Panda (empty body)',
                exitIp: exitIp,
              ),
              nodeName: exitNode,
              port: exitPort,
            );
          }
        }
        final code = response.statusCode;
        if (code == 429 || code == 509) {
          hasLimitSignal = true;
          EHRequestMeter.instance.onErrorCode('$code');
          // 429 is the same "no quota on this exit IP" signal as 509: switch node,
          // and honour the cooldown the site states on the page (fallback when absent).
          _reportLimitFromRequest(response.requestOptions, _cooldownFromResponse(response));
        } else if (!hasLimitSignal &&
            isSiteHost &&
            code == 200 &&
            data is String &&
            data.isNotEmpty &&
            data.contains('<title>')) {
          final int? startedAt = response.requestOptions.extra[EHRequestMeter.extraStartedAtKey] as int?;
          final int latencyMs = startedAt == null ? 0 : (DateTime.now().millisecondsSinceEpoch - startedAt);
          clashBridgeService.recordNodeUsability(
            SiteUsabilityResult(
              status: SiteUsabilityStatus.usable,
              latencyMs: latencyMs > 0 ? latencyMs : 1,
              siteUrl: siteUrl,
              checkedAt: DateTime.now(),
              exitIp: exitIp,
            ),
            nodeName: exitNode,
            port: exitPort,
          );
        }
        handler.next(response);
      },
      onError: (DioException e, ErrorInterceptorHandler handler) {
        final category = e.requestOptions.extra[EHRequestMeter.extraCategoryKey]?.toString() ?? 'other';
        EHRequestMeter.instance.onRequestEnd(category);
        final code = e.response?.statusCode;
        if (code != null) {
          EHRequestMeter.instance.onErrorCode('$code');
          if (code == 429 || code == 509) {
            _reportLimitFromRequest(e.requestOptions, _cooldownFromError(e));
          }
        } else {
          EHRequestMeter.instance.onErrorCode(e.type.name);
          // No HTTP response at all => the link itself is down (Clash not up /
          // no node), not an IP quota limit. Switching node is useless here.
          _reportNetworkFailureIfLinkDown(e);
        }
        final data = e.response?.data;
        if (data is String) {
          if (data.startsWith('Your IP address') || data.startsWith('This IP address')) {
            EHRequestMeter.instance.onErrorCode('banned', bannedSnippet: data);
            _reportLimitFromRequest(
              e.requestOptions,
              parseEhLimitCooldown(data) ?? defaultLimitCooldown,
            );
          } else if (data.contains('509.gif') || data.contains('You have exceeded your image')) {
            EHRequestMeter.instance.onErrorCode('image_limit');
            _reportLimitFromRequest(
              e.requestOptions,
              parseEhLimitCooldown(data) ?? defaultLimitCooldown,
            );
          }
        }
        handler.next(e);
      },
    ));
  }

  void _initDomainFronting() {
    /// domain fronting interceptor
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (RequestOptions options, RequestInterceptorHandler handler) {
        if (networkSetting.enableDomainFronting.isFalse) {
          handler.next(options);
          return;
        }

        String rawPath = options.path;
        String host = options.uri.host;
        if (!_ehIpProvider.supports(host)) {
          handler.next(options);
          return;
        }

        String ip = _ehIpProvider.nextIP(host);
        handler.next(options.copyWith(
          path: rawPath.replaceFirst(host, ip),
          headers: {...options.headers, 'host': host},
          extra: options.extra..[domainFrontingExtraKey] = {'host': host, 'ip': ip},
        ));
      },
      onError: (DioException e, ErrorInterceptorHandler handler) {
        if (!e.requestOptions.extra.containsKey(domainFrontingExtraKey)) {
          handler.next(e);
          return;
        }

        if (e.type == DioExceptionType.connectionTimeout || e.type == DioExceptionType.badResponse || e.type == DioExceptionType.connectionError) {
          String host = e.requestOptions.extra[domainFrontingExtraKey]['host'];
          String ip = e.requestOptions.extra[domainFrontingExtraKey]['ip'];
          _ehIpProvider.addUnavailableIp(host, ip);
          log.info('Add unavailable host-ip: $host-$ip');
        }

        handler.next(e);
      },
    ));
  }

  /// https://github.com/dart-lang/io/issues/83
  void _initCertificateForAndroidWithOldVersion() {
    if (GetPlatform.isAndroid) {
      const isrgRootX1 = '''-----BEGIN CERTIFICATE-----
MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw
TzELMAkGA1UEBhMCVVMxKTAnBgNVBAoTIEludGVybmV0IFNlY3VyaXR5IFJlc2Vh
cmNoIEdyb3VwMRUwEwYDVQQDEwxJU1JHIFJvb3QgWDEwHhcNMTUwNjA0MTEwNDM4
WhcNMzUwNjA0MTEwNDM4WjBPMQswCQYDVQQGEwJVUzEpMCcGA1UEChMgSW50ZXJu
ZXQgU2VjdXJpdHkgUmVzZWFyY2ggR3JvdXAxFTATBgNVBAMTDElTUkcgUm9vdCBY
MTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAK3oJHP0FDfzm54rVygc
h77ct984kIxuPOZXoHj3dcKi/vVqbvYATyjb3miGbESTtrFj/RQSa78f0uoxmyF+
0TM8ukj13Xnfs7j/EvEhmkvBioZxaUpmZmyPfjxwv60pIgbz5MDmgK7iS4+3mX6U
A5/TR5d8mUgjU+g4rk8Kb4Mu0UlXjIB0ttov0DiNewNwIRt18jA8+o+u3dpjq+sW
T8KOEUt+zwvo/7V3LvSye0rgTBIlDHCNAymg4VMk7BPZ7hm/ELNKjD+Jo2FR3qyH
B5T0Y3HsLuJvW5iB4YlcNHlsdu87kGJ55tukmi8mxdAQ4Q7e2RCOFvu396j3x+UC
B5iPNgiV5+I3lg02dZ77DnKxHZu8A/lJBdiB3QW0KtZB6awBdpUKD9jf1b0SHzUv
KBds0pjBqAlkd25HN7rOrFleaJ1/ctaJxQZBKT5ZPt0m9STJEadao0xAH0ahmbWn
OlFuhjuefXKnEgV4We0+UXgVCwOPjdAvBbI+e0ocS3MFEvzG6uBQE3xDk3SzynTn
jh8BCNAw1FtxNrQHusEwMFxIt4I7mKZ9YIqioymCzLq9gwQbooMDQaHWBfEbwrbw
qHyGO0aoSCqI3Haadr8faqU9GY/rOPNk3sgrDQoo//fb4hVC1CLQJ13hef4Y53CI
rU7m2Ys6xt0nUW7/vGT1M0NPAgMBAAGjQjBAMA4GA1UdDwEB/wQEAwIBBjAPBgNV
HRMBAf8EBTADAQH/MB0GA1UdDgQWBBR5tFnme7bl5AFzgAiIyBpY9umbbjANBgkq
hkiG9w0BAQsFAAOCAgEAVR9YqbyyqFDQDLHYGmkgJykIrGF1XIpu+ILlaS/V9lZL
ubhzEFnTIZd+50xx+7LSYK05qAvqFyFWhfFQDlnrzuBZ6brJFe+GnY+EgPbk6ZGQ
3BebYhtF8GaV0nxvwuo77x/Py9auJ/GpsMiu/X1+mvoiBOv/2X/qkSsisRcOj/KK
NFtY2PwByVS5uCbMiogziUwthDyC3+6WVwW6LLv3xLfHTjuCvjHIInNzktHCgKQ5
ORAzI4JMPJ+GslWYHb4phowim57iaztXOoJwTdwJx4nLCgdNbOhdjsnvzqvHu7Ur
TkXWStAmzOVyyghqpZXjFaH3pO3JLF+l+/+sKAIuvtd7u+Nxe5AW0wdeRlN8NwdC
jNPElpzVmbUq4JUagEiuTDkHzsxHpFKVK7q4+63SM1N95R1NbdWhscdCb+ZAJzVc
oyi3B43njTOQ5yOf+1CceWxG1bQVs5ZufpsMljq4Ui0/1lvh+wjChP4kqKOJ2qxq
4RgqsahDYVvTH9w7jXbyLeiNdd8XM2w9U/t7y0Ff/9yi0GE44Za4rF2LN9d11TPA
mRGunUHBcnWEvgJBQl9nJEiU0Zsnvgc/ubhPgXRR4Xq37Z0j4r7g1SgEEzwxA57d
emyPxgcYxn/eR44/KJ4EBs+lVDR3veyJm+kXQ99b21/+jh5Xos1AnX5iItreGCc=
-----END CERTIFICATE-----
''';
      SecurityContext.defaultContext.setTrustedCertificatesBytes(Uint8List.fromList(isrgRootX1.codeUnits));
    }
  }

  void _initTimeOutTranslator() {
    _dio.interceptors.add(EHTimeoutTranslator());
  }

  Future<void> storeEHCookies(List<Cookie> cookies) {
    return _cookieManager.storeEHCookies(cookies);
  }

  Future<bool> removeAllCookies() {
    return _cookieManager.removeAllCookies();
  }

  Future<bool>? _inFlightIgneousRefresh;

  /// 清掉当前可能过期的 `igneous`，带 `ipb_member_id` + `ipb_pass_hash` 重新向 ExHentai 领取新的 `igneous`。
  /// 传入 [viaPort] 时严格走该独立代理端口，避免走错节点。
  Future<bool> refreshIgneousCookie({int? viaPort}) {
    final Future<bool>? inflight = _inFlightIgneousRefresh;
    if (inflight != null) {
      return inflight;
    }
    final Future<bool> task = () async {
      final List<Cookie> withoutIgneous = _cookieManager.cookies
          .where((Cookie c) => c.name != EHConsts.igneousCookieName)
          .toList();
      final bool hasAuth = withoutIgneous.any((Cookie c) => c.name == 'ipb_member_id') &&
          withoutIgneous.any((Cookie c) => c.name == 'ipb_pass_hash');
      if (!hasAuth) {
        return false;
      }

      final int? port = viaPort ?? clashBridgeService.activePort;
      final Dio refreshDio = _createPortBoundDio(
        viaPort: port,
        connectTimeout: const Duration(seconds: 6),
        receiveTimeout: const Duration(seconds: 10),
      );
      try {
        final Response<String> resp = await refreshDio.get<String>(
          '${EHConsts.EXIndex}/',
          options: Options(
            headers: <String, dynamic>{
              HttpHeaders.cookieHeader: CookieUtil.parse2String(withoutIgneous),
              HttpHeaders.userAgentHeader:
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            },
            followRedirects: false,
            validateStatus: (int? s) => s != null && s < 500,
          ),
        );
        final List<String> setCookies =
            resp.headers[HttpHeaders.setCookieHeader] ?? const <String>[];
        for (final String raw in setCookies) {
          final Cookie parsed = Cookie.fromSetCookieValue(raw);
          if (parsed.name == EHConsts.igneousCookieName &&
              parsed.value.isNotEmpty &&
              parsed.value != 'mystery' &&
              parsed.value != 'deleted') {
            await _cookieManager.storeEHCookies(<Cookie>[
              Cookie(EHConsts.igneousCookieName, parsed.value),
            ]);
            log.info('ProxyPool: auto-refreshed igneous cookie successfully (port=${port ?? "default"})');
            return true;
          }
        }
        log.warning(
          'ProxyPool: refreshIgneousCookie did not receive valid igneous (port=${port ?? "default"}, status=${resp.statusCode})',
        );
        return false;
      } catch (e) {
        log.warning('ProxyPool: refreshIgneousCookie failed (port=${port ?? "default"}): $e');
        return false;
      } finally {
        refreshDio.close(force: true);
        _inFlightIgneousRefresh = null;
      }
    }();
    _inFlightIgneousRefresh = task;
    return task;
  }

  /// 通过当前活跃端口实测目标站点真实可用性。
  Future<SiteUsabilityResult> probeCurrentSiteUsability() {
    final int port = clashBridgeService.activePort ?? 0;
    return probeSiteUsabilityViaPort(port);
  }

  /// 通过指定本地代理端口直连探测目标站点（EX 或 EH）是否**真可用**，与活跃通道完全隔离。
  ///
  /// 遇到 EX 过期 `igneous` 会先沿同端口尝试自动续签一次；
  /// 仍返回空体或 `igneous=mystery` 时如实判为 [SiteUsabilityStatus.sadPanda]。
  Future<SiteUsabilityResult> probeSiteUsabilityViaPort(int port) async {
    final bool isEx = ehSetting.site.value == 'EX';
    final String siteUrl = isEx ? '${EHConsts.EXIndex}/' : '${EHConsts.EHIndex}/';
    final Dio probeDio = _createPortBoundDio(
      viaPort: port > 0 ? port : null,
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 10),
    );
    try {
      for (int attempt = 0; attempt < 2; attempt++) {
        final Stopwatch sw = Stopwatch()..start();
        final Response<dynamic> resp = await probeDio.get<dynamic>(
          siteUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: <String, dynamic>{
              HttpHeaders.cookieHeader: CookieUtil.parse2String(_cookieManager.cookies),
              HttpHeaders.userAgentHeader:
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
            },
            followRedirects: false,
            validateStatus: (int? s) => s != null && s < 600,
          ),
        );
        sw.stop();

        final int code = resp.statusCode ?? 0;
        final String body = resp.data?.toString() ?? '';
        if (code == 429 || code == 509) {
          return SiteUsabilityResult(
            status: SiteUsabilityStatus.banned,
            latencyMs: sw.elapsedMilliseconds,
            banCooldown: parseEhLimitCooldown(body) ?? defaultLimitCooldown,
            siteUrl: siteUrl,
            checkedAt: DateTime.now(),
            detail: 'HTTP $code',
          );
        }

        if (code == 200) {
          final List<String> setCookies =
              resp.headers[HttpHeaders.setCookieHeader] ?? const <String>[];
          final bool hasMystery = setCookies.any(
            (String s) => s.toLowerCase().contains('igneous=mystery'),
          );
          if (body.isEmpty || hasMystery) {
            if (isEx && attempt == 0 && await refreshIgneousCookie(viaPort: port > 0 ? port : null)) {
              continue;
            }
            return SiteUsabilityResult(
              status: SiteUsabilityStatus.sadPanda,
              latencyMs: sw.elapsedMilliseconds,
              siteUrl: siteUrl,
              checkedAt: DateTime.now(),
              detail: hasMystery ? 'igneous=mystery' : 'Sad Panda (empty body)',
            );
          }

          if (body.startsWith('Your IP address') ||
              body.startsWith('This IP address') ||
              body.contains('509.gif') ||
              body.contains('You have exceeded your image')) {
            return SiteUsabilityResult(
              status: SiteUsabilityStatus.banned,
              latencyMs: sw.elapsedMilliseconds,
              banCooldown: parseEhLimitCooldown(body) ?? defaultLimitCooldown,
              siteUrl: siteUrl,
              checkedAt: DateTime.now(),
              detail: 'IP banned / limit',
            );
          }

          if (body.contains('Page load has been aborted due to a fatal error')) {
            return SiteUsabilityResult(
              status: SiteUsabilityStatus.error,
              latencyMs: sw.elapsedMilliseconds,
              siteUrl: siteUrl,
              checkedAt: DateTime.now(),
              detail: 'site fatal error',
            );
          }

          if (body.contains('<title>')) {
            return SiteUsabilityResult(
              status: SiteUsabilityStatus.usable,
              latencyMs: sw.elapsedMilliseconds > 0 ? sw.elapsedMilliseconds : 1,
              siteUrl: siteUrl,
              checkedAt: DateTime.now(),
            );
          }
        }

        return SiteUsabilityResult(
          status: SiteUsabilityStatus.error,
          latencyMs: sw.elapsedMilliseconds,
          siteUrl: siteUrl,
          checkedAt: DateTime.now(),
          detail: 'HTTP $code',
        );
      }
      return SiteUsabilityResult(
        status: SiteUsabilityStatus.sadPanda,
        siteUrl: siteUrl,
        checkedAt: DateTime.now(),
        detail: 'Sad Panda',
      );
    } catch (e) {
      return SiteUsabilityResult(
        status: SiteUsabilityStatus.error,
        siteUrl: siteUrl,
        checkedAt: DateTime.now(),
        detail: e.toString(),
      );
    } finally {
      probeDio.close(force: true);
    }
  }

  Future<void> removeCacheByUrl(String url) {
    return _cacheManager.removeCacheByUrl(url);
  }

  Future<void> removeCacheByGalleryUrlAndPage(String galleryUrl, int pageIndex) {
    Uri uri = Uri.parse(galleryUrl);
    uri = uri.replace(queryParameters: {'p': pageIndex.toString()});

    List<Future> futures = [];
    futures.add(removeCacheByUrlPrefix(uri.toString()));

    NetworkSetting.host2IPs[uri.host]?.forEach((ip) {
      futures.add(removeCacheByUrlPrefix(uri.replace(host: ip).toString()));
    });

    return Future.wait(futures);
  }

  Future<void> removeCacheByUrlPrefix(String url) {
    return _cacheManager.removeCacheByUrlPrefix(url);
  }

  Future<void> removeAllCache() {
    return _cacheManager.removeAllCache();
  }

  ProxyConfig? currentProxyConfig() {
    switch (networkSetting.proxyType.value) {
      case JProxyType.system:
        if (systemProxyAddress.trim().isEmpty) {
          return null;
        }
        return ProxyConfig(
          type: ProxyType.http,
          address: systemProxyAddress,
        );
      case JProxyType.http:
        return ProxyConfig(
          type: ProxyType.http,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.socks5:
        return ProxyConfig(
          type: ProxyType.socks5,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.socks4:
        return ProxyConfig(
          type: ProxyType.socks4,
          address: networkSetting.proxyAddress.value,
          username: networkSetting.proxyUsername.value,
          password: networkSetting.proxyPassword.value,
        );
      case JProxyType.direct:
        return ProxyConfig(
          type: ProxyType.direct,
          address: '',
        );
    }
  }

  void setConnectTimeout(int connectTimeout) {
    _dio.options.connectTimeout = Duration(milliseconds: connectTimeout);
  }

  void setReceiveTimeout(int receiveTimeout) {
    _dio.options.receiveTimeout = Duration(milliseconds: receiveTimeout);
  }

  Future<T> requestLogin<T>(String userName, String passWord, HtmlParser<T> parser) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EForums,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: {'act': 'Login', 'CODE': '01'},
      data: {
        'referer': 'https://forums.e-hentai.org/index.php?',
        'b': '',
        'bt': '',
        'UserName': userName,
        'PassWord': passWord,
        'CookieDate': 365,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<void> requestLogout() async {
    await removeAllCookies();
    await userSetting.clearBeanConfig();
    if (GetPlatform.isWindows || GetPlatform.isLinux) {
      Directory directory = Directory(join(pathService.getVisibleDir().path, EHConsts.desktopWebviewDirectoryName));
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } else {
      await WebViewCookieManager().clearCookies();
    }
  }

  Future<T> requestHomePage<T>({HtmlParser<T>? parser, Options? options}) async {
    Response response = await _getWithErrorHandler(EHConsts.EHome, options: options);
    return _parseResponse(response, parser);
  }

  Future<T> requestNews<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.ENews);
    return _parseResponse(response, parser);
  }

  Future<T> requestForum<T>(int ipbMemberId, HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EForums,
      queryParameters: {
        'showuser': ipbMemberId,
      },
    );
    return _parseResponse(response, parser);
  }

  /// [url]: used for file search
  /// [meterCategory]: EHRequestMeter bucket; use `exactCount` for background total resolve.
  Future<T> requestGalleryPage<T>({
    String? url,
    String? prevGid,
    String? nextGid,
    DateTime? seek,
    SearchConfig? searchConfig,
    required HtmlParser<T> parser,
    String meterCategory = 'listPage',
  }) async {
    SearchConfig? effectiveConfig = searchConfig;
    if (effectiveConfig != null) {
      effectiveConfig = withExactTagSiteFiltersIfNeeded(effectiveConfig);
    }
    final bool isFavoriteList = effectiveConfig?.searchType == SearchType.favorite;
    final Map<String, dynamic> queryParameters = {
      if (prevGid != null) 'prev': prevGid,
      if (nextGid != null) 'next': nextGid,
      if (seek != null) 'seek': DateFormat('yyyy-MM-dd').format(seek),
      ...?effectiveConfig?.toQueryParameters(),
      /// Extended list HTML carries tags/uploader directly, so local block rules,
      /// account Hidden rules and single-parody filtering run at list stage without
      /// opening every gallery detail page. Favorites uses inline_set for its sort
      /// order (fs_p/fs_f), so leave that page's value untouched.
      if (!isFavoriteList) 'inline_set': 'dm_e',
    };
    if (effectiveConfig != null && searchConfigHasExactTagToken(effectiveConfig)) {
      queryParameters['f_sft'] = 'on';
      queryParameters['f_sfu'] = 'on';
      queryParameters['f_sfl'] = 'on';
      log.info(
        'exactTagListRequest f_search=${queryParameters['f_search']} params=$queryParameters',
      );
    }
    Response response = await _getWithErrorHandler(
      url ?? effectiveConfig!.toPath(),
      queryParameters: queryParameters,
      options: Options(extra: {EHRequestMeter.extraCategoryKey: meterCategory}),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestDetailPage<T>({
    required String galleryUrl,
    int thumbnailsPageIndex = 0,
    bool useCacheIfAvailable = true,
    CancelToken? cancelToken,
    required HtmlParser<T> parser,
  }) async {
    final Options baseOptions =
        useCacheIfAvailable ? CacheOptions.cacheOptions.toOptions() : CacheOptions.noCacheOptions.toOptions();
    // Cache/Dio may leave extra as Map<dynamic,dynamic>. Spreading that into a
    // map literal still yields a dynamic map at runtime and Options.extra rejects it.
    final Map<String, dynamic> extra = Map<String, dynamic>.from(baseOptions.extra ?? const <String, dynamic>{});
    extra[EHRequestMeter.extraCategoryKey] = 'galleryHtml';
    Response response = await _getWithErrorHandler(
      galleryUrl,
      queryParameters: {
        'p': thumbnailsPageIndex,

        /// show all comments
        'hc': preferenceSetting.showAllComments.isTrue ? 1 : 0,
      },
      cancelToken: cancelToken,
      options: baseOptions.copyWith(extra: extra),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestGalleryMetadata<T>({
    required int gid,
    required String token,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      options: Options(
        contentType: Headers.jsonContentType,
        extra: const {EHRequestMeter.extraCategoryKey: 'gdata'},
      ),
      data: {
        'method': 'gdata',
        'gidlist': [
          [gid, token]
        ],
        "namespace": 1,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestGalleryMetadatas<T>({
    required List<({int gid, String token})> list,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      options: Options(
        contentType: Headers.jsonContentType,
        extra: const {EHRequestMeter.extraCategoryKey: 'gdata'},
      ),
      data: {
        'method': 'gdata',
        'gidlist': list.map((item) => [item.gid, item.token]).toList(),
        "namespace": 1,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestRanklistPage<T>({required RanklistType ranklistType, required int pageNo, required HtmlParser<T> parser}) async {
    int tl;

    switch (ranklistType) {
      case RanklistType.day:
        tl = 15;
        break;
      case RanklistType.month:
        tl = 13;
        break;
      case RanklistType.year:
        tl = 12;
        break;
      case RanklistType.allTime:
        tl = 11;
        break;
      default:
        tl = 15;
    }

    Response response = await _getWithErrorHandler('${EHConsts.ERanklist}?tl=$tl&p=$pageNo');
    return _parseResponse(response, parser);
  }

  Future<T> requestSubmitRating<T>(int gid, String token, int apiuid, String apikey, int rating, HtmlParser<T> parser) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "rategallery",
        'rating': rating,
        'token': token,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestPopupPage<T>(int gid, String token, String act, HtmlParser<T> parser) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _getWithErrorHandler(
      EHConsts.EPopup,
      queryParameters: {
        'gid': gid,
        't': token,
        'act': act,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestFavoritePage<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.EFavorite);

    return _parseResponse(response, parser);
  }

  Future<T> requestChangeFavoriteSortOrder<T>(FavoriteSortOrder sortOrder, {HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(
      EHConsts.EFavorite,
      queryParameters: {
        'inline_set': sortOrder == FavoriteSortOrder.publishedTime ? 'fs_p' : 'fs_f',
      },
    );

    return _parseResponse(response, parser);
  }

  /// favcat: the favorite tag index
  Future<T> requestAddFavorite<T>(int gid, String token, int favcat, String note, {HtmlParser<T>? parser}) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _postWithErrorHandler(
      EHConsts.EPopup,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: {
        'gid': gid,
        't': token,
        'act': 'addfav',
      },
      data: {
        'favcat': favcat,
        'favnote': note,
        'apply': 'Add to Favorites',
        'update': 1,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestRemoveFavorite<T>(int gid, String token, {HtmlParser<T>? parser}) async {
    /// eg: ?gid=2165080&t=725f6a7a58&act=addfav
    Response response = await _postWithErrorHandler(
      EHConsts.EPopup,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      queryParameters: {
        'gid': gid,
        't': token,
        'act': 'addfav',
      },
      data: {
        'favcat': 'favdel',
        'favnote': '',
        'apply': 'Apply Changes',
        'update': 1,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestImagePage<T>(
    String href, {
    String? reloadKey,
    CancelToken? cancelToken,
    bool useCacheIfAvailable = true,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _getWithErrorHandler(
      href,
      queryParameters: {
        if (reloadKey != null) 'nl': reloadKey,
      },
      cancelToken: cancelToken,
      options: useCacheIfAvailable ? CacheOptions.cacheOptionsIgnoreParams.toOptions() : CacheOptions.noCacheOptionsIgnoreParams.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestTorrentPage<T>(int gid, String token, HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(
      EHConsts.ETorrent,
      queryParameters: {
        'gid': gid,
        't': token,
      },
      options: CacheOptions.cacheOptions.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestSettingPage<T>(HtmlParser<T> parser) async {
    Response response = await _getWithErrorHandler(EHConsts.EUconfig);
    return _parseResponse(response, parser);
  }

  Future<T> createProfile<T>({HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EUconfig,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {
        'profile_action': 'create',
        'profile_name': 'JHenTai',
        'profile_set': '616',
      },
    );
    return _parseResponse(response, parser);
  }

  /// 账号标签接口（`/mytags`）带 E 站登录 Cookie 请求原站/已启用通用反代。出口 IP
  /// 被 E 站限流封禁（ban 页）或 EX 站 Sad Panda 时，切到经真实站点验证可用的
  /// 代理池出口后重试（最多 15 次）；全部失败则抛回给调用方处理。
  Future<T> _withSiteIpBanRecovery<T>(Future<T> Function() action, {String tag = 'myTags'}) async {
    int banRetries = 0;
    while (true) {
      try {
        return await action();
      } on EHSiteException catch (e) {
        if ((e.type == EHSiteExceptionType.banned || e.type == EHSiteExceptionType.blankBody) &&
            banRetries < 15 &&
            await switchNodeOnSiteIpBan(e, tag: tag)) {
          banRetries++;
          log.warning('$tag: site IP ban/Sad Panda, switched exit and retry ($banRetries)');
          continue;
        }
        rethrow;
      }
    }
  }

  Future<T> requestMyTagsPage<T>({int tagSetNo = 1, required HtmlParser<T> parser}) {
    return _withSiteIpBanRecovery(() async {
      Response response = await _getWithErrorHandler(
        EHConsts.EMyTags,
        queryParameters: {'tagset': tagSetNo},
      );
      return _parseResponse(response, parser);
    }, tag: 'myTags');
  }

  Future<T> requestStatPage<T>({required int gid, required String token, required HtmlParser<T> parser}) async {
    Response response = await _getWithErrorHandler(
      '${EHConsts.EStat}?gid=$gid&t=$token',
      options: CacheOptions.cacheOptions.toOptions(),
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestAddWatchedTag<T>({
    required String tag,
    String? tagColor,
    required int tagWeight,
    required bool watch,
    required bool hidden,
    int tagSetNo = 1,
    HtmlParser<T>? parser,
  }) {
    return _withSiteIpBanRecovery(() async {
      Map<String, dynamic> data = {
        'usertag_action': "add",
        'tagname_new': tag,
        'tagcolor_new': tagColor ?? "",
        'usertag_target': 0,
        'tagweight_new': tagWeight,
      };

      if (hidden) {
        data['taghide_new'] = 'on';
      }
      if (watch) {
        data['tagwatch_new'] = 'on';
      }

      Response response;
      try {
        response = await _postWithErrorHandler(
          EHConsts.EMyTags,
          options: Options(contentType: Headers.formUrlEncodedContentType),
          queryParameters: {'tagset': tagSetNo},
          data: data,
        );
      } on DioException catch (e) {
        if (e.response?.statusCode == 302) {
          response = e.response!;
        } else {
          rethrow;
        }
      }

      return _parseResponse(response, parser);
    }, tag: 'myTags');
  }

  Future<T> requestDeleteWatchedTag<T>({required int watchedTagId, int tagSetNo = 1, HtmlParser<T>? parser}) {
    return _withSiteIpBanRecovery(() async {
      Response response;
      try {
        response = await _postWithErrorHandler(
          EHConsts.EMyTags,
          options: Options(contentType: Headers.formUrlEncodedContentType),
          queryParameters: {'tagset': tagSetNo},
          data: {
            'usertag_action': 'mass',
            'tagname_new': '',
            'tagcolor_new': '',
            'usertag_target': 0,
            'tagweight_new': 10,
            'modify_usertags[]': watchedTagId,
          },
        );
      } on DioException catch (e) {
        if (e.response?.statusCode != 302) {
          rethrow;
        }
        response = e.response!;
      }

      return _parseResponse(response, parser);
    }, tag: 'myTags');
  }

  Future<T> requestUpdateTagSet<T>({
    required int tagSetNo,
    required bool enable,
    required String? color,
    HtmlParser<T>? parser,
  }) {
    return _withSiteIpBanRecovery(() async {
      Response response;
      try {
        response = await _postWithErrorHandler(
          EHConsts.EMyTags,
          options: Options(contentType: Headers.formUrlEncodedContentType),
          queryParameters: {'tagset': tagSetNo},
          data: {
            'tagset_action': 'update',
            'tagset_name': '',
            if (enable) 'tagset_enable': 'on',
            'tagset_color': color ?? '',
          },
        );
      } on DioException catch (e) {
        if (e.response?.statusCode != 302) {
          rethrow;
        }
        response = e.response!;
      }

      return _parseResponse(response, parser);
    }, tag: 'myTags');
  }

  Future<T> requestUpdateWatchedTag<T>({
    required int apiuid,
    required String apikey,
    required int tagId,
    required String? tagColor,
    required int tagWeight,
    required bool watch,
    required bool hidden,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EHApi,
      options: Options(contentType: Headers.jsonContentType),
      data: {
        'method': "setusertag",
        'apiuid': apiuid,
        'apikey': apikey,
        'tagcolor': tagColor ?? "",
        'taghide': hidden ? 1 : 0,
        'tagwatch': watch ? 1 : 0,
        'tagid': tagId,
        'tagweight': tagWeight.toString(),
      },
    );
    return _parseResponse(response, parser);
  }

  /// 图片地址是否落在镜像站（含其 `proxy.` 图片子域）。
  ///
  /// 镜像图页给的图片地址是 `proxy.<镜像域>/h/...`。它必须走镜像自己的出口
  /// （`_mirrorImageDio` / `_mirrorImageProxyDio`），不能落进 `_dio` 的 clash 节点：
  /// 否则等于让镜像流量占原站代理链和 E 站 IP 池，既违背“镜像独立出口”，也会引出 IP 限额。
  bool _isMirrorImageHost(String host) => _mirrorSiteForHost(host) != null;

  /// 找到该 host（含 `proxy.` 子域）对应的镜像配置，用来决定走直连还是代理、
  /// 以及页面连接与图片连接各自的并发是否要照顾。
  MirrorSiteConfig? _mirrorSiteForHost(String host) {
    for (final MirrorSiteConfig site in mirrorDownloadSetting.mirrors) {
      final Uri? uri = Uri.tryParse(site.baseUrl);
      if (uri == null || uri.host.isEmpty) {
        continue;
      }
      if (host == uri.host) {
        return site;
      }
      final List<String> parts = uri.host.split('.');
      final String rootDomain = parts.length >= 2 ? parts.sublist(parts.length - 2).join('.') : uri.host;
      if (host.endsWith('.$rootDomain')) {
        return site;
      }
    }
    return null;
  }

  /// 镜像图片该用哪条连接：直连 or 代理，由镜像的 `useProxy` 决定。
  Dio _mirrorImageClientFor(String host) {
    final bool useProxy = _mirrorSiteForHost(host)?.useProxy ?? false;
    return useProxy ? _mirrorImageProxyDio : _mirrorImageDio;
  }

  /// 镜像 HTML 页面固定走直连出口：实测同一详情页 12,736 字节，直连 2.25s、
/// 走活跃代理 6.75s——页面小、耗时全在 RTT，代理绕一圈反而慢 3 倍。
  /// 只有镜像**图片**才需要 `useProxy`（直连 4.9 KB/s vs 代理 19.9 KB/s）。
  Dio _mirrorPageClientFor(MirrorSiteConfig mirror) => _mirrorDio;

  Future<T> download<T>({
    required String url,
    required String path,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
    bool appendMode = false,
    bool preserveHeaderCase = true,
    int? receiveTimeout,
    String? range,
    bool deleteOnError = true,
    HtmlParser<T>? parser,
  }) async {
    final Uri? targetUri = Uri.tryParse(url);
    final Dio client = (targetUri != null && _isMirrorImageHost(targetUri.host))
        ? _mirrorImageClientFor(targetUri.host)
        : _dio;
    Response response;
    try {
      response = await client.download(
        url,
        path,
        onReceiveProgress: onReceiveProgress,
        shouldAppendFile: appendMode,
        cancelToken: cancelToken,
        deleteOnError: deleteOnError,
        options: Options(
          preserveHeaderCase: preserveHeaderCase,
          headers: range == null ? null : {'Range': range},
          receiveTimeout: Duration(milliseconds: receiveTimeout ?? 0),
          extra: const {EHRequestMeter.extraCategoryKey: 'image'},
        ),
      );
    } on DioException {
      rethrow;
    } catch (e) {
      // F127: 底层流/磁盘异常必须统一归类为 DioException，调用方的重试/补漏
      // 分支才能接住；否则异常会直接逃出 executor，留下永远 downloading 的图片。
      throw DioException(
        requestOptions: RequestOptions(path: url),
        type: DioExceptionType.unknown,
        error: e,
      );
    }

    if (parser == null) {
      return response as T;
    }
    return parser(response.headers, response.data);
  }

  /// 下载图片到内存字节（不落本地文件），供「云端直存」直接上传 Google Drive。
  ///
  /// 出口选择与 [download] 完全一致：镜像图片 host 走镜像图片 client，其余走 `_dio`。
  Future<Uint8List> downloadBytes({
    required String url,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
    int? receiveTimeout,
    bool preserveHeaderCase = true,
  }) async {
    final Uri? targetUri = Uri.tryParse(url);
    final Dio client = (targetUri != null && _isMirrorImageHost(targetUri.host))
        ? _mirrorImageClientFor(targetUri.host)
        : _dio;
    Response<ResponseBody> response;
    try {
      response = await client.get<ResponseBody>(
        url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          preserveHeaderCase: preserveHeaderCase,
          receiveTimeout: Duration(milliseconds: receiveTimeout ?? 0),
          extra: const {EHRequestMeter.extraCategoryKey: 'image'},
        ),
      );
    } on DioException {
      rethrow;
    } catch (e) {
      throw DioException(
        requestOptions: RequestOptions(path: url),
        type: DioExceptionType.unknown,
        error: e,
      );
    }
    final ResponseBody? body = response.data;
    if (body == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        type: DioExceptionType.badResponse,
        error: 'empty image response body',
      );
    }
    final int total = int.tryParse(response.headers.value(Headers.contentLengthHeader) ?? '') ?? -1;
    final BytesBuilder builder = BytesBuilder(copy: false);
    int received = 0;
    try {
      await for (final Uint8List chunk in body.stream) {
        builder.add(chunk);
        received += chunk.length;
        onReceiveProgress?.call(received, total);
      }
    } on DioException {
      rethrow;
    } catch (e) {
      // F127: body.stream 阶段的 HttpException（Connection closed while receiving data
      // / Connection closed before full header was received）不是 DioException；
      // 不包装就会逃出 _downloadCloudDirectImageTask，导致任务消失、图片悬挂。
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        type: DioExceptionType.receiveTimeout,
        error: e,
      );
    }
    return builder.takeBytes();
  }

  /// 下载 `.torrent` 文件字节。镜像浏览开启时优先通过已启用镜像（含通用反代）拿
  /// `/torrent/...`：该路径直连 exhentai.org 会消耗本机出口 IP 并触发 E 站 ban。
  /// 镜像返回内容必须是 bencode（首字节 `d`）才算成功；纯镜像模式全失败时抛错，
  /// 由 BT 服务改走磁力链，绝不把请求漏给原站。
  Future<Uint8List> requestTorrentBytes(String url, {int receiveTimeout = 30000}) async {
    final Uri? originUri = Uri.tryParse(url);
    if (mirrorDownloadSetting.enableMirrorBrowse.isTrue &&
        originUri != null &&
        MirrorBrowseRouter.isOriginSiteHost(originUri.host)) {
      final Uint8List? bytes = await _tryMirrorTorrentBytes(originUri, receiveTimeout: receiveTimeout);
      if (bytes != null) {
        return bytes;
      }
      final bool mirrorOnly = mirrorDownloadSetting.fallbackToOriginOnFailure.isFalse &&
          mirrorDownloadSetting.enabledMirrors.isNotEmpty;
      if (mirrorOnly) {
        throw EHSiteException(
          type: EHSiteExceptionType.ehServerError,
          message: 'Mirror torrent unavailable: all enabled mirrors failed for ${originUri.path}',
          shouldPauseAllDownloadTasks: false,
        );
      }
    }
    return downloadBytes(url: url, receiveTimeout: receiveTimeout);
  }

  Future<Uint8List?> _tryMirrorTorrentBytes(Uri originUri, {required int receiveTimeout}) async {
    final List<MirrorSiteConfig> sites = mirrorDownloadSetting.enabledMirrors;
    if (sites.isEmpty) {
      return null;
    }
    final List<MirrorSiteConfig> orderedSites = <MirrorSiteConfig>[
      ...sites.where((MirrorSiteConfig s) => s.lastStatus == MirrorProbeStatus.available),
      ...sites.where((MirrorSiteConfig s) => s.lastStatus != MirrorProbeStatus.available),
    ];
    final Dio client = _mirrorPageClientFor(orderedSites.first);
    for (final MirrorSiteConfig site in orderedSites) {
      if (MirrorBrowseRouter.isMirrorCoolingDown(site.baseUrl)) {
        continue;
      }
      final String targetUrl = MirrorBrowseRouter.buildMirrorUrl(originUri, site.baseUrl);
      final bool useExCookie = MirrorSiteConfig.isKnownReverseProxyBaseUrl(site.baseUrl) &&
          Uri.tryParse(targetUrl)?.queryParameters['proxy_host']?.toLowerCase() == 'exhentai.org';
      final String cookieHeader = useExCookie
          ? CookieUtil.parse2String(_cookieManager.cookies)
          : _mirrorCookieJar.entries.map((MapEntry<String, String> e) => '${e.key}=${e.value}').join('; ');
      try {
        final Response<List<int>> response = await client.get<List<int>>(
          targetUrl,
          options: Options(
            responseType: ResponseType.bytes,
            validateStatus: (_) => true,
            receiveTimeout: Duration(milliseconds: receiveTimeout),
            headers: <String, dynamic>{
              ...MirrorDownloadService.buildHtmlHeaders(),
              HttpHeaders.acceptHeader: 'application/x-bittorrent, application/octet-stream, */*',
              if (cookieHeader.isNotEmpty) HttpHeaders.cookieHeader: cookieHeader,
            },
          ),
        );
        final List<int>? data = response.data;
        if (response.statusCode == 200 && data != null && data.isNotEmpty && data[0] == 0x64) {
          MirrorBrowseRouter.clearMirrorFailure(site.baseUrl);
          log.info('mirrorTorrent hit ${site.name} path=${originUri.path} bytes=${data.length}');
          return Uint8List.fromList(data);
        }
        log.info(
          'mirrorTorrent invalid ${site.name} path=${originUri.path} status=${response.statusCode} bytes=${data?.length ?? 0}',
        );
      } catch (e) {
        log.info('mirrorTorrent error ${site.name} path=${originUri.path}: $e');
      }
    }
    return null;
  }

  Future<T> voteTag<T>(int gid, String token, int apiuid, String apikey, String tag, bool isVotingUp, {HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "taggallery",
        'token': token,
        'vote': isVotingUp ? 1 : -1,
        'tags': tag,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> voteComment<T>(int gid, String token, int apiuid, String apikey, int commentId, bool isVotingUp, {HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      data: {
        'apikey': apikey,
        'apiuid': apiuid,
        'gid': gid,
        'method': "votecomment",
        'token': token,
        'comment_vote': isVotingUp ? 1 : -1,
        'comment_id': commentId,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestTagSuggestion<T>(String keyword, HtmlParser<T> parser) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EApi,
      data: {
        'method': "tagsuggest",
        'text': keyword,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestSendComment<T>({
    required String galleryUrl,
    required String content,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      galleryUrl,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {
        'commenttext_new': content,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestUpdateComment<T>({
    required String galleryUrl,
    required String content,
    required int commentId,
    required HtmlParser<T> parser,
  }) async {
    Response response = await _postWithErrorHandler(
      galleryUrl,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {
        'edit_comment': commentId,
        'commenttext_edit': content,
      },
    );
    return _parseResponse(response, parser);
  }

  Future<T> requestLookup<T>({
    required String imagePath,
    required String imageName,
    required HtmlParser<T> parser,
  }) async {
    try {
      await _postWithErrorHandler(
        EHConsts.ELookup,
        data: FormData.fromMap({
          'sfile': MultipartFile.fromFileSync(
            imagePath,
            filename: imageName,
            contentType: MediaType.parse('application/octet-stream'),
          ),
          'f_sfile': "File Search",
          'fs_similar': 'on',
          'fs_exp': 'on',
        }),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 302) {
        rethrow;
      }

      return _parseResponse(e.response!, parser);
    }

    throw EHSiteException(message: 'Look up response error', type: EHSiteExceptionType.internalError);
  }

  Future<T> requestUnlockArchive<T>({
    required String url,
    required bool isOriginal,
    CancelToken? cancelToken,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      url,
      data: {
        'dltype': isOriginal ? 'org' : 'res',
        'dlcheck': isOriginal ? 'Download Original Archive' : 'Download Resample Archive',
      },
      options: Options(
        contentType: Headers.formUrlEncodedContentType,
      ),
      cancelToken: cancelToken,
    );

    return _parseResponse(response, parser);
  }

  Future<T> requestCancelArchive<T>({required String url, CancelToken? cancelToken, HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      url,
      cancelToken: cancelToken,
      data: {'invalidate_sessions': 1},
      options: Options(contentType: Headers.formUrlEncodedContentType),
    );

    return _parseResponse(response, parser);
  }

  Future<T> requestHHDownload<T>({
    required String url,
    required String resolution,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      url,
      data: {'hathdl_xres': resolution},
      options: Options(contentType: Headers.formUrlEncodedContentType),
    );

    return _parseResponse(response, parser);
  }

  Future<T> requestExchangePage<T>({HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(EHConsts.EExchange);

    return _parseResponse(response, parser);
  }

  Future<T> requestHathPage<T>({HtmlParser<T>? parser}) async {
    Response response = await _getWithErrorHandler(EHConsts.EHathPerks);

    return _parseResponse(response, parser);
  }

  Future<T> requestResetImageLimit<T>({HtmlParser<T>? parser}) async {
    Response response = await _postWithErrorHandler(
      EHConsts.EHome,
      options: Options(contentType: Headers.formUrlEncodedContentType),
      data: {
        'reset_imagelimit': 'Reset Quota',
      },
    );

    return _parseResponse(response, parser);
  }

  Future<T> get<T>({
    required String url,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _getWithErrorHandler(
      url,
      cancelToken: cancelToken,
      queryParameters: queryParameters,
      options: options,
    );

    return _parseResponse(response, parser);
  }

  Future<T> post<T>({
    required String url,
    data,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    HtmlParser<T>? parser,
  }) async {
    Response response = await _postWithErrorHandler(
      url,
      data: data,
      cancelToken: cancelToken,
      queryParameters: queryParameters,
      options: options,
    );

    return _parseResponse(response, parser);
  }

  /// F121：自更新下载安装包（走同一条代理/直连链路，支持进度回调）。
  Future<Response> downloadToFile({
    required String url,
    required String savePath,
    ProgressCallback? onReceiveProgress,
    CancelToken? cancelToken,
  }) {
    return _dio.download(
      url,
      savePath,
      onReceiveProgress: onReceiveProgress,
      cancelToken: cancelToken,
      deleteOnError: true,
    );
  }

  Future<Response> head<T>({required String url, CancelToken? cancelToken, Options? options}) {
    return _dio.head(
      url,
      cancelToken: cancelToken,
      options: options,
    );
  }

  Future<T> _parseResponse<T>(Response response, HtmlParser<T>? parser) async {
    if (parser == null) {
      return response as T;
    }
    return isolateService.run((list) => parser(list[0], list[1]), [response.headers, response.data]);
  }

  Future<Response> _getWithErrorHandler<T>(
    String url, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    final Response? mirrorResponse = await _tryMirrorBrowse(
      url,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
      onReceiveProgress: onReceiveProgress,
    );
    if (mirrorResponse != null) {
      return mirrorResponse;
    }

    /// 镜像浏览开启、且关闭了原站回退时，浏览链路绝不允许把请求漏给 exhentai.org：
    /// 原站请求会拉起代理池换节点、消耗 E 站出口 IP 并产生 ban 日志，而这正是镜像要规避的。
    /// 此时直接报「镜像暂不可用」，等冷却结束自动恢复，而不是静默走 IP 链。
    final Uri? parsedUrl = Uri.tryParse(url);
    /// 不再要求 `site == 'EX'`：镜像开启后公共浏览请求一律不许落回原站。
    /// 之前带这个条件时，站点选成 `E` 的机器上 mirrorOnly 恒为 false，镜像偶发失败
    /// 就会把请求漏给原站、经代理池换节点并吃 IP ban——镜像模式下不该出现这种流量。
    final bool mirrorOnly = mirrorDownloadSetting.enableMirrorBrowse.isTrue &&
        mirrorDownloadSetting.fallbackToOriginOnFailure.isFalse &&
        mirrorDownloadSetting.enabledMirrors.isNotEmpty &&
        parsedUrl != null &&
        (MirrorBrowseRouter.isBrowseableOriginPath(parsedUrl) ||
            mirrorDownloadSetting.enabledMirrors.any(
              (MirrorSiteConfig m) => Uri.tryParse(m.baseUrl)?.host == parsedUrl.host,
            ));
    if (mirrorOnly) {
      throw EHSiteException(
        type: EHSiteExceptionType.ehServerError,
        message: 'Mirror unavailable: all enabled mirrors failed for ${parsedUrl.path.isEmpty ? '/' : parsedUrl.path}',
        shouldPauseAllDownloadTasks: false,
      );
    }

    Response response;

    try {
      response = await _dio.get(
        url,
        queryParameters: queryParameters,
        options: options,
        cancelToken: cancelToken,
        onReceiveProgress: onReceiveProgress,
      );
    } on DioException catch (e) {
      throw _convertExceptionIfGalleryDeleted(e);
    }

    try {
      _emitEHExceptionIfFailed(response);
    } on EHSiteException catch (_) {
      removeCacheByUrl(response.requestOptions.uri.toString());
      rethrow;
    }

    return response;
  }

  /// 浏览链路镜像优先：公共页面（首页 / 搜索 / 标签 / 详情 / 缩略图 / 图页 / 排行榜）
  /// 解析镜像响应里的 Set-Cookie，维护到 [_mirrorCookieJar]。
  /// 只保留 name=value，丢弃属性；value 为空视为删除。
  void _absorbMirrorCookies(Headers headers) {
    final dynamic raw = headers[HttpHeaders.setCookieHeader];
    final List<String> items = raw is List
        ? raw.map((dynamic e) => '$e').toList()
        : (raw is String ? <String>[raw] : const <String>[]);
    for (final String item in items) {
      final int eq = item.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      final String name = item.substring(0, eq).trim();
      if (name.isEmpty) {
        continue;
      }
      final String tail = item.substring(eq + 1);
      final int semicolon = tail.indexOf(';');
      final String value = (semicolon >= 0 ? tail.substring(0, semicolon) : tail).trim();
      if (value.isEmpty) {
        _mirrorCookieJar.remove(name);
      } else {
        _mirrorCookieJar[name] = value;
      }
    }
  }

  /// 先向启用的镜像取 HTML；返回内容不是 E 站页面（镜像 SPA 外壳、限流页、超时）时返回 null，
  /// 由调用方原站流程接管。登录态页面不会进入这里，避免向第三方镜像泄漏 Cookie。
  Future<Response?> _tryMirrorBrowse(
    String url, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    if (mirrorDownloadSetting.enableMirrorBrowse.isFalse) {
      return null;
    }
    // 镜像开启后公共浏览不区分 EH/EX 站点：新装默认站点是 EH，若在这里跳过，
    // 下方 mirrorOnly 会把所有公共请求直接判成「镜像不可用」，页面永远刷新不出来。
    final List<MirrorSiteConfig> sites = mirrorDownloadSetting.enabledMirrors;
    if (sites.isEmpty) {
      return null;
    }
    final Uri? originUri = Uri.tryParse(url);
    if (originUri == null) {
      return null;
    }
    final bool fromOrigin = MirrorBrowseRouter.isBrowseableOriginPath(originUri);
    final bool fromMirror = sites.any(
      (MirrorSiteConfig site) => Uri.tryParse(site.baseUrl)?.host == originUri.host,
    );
    // 登录态页面（收藏列表 / 收藏弹窗）：普通镜像不可用，只有携带 App Cookie 的通用反代能读写。
    final bool fromLoginOnly =
        !fromOrigin && !fromMirror && MirrorBrowseRouter.isReverseProxyLoginPath(originUri);
    if (!fromOrigin && !fromMirror && !fromLoginOnly) {
      return null;
    }
    final List<MirrorSiteConfig> candidates = fromLoginOnly
        ? sites.where((MirrorSiteConfig site) => MirrorSiteConfig.isKnownReverseProxyBaseUrl(site.baseUrl)).toList()
        : sites;
    if (candidates.isEmpty) {
      return null;
    }

    /// 运行期健康度优先：本次运行最近成功过的镜像排最前，其次持久化探测可用，
    /// 原配置顺序兜底。避免每次都先撞一个已被源站限流封禁的反代出口。
    final List<MirrorSiteConfig> orderedSites =
        MirrorBrowseRouter.orderMirrorsByHealth(candidates);

    /// 翻页/搜索参数既可能挂在 URL 上，也可能通过 `queryParameters` 传入（列表 loadMore 就是后者）。
    /// 这里先把两者合并进一个 URI，再交给 buildMirrorUrl，保证镜像 URL、缓存键、冷却键、
    /// 日志用的是同一份最终参数，不会出现「nextGid 有了但请求还是首页」或「翻页命中首页缓存」。
    final Map<String, String> mergedQuery = <String, String>{
      ...originUri.queryParameters,
      if (queryParameters != null)
        for (final MapEntry<String, dynamic> entry in queryParameters.entries)
          entry.key: '${entry.value}',
    };
    final Uri effectiveOriginUri =
        mergedQuery.isEmpty ? originUri : originUri.replace(queryParameters: mergedQuery);

    /// 单轮：只用镜像直连出口依次尝试每个镜像，一个失败就切下一个；
    /// 不走系统代理、不选节点、不换 IP，也不回退原站。
    /// 所有镜像都在整站故障冷却里时直接返回失败，绝不清空冷却重来——
    /// 源站挂掉（Cloudflare 521/522）时清冷却只会让每个页面重新等满超时，
    /// 表现就是「一直卡在详情页」。
    if (orderedSites.every(
      (MirrorSiteConfig s) => MirrorBrowseRouter.isMirrorCoolingDown(s.baseUrl),
    )) {
      log.info('mirrorBrowse skip: all mirrors cooling down url=$url');
      return null;
    }
    for (final MirrorSiteConfig site in orderedSites) {
        if (MirrorBrowseRouter.isMirrorCoolingDown(site.baseUrl)) {
          log.info('mirrorBrowse skip ${site.name}: mirror cooling down url=$url');
          continue;
        }
        // 失败冷却按「镜像 + 路径 + 查询串」记录，单个镜像失败只跳过它自己，继续试下一个镜像。
        final String key = MirrorBrowseRouter.cooldownKey(effectiveOriginUri, site.baseUrl);
        if (MirrorBrowseRouter.isCoolingDown(key)) {
          continue;
        }
      final String targetUrl = (fromOrigin || fromLoginOnly)
          ? MirrorBrowseRouter.buildMirrorUrl(effectiveOriginUri, site.baseUrl)
          : url;
      final Map<String, dynamic>? effectiveQuery = (fromOrigin || fromLoginOnly) ? null : queryParameters;
      final String? cached = fromLoginOnly ? null : MirrorBrowseRouter.getCachedPage(targetUrl);
      if (cached != null) {
        log.info('mirrorBrowse cache hit ${site.name} $targetUrl');
        return Response(
          requestOptions: RequestOptions(path: targetUrl, method: 'GET'),
          data: cached,
          statusCode: 200,
        );
      }

      final Dio client = _mirrorPageClientFor(site);

      /// 图页 `/s/...` 必须带 Referer，否则 E 站/镜像都会回一份约 4KB 的错误壳页
      /// （status 200、无 `id="img"`），被 [MirrorBrowseRouter.looksLikeValidPage] 判无效，
      /// 表现就是在线阅读每一页都报 `Mirror unavailable: all enabled mirrors failed for /s/...`。
      /// 下载链路 `MirrorDownloadService.requestImagePage` 一直带 `referer: '<镜像域名>/'`，
      /// 这里补齐同一份口径，其余页面维持不带 Referer。
      final String? mirrorReferer = originUri.path.startsWith('/s/')
          ? '${MirrorSiteConfig.normalizeBaseUrl(site.baseUrl)}/'
          : null;
      final Options mirrorOptions = (options ?? Options()).copyWith(
        headers: <String, dynamic>{
          ...?options?.headers,
          ...MirrorDownloadService.buildHtmlHeaders(referer: mirrorReferer),
          /// 通用反代访问 exhentai.org 时必须附带 App 已有的 EX Cookie：
          /// 反代只是转发请求，没有 Cookie 时 ExHentai 会 302 到 /?poni=no。
          /// 其它镜像（ex.* 专有镜像）仍清空 E 站 Cookie，只填镜像自己的会话 Cookie。
          HttpHeaders.cookieHeader: MirrorSiteConfig.isKnownReverseProxyBaseUrl(
                      site.baseUrl) &&
                  (fromLoginOnly ||
                      Uri.tryParse(targetUrl)?.queryParameters['proxy_host']
                              ?.toLowerCase() ==
                          'exhentai.org')
              ? CookieUtil.parse2String(_cookieManager.cookies)
              : _mirrorCookieJar.entries
                  .map((MapEntry<String, String> entry) => '${entry.key}=${entry.value}')
                  .join('; '),
        },
        // 手动处理跳转：镜像/代理可能返回无 Location 的 3xx，交给 dart:io 会直接抛
        // “Response has no Location header for redirect”。
        followRedirects: false,
        validateStatus: (_) => true,
        /// 浏览页不该等满 30s：源站挂掉时 Cloudflare 会挂到客户端超时，
        /// 12s 内无首字节就按镜像故障冷却并换下一个，避免详情页长时间转圈。
        receiveTimeout: const Duration(seconds: 12),
      );

      /// 同一镜像最多试 3 次：Cloudflare 挑战页是瞬时的，短退避重试通常就能拿到真页面；
      /// 连接级错误不重试，直接换下一个镜像。
      for (int attempt = 0; attempt < 3; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(Duration(milliseconds: 400 * attempt * attempt));
        }
        try {
          log.info('mirrorBrowse request ${site.name} $targetUrl attempt=$attempt');
          Response response = await client.get(
            targetUrl,
            queryParameters: effectiveQuery,
            options: mirrorOptions,
            cancelToken: cancelToken,
            onReceiveProgress: onReceiveProgress,
          );

          String currentUrl = targetUrl;
          int hops = 0;
          bool offMirror = false;
          while (response.statusCode != null &&
              response.statusCode! >= 300 &&
              response.statusCode! < 400 &&
              hops < 3) {
            final String? location = response.headers.value(HttpHeaders.locationHeader);
            if (location == null || location.isEmpty) {
              break;
            }
            final Uri hopUri = Uri.parse(currentUrl).resolve(location);
            /// 镜像在缺会话 Cookie 时会把带 query 的请求踢去 chatto 聊天站；
            /// 这类跳转不是列表页，继续跟只会拿到聊天页，必须按失败处理。
            final bool hopIsMirror = sites.any(
              (MirrorSiteConfig s) => Uri.tryParse(s.baseUrl)?.host == hopUri.host,
            );
            if (!hopIsMirror) {
              offMirror = true;
              log.info('mirrorBrowse off-mirror redirect ${site.name} -> $hopUri');
              break;
            }
            currentUrl = hopUri.toString();
            response = await client.get(
              currentUrl,
              options: mirrorOptions,
              cancelToken: cancelToken,
              onReceiveProgress: onReceiveProgress,
            );
            hops++;
          }

          /// 会话 Cookie 还没建立就先预热一次镜像首页，把 Set-Cookie 拿到手再重试。
          if (!fromLoginOnly && offMirror && _mirrorCookieJar.isEmpty && attempt == 0) {
            try {
              await client.get(
                MirrorSiteConfig.normalizeBaseUrl(site.baseUrl),
                options: mirrorOptions,
                cancelToken: cancelToken,
              );
            } catch (_) {}
            continue;
          }

          final dynamic data = response.data;
          final String body = data is String ? data : (data?.toString() ?? '');
          final bool validPage = fromLoginOnly
              ? MirrorBrowseRouter.looksLikeValidLoginPage(body, originUri)
              : MirrorBrowseRouter.looksLikeValidPage(body, originUri);
          if (response.statusCode == 200 && validPage) {
            MirrorBrowseRouter.clearFailure(key);
            MirrorBrowseRouter.clearMirrorFailure(site.baseUrl);
            MirrorBrowseRouter.noteMirrorSuccess(site.baseUrl);
            final String rewritten = MirrorBrowseRouter.absolutizeHrefs(body, mirrorBaseUrl: site.baseUrl);
            if (!fromLoginOnly) {
              MirrorBrowseRouter.putCachedPage(targetUrl, rewritten);
            }
            response.data = rewritten;
            log.info('mirrorBrowse hit ${site.name} $targetUrl');

            /// `/s/<hash>/<gid>-<page>`：记下这本画廊的图页是哪个镜像给的，
            /// 阅读页改写图片地址时会优先用同一个镜像的图片代理。
            if (originUri.path.startsWith('/s/')) {
              final List<String> segs = originUri.pathSegments;
              if (segs.length >= 3) {
                final int? gid = int.tryParse(segs[2].split('-').first);
                if (gid != null) {
                  mirrorDownloadService.noteServingMirror(gid, site.id);
                }
              }
            }
            return response;
          }
          final bool challenge = MirrorBrowseRouter.isChallengePage(body);
          final String rawHead = body.replaceAll(RegExp(r'\s+'), ' ');
          log.info(
            'mirrorBrowse invalid ${site.name} $targetUrl status=${response.statusCode} '
            'challenge=$challenge len=${body.length} attempt=$attempt '
            'ctype=${response.headers.value(HttpHeaders.contentTypeHeader)} '
            'cenc=${response.headers.value(HttpHeaders.contentEncodingHeader)} '
            'head=${rawHead.length > 200 ? rawHead.substring(0, 200) : rawHead}',
          );
          /// 无效页如果是 200，dio_cache 会把它记在这条 URL 上：下一次重试先命中缓存、
          /// 再被判无效，一次瞬时失败就被固化成「永远失败」（用户看到的一直刷新不出来）。
          /// 判无效即删缓存，下一轮重试才可能拿到真页面。
          if (response.statusCode == 200) {
            try {
              await removeCacheByUrl(response.requestOptions.uri.toString());
            } catch (_) {}
          }
          /// 反代出口 IP 被 E 站限流封禁（200 + `This IP address has been temporarily
          /// banned due to an excessive request rate.`）：这是镜像整站级故障，不是单页
          /// 坏了；只按路径冷却会让每个页面/每张图都先打它一次再换下一个，必须整站冷却。
          if (MirrorBrowseRouter.isOriginBanPage(body)) {
            MirrorBrowseRouter.markMirrorFailure(
              site.baseUrl,
              cooldown: MirrorBrowseRouter.mirrorOriginBanCooldown,
            );
            log.info(
              'mirrorBrowse origin banned ${site.name} $targetUrl, '
              'skip ${MirrorBrowseRouter.mirrorOriginBanCooldown.inSeconds}s',
            );
            break;
          }
          if (challenge && attempt < 2) {
            continue;
          }
          final int? statusCode = response.statusCode;
          final bool originOutage =
              statusCode != null && MirrorBrowseRouter.isCloudflareOriginOutage(statusCode);
          if (originOutage) {
            /// 521/522 等 Cloudflare 源站错误：镜像源站本身不可用，与 Cookie 无关，
            /// 不做无 Cookie 复测，直接把整站冷却 60s，后续请求秒失败。
            MirrorBrowseRouter.markMirrorOutage(site.baseUrl);
            log.info(
              'mirrorBrowse outage ${site.name} $targetUrl status=$statusCode '
              '(Cloudflare origin unavailable), skip ${MirrorBrowseRouter.mirrorOutageCooldown.inSeconds}s',
            );
            break;
          }
          /// 镜像会话 Cookie 本身可能已经「脏」：会话过期、或 CF clearance 与本机出口不匹配，
          /// 带着它请求会让镜像后端直接 5xx（502/521），而同一个地址不带 Cookie 就是 200。
          /// 这里用一次无 Cookie 请求确认；成功就丢掉这组脏 Cookie 并采用页面，
          /// 不能让一组坏 Cookie 把整条镜像链路锁成「所有镜像不可用」。
          if (!fromLoginOnly &&
              response.statusCode != null &&
              response.statusCode! >= 500 &&
              _mirrorCookieJar.isNotEmpty) {
            final Options bareOptions = mirrorOptions.copyWith(
              headers: <String, dynamic>{
                ...?mirrorOptions.headers,
                HttpHeaders.cookieHeader: '',
              },
            );
            try {
              final Response bare = await client.get(
                targetUrl,
                options: bareOptions,
                cancelToken: cancelToken,
              );
              final String bareBody = bare.data is String ? bare.data as String : '';
              log.info(
                'mirrorBrowse no-cookie retry ${site.name} $targetUrl '
                'status=${bare.statusCode} len=${bareBody.length} '
                'cookieKeys=${_mirrorCookieJar.keys.join(",")}',
              );
              if (bare.statusCode == 200 &&
                  MirrorBrowseRouter.looksLikeValidPage(bareBody, originUri)) {
                _mirrorCookieJar.clear();
                MirrorBrowseRouter.clearFailure(key);
                MirrorBrowseRouter.clearMirrorFailure(site.baseUrl);
                MirrorBrowseRouter.noteMirrorSuccess(site.baseUrl);
                final String bareRewritten =
                    MirrorBrowseRouter.absolutizeHrefs(bareBody, mirrorBaseUrl: site.baseUrl);
                MirrorBrowseRouter.putCachedPage(targetUrl, bareRewritten);
                bare.data = bareRewritten;
                log.info('mirrorBrowse hit(no-cookie) ${site.name} $targetUrl');
                return bare;
              }
            } catch (_) {
              // 无 Cookie 复测也失败：说明确实是镜像/上游 5xx，按原流程失败处理。
            }
          }
          if (statusCode != null && statusCode >= 500) {
            MirrorBrowseRouter.markMirrorOutage(site.baseUrl);
            log.info(
              'mirrorBrowse outage ${site.name} $targetUrl status=$statusCode, '
              'skip ${MirrorBrowseRouter.mirrorOutageCooldown.inSeconds}s',
            );
          }
          break;
        } catch (e) {
          /// 本机 socket 资源瞬时不足（Windows errno 10055）不是镜像坏了：
          /// 退一小步重试，别把整个镜像标记成不可用，否则会连锁触发
          /// 「所有已启用镜像均不可用」。
          final String errText = e is DioException ? '${e.message} ${e.error}' : '$e';
          final bool localSocketStarved = errText.contains('10055') ||
              errText.contains('缓冲区空间不足') ||
              errText.contains('buffer space');
          if (localSocketStarved && attempt < 2) {
            await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
            log.info('mirrorBrowse retry ${site.name} local socket starved: $errText');
            continue;
          }
          // 连不上（DNS/TLS/连接超时）按整站失败处理；其余按单路径失败处理。
          // 接收超时说明镜像连上了却一直不回数据（源站 521/522 时 Cloudflare 就是这种表现），
          // 同样按整站故障冷却 60s，避免每次打开详情页都重新等一轮超时。
          final DioException? dio = e is DioException ? e : null;
          /// 部分镜像（如 ex.4545810.xyz）会间歇性在 TLS 握手阶段被对端掐断：dio 归为
          /// unknown + HandshakeException，本质是连接级失败，必须按镜像故障冷却并切下一个，
          /// 否则唯一可用镜像一次握手失败就把整轮请求判成 Mirror unavailable。
          final bool tlsHandshakeFailure = errText.contains('HandshakeException') ||
              errText.contains('Connection terminated during handshake') ||
              errText.contains('TlsException') ||
              (dio?.error is TlsException);
          if (dio != null &&
              (dio.type == DioExceptionType.connectionTimeout ||
                  dio.type == DioExceptionType.connectionError ||
                  dio.type == DioExceptionType.badCertificate ||
                  tlsHandshakeFailure)) {
            MirrorBrowseRouter.markMirrorFailure(site.baseUrl);
            log.info(
              'mirrorBrowse outage ${site.name} $targetUrl type=${dio.type.name}, '
              'skip ${MirrorBrowseRouter.mirrorCooldown.inSeconds}s',
            );
          } else if (dio != null && dio.type == DioExceptionType.receiveTimeout) {
            MirrorBrowseRouter.markMirrorOutage(site.baseUrl);
            log.info(
              'mirrorBrowse outage ${site.name} $targetUrl type=${dio.type.name}, '
              'skip ${MirrorBrowseRouter.mirrorOutageCooldown.inSeconds}s',
            );
          }
          log.info(
            'mirrorBrowse error ${site.name} $targetUrl: '
            'type=${e is DioException ? e.type : e.runtimeType} '
            'msg=${e is DioException ? e.message : ''} '
            'err=${e is DioException ? e.error : e}',
          );
          break;
        }
      }
      MirrorBrowseRouter.markFailure(key);
    }

    return null;
  }

  Future<Response> _postWithErrorHandler<T>(
    String url, {
    data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
  }) async {
    final Response? mirrorResponse = await _tryMirrorLoginPost(
      url,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
      onSendProgress: onSendProgress,
      onReceiveProgress: onReceiveProgress,
    );
    if (mirrorResponse != null) {
      return mirrorResponse;
    }

    Response response;
    try {
      response = await _dio.post(
        url,
        data: data,
        queryParameters: queryParameters,
        options: options,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        onReceiveProgress: onReceiveProgress,
      );
    } on DioException catch (e) {
      throw _convertExceptionIfGalleryDeleted(e);
    }

    _emitEHExceptionIfFailed(response);

    return response;
  }

  /// 登录态写入（收藏 addfav / favdel 等）经通用反代转发。
  ///
  /// 收藏等登录态接口只能打原站；Android 手机没有原站代理时直连 exhentai.org 会超时/被墙，
  /// 表现为所有收藏操作全部失败。通用反代（proxy_host=exhentai.org）已验证会把 POST 原样
  /// 转发给原站（带 App 的 EX Cookie 返回原站真实响应），所以镜像浏览开启时优先走通用反代，
  /// 全部失败才回退到原来的原站直连（桌面端 Clash 仍可作为兜底）。
  /// 只对 [MirrorBrowseRouter.isReverseProxyLoginPath] 的路径生效，普通镜像拿不到登录 Cookie。
  Future<Response?> _tryMirrorLoginPost(
    String url, {
    data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
  }) async {
    if (mirrorDownloadSetting.enableMirrorBrowse.isFalse) {
      return null;
    }
    final Uri? originUri = Uri.tryParse(url);
    if (originUri == null || !MirrorBrowseRouter.isReverseProxyLoginPath(originUri)) {
      return null;
    }
    final List<MirrorSiteConfig> sites = mirrorDownloadSetting.enabledMirrors
        .where((MirrorSiteConfig site) => MirrorSiteConfig.isKnownReverseProxyBaseUrl(site.baseUrl))
        .toList();
    if (sites.isEmpty) {
      return null;
    }
    final Map<String, String> mergedQuery = <String, String>{
      ...originUri.queryParameters,
      if (queryParameters != null)
        for (final MapEntry<String, dynamic> entry in queryParameters.entries) entry.key: '${entry.value}',
    };
    final Uri effectiveOriginUri = mergedQuery.isEmpty ? originUri : originUri.replace(queryParameters: mergedQuery);
    final String cookieHeader = CookieUtil.parse2String(_cookieManager.cookies);

    for (final MirrorSiteConfig site in sites) {
      if (MirrorBrowseRouter.isMirrorCoolingDown(site.baseUrl)) {
        continue;
      }
      final String targetUrl = MirrorBrowseRouter.buildMirrorUrl(effectiveOriginUri, site.baseUrl);
      final Dio client = _mirrorPageClientFor(site);
      try {
        final Response response = await client.post<String>(
          targetUrl,
          data: data,
          cancelToken: cancelToken,
          onSendProgress: onSendProgress,
          onReceiveProgress: onReceiveProgress,
          options: Options(
            contentType: options?.contentType,
            responseType: ResponseType.plain,
            followRedirects: false,
            validateStatus: (_) => true,
            receiveTimeout: const Duration(seconds: 20),
            headers: <String, dynamic>{
              ...MirrorDownloadService.buildHtmlHeaders(),
              HttpHeaders.acceptHeader: 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
              if (cookieHeader.isNotEmpty) HttpHeaders.cookieHeader: cookieHeader,
            },
          ),
        );
        final String body = response.data ?? '';
        if (response.statusCode == 200 && MirrorBrowseRouter.looksLikeValidLoginPostResponse(body)) {
          MirrorBrowseRouter.clearMirrorFailure(site.baseUrl);
          log.info('mirrorLogin post hit ${site.name} ${originUri.path}');
          return response;
        }
        log.info(
          'mirrorLogin post invalid ${site.name} ${originUri.path} status=${response.statusCode} len=${body.length}',
        );
      } catch (e) {
        log.info('mirrorLogin post error ${site.name} ${originUri.path}: $e');
      }
    }
    return null;
  }

  Exception _convertExceptionIfGalleryDeleted(DioException e) {
    if (e.response?.statusCode == 404 && networkSetting.allHostAndIPs.contains(e.requestOptions.uri.host)) {
      String? errMessage = EHSpiderParser.a404Page2GalleryDeletedHint(e.response!.headers, e.response!.data);
      if (!isEmptyOrNull(errMessage)) {
        return EHSiteException(
          type: EHSiteExceptionType.galleryDeleted,
          message: errMessage!,
          shouldPauseAllDownloadTasks: false,
        );
      }
    }
    if (e.response?.statusCode == 403 && networkSetting.allHostAndIPs.contains(e.requestOptions.uri.host)) {
      return EHSiteException(
        type: EHSiteExceptionType.cloudflare,
        message: 'cloudflare403'.tr,
        shouldPauseAllDownloadTasks: false,
      );
    }

    return e;
  }

  /// 请求发出时的出口节点名 / 本地端口 / 真实出口 IP，存在 `RequestOptions.extra` 里。
  static const String ehExitNodeExtraKey = 'ehExitNode';
  static const String ehExitPortExtraKey = 'ehExitPort';
  static const String ehExitIpExtraKey = 'ehExitIp';

  /// 把「这条响应撞了站点限流」报告给多端口调度器，并严格按发出时的来源归因。
  void _reportLimitFromRequest(RequestOptions options, Duration cooldown) {
    final String? node = options.extra[ehExitNodeExtraKey]?.toString();
    final int? port = options.extra[ehExitPortExtraKey] as int?;
    final String? exitIp = options.extra[ehExitIpExtraKey]?.toString();
    if (node == null && port == null && exitIp == null && clashBridgeService.configured) {
      log.info(
        'ProxyPool: ignore untagged pre-setup limit response for '
        '${options.uri.path} because active exit "${clashBridgeService.currentNode}" is already configured',
      );
      return;
    }
    clashBridgeService.reportBanFromOrigin(
      nodeName: node,
      port: port,
      exitIp: exitIp,
      cooldown: cooldown,
    );
  }

  /// Fire-and-forget: switch dedicated Clash group node on IP/image/archive limits.
  ///
  /// Delegates to [ClashBridgeService.autoSwitchOnIpLimit] so cooldown is shared
  /// with archive download and other callers. Does not touch system proxy.
  void autoSwitchProxyNode({Duration? cooldown}) {
    clashBridgeService.autoSwitchOnIpLimit(cooldown: cooldown ?? defaultLimitCooldown);
  }

  /// Cooldown to hand to the bridge for a limit response, taken from the page
  /// body when the site states it, otherwise [defaultLimitCooldown].
  Duration _cooldownFromResponse(Response response) {
    final data = response.data;
    if (data is String) {
      return parseEhLimitCooldown(data) ?? defaultLimitCooldown;
    }
    return defaultLimitCooldown;
  }

  /// Same as [_cooldownFromResponse] for the error branch (429/509 bodies).
  Duration _cooldownFromError(DioException e) {
    final data = e.response?.data;
    if (data is String) {
      return parseEhLimitCooldown(data) ?? defaultLimitCooldown;
    }
    return defaultLimitCooldown;
  }

  /// A request that never reached the site: [DioExceptionType.connectionTimeout],
  /// [sendTimeout], [receiveTimeout], [connectionError], or [unknown] with no
  /// response. That means the proxy link is broken, so ask the bridge to repair
  /// the link instead of rotating to another node (which cannot help).
  ///
  /// EH/EX hosts only, and throttled by [_networkFailureNotifyInterval].
  void _reportNetworkFailureIfLinkDown(DioException e) {
    final bool isHardConnError = e.type == DioExceptionType.connectionError;
    final bool isTransientTimeout;
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        isTransientTimeout = true;
        break;
      case DioExceptionType.unknown:
        isTransientTimeout = e.response == null;
        break;
      default:
        isTransientTimeout = false;
        break;
    }
    if (!isHardConnError && !isTransientTimeout) {
      return;
    }

    final Uri uri = e.requestOptions.uri;
    if (!networkSetting.allHostAndIPs.contains(uri.host)) {
      return;
    }

    final DateTime now = DateTime.now();
    if (!isHardConnError) {
      final DateTime? first = _firstTimeoutInWindowAt;
      if (first == null || now.difference(first) > _transientTimeoutWindow) {
        _firstTimeoutInWindowAt = now;
        _consecutiveTimeoutCount = 1;
      } else {
        _consecutiveTimeoutCount++;
      }
      if (_consecutiveTimeoutCount < _transientTimeoutThreshold) {
        return;
      }
    }

    final DateTime? last = _lastNetworkFailureNotifyTime;
    if (last != null && now.difference(last) < _networkFailureNotifyInterval) {
      return;
    }
    _lastNetworkFailureNotifyTime = now;
    _consecutiveTimeoutCount = 0;
    _firstTimeoutInWindowAt = null;

    /// 镜像模式下请求根本不走原站 IP 池，这里弹「N 节点 / 独立出口 IP 均不可用」
    /// 纯属误导：用户看到的是镜像临时失败，却被告知一堆机场节点不可用。
    /// 镜像链路只报镜像自己的错误，不再触发节点池诊断。
    if (mirrorDownloadSetting.enableMirrorBrowse.isTrue &&
        mirrorDownloadSetting.fallbackToOriginOnFailure.isFalse) {
      return;
    }
    clashBridgeService.handleNetworkFailure();
  }

  void _emitEHExceptionIfFailed(Response response) {
    if (!networkSetting.allHostAndIPs.contains(response.requestOptions.uri.host)) {
      return;
    }

    final String? exitNode = response.requestOptions.extra[ehExitNodeExtraKey]?.toString();
    final int? exitPort = response.requestOptions.extra[ehExitPortExtraKey] as int?;
    final String? exitIp = response.requestOptions.extra[ehExitIpExtraKey]?.toString();

    if (response.data is String) {
      String data = response.data.toString();

      if (data.isEmpty) {
        throw EHSiteException(
          type: EHSiteExceptionType.blankBody,
          message: 'sadPanda'.tr,
          referLink: 'sadPandaReferLink'.tr,
          exitNode: exitNode,
          exitPort: exitPort,
          exitIp: exitIp,
        );
      }

      if (data.startsWith('Your IP address')) {
        throw EHSiteException(
          type: EHSiteExceptionType.banned,
          message: response.data,
          exitNode: exitNode,
          exitPort: exitPort,
          exitIp: exitIp,
        );
      }
      if (data.startsWith('This IP address')) {
        throw EHSiteException(
          type: EHSiteExceptionType.banned,
          message: response.data,
          exitNode: exitNode,
          exitPort: exitPort,
          exitIp: exitIp,
        );
      }

      if (data.startsWith('You have exceeded your image')) {
        throw EHSiteException(
          type: EHSiteExceptionType.exceedLimit,
          message: 'exceedImageLimits'.tr,
          exitNode: exitNode,
          exitPort: exitPort,
          exitIp: exitIp,
        );
      }

      if (data.contains('Page load has been aborted due to a fatal error')) {
        throw EHSiteException(
          type: EHSiteExceptionType.ehServerError,
          message: 'ehServerError'.tr,
          shouldPauseAllDownloadTasks: false,
          exitNode: exitNode,
          exitPort: exitPort,
          exitIp: exitIp,
        );
      }
    }
  }
}
