import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/link_repair_circuit.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/mihomo_proxy_pool.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/eh_limit_cooldown_parser.dart'
    show defaultLimitCooldown, maxLimitCooldown, minLimitCooldown;

/// 节点针对目标站点的真实内容可用性状态。
enum SiteUsabilityStatus { usable, banned, sadPanda, error }

/// 单次真实站点可用性探测结果。
class SiteUsabilityResult {
  const SiteUsabilityResult({
    required this.status,
    required this.siteUrl,
    required this.checkedAt,
    this.latencyMs = 0,
    this.banCooldown,
    this.detail,
    this.exitIp,
  });

  final SiteUsabilityStatus status;
  final int latencyMs;
  final Duration? banCooldown;
  final String? detail;
  final String siteUrl;
  final DateTime checkedAt;
  final String? exitIp;
}

/// 单个代理节点（本地端口）对前端公开的真实状态分类。
enum ClashNodeProbeStatus { available, unverified, sadPanda, error, buffering, unknown }

/// 单个代理节点状态快照，供前端诊断与设置页展示。
class ClashNodeState {
  const ClashNodeState({
    required this.name,
    required this.isRealNode,
    this.localPort,
    this.server,
    this.protocol,
    this.exitIp,
    required this.delayMs,
    this.siteStatus,
    this.siteDetail,
    this.recoverUntil,
    required this.recoverRemainingSeconds,
    required this.status,
  });

  final String name;
  final bool isRealNode;
  final int? localPort;
  final String? server;
  final String? protocol;
  final String? exitIp;
  final int delayMs;
  final SiteUsabilityStatus? siteStatus;
  final String? siteDetail;
  final DateTime? recoverUntil;
  final int recoverRemainingSeconds;
  final ClashNodeProbeStatus status;

  String get stateName {
    switch (status) {
      case ClashNodeProbeStatus.available:
        return 'available';
      case ClashNodeProbeStatus.unverified:
        return 'unverified';
      case ClashNodeProbeStatus.sadPanda:
        return 'sad_panda';
      case ClashNodeProbeStatus.buffering:
        return 'buffering';
      case ClashNodeProbeStatus.error:
        return 'error';
      case ClashNodeProbeStatus.unknown:
        return 'unknown';
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'isRealNode': isRealNode,
        if (localPort != null) 'localPort': localPort,
        if (server != null) 'server': server,
        if (protocol != null) 'protocol': protocol,
        if (exitIp != null) 'exitIp': exitIp,
        'delayMs': delayMs,
        if (siteStatus != null) 'siteStatus': siteStatus!.name,
        if (siteDetail != null) 'siteDetail': siteDetail,
        'state': stateName,
        'isBuffering': status == ClashNodeProbeStatus.buffering,
        'isError': status == ClashNodeProbeStatus.error,
        'isSadPanda': status == ClashNodeProbeStatus.sadPanda,
        if (recoverUntil != null) 'recoverUntil': recoverUntil!.toUtc().toIso8601String(),
        'recoverRemainingSeconds': recoverRemainingSeconds,
      };
}

class _ProxyPortRecord {
  _ProxyPortRecord({required this.spec});

  ProxyNodeSpec spec;
  String? exitIp;
  DateTime? exitIpCheckedAt;
  SiteUsabilityResult? usability;
}

class _StatusNotifier extends ChangeNotifier {
  void emit() => notifyListeners();
}

/// 基于独立 Mihomo 多端口代理池的 JHenTai 代理调度服务。
///
/// 核心设计：
/// 1. 只读读取 Clash Verge 订阅并拉起独立 `verge-mihomo.exe` 多端口子进程，零改写用户 Clash 配置；
/// 2. 每个真实节点独占 `127.0.0.1:<localPort>`，并发探测互不串台、不影响正在下载/浏览的连接；
/// 3. 按真实出口 IP 去重与共享封禁冷却，避免同出口 IP 的多个入口节点反复撞限流；
/// 4. 严格按请求发起时的来源端口/IP 归因，防止晚到的并发限流响应连坐误杀刚切换好的新节点；
/// 5. 严禁使用 error / 缓冲 / Sad Panda 节点兜底。
ClashBridgeService clashBridgeService = ClashBridgeService();

class ClashBridgeService with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  ClashBridgeService({
    MihomoPoolController? poolController,
    String? vergeDirPath,
    this.basePort = 28100,
  })  : _poolController = poolController ?? MihomoProxyPoolProcess(),
        _vergeDirPath = vergeDirPath;

  static const String defaultSiteProbeUrl = 'https://e-hentai.org/';
  static const Duration _usabilityCacheTtl = Duration(minutes: 10);
  static const Duration _exitIpCacheTtl = Duration(minutes: 15);
  static const Duration _switchThrottle = Duration(seconds: 3);
  static const Duration _networkFailureThrottle = Duration(seconds: 15);
  static const int _probeConcurrency = 6;

  final int basePort;
  String? _vergeDirPath;
  MihomoPoolController _poolController;

  bool _configured = false;
  String? _lastError;
  String? _profileName;
  String? _currentNode;
  int? _activePort;
  int? _directPort;
  DateTime? _lastSwitchAt;
  DateTime? _lastNetworkFailureAt;

  Completer<void>? _setupCompleter;
  final _StatusNotifier _notifier = _StatusNotifier();

  final List<_ProxyPortRecord> _records = <_ProxyPortRecord>[];
  final Map<String, DateTime> _exitCooldownUntil = <String, DateTime>{};
  final Map<String, DateTime> _exitBannedAt = <String, DateTime>{};
  final Map<String, String> _exitCooldownReason = <String, String>{};

  Future<void> _serialTail = Future<void>.value();
  Future<Map<String, dynamic>>? _inFlightProbeAll;
  Future<void>? _inFlightNetworkRepair;

  final LinkRepairCircuit linkCircuit = LinkRepairCircuit();

  /// 测试/集成覆盖用：绕开 15s 失败节流。
  Duration? networkFailureThrottleOverride;

  /// 由 [ehRequest] 注入：返回当前活跃目标站点首页（EX 或 EH）。
  String Function()? targetSiteUrlProvider;

  /// 由 [ehRequest] 注入：通过指定本地代理端口实测目标站点真实可用性。
  Future<SiteUsabilityResult> Function(int port)? portSiteUsabilityProbe;

  /// 探测指定本地端口的真实公网出口 IP；测试时可覆盖。
  Future<String?> Function(int port)? portExitIpProbe;

