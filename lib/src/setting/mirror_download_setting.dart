import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';

import '../service/jh_service.dart';

enum MirrorProbeStatus {
  untested,
  probing,
  available,
  challenge,
  invalid,
  error,
}

class MirrorSiteConfig {
  const MirrorSiteConfig({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.enabled,
    this.useProxy = false,
    this.lastStatus = MirrorProbeStatus.untested,
    this.lastLatencyMs,
    this.lastDetail,
    this.lastCheckedAt,
  });

  final String id;
  final String name;
  final String baseUrl;
  final bool enabled;
  final bool useProxy;
  final MirrorProbeStatus lastStatus;
  final int? lastLatencyMs;
  final String? lastDetail;
  final DateTime? lastCheckedAt;

  static String normalizeBaseUrl(String raw) {
    String trimmed = raw.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  /// 通用反代入口（基址查询串带 `proxy_host`），如 `proxy.4545810.xyz`、
  /// `proxy.moonchan.xyz`：同一入口可代理 `e-hentai.org` 与 `exhentai.org`，
  /// 真正访问哪个站由 `proxy_host` 决定，不能把 `proxy_host` 写死在基址里。
  static bool isReverseProxyBaseUrl(String baseUrl) {
    final Uri? uri = Uri.tryParse(normalizeBaseUrl(baseUrl));
    return uri != null && uri.queryParameters.containsKey('proxy_host');
  }

  /// 允许附带 EX Cookie 的通用反代域名白名单：只在月岛两个反代入口上转发
  /// Cookie，避免用户自行填入的任意带 `proxy_host` 的域名拿到登录态。
  static const Set<String> knownReverseProxyHosts = <String>{
    'proxy.4545810.xyz',
    'proxy.moonchan.xyz',
  };

  static bool isKnownReverseProxyBaseUrl(String baseUrl) {
    final Uri? uri = Uri.tryParse(normalizeBaseUrl(baseUrl));
    return uri != null &&
        uri.queryParameters.containsKey('proxy_host') &&
        knownReverseProxyHosts.contains(uri.host.toLowerCase());
  }

  /// 镜像站自带的通用图片代理地址（由站点 service worker 的 proxyBaseUrl 公告）。
  /// 目前只有 proxy.moonchan.xyz 稳定可用，其它镜像域下的 proxy 子域多数在 TLS 阶段被断，
  /// 所以图片下载统一走 MirrorDownloadService.imageProxyBaseUrl，这里不再按域名推导。
  String? get imageProxyBaseUrl {
    return null;
  }

  MirrorSiteConfig copyWith({
    String? id,
    String? name,
    String? baseUrl,
    bool? enabled,
    bool? useProxy,
    MirrorProbeStatus? lastStatus,
    int? lastLatencyMs,
    bool clearLatency = false,
    String? lastDetail,
    bool clearDetail = false,
    DateTime? lastCheckedAt,
    bool clearCheckedAt = false,
  }) {
    return MirrorSiteConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      baseUrl: normalizeBaseUrl(baseUrl ?? this.baseUrl),
      enabled: enabled ?? this.enabled,
      useProxy: useProxy ?? this.useProxy,
      lastStatus: lastStatus ?? this.lastStatus,
      lastLatencyMs:
          clearLatency ? null : (lastLatencyMs ?? this.lastLatencyMs),
      lastDetail: clearDetail ? null : (lastDetail ?? this.lastDetail),
      lastCheckedAt:
          clearCheckedAt ? null : (lastCheckedAt ?? this.lastCheckedAt),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'baseUrl': normalizeBaseUrl(baseUrl),
        'enabled': enabled,
        'useProxy': useProxy,
        'lastStatus': lastStatus.name,
        if (lastLatencyMs != null) 'lastLatencyMs': lastLatencyMs,
        if (lastDetail != null) 'lastDetail': lastDetail,
        if (lastCheckedAt != null)
          'lastCheckedAt': lastCheckedAt!.toIso8601String(),
      };

  static MirrorSiteConfig fromJson(Map<String, dynamic> json) {
    final String statusName = (json['lastStatus'] ?? 'untested').toString();
    MirrorProbeStatus parsedStatus = MirrorProbeStatus.untested;
    for (final MirrorProbeStatus candidate in MirrorProbeStatus.values) {
      if (candidate.name == statusName) {
        parsedStatus = candidate;
        break;
      }
    }
    if (parsedStatus == MirrorProbeStatus.probing) {
      parsedStatus = MirrorProbeStatus.untested;
    }

    final String? checkedRaw = json['lastCheckedAt']?.toString();
    return MirrorSiteConfig(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      baseUrl: normalizeBaseUrl((json['baseUrl'] ?? '').toString()),
      enabled: json['enabled'] == true,
      useProxy: json['useProxy'] == true,
      lastStatus: parsedStatus,
      lastLatencyMs: json['lastLatencyMs'] as int?,
      lastDetail: json['lastDetail']?.toString(),
      lastCheckedAt: checkedRaw != null ? DateTime.tryParse(checkedRaw) : null,
    );
  }
}

MirrorDownloadSetting mirrorDownloadSetting = MirrorDownloadSetting();

/// 各镜像自己的图片代理域（由其站点 `sw.js` 的 `IMAGE_PROXY_CONFIG.proxyBaseUrl` 公告）。
/// 下载与浏览两条链路共用这张表：谁的页面，就用谁的图。
/// 2026-12-14 实测：`proxy.moonchan.xyz`、`proxy.4545810.xyz` 可正常代理 ExHentai 图；
/// `proxy.fangliding.eu.org` TLS 阶段即被断、`proxy.nmbyd2.top` 返回 403，未列入。
const Map<String, String> knownMirrorImageProxyBases = <String, String>{
  'ex.moonchan.xyz': 'https://proxy.moonchan.xyz',
  'ex.4545810.xyz': 'https://proxy.4545810.xyz',
  'proxy.4545810.xyz': 'https://proxy.4545810.xyz',
  'proxy.moonchan.xyz': 'https://proxy.moonchan.xyz',
};

/// 明确连不上的镜像 host。这些域名写进配置也不去连：
/// 连一次必然失败，且会把「所有镜像站均不可用」弹给用户。
///
/// 2026-12-15 复查：镜像站公告 810114.xyz 被举报、启用了新域名 `ex.4545810.xyz`，
/// 同时 `ex.4545810.xyz` 与 `proxy.4545810.xyz` 实测都已恢复 200（此前记录的是 TLS 直断），
/// 因此从死域名单移除。名单本身保留，供以后域名再次失效时登记。
const Set<String> deadMirrorHosts = <String>{};

/// 各图片代理域**明确不放行**的目标站/图床域。
///
/// 反代是对外网关，能不能代理某个目标域由它自己白名单决定，不看它是否「在线」：
/// 2026-12-25 实测 `proxy.moonchan.xyz` 对 `zoycbewnml.hath.network/.../4199496-0.webp`
/// 返回 `403 Proxy Error: target host "zoycbewnml.hath.network" is not allowed`
/// （补 UA/Referer 也是 403），同一地址 `proxy.4545810.xyz` 返回 200。
/// EX 画廊的 small 缩略图恰好全部落在 `*.hath.network`，所以「谁都能代理」的假设
/// 会让详情页缩略图整片 403 裂图。
const Map<String, Set<String>> deniedImageProxyTargets = <String, Set<String>>{
  'proxy.moonchan.xyz': <String>{'hath.network'},
};

/// 判断某个图片代理域是否允许代理 `targetHost`（按域名后缀匹配，含子域）。
bool imageProxyAllowsTargetHost(String proxyBase, String targetHost) {
  final String? proxyHost = Uri.tryParse(proxyBase)?.host.toLowerCase();
  final String target = targetHost.toLowerCase();
  if (proxyHost == null || proxyHost.isEmpty || target.isEmpty) {
    return true;
  }
  final Set<String>? denied = deniedImageProxyTargets[proxyHost];
  if (denied == null) {
    return true;
  }
  return !denied.any(
    (String suffix) => target == suffix || target.endsWith('.$suffix'),
  );
}

/// 按镜像 baseUrl 取其自己的图片代理域；没有可用代理域时返回 null。
String? imageProxyBaseForMirrorBaseUrl(String mirrorBaseUrl) {
  final String? host =
      Uri.tryParse(MirrorSiteConfig.normalizeBaseUrl(mirrorBaseUrl))?.host;
  if (host == null || host.isEmpty) {
    return null;
  }
  return knownMirrorImageProxyBases[host.toLowerCase()];
}

class MirrorDownloadSetting
    with JHLifeCircleBeanWithConfigStorage
    implements JHLifeCircleBean {
  static const int currentSchemaVersion = 5;

  /// `proxy.4545810.xyz` 是月岛提供的通用反代：把目标站点放在 `proxy_host` 查询串里。
  /// 镜像主站 ex.moonchan.xyz / ex.4545810.xyz 源站不可达时，直接走该反代访问
  /// e-hentai.org / exhentai.org（EX 页面需随请求附带 App 已有的 EX Cookie）。
  static const String proxy4545810BaseUrl =
      'https://proxy.4545810.xyz/?proxy_host=e-hentai.org&proxy_scheme=https';

  /// 月岛第二个通用反代入口（`proxy.moonchan.xyz`）。两个反代各自独立域名，
  /// 都按真实画廊网页能否打开判断可用性，不能只依赖一个入口。
  static const String proxyMoonchanBaseUrl =
      'https://proxy.moonchan.xyz/?proxy_host=e-hentai.org&proxy_scheme=https';

  static List<MirrorSiteConfig> defaultMirrors() => const <MirrorSiteConfig>[
        MirrorSiteConfig(
          id: 'proxy4545810',
          name: '4545810 反代',
          baseUrl: proxy4545810BaseUrl,
          enabled: true,
          useProxy: false,
        ),
        MirrorSiteConfig(
          id: 'proxyMoonchan',
          name: '月岛反代',
          baseUrl: proxyMoonchanBaseUrl,
          enabled: true,
          useProxy: false,
        ),

        /// 镜像一律直连：不经过本机 Clash 的任何代理端口，也不占用 E 站出口 IP。
        MirrorSiteConfig(
          id: 'moonchan',
          name: '月岛镜像 (ex.moonchan.xyz)',
          baseUrl: 'https://ex.moonchan.xyz',
          enabled: true,
          useProxy: false,
        ),

        /// 2026-12-15 镜像站公告：810114.xyz 被举报，新域名为 ex.4545810.xyz；
        /// 当日实测页面与图代理均 200，恢复默认启用，作为月岛的第二出口。
        MirrorSiteConfig(
          id: 'moonchan_4545',
          name: '月岛镜像2 (ex.4545810.xyz)',
          baseUrl: 'https://ex.4545810.xyz',
          enabled: true,
          useProxy: false,
        ),
        MirrorSiteConfig(
          id: 'fangliding',
          name: 'Fangliding 镜像 (ex.fangliding.eu.org)',
          baseUrl: 'https://ex.fangliding.eu.org',
          enabled: false,
          useProxy: false,
        ),
        MirrorSiteConfig(
          id: 'nmbyd2',
          name: 'Nmbyd2 镜像 (ex.nmbyd2.top)',
          baseUrl: 'https://ex.nmbyd2.top',
          enabled: false,
          useProxy: false,
        ),
      ];

  /// 迁移只改内存，等 bean ready 后落盘，避免在 applyBeanConfig 里直接写库。
  bool _pendingSchemaPersist = false;

  RxBool enableMirrorDownload = true.obs;

  /// 浏览链路（首页/搜索/标签/详情/缩略图/图页/排行榜）是否优先由镜像接管。
  /// 登录态页面（收藏、关注、我的标签、设置、上传、H@H 配额）始终走原站，不向镜像泄漏 Cookie。
  RxBool enableMirrorBrowse = true.obs;
  RxBool fallbackToOriginOnFailure = false.obs;
  RxList<MirrorSiteConfig> mirrors = defaultMirrors().obs;

  List<MirrorSiteConfig> get enabledMirrors => mirrors
      .where((MirrorSiteConfig m) => m.enabled && m.baseUrl.isNotEmpty)
      .toList();

  /// 纯镜像直连模式：浏览与下载都只走已启用镜像、不允许回退原站，且所有启用镜像
  /// 都不走代理。满足时首屏与下载完全不需要 ClashBridge 代理池：启动时不拉起
  /// MihomoPool、不探测 13 个节点、也不改写网络代理设置。
  bool get isDirectMirrorOnlyMode =>
      enableMirrorBrowse.isTrue &&
      enableMirrorDownload.isTrue &&
      fallbackToOriginOnFailure.isFalse &&
      enabledMirrors.isNotEmpty &&
      enabledMirrors.every((MirrorSiteConfig m) => !m.useProxy);

  @override
  ConfigEnum get configEnum => ConfigEnum.mirrorDownloadSetting;

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {
    if (_pendingSchemaPersist) {
      _pendingSchemaPersist = false;
      saveBeanConfig();
    }
  }

  @override
  void applyBeanConfig(String configString) {
    final Map<String, dynamic> map =
        jsonDecode(configString) as Map<String, dynamic>;
    final int schemaVersion = map['schemaVersion'] as int? ?? 1;
    enableMirrorDownload.value =
        map['enableMirrorDownload'] as bool? ?? enableMirrorDownload.value;
    enableMirrorBrowse.value =
        map['enableMirrorBrowse'] as bool? ?? enableMirrorBrowse.value;
    fallbackToOriginOnFailure.value =
        map['fallbackToOriginOnFailure'] as bool? ??
            fallbackToOriginOnFailure.value;

    final dynamic rawList = map['mirrors'];
    if (rawList is List) {
      final List<MirrorSiteConfig> loaded = rawList
          .whereType<Map>()
          .map((Map item) =>
              MirrorSiteConfig.fromJson(Map<String, dynamic>.from(item)))
          .where(
              (MirrorSiteConfig m) => m.id.isNotEmpty && m.baseUrl.isNotEmpty)
          .toList();
      if (loaded.isNotEmpty) {
        /// 死域守卫：名单里的域名连一次必然失败，最后弹出「所有镜像均不可用」，
        /// 所以加载时按域名强制关掉，不看旧配置里的 enabled；用户自己加的其它镜像不动。
        /// 当前名单为空（ex.4545810.xyz 已被公告为新域名且实测恢复），机制保留给以后的失效域名用。
        mirrors.value = loaded.map((MirrorSiteConfig m) {
          final String? host =
              Uri.tryParse(MirrorSiteConfig.normalizeBaseUrl(m.baseUrl))?.host;
          if (host != null &&
              deadMirrorHosts.contains(host.toLowerCase()) &&
              m.enabled) {
            return m.copyWith(enabled: false);
          }
          return m;
        }).toList();
      }
    }

    /// Schema v1 默认打开了 fallbackToOriginOnFailure，会把超时流量漏给 exhentai.org
    /// 导致 EX IP 封禁，升级到 v2 时必须关掉；v2 之后用户手动打开则属于用户选择，
    /// 不能再被版本升级覆盖（判断写死 2，不跟 currentSchemaVersion 一起漂）。
    if (schemaVersion < 2) {
      fallbackToOriginOnFailure.value = false;
    }

    /// Schema v3：镜像站 2026-12-15 公告 810114.xyz 被举报、新域名 ex.4545810.xyz，
    /// 且该域与 proxy.4545810.xyz 当日实测均恢复 200。旧配置里它被死域规则按「禁用」写入过，
    /// 升级时补回列表并重新启用（仍然直连，不占 Clash 代理与 E 站出口 IP）。
    /// 只处理这一个域名：用户手动关掉的其它镜像一律不动。
    if (schemaVersion < 3) {
      const String revivedBaseUrl = 'https://ex.4545810.xyz';
      const String revivedId = 'moonchan_4545';
      final List<MirrorSiteConfig> migrated =
          List<MirrorSiteConfig>.from(mirrors.value);
      final int index = migrated.indexWhere(
        (MirrorSiteConfig m) =>
            m.baseUrl == revivedBaseUrl || m.id == revivedId,
      );
      if (index < 0) {
        migrated.add(
          defaultMirrors()
              .firstWhere((MirrorSiteConfig m) => m.baseUrl == revivedBaseUrl),
        );
      } else if (!migrated[index].enabled) {
        migrated[index] =
            migrated[index].copyWith(enabled: true, useProxy: false);
      }
      mirrors.value = migrated;
    }

    /// Schema v4：月岛镜像主站源站故障时，新增其通用反代入口访问 e-hentai.org，
    /// 放在列表最前，避免每次请求都先等两个已挂主站的 12 秒超时。
    if (schemaVersion < 4) {
      final List<MirrorSiteConfig> migrated =
          List<MirrorSiteConfig>.from(mirrors.value);
      if (!migrated.any((MirrorSiteConfig m) =>
          m.baseUrl == proxy4545810BaseUrl || m.id == 'proxy4545810')) {
        migrated.insert(
          0,
          defaultMirrors()
              .firstWhere((MirrorSiteConfig m) => m.id == 'proxy4545810'),
        );
        mirrors.value = migrated;
      }
    }

    /// Schema v5：反代入口按目标站动态改写 `proxy_host`，可同时代理 e-hentai.org
    /// 与 exhentai.org；再补入第二个通用反代 `proxy.moonchan.xyz`，并把旧默认名
    /// 「4545810 反代 (e-hentai.org)」更新为不再限定单一目标站的名字。
    if (schemaVersion < 5) {
      final List<MirrorSiteConfig> migrated =
          List<MirrorSiteConfig>.from(mirrors.value);
      final int proxy4545810Index = migrated.indexWhere(
          (MirrorSiteConfig m) => m.id == 'proxy4545810');
      if (proxy4545810Index >= 0) {
        migrated[proxy4545810Index] =
            migrated[proxy4545810Index].copyWith(name: '4545810 反代');
      }
      if (!migrated.any((MirrorSiteConfig m) =>
          m.baseUrl == proxyMoonchanBaseUrl || m.id == 'proxyMoonchan')) {
        final MirrorSiteConfig proxyMoonchan = defaultMirrors()
            .firstWhere((MirrorSiteConfig m) => m.id == 'proxyMoonchan');
        migrated.insert(proxy4545810Index + 1, proxyMoonchan);
        mirrors.value = migrated;
      } else {
        mirrors.value = migrated;
      }
    }

    if (schemaVersion < currentSchemaVersion) {
      _pendingSchemaPersist = true;
    }
  }

  @override
  String toConfigString() => jsonEncode(<String, dynamic>{
        'schemaVersion': currentSchemaVersion,
        'enableMirrorDownload': enableMirrorDownload.value,
        'enableMirrorBrowse': enableMirrorBrowse.value,
        'fallbackToOriginOnFailure': fallbackToOriginOnFailure.value,
        'mirrors': mirrors.map((MirrorSiteConfig m) => m.toJson()).toList(),
      });

  Future<void> saveEnableMirrorDownload(bool value) async {
    enableMirrorDownload.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableMirrorBrowse(bool value) async {
    enableMirrorBrowse.value = value;
    await saveBeanConfig();
  }

  Future<void> saveFallbackToOriginOnFailure(bool value) async {
    fallbackToOriginOnFailure.value = value;
    await saveBeanConfig();
  }

  Future<void> saveMirrors(List<MirrorSiteConfig> value) async {
    mirrors.value = value;
    await saveBeanConfig();
  }

  Future<void> addMirror({
    required String name,
    required String baseUrl,
    bool enabled = true,
    bool useProxy = false,
  }) async {
    final String normalizedUrl = MirrorSiteConfig.normalizeBaseUrl(baseUrl);
    final String cleanName = name.trim().isNotEmpty
        ? name.trim()
        : (Uri.tryParse(normalizedUrl)?.host ?? normalizedUrl);
    final String id = 'mirror_${DateTime.now().microsecondsSinceEpoch}';
    mirrors.add(
      MirrorSiteConfig(
        id: id,
        name: cleanName,
        baseUrl: normalizedUrl,
        enabled: enabled,
        useProxy: useProxy,
      ),
    );
    await saveBeanConfig();
  }

  Future<void> updateMirror(MirrorSiteConfig updated) async {
    final int idx =
        mirrors.indexWhere((MirrorSiteConfig m) => m.id == updated.id);
    if (idx < 0) {
      return;
    }
    mirrors[idx] = updated;
    await saveBeanConfig();
  }

  Future<void> deleteMirror(String id) async {
    mirrors.removeWhere((MirrorSiteConfig m) => m.id == id);
    await saveBeanConfig();
  }

  Future<void> moveMirror(int oldIndex, int newIndex) async {
    if (oldIndex < 0 ||
        oldIndex >= mirrors.length ||
        newIndex < 0 ||
        newIndex >= mirrors.length ||
        oldIndex == newIndex) {
      return;
    }
    final MirrorSiteConfig item = mirrors.removeAt(oldIndex);
    mirrors.insert(newIndex, item);
    await saveBeanConfig();
  }

  Future<void> toggleMirrorEnabled(String id, bool enabled) async {
    final int idx = mirrors.indexWhere((MirrorSiteConfig m) => m.id == id);
    if (idx < 0) {
      return;
    }
    mirrors[idx] = mirrors[idx].copyWith(enabled: enabled);
    await saveBeanConfig();
  }

  Future<void> toggleMirrorUseProxy(String id, bool useProxy) async {
    final int idx = mirrors.indexWhere((MirrorSiteConfig m) => m.id == id);
    if (idx < 0) {
      return;
    }
    mirrors[idx] = mirrors[idx].copyWith(useProxy: useProxy);
    await saveBeanConfig();
  }

  void setMirrorProbing(String id) {
    final int idx = mirrors.indexWhere((MirrorSiteConfig m) => m.id == id);
    if (idx < 0) {
      return;
    }
    mirrors[idx] = mirrors[idx].copyWith(
      lastStatus: MirrorProbeStatus.probing,
      lastDetail: '探测中...',
      clearLatency: true,
    );
  }

  Future<void> updateMirrorProbeResult(
    String id, {
    required MirrorProbeStatus status,
    int? latencyMs,
    String? detail,
    DateTime? checkedAt,
    bool persist = true,
  }) async {
    final int idx = mirrors.indexWhere((MirrorSiteConfig m) => m.id == id);
    if (idx < 0) {
      return;
    }
    mirrors[idx] = mirrors[idx].copyWith(
      lastStatus: status,
      lastLatencyMs: latencyMs,
      clearLatency: latencyMs == null,
      lastDetail: detail,
      lastCheckedAt: checkedAt ?? DateTime.now(),
    );
    if (persist) {
      await saveBeanConfig();
    }
  }
}