  /// 切换活跃本地端口时回调（用于立即重置 Dio `IOHttpClientAdapter` 断开旧 Keep-Alive）。
  void Function(int port)? onActivePortChanged;

  ChangeNotifier get notifier => _notifier;
  Future<void> get setupDone => _setupCompleter?.future ?? Future<void>.value();

  bool get configured => _configured;
  String? get lastError => _lastError;
  String? get currentNode => _currentNode;
  int? get activePort => _activePort;
  int? get directPort => _directPort;
  int? get lastMixedPort => _activePort;
  String? get lastTransport => _configured ? 'mihomo-pool' : null;
  String? get profileName => _profileName;
  int? get poolPid => _poolController.pid;
  DateTime? get lastSwitchAt => _lastSwitchAt;
  String get currentSiteProbeUrl => targetSiteUrlProvider?.call() ?? defaultSiteProbeUrl;

  String? get currentExitIp => _findActiveRecord()?.exitIp;

  int get uniqueExitIpCount {
    final Set<String> keys = _records.map(_exitKeyForRecord).toSet();
    return keys.length;
  }

  /// 当前平台是否支持本机多端口 Mihomo 代理池（只有 Windows 桌面端支持）。
  ///
  /// Android / iOS 没有 Clash Verge 订阅也没有 mihomo 子进程，请求直接走系统网络或
  /// 系统代理；这些平台上 [formatFailureDiagnosis] 必须返回空串，否则任何失败提示后
  /// 都会被拼上「代理池未就绪 / 仅支持 Windows」这类根本不存在的东西。
  /// 单测可通过 [proxyPoolSupportedOverride] 覆盖平台判断。
  static bool? proxyPoolSupportedOverride;

  static bool get isProxyPoolSupported => proxyPoolSupportedOverride ?? Platform.isWindows;

  @override
  ConfigEnum get configEnum => ConfigEnum.clashBridgeSetting;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..add(networkSetting);

  @override
  void applyBeanConfig(String configString) {
    // 多端口池配置由运行时订阅只读生成，这里仅保留配置项占位以兼容旧表存储。
  }

  @override
  String toConfigString() => jsonEncode(<String, dynamic>{
        'mode': 'mihomo-pool',
        'preferredNode': _currentNode,
      });

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}

  Future<void> dispose() async {
    await _poolController.stop();
  }

  void setPoolControllerForTest(
    MihomoPoolController controller, {
    String? vergeDirPath,
  }) {
    _poolController = controller;
    if (vergeDirPath != null) {
      _vergeDirPath = vergeDirPath;
    }
  }

  void resetLinkCircuit() {
    linkCircuit.reset();
  }

  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _serialTail = _serialTail.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  String _exitKeyForRecord(_ProxyPortRecord record) {
    final String? ip = record.exitIp?.trim();
    if (ip != null && ip.isNotEmpty) {
      return 'ip:$ip';
    }
    return 'node:${record.spec.name}';
  }

  _ProxyPortRecord? _findActiveRecord() {
    if (_activePort != null) {
      for (final _ProxyPortRecord r in _records) {
        if (r.spec.localPort == _activePort) {
          return r;
        }
      }
    }
    if (_currentNode != null) {
      for (final _ProxyPortRecord r in _records) {
        if (r.spec.name == _currentNode) {
          return r;
        }
      }
    }
    return null;
  }

  _ProxyPortRecord? _findRecordByOrigin({
    String? nodeName,
    int? port,
    String? exitIp,
  }) {
    if (port != null) {
      for (final _ProxyPortRecord r in _records) {
        if (r.spec.localPort == port) {
          return r;
        }
      }
    }
    if (nodeName != null && nodeName.isNotEmpty) {
      for (final _ProxyPortRecord r in _records) {
        if (r.spec.name == nodeName) {
          return r;
        }
      }
    }
    if (exitIp != null && exitIp.isNotEmpty) {
      for (final _ProxyPortRecord r in _records) {
        if (r.exitIp == exitIp) {
          return r;
        }
      }
    }
    return null;
  }

  void _pruneExpiredCooldowns(DateTime now) {
    final List<String> expired = <String>[];
    for (final MapEntry<String, DateTime> entry in _exitCooldownUntil.entries) {
      if (!entry.value.isAfter(now)) {
        expired.add(entry.key);
      }
    }
    for (final String key in expired) {
      _exitCooldownUntil.remove(key);
      _exitBannedAt.remove(key);
      _exitCooldownReason.remove(key);
    }
  }

  void _migrateNodeCooldownToIp(_ProxyPortRecord record, String ip) {
    final String nodeKey = 'node:${record.spec.name}';
    final String ipKey = 'ip:$ip';
    final DateTime? existingNodeUntil = _exitCooldownUntil.remove(nodeKey);
    final DateTime? existingNodeAt = _exitBannedAt.remove(nodeKey);
    final String? existingReason = _exitCooldownReason.remove(nodeKey);
    if (existingNodeUntil != null) {
      final DateTime? currentIpUntil = _exitCooldownUntil[ipKey];
      if (currentIpUntil == null || existingNodeUntil.isAfter(currentIpUntil)) {
        _exitCooldownUntil[ipKey] = existingNodeUntil;
        if (existingNodeAt != null) {
          _exitBannedAt[ipKey] = existingNodeAt;
        }
        if (existingReason != null) {
          _exitCooldownReason[ipKey] = existingReason;
        }
      }
    }
  }

  DateTime? _cooldownUntilForRecord(_ProxyPortRecord record, DateTime now) {
    _pruneExpiredCooldowns(now);
    final String ip = (record.exitIp ?? '').trim();
    if (ip.isNotEmpty) {
      final DateTime? byIp = _exitCooldownUntil['ip:$ip'];
      if (byIp != null && byIp.isAfter(now)) {
        return byIp;
      }
    }
    final DateTime? byNode = _exitCooldownUntil['node:${record.spec.name}'];
    if (byNode != null && byNode.isAfter(now)) {
      return byNode;
    }
    return null;
  }

  bool _isRecordBuffering(_ProxyPortRecord record, DateTime now) {
    return _cooldownUntilForRecord(record, now) != null;
  }

  void _markExitBanned(
    String exitKey,
    Duration cooldown, {
    String? reason,
  }) {
    final DateTime now = DateTime.now();
    Duration effective = cooldown;
    if (effective < minLimitCooldown) {
      effective = minLimitCooldown;
    } else if (effective > maxLimitCooldown) {
      effective = maxLimitCooldown;
    }
    final DateTime until = now.add(effective);
    final DateTime? prev = _exitCooldownUntil[exitKey];
    // 已有更长真实封禁时不准被较短时间覆盖
    if (prev == null || until.isAfter(prev)) {
      _exitCooldownUntil[exitKey] = until;
    }
    _exitBannedAt[exitKey] = now;
    if (reason != null && reason.isNotEmpty) {
      _exitCooldownReason[exitKey] = reason;
    }
    log.info(
      'ProxyPool: buffered exit="$exitKey" for ${effective.inSeconds}s'
      '${reason != null ? ' ($reason)' : ''}',
    );
  }

  void _mergeNodesIntoRecords(List<ProxyNodeSpec> specs) {
    final Map<String, _ProxyPortRecord> previousByName = <String, _ProxyPortRecord>{
      for (final _ProxyPortRecord r in _records) r.spec.name: r,
    };
    _records.clear();
    for (final ProxyNodeSpec spec in specs) {
      final _ProxyPortRecord? prev = previousByName[spec.name];
      if (prev != null && prev.spec.server == spec.server && prev.spec.port == spec.port) {
        final bool sameLocalPort = prev.spec.localPort == spec.localPort;
        prev.spec = spec;
        if (!sameLocalPort) {
          prev.usability = null;
        }
        _records.add(prev);
      } else {
        _records.add(_ProxyPortRecord(spec: spec));
      }
    }
  }

  Future<bool> _ensurePoolSynced() async {
    if (!isProxyPoolSupported) {
      _configured = false;
      _lastError = null;
      _directPort = null;
      return false;
    }
    final MihomoPoolStartResult startRes = await _poolController.ensureStarted(
      vergeDirPath: _vergeDirPath,
      basePort: basePort,
    );
    if (!startRes.ok || startRes.nodes.isEmpty) {
      _lastError = startRes.error ?? '多端口代理池启动失败';
      _configured = false;
      _directPort = null;
      return false;
    }
    _profileName = startRes.profileName;
    _mergeNodesIntoRecords(startRes.nodes);

    _directPort = startRes.directPort;
    return true;
  }

  Future<void> _fallbackProxyToSystemIfPointingAtLoopback() async {
    _activePort = null;
    _currentNode = null;
    _directPort = null;
    if (networkSetting.proxyType.value == JProxyType.http &&
        networkSetting.proxyAddress.value.startsWith('127.0.0.1:')) {
      try {
        await networkSetting.saveProxy(JProxyType.system, '', null, null);
      } catch (_) {
        networkSetting.proxyType.value = JProxyType.system;
        networkSetting.proxyAddress.value = '';
        networkSetting.proxyUsername.value = null;
        networkSetting.proxyPassword.value = null;
      }
      onActivePortChanged?.call(0);
    }
  }

  /// H@H 图片节点 (*.hath.network) 没有 E 站网页的 IP 频率封禁与配额限制。
  /// 因此所有网络可达（非 error）的代理节点——即使其出口 IP 在 exhentai.org 上处于缓冲冷却——
  /// 都可用于拉取 H@H 图片，并按真实出口 IP 去重排序。
  List<int> getReachableProxyPortsForHath() {
    if (_records.isEmpty) {
      return const <int>[];
    }

    final bool anyProbed = _records.any((_ProxyPortRecord r) => r.exitIp != null || r.usability != null);
    if (!anyProbed) {
      return _records.map((_ProxyPortRecord r) => r.spec.localPort).take(3).toList(growable: false);
    }

    final List<_ProxyPortRecord> eligible = <_ProxyPortRecord>[];
    for (final _ProxyPortRecord r in _records) {
      if (r.usability?.status == SiteUsabilityStatus.error) {
        continue;
      }
      if (r.exitIp != null || r.usability != null) {
        eligible.add(r);
      }
    }
    if (eligible.isEmpty) {
      return const <int>[];
    }

    eligible.sort((_ProxyPortRecord a, _ProxyPortRecord b) {
      final bool aUsable = a.usability?.status == SiteUsabilityStatus.usable;
      final bool bUsable = b.usability?.status == SiteUsabilityStatus.usable;
      if (aUsable != bUsable) {
        return aUsable ? -1 : 1;
      }
      final int da = (a.usability?.latencyMs ?? 0) > 0 ? a.usability!.latencyMs : 999999;
      final int db = (b.usability?.latencyMs ?? 0) > 0 ? b.usability!.latencyMs : 999999;
      return da.compareTo(db);
    });

    final Set<String> seenExitKeys = <String>{};
    final List<int> ports = <int>[];
    for (final _ProxyPortRecord r in eligible) {
      if (seenExitKeys.add(_exitKeyForRecord(r))) {
        ports.add(r.spec.localPort);
      }
    }
    return ports;
  }

  /// 初始化或手工配置多端口代理池：
  /// 只读 Clash Verge 订阅 -> 启动独立 Mihomo 多端口子进程 -> 并发探测真出口 IP 与目标站可用性 -> 绑定最优端口。
  Future<Map<String, dynamic>> setupJhentaiOnly() {
    return _runSerialized(() => _setupJhentaiOnlyLocked());
  }

  Future<Map<String, dynamic>> _setupJhentaiOnlyLocked() async {
    if (!isProxyPoolSupported) {
      _configured = false;
      _lastError = 'windows_only';
      return <String, dynamic>{'ok': false, 'error': _lastError};
    }

    final bool started = await _ensurePoolSynced();
    if (!started) {
      await _fallbackProxyToSystemIfPointingAtLoopback();
      _notifier.emit();
      return <String, dynamic>{
        'ok': false,
        'error': _lastError ?? '代理池未就绪',
      };
    }

    // 执行全节点真实出口 IP 与站点可用性并行探测（无探针注入时仅校验端口就绪）
    await _probeAllLocked();

    final _ProxyPortRecord? best = _pickBestUsableRecord();
    if (best != null) {
      await _activateRecord(best);
      _configured = true;
      _lastError = null;
      linkCircuit.reset();
      _notifier.emit();
      return <String, dynamic>{
        'ok': true,
        'mixedPort': best.spec.localPort,
        'dedicatedGroup': _profileName ?? 'mihomo-pool',
        'dedicatedNow': best.spec.name,
        'transport': 'mihomo-pool',
        'exitIp': best.exitIp,
        'pid': _poolController.pid,
        'nodeCount': _records.length,
        'uniqueExitIpCount': uniqueExitIpCount,
      };
    }

    // 所有节点均不可用（全缓冲/全 error/全 Sad Panda），绝不用 error/缓冲节点兜底。
    // 也不能把第一个本地端口写进网络设置：那个端口背后是刚被判死的节点
    // （实测 127.0.0.1:28115 访问镜像根路径被 302 到 chatto.moonchan.xyz，
    // 30s receiveTimeout），写进去会把原本可用的系统代理顶掉，
    // 首页首屏请求直接失败，界面只剩空白和刷新图标。
    // 若当前代理正指向本地回环（旧代理池端口/坏节点端口），回退到系统代理；
    // 用户手工配置的非回环代理保持不动。
    await _fallbackProxyToSystemIfPointingAtLoopback();
    _configured = false;
    final Map<String, dynamic> diagMap = _buildNodeStatesSnapshot();
    _lastError = '当前无真可用代理出口${_formatDiagnosisFromMap(diagMap)}';
    _notifier.emit();
    return <String, dynamic>{
      'ok': false,
      'mixedPort': null,
      'dedicatedGroup': _profileName ?? 'mihomo-pool',
      'error': _lastError,
      'nodeStates': diagMap,
    };
  }

  Future<String?> autoSetupOnStartup() async {
    _setupCompleter = Completer<void>();
    if (!isProxyPoolSupported) {
      _setupCompleter!.complete();
      return null;
    }
    try {
      final Map<String, dynamic> result = await setupJhentaiOnly();
      if (result['ok'] == true) {
        return 'auto_configured: pool_port=${result['mixedPort']} '
            'node=${result['dedicatedNow']} exitIp=${result['exitIp']} '
            'nodes=${result['nodeCount']} uniqueIps=${result['uniqueExitIpCount']}';
      }
      return 'auto_setup_failed: ${result['error']}';
    } finally {
      if (!(_setupCompleter?.isCompleted ?? true)) {
        _setupCompleter!.complete();
      }
    }
  }

  /// 对某个指定端口（或当前活跃端口）记录站点内容可用性结果。
  void recordNodeUsability(
    SiteUsabilityResult result, {
    String? nodeName,
    int? port,
  }) {
    final _ProxyPortRecord? record = _findRecordByOrigin(
      nodeName: nodeName,
      port: port,
      exitIp: result.exitIp,
    ) ??
        _findActiveRecord();
    if (record == null) {
      return;
    }

    record.usability = result;
    if (result.exitIp != null && result.exitIp!.isNotEmpty) {
      record.exitIp = result.exitIp;
      record.exitIpCheckedAt = result.checkedAt;
      _migrateNodeCooldownToIp(record, result.exitIp!);
    }

    final String key = _exitKeyForRecord(record);
    if (result.status == SiteUsabilityStatus.banned) {
      _markExitBanned(
        key,
        result.banCooldown ?? defaultLimitCooldown,
        reason: result.detail ?? 'banned',
      );
    } else if (result.status == SiteUsabilityStatus.usable) {
      final DateTime? bannedAt = _exitBannedAt[key];
      if (bannedAt == null || result.checkedAt.isAfter(bannedAt)) {
        _exitCooldownUntil.remove(key);
        _exitBannedAt.remove(key);
        _exitCooldownReason.remove(key);
      }
    }
    _notifier.emit();
  }

  /// 记录来自特定出口节点/端口的站点封禁；仅当它就是当前活跃出口时才触发切换，彻底消除连坐误杀。
  Future<void> reportBanFromNode(
    String? nodeName, {
    required Duration cooldown,
  }) {
    return reportBanFromOrigin(nodeName: nodeName, cooldown: cooldown);
  }

  Future<void> reportBanFromOrigin({
    String? nodeName,
    int? port,
    String? exitIp,
    required Duration cooldown,
  }) {
    return _runSerialized(() async {
      if (!isProxyPoolSupported) {
        return;
      }
      final _ProxyPortRecord? origin = _findRecordByOrigin(
        nodeName: nodeName,
        port: port,
        exitIp: exitIp,
      );
      if (origin == null) {
        return;
      }

      final String originKey = _exitKeyForRecord(origin);
      origin.usability = SiteUsabilityResult(
        status: SiteUsabilityStatus.banned,
        banCooldown: cooldown,
        siteUrl: currentSiteProbeUrl,
        checkedAt: DateTime.now(),
        detail: 'IP banned (${cooldown.inSeconds}s)',
        exitIp: origin.exitIp,
      );
      _markExitBanned(originKey, cooldown, reason: 'IP banned');

      final _ProxyPortRecord? active = _findActiveRecord();
      if (active == null || _exitKeyForRecord(active) != originKey) {
        log.info(
          'ProxyPool: late ban from "$originKey" (${cooldown.inSeconds}s) '
          'ignored for active switch (active="${active?.spec.name ?? 'none'}")',
        );
        _notifier.emit();
        return;
      }

      final bool switched = await _switchAwayFromLocked(originKey);
      if (!switched) {
        _configured = false;
      }
      _notifier.emit();
    });
  }

  /// 节流型自动换 IP 入口（主要用于底层非精确归因调用方的限流恢复）。
  Future<bool> autoSwitchOnIpLimit({Duration? cooldown}) async {
    final DateTime? last = _lastSwitchAt;
    if (last != null && DateTime.now().difference(last) < _switchThrottle) {
      return false;
    }
    return forceSwitchNode(cooldown: cooldown ?? defaultLimitCooldown);
  }

  /// 强制切换离开被封或不可用节点；绝不进入缓冲/error/Sad Panda 节点。
  Future<bool> forceSwitchNode({
    Duration? cooldown,
    String? originNode,
    int? originPort,
    String? originExitIp,
    bool punishActiveWhenOriginUnknown = true,
  }) {
    return _runSerialized(() async {
      if (!isProxyPoolSupported) {
        return false;
      }
      if (_records.isEmpty && !await _ensurePoolSynced()) {
        return false;
      }

      final _ProxyPortRecord? active = _findActiveRecord();
      final bool hasExplicitOrigin =
          originNode != null || originPort != null || originExitIp != null;
      if (!hasExplicitOrigin && !punishActiveWhenOriginUnknown) {
        if (active != null &&
            !_isRecordBuffering(active, DateTime.now()) &&
            (active.usability == null ||
                active.usability!.status == SiteUsabilityStatus.usable)) {
          log.info(
            'ProxyPool: ignore untagged pre-setup ban response because active exit '
            '"${active.spec.name}" (:${active.spec.localPort}) is healthy',
          );
          _notifier.emit();
          return true;
        }
        return _switchAwayFromLocked(null);
      }

      final _ProxyPortRecord? origin = _findRecordByOrigin(
        nodeName: originNode,
        port: originPort,
        exitIp: originExitIp,
      ) ??
          active;

      if (origin != null) {
        final String originKey = _exitKeyForRecord(origin);
        final Duration effectiveCooldown = cooldown ?? defaultLimitCooldown;
        origin.usability = SiteUsabilityResult(
          status: SiteUsabilityStatus.banned,
          banCooldown: effectiveCooldown,
          siteUrl: currentSiteProbeUrl,
          checkedAt: DateTime.now(),
          detail: 'banned (${effectiveCooldown.inSeconds}s)',
          exitIp: origin.exitIp,
        );
        _markExitBanned(originKey, effectiveCooldown, reason: 'site ban');

        // 如果这个 ban 响应其实来自已经切走的旧出口，那么当前活跃出口本身就是健康的，无需再次切换！
        if (active != null && _exitKeyForRecord(active) != originKey) {
          log.info(
            'ProxyPool: ban from old exit "$originKey" buffered without interrupting '
            'current healthy exit "${active.spec.name}"',
          );
          _notifier.emit();
          return true;
        }
      }

      final String? excludedKey = active != null ? _exitKeyForRecord(active) : null;
      return _switchAwayFromLocked(excludedKey);
    });
  }

  /// 手动切换到下一个可用节点，或供设置页直接点击指定节点。
  Future<Map<String, dynamic>> switchToNextNode() async {
    final bool ok = await forceSwitchNode(cooldown: const Duration(minutes: 2));
    return <String, dynamic>{
      'ok': ok,
      'current': _currentNode,
      'activePort': _activePort,
      'exitIp': currentExitIp,
      if (!ok) 'error': _lastError ?? await formatFailureDiagnosis(),
    };
  }

  Future<bool> selectNodeByName(String nodeName) {
    return _runSerialized(() async {
      final _ProxyPortRecord? target = _findRecordByOrigin(nodeName: nodeName);
      if (target == null) {
        return false;
      }
      final DateTime now = DateTime.now();
      if (_isRecordBuffering(target, now)) {
        return false;
      }
      if (target.usability?.status == SiteUsabilityStatus.error ||
          target.usability?.status == SiteUsabilityStatus.sadPanda) {
        return false;
      }
      await _activateRecord(target);
      _configured = true;
      _lastError = null;
      _notifier.emit();
      return true;
    });
  }

  /// 并行探测所有本地端口的真实出口 IP 与目标站点真可用性，全程零干扰当前活跃端口。
  Future<Map<String, dynamic>> probeAllNodesUsability() {
    final Future<Map<String, dynamic>>? inflight = _inFlightProbeAll;
    if (inflight != null) {
      return inflight;
    }
    final Future<Map<String, dynamic>> task = () async {
      try {
        if (_records.isEmpty) {
          await _ensurePoolSynced();
        }
        await _probeAllLocked();
        _notifier.emit();
        return _buildNodeStatesSnapshot();
      } finally {
        _inFlightProbeAll = null;
      }
    }();
    _inFlightProbeAll = task;
    return task;
  }

  Future<Map<String, dynamic>> buildNodeStates({bool refreshDelays = false}) async {
    if (_records.isEmpty) {
      await _ensurePoolSynced();
    }
    if (refreshDelays && _records.isNotEmpty) {
      await _probeAllLocked();
    }
    return _buildNodeStatesSnapshot();
  }

  /// 断网 / 连接失败自愈入口：带熔断器防无限循环，必要时重启死亡代理池并切往可用端口。
  Future<void> handleNetworkFailure() {
    final Future<void>? inflight = _inFlightNetworkRepair;
    if (inflight != null) {
      return inflight;
    }
    final Future<void> task = () async {
      try {
        if (!isProxyPoolSupported) {
          return;
        }
        final DateTime now = DateTime.now();
        final Duration throttle = networkFailureThrottleOverride ?? _networkFailureThrottle;
        if (_lastNetworkFailureAt != null && now.difference(_lastNetworkFailureAt!) < throttle) {
          return;
        }
        _lastNetworkFailureAt = now;

        // 先无副作用查看熔断退避窗口；退避期内静默返回，绝不刷新 retryAt 或递增计数
        if (linkCircuit.isInBackoffWindow(now)) {
          return;
        }
        if (!linkCircuit.shouldRotateNodes(now)) {
          return;
        }

        await _runSerialized(() async {
          try {
            final bool alive = await _poolController.isAlive();
            if (!alive || _records.isEmpty) {
              final bool synced = await _ensurePoolSynced();
              if (!synced) {
                _notifier.emit();
                return;
              }
            }

            await _probeAllLocked();
            final _ProxyPortRecord? active = _findActiveRecord();
            if (active != null &&
                active.usability?.status == SiteUsabilityStatus.usable &&
                !_isRecordBuffering(active, DateTime.now())) {
              _configured = true;
              _lastError = null;
              _notifier.emit();
              return;
            }
            final String? excludeKey =
                (active != null && active.usability?.status != SiteUsabilityStatus.usable)
                    ? _exitKeyForRecord(active)
                    : null;
            final _ProxyPortRecord? best = _pickBestUsableRecord(excludeExitKey: excludeKey);
            if (best != null) {
              await _activateRecord(best);
              _configured = true;
              _lastError = null;
            }
            _notifier.emit();
          } finally {
            linkCircuit.markRepairCompleted(DateTime.now());
          }
        });
      } finally {
        _inFlightNetworkRepair = null;
      }
    }();
    _inFlightNetworkRepair = task;
    return task;
  }

  Future<Map<String, dynamic>> status() async {
    return <String, dynamic>{
      'ok': _configured && _currentNode != null,
      'configured': _configured,
      'transport': lastTransport,
      'profileName': _profileName,
      'pid': _poolController.pid,
      'activePort': _activePort,
      'current': _currentNode,
      'exitIp': currentExitIp,
      'nodeCount': _records.length,
      'uniqueExitIpCount': uniqueExitIpCount,
      'lastError': _lastError,
      'linkCircuit': linkCircuit.toJson(DateTime.now()),
      'nodeStates': _buildNodeStatesSnapshot(),
    };
  }

  Duration? earliestCooldownRemaining() {
    final DateTime now = DateTime.now();
    _pruneExpiredCooldowns(now);
    DateTime? earliest;
    for (final _ProxyPortRecord record in _records) {
      final DateTime? until = _cooldownUntilForRecord(record, now);
      if (until != null && (earliest == null || until.isBefore(earliest))) {
        earliest = until;
      }
    }
    if (earliest == null) {
      return null;
    }
    return earliest.difference(now);
  }

  /// 失败提示后面允许拼接的诊断尾巴。
  ///
  /// 两种情况下返回空串：
  /// - 非 Windows 平台（Android 等）根本没有本机代理池；
  /// - 镜像链路自己的失败（`Mirror unavailable` / 镜像连接超时等），请求没走原站
  ///   IP 池，不能把原站节点状态拼给用户。
  Future<String> failureDiagnosisSuffix(String? errorMessage) async {
    if (!isProxyPoolSupported) {
      return '';
    }
    final String msg = errorMessage ?? '';
    if (msg.startsWith('Mirror unavailable') || msg.startsWith('镜像连接超时')) {
      return '';
    }
    return formatFailureDiagnosis();
  }

  Future<String> formatFailureDiagnosis({bool refreshIfEmpty = false}) async {
    // 非 Windows 平台没有本机代理池，任何失败都不该附带「代理池未就绪 / 无可用节点」
    // 这类诊断：那不是这一侧的原因，只会把站点/镜像/系统的真实错误盖掉。
    if (!isProxyPoolSupported) {
      return '';
    }
    if (refreshIfEmpty && _records.isEmpty) {
      await _ensurePoolSynced();
    }
    return _formatDiagnosisFromMap(_buildNodeStatesSnapshot());
  }

  String _formatDiagnosisFromMap(Map<String, dynamic> ns) {
    if (!isProxyPoolSupported) {
      return '';
    }
    final int real = (ns['realNodeCount'] as int?) ?? 0;
    final int uniqueIps = (ns['uniqueExitIpCount'] as int?) ?? 0;
    final int avail = (ns['availableCount'] as int?) ?? 0;
    final int availIps = (ns['availableExitIpCount'] as int?) ?? 0;
    final int unverified = (ns['unverifiedCount'] as int?) ?? 0;
    final int sadPanda = (ns['sadPandaCount'] as int?) ?? 0;
    final int err = (ns['errorCount'] as int?) ?? 0;
    final int buffering = (ns['bufferingCount'] as int?) ?? 0;
    final int bufferingIps = (ns['bufferingExitIpCount'] as int?) ?? 0;
    final bool allUnavailable = ns['allUnavailable'] == true;
    final int? earliestSec = ns['earliestRecoverSeconds'] as int?;
    final String earliestNode = (ns['earliestRecoverNode'] ?? '').toString();
    final String current = (ns['current'] ?? '').toString();
    final int? port = ns['activePort'] as int?;
    final String? exitIp = ns['currentExitIp']?.toString();

    if (real == 0) {
      return _lastError != null ? '｜代理池未就绪：$_lastError' : '｜代理池未就绪（暂无可用代理节点）';
    }

    final String recoverHint = (earliestSec != null && earliestSec > 0 && earliestNode.isNotEmpty)
        ? '，最早恢复「$earliestNode」剩${_formatChineseDuration(earliestSec)}'
        : '';

    final StringBuffer prefix = StringBuffer('｜');
    if (current.isNotEmpty) {
      prefix.write('出口「$current」');
      if (port != null) {
        prefix.write('(:$port');
        if (exitIp != null && exitIp.isNotEmpty) {
          prefix.write('·$exitIp');
        }
        prefix.write(')');
      }
      prefix.write(' ');
    }

    if (allUnavailable) {
      final List<String> reasons = <String>[];
      if (buffering > 0) reasons.add('缓冲 $buffering节点/$bufferingIps IP');
      if (sadPanda > 0) reasons.add('Sad Panda $sadPanda');
      if (err > 0) reasons.add('error $err');
      if (unverified > 0) reasons.add('待验 $unverified');
      return '${prefix}所有 $real 节点($uniqueIps 独立出口IP)均不可用'
          '（${reasons.join('、')}$recoverHint）';
    }

    final List<String> parts = <String>[
      '真可用 $avail节点/$availIps IP',
      if (unverified > 0) '待验 $unverified',
      if (sadPanda > 0) 'Sad Panda $sadPanda',
      if (err > 0) 'error $err',
      if (buffering > 0) '缓冲 $buffering节点/$bufferingIps IP',
    ];
    return '${prefix}共 $real 节点($uniqueIps 独立出口IP)：${parts.join('、')}$recoverHint';
  }

  static String _formatChineseDuration(int totalSeconds) {
    if (totalSeconds <= 0) return '0秒';
    final int h = totalSeconds ~/ 3600;
    final int m = (totalSeconds % 3600) ~/ 60;
    final int s = totalSeconds % 60;
    if (h > 0) {
      return '$h小时$m分';
    }
    if (m > 0) {
      return '$m分$s秒';
    }
    return '$s秒';
  }

  Future<bool> _switchAwayFromLocked(String? excludedExitKey) async {
    // 1. 先尝试从已有新鲜真可用缓存中直接挑出不同出口 IP 的最低延迟节点（免重新全量探测）
    _ProxyPortRecord? best = _pickBestUsableRecord(excludeExitKey: excludedExitKey);

    // 2. 若缓存里没有可用的不同出口，再触发一次全节点并行探测核验最新状态
    if (best == null) {
      await _probeAllLocked();
      best = _pickBestUsableRecord(excludeExitKey: excludedExitKey);
    }

    if (best == null) {
      final Map<String, dynamic> diag = _buildNodeStatesSnapshot();
      _lastError = '无真可用非缓冲节点可切换${_formatDiagnosisFromMap(diag)}';
      _configured = false;
      _notifier.emit();
      return false;
    }

    await _activateRecord(best);
    _configured = true;
    _lastError = null;
    linkCircuit.reset();
    _notifier.emit();
    return true;
  }

  _ProxyPortRecord? _pickBestUsableRecord({String? excludeExitKey}) {
    final DateTime now = DateTime.now();
    final String expectedSite = currentSiteProbeUrl;
    final List<_ProxyPortRecord> candidates = <_ProxyPortRecord>[];

    for (final _ProxyPortRecord record in _records) {
      final String key = _exitKeyForRecord(record);
      if (excludeExitKey != null && key == excludeExitKey) {
        continue;
      }
      if (_isRecordBuffering(record, now)) {
        continue;
      }
      final SiteUsabilityResult? u = record.usability;
      if (portSiteUsabilityProbe != null) {
        if (u == null ||
            u.status != SiteUsabilityStatus.usable ||
            u.siteUrl != expectedSite ||
            now.difference(u.checkedAt) > _usabilityCacheTtl) {
          continue;
        }
      } else {
        if (u != null && u.status != SiteUsabilityStatus.usable) {
          continue;
        }
      }
      candidates.add(record);
    }

    if (candidates.isEmpty) {
      return null;
    }

    candidates.sort((_ProxyPortRecord a, _ProxyPortRecord b) {
      final int da = (a.usability?.latencyMs ?? 0) > 0 ? a.usability!.latencyMs : 999999;
      final int db = (b.usability?.latencyMs ?? 0) > 0 ? b.usability!.latencyMs : 999999;
      return da.compareTo(db);
    });
    return candidates.first;
  }

  Future<void> _activateRecord(_ProxyPortRecord record) async {
    final int? previousPort = _activePort;
    _currentNode = record.spec.name;
    _activePort = record.spec.localPort;
    _lastSwitchAt = DateTime.now();

    await _persistHttpProxyPort(record.spec.localPort);
    if (previousPort != record.spec.localPort) {
      try {
        onActivePortChanged?.call(record.spec.localPort);
      } catch (e) {
        log.warning('ProxyPool: onActivePortChanged error: $e');
      }
    }

    log.info(
      'ProxyPool: active exit -> "${record.spec.name}" '
      '(127.0.0.1:${record.spec.localPort}, ip=${record.exitIp ?? "unknown"}, '
      'latency=${record.usability?.latencyMs ?? -1}ms)',
    );
  }

  Future<void> _persistHttpProxyPort(int port) async {
    final String expectedAddr = '127.0.0.1:$port';
    if (networkSetting.proxyType.value == JProxyType.http &&
        networkSetting.proxyAddress.value == expectedAddr) {
      return;
    }
    try {
      await networkSetting.saveProxy(JProxyType.http, expectedAddr, null, null);
    } catch (_) {
      // 单测环境里 localConfigService 可能未初始化，仍更新内存值确保逻辑正确
      networkSetting.proxyType.value = JProxyType.http;
      networkSetting.proxyAddress.value = expectedAddr;
      networkSetting.proxyUsername.value = null;
      networkSetting.proxyPassword.value = null;
    }
  }

  Future<void> _probeAllLocked() async {
    if (_records.isEmpty) {
      return;
    }

    // 阶段 1：并发解析所有端口真实公网出口 IP，用于按真出口去重
    final int ipWorkerCount =
        _records.length < _probeConcurrency ? _records.length : _probeConcurrency;
    int nextIpIndex = 0;
    Future<void> ipWorker() async {
      while (true) {
        final int idx = nextIpIndex++;
        if (idx >= _records.length) {
          return;
        }
        await _probeExitIpForRecord(_records[idx]);
      }
    }

    await Future.wait(List<Future<void>>.generate(ipWorkerCount, (_) => ipWorker()));

    // 阶段 2：按 _exitKeyForRecord 去重，每个独立出口 IP 仅向目标站点发送 1 次探测请求
    final Future<SiteUsabilityResult> Function(int port)? probe = portSiteUsabilityProbe;
    if (probe == null) {
      return;
    }

    final Map<String, List<_ProxyPortRecord>> groupsByExitKey =
        <String, List<_ProxyPortRecord>>{};
    for (final _ProxyPortRecord record in _records) {
      final String key = _exitKeyForRecord(record);
      groupsByExitKey.putIfAbsent(key, () => <_ProxyPortRecord>[]).add(record);
    }

    final List<List<_ProxyPortRecord>> probeGroups = <List<_ProxyPortRecord>>[];
    final DateTime now = DateTime.now();
    for (final List<_ProxyPortRecord> group in groupsByExitKey.values) {
      final bool groupBuffering = group.any((_ProxyPortRecord r) => _isRecordBuffering(r, now));
      if (!groupBuffering) {
        probeGroups.add(group);
      }
    }
    if (probeGroups.isEmpty) {
      return;
    }

    final int siteWorkerCount =
        probeGroups.length < _probeConcurrency ? probeGroups.length : _probeConcurrency;
    int nextGroupIndex = 0;
    Future<void> siteWorker() async {
      while (true) {
        final int idx = nextGroupIndex++;
        if (idx >= probeGroups.length) {
          return;
        }
        await _probeGroupSiteUsability(probeGroups[idx], probe);
      }
    }

    await Future.wait(List<Future<void>>.generate(siteWorkerCount, (_) => siteWorker()));
  }

  Future<void> _probeExitIpForRecord(_ProxyPortRecord record) async {
    final DateTime now = DateTime.now();
    if (record.exitIp == null ||
        record.exitIpCheckedAt == null ||
        now.difference(record.exitIpCheckedAt!) > _exitIpCacheTtl) {
      try {
        final String? ip = await (portExitIpProbe ?? _defaultProbeExitIp)(record.spec.localPort);
        if (ip != null && ip.trim().isNotEmpty) {
          final String trimmed = ip.trim();
          record.exitIp = trimmed;
          record.exitIpCheckedAt = DateTime.now();
          _migrateNodeCooldownToIp(record, trimmed);
        }
      } catch (e) {
        log.debug('ProxyPool: exit IP probe failed on :${record.spec.localPort}: $e');
      }
    }
  }

  Future<void> _probeGroupSiteUsability(
    List<_ProxyPortRecord> group,
    Future<SiteUsabilityResult> Function(int port) probe,
  ) async {
    _ProxyPortRecord representative = group.first;
    for (final _ProxyPortRecord r in group) {
      if (r.spec.localPort == _activePort) {
        representative = r;
        break;
      }
    }

    try {
      final SiteUsabilityResult res = await probe(representative.spec.localPort);
      for (final _ProxyPortRecord record in group) {
        record.usability = res;
        if (res.exitIp != null && res.exitIp!.isNotEmpty && record.exitIp == null) {
          record.exitIp = res.exitIp;
          record.exitIpCheckedAt = res.checkedAt;
          _migrateNodeCooldownToIp(record, res.exitIp!);
        }
      }

      final String key = _exitKeyForRecord(representative);
      if (res.status == SiteUsabilityStatus.banned) {
        _markExitBanned(
          key,
          res.banCooldown ?? defaultLimitCooldown,
          reason: res.detail ?? 'banned',
        );
      } else if (res.status == SiteUsabilityStatus.usable) {
        final DateTime? bannedAt = _exitBannedAt[key];
        if (bannedAt == null || res.checkedAt.isAfter(bannedAt)) {
          _exitCooldownUntil.remove(key);
          _exitBannedAt.remove(key);
          _exitCooldownReason.remove(key);
        }
      }
    } catch (e) {
      final SiteUsabilityResult errResult = SiteUsabilityResult(
        status: SiteUsabilityStatus.error,
        siteUrl: currentSiteProbeUrl,
        checkedAt: DateTime.now(),
        detail: e.toString(),
      );
      for (final _ProxyPortRecord record in group) {
        record.usability = errResult;
      }
    }
  }

  /// 默认出口 IP 探测：走独立 `HttpClient` 指定 `PROXY 127.0.0.1:<port>` 请求纯文本 IP 接口。
  static Future<String?> _defaultProbeExitIp(int port) async {
    const List<String> endpoints = <String>[
      'https://api.ipify.org',
      'http://ip-api.com/line/?fields=query',
      'https://ifconfig.me/ip',
    ];
    final HttpClient client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 5);
    client.findProxy = (_) => 'PROXY 127.0.0.1:$port';
    try {
      for (final String url in endpoints) {
        try {
          final HttpClientRequest req =
              await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 6));
          req.headers.set(HttpHeaders.userAgentHeader, 'curl/8.0');
          final HttpClientResponse resp = await req.close().timeout(const Duration(seconds: 6));
          if (resp.statusCode == 200) {
            final String body =
                (await utf8.decodeStream(resp)).trim().split('\n').first.trim();
            if (body.isNotEmpty && InternetAddress.tryParse(body) != null) {
              return body;
            }
          } else {
            await resp.drain<void>();
          }
        } catch (_) {}
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Map<String, dynamic> _buildNodeStatesSnapshot() {
    final DateTime now = DateTime.now();
    _pruneExpiredCooldowns(now);
    final String expectedSite = currentSiteProbeUrl;

    final List<ClashNodeState> nodeList = <ClashNodeState>[];
    final Set<String> allExitKeys = <String>{};
    final Set<String> availableExitKeys = <String>{};
    final Set<String> bufferingExitKeys = <String>{};

    int availableCount = 0;
    int unverifiedCount = 0;
    int sadPandaCount = 0;
    int errorCount = 0;
    int bufferingCount = 0;
    int? earliestSec;
    String? earliestNode;
    String? earliestExitIp;

    for (final _ProxyPortRecord record in _records) {
      final String exitKey = _exitKeyForRecord(record);
      allExitKeys.add(exitKey);

      final DateTime? until = _cooldownUntilForRecord(record, now);
      final SiteUsabilityResult? u = record.usability;
      final int delayMs = (u != null && u.latencyMs > 0) ? u.latencyMs : 0;

      final ClashNodeProbeStatus status;
      int remSec = 0;
      if (until != null) {
        status = ClashNodeProbeStatus.buffering;
        bufferingCount++;
        bufferingExitKeys.add(exitKey);
        remSec = until.difference(now).inSeconds;
        if (remSec < 1) remSec = 1;
        if (earliestSec == null || remSec < earliestSec) {
          earliestSec = remSec;
          earliestNode = record.spec.name;
          earliestExitIp = record.exitIp;
        }
      } else if (u == null) {
        status = ClashNodeProbeStatus.unverified;
        unverifiedCount++;
      } else if (u.status == SiteUsabilityStatus.sadPanda) {
        status = ClashNodeProbeStatus.sadPanda;
        sadPandaCount++;
      } else if (u.status == SiteUsabilityStatus.error) {
        status = ClashNodeProbeStatus.error;
        errorCount++;
      } else if (u.status == SiteUsabilityStatus.banned) {
        status = ClashNodeProbeStatus.buffering;
        bufferingCount++;
        bufferingExitKeys.add(exitKey);
      } else if (u.status == SiteUsabilityStatus.usable &&
          (u.siteUrl == expectedSite || portSiteUsabilityProbe == null)) {
        status = ClashNodeProbeStatus.available;
        availableCount++;
        availableExitKeys.add(exitKey);
      } else {
        status = ClashNodeProbeStatus.unverified;
        unverifiedCount++;
      }

      nodeList.add(
        ClashNodeState(
          name: record.spec.name,
          isRealNode: true,
          localPort: record.spec.localPort,
          server: record.spec.server,
          protocol: record.spec.type,
          exitIp: record.exitIp,
          delayMs: delayMs,
          siteStatus: u?.status,
          siteDetail: until != null ? (_exitCooldownReason[exitKey] ?? u?.detail) : u?.detail,
          recoverUntil: until,
          recoverRemainingSeconds: remSec,
          status: status,
        ),
      );
    }

    int rank(ClashNodeProbeStatus s) {
      switch (s) {
        case ClashNodeProbeStatus.available:
          return 0;
        case ClashNodeProbeStatus.unverified:
          return 1;
        case ClashNodeProbeStatus.buffering:
          return 2;
        case ClashNodeProbeStatus.sadPanda:
          return 3;
        case ClashNodeProbeStatus.error:
          return 4;
        case ClashNodeProbeStatus.unknown:
          return 5;
      }
    }

    nodeList.sort((ClashNodeState a, ClashNodeState b) {
      final int r = rank(a.status).compareTo(rank(b.status));
      if (r != 0) return r;
      if (a.status == ClashNodeProbeStatus.buffering) {
        return a.recoverRemainingSeconds.compareTo(b.recoverRemainingSeconds);
      }
      final int da = a.delayMs > 0 ? a.delayMs : 999999;
      final int db = b.delayMs > 0 ? b.delayMs : 999999;
      return da.compareTo(db);
    });

    final bool allUnavailable =
        _records.isNotEmpty && availableCount == 0 && unverifiedCount == 0;

    return <String, dynamic>{
      'profileName': _profileName,
      'siteUrl': expectedSite,
      'current': _currentNode,
      'activePort': _activePort,
      'currentExitIp': currentExitIp,
      'realNodeCount': _records.length,
      'uniqueExitIpCount': allExitKeys.length,
      'availableCount': availableCount,
      'availableExitIpCount': availableExitKeys.length,
      'unverifiedCount': unverifiedCount,
      'sadPandaCount': sadPandaCount,
      'errorCount': errorCount,
      'bufferingCount': bufferingCount,
      'bufferingExitIpCount': bufferingExitKeys.length,
      'allUnavailable': allUnavailable,
      if (earliestSec != null) 'earliestRecoverSeconds': earliestSec,
      if (earliestNode != null) 'earliestRecoverNode': earliestNode,
      if (earliestExitIp != null) 'earliestRecoverExitIp': earliestExitIp,
      'nodes': nodeList.map((ClashNodeState s) => s.toJson()).toList(),
    };
  }
}
