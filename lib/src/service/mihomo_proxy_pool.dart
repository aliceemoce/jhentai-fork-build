import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:yaml/yaml.dart';

/// 单个代理节点与分配给它的独立本地监听端口。
class ProxyNodeSpec {
  const ProxyNodeSpec({
    required this.name,
    required this.type,
    required this.server,
    required this.port,
    required this.localPort,
    required this.rawProxy,
  });

  final String name;
  final String type;
  final String server;
  final int port;
  final int localPort;
  final Map<String, dynamic> rawProxy;
}

/// 只读解析 Clash Verge 当前活跃订阅后的结果。
class VergeProfileResolution {
  const VergeProfileResolution({
    required this.profileName,
    required this.profilePath,
    required this.yamlContent,
  });

  final String profileName;
  final String profilePath;
  final String yamlContent;
}

/// 启动或重载独立 Mihomo 多端口代理池子进程的结果。
class MihomoPoolStartResult {
  const MihomoPoolStartResult({
    required this.ok,
    this.error,
    this.profileName,
    this.profilePath,
    this.configPath,
    this.mihomoExePath,
    this.pid,
    this.configHash,
    this.directPort,
    this.nodes = const <ProxyNodeSpec>[],
  });

  final bool ok;
  final String? error;
  final String? profileName;
  final String? profilePath;
  final String? configPath;
  final String? mihomoExePath;
  final int? pid;
  final String? configHash;
  final int? directPort;
  final List<ProxyNodeSpec> nodes;
}

/// 多端口 Mihomo 代理池控制器接口，方便单元测试 mock。
abstract class MihomoPoolController {
  int? get pid;
  String? get configPath;
  String? get profileName;

  Future<MihomoPoolStartResult> ensureStarted({
    String? vergeDirPath,
    int basePort = 28100,
  });

  Future<bool> isAlive();

  Future<void> stop();
}

const Set<String> _reservedProxyNamesLower = <String>{
  'direct',
  'reject',
  'compatible',
  'pass',
  'global',
};

const Set<String> _nonProxyTypesLower = <String>{
  'direct',
  'reject',
  'pass',
  'compatible',
};

const List<String> _subscriptionInfoKeywords = <String>[
  '剩余流量',
  '套餐到期',
  '到期',
  '过期',
  '官网',
  '重置',
  '失联',
  '公告',
  '流量',
  '订阅',
  '客服',
  '续费',
  '地址',
  '网址',
];

/// 判断节点名是否属于订阅提示/内置保留条目而非可用代理出口。
bool isSubscriptionInfoNodeName(String name) {
  final String trimmed = name.trim();
  if (trimmed.isEmpty) {
    return true;
  }
  final String lower = trimmed.toLowerCase();
  if (_reservedProxyNamesLower.contains(lower)) {
    return true;
  }
  for (final String keyword in _subscriptionInfoKeywords) {
    if (trimmed.contains(keyword)) {
      return true;
    }
  }
  return false;
}

/// 递归把 `package:yaml` 返回的 [YamlMap] / [YamlList] 转为普通 Dart 容器，确保可 `jsonEncode`。
dynamic yamlToPlainDart(dynamic value) {
  if (value is YamlMap) {
    final Map<String, dynamic> map = <String, dynamic>{};
    for (final MapEntry<dynamic, dynamic> entry in value.entries) {
      map[entry.key.toString()] = yamlToPlainDart(entry.value);
    }
    return map;
  }
  if (value is Map) {
    final Map<String, dynamic> map = <String, dynamic>{};
    for (final MapEntry<dynamic, dynamic> entry in value.entries) {
      map[entry.key.toString()] = yamlToPlainDart(entry.value);
    }
    return map;
  }
  if (value is YamlList) {
    return value.map<dynamic>(yamlToPlainDart).toList();
  }
  if (value is List) {
    return value.map<dynamic>(yamlToPlainDart).toList();
  }
  if (value is YamlScalar) {
    return value.value;
  }
  return value;
}

/// 从订阅 YAML 内容中提取全部真实代理节点，过滤订阅提示条目并分配连续本地端口。
List<ProxyNodeSpec> extractRealProxiesFromYaml(
  String yamlContent, {
  int basePort = 27901,
}) {
  if (yamlContent.trim().isEmpty) {
    return const <ProxyNodeSpec>[];
  }
  final dynamic doc = loadYaml(yamlContent);
  final dynamic plain = yamlToPlainDart(doc);
  if (plain is! Map) {
    return const <ProxyNodeSpec>[];
  }
  final dynamic rawProxies = plain['proxies'];
  if (rawProxies is! List) {
    return const <ProxyNodeSpec>[];
  }

  final List<ProxyNodeSpec> result = <ProxyNodeSpec>[];
  final Set<String> seenNames = <String>{};

  for (final dynamic item in rawProxies) {
    if (item is! Map) {
      continue;
    }
    final Map<String, dynamic> raw = Map<String, dynamic>.from(item);
    final String name = (raw['name'] ?? '').toString().trim();
    final String type = (raw['type'] ?? '').toString().trim();
    final String server = (raw['server'] ?? '').toString().trim();
    final int port = int.tryParse((raw['port'] ?? '').toString()) ?? 0;

    if (name.isEmpty || type.isEmpty || server.isEmpty) {
      continue;
    }
    if (_nonProxyTypesLower.contains(type.toLowerCase())) {
      continue;
    }
    if (isSubscriptionInfoNodeName(name)) {
      continue;
    }
    if (!seenNames.add(name)) {
      continue;
    }

    raw['name'] = name;
    final int localPort = basePort + result.length;
    result.add(
      ProxyNodeSpec(
        name: name,
        type: type,
        server: server,
        port: port,
        localPort: localPort,
        rawProxy: raw,
      ),
    );
  }
  return result;
}

/// 预先通过实际 bind 测试挑选 [count] 个本机可用环回端口，自动跳过 Hyper-V/WinNAT 保留段与被占端口。
Future<List<int>> allocateBindableLocalPorts(
  int count, {
  int preferredStart = 28100,
}) async {
  if (count <= 0) {
    return const <int>[];
  }
  final List<ServerSocket> held = <ServerSocket>[];
  try {
    int candidate = preferredStart < 1024 ? 28100 : preferredStart;
    while (held.length < count && candidate <= 60000) {
      try {
        final ServerSocket sock = await ServerSocket.bind(InternetAddress.loopbackIPv4, candidate);
        held.add(sock);
      } on SocketException {
        // 端口被 Hyper-V 保留段或其它进程占用，跳过继续顺延。
      }
      candidate++;
    }
    while (held.length < count) {
      final ServerSocket sock = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      held.add(sock);
    }
    return held.map((ServerSocket s) => s.port).toList(growable: false);
  } finally {
    await Future.wait(
      held.map((ServerSocket s) => s.close().catchError((_) => s)),
    );
  }
}

/// 将动态分配到的端口依次绑定到节点列表。
List<ProxyNodeSpec> assignPortsToSpecs(List<ProxyNodeSpec> specs, List<int> ports) {
  return List<ProxyNodeSpec>.generate(
    specs.length,
    (int i) => ProxyNodeSpec(
      name: specs[i].name,
      type: specs[i].type,
      server: specs[i].server,
      port: specs[i].port,
      localPort: ports[i],
      rawProxy: specs[i].rawProxy,
    ),
    growable: false,
  );
}

/// 构造 Mihomo 多端口 `listeners` 配置文本（JSON 为合法 YAML 1.2，避免引号/emoji 转义隐患）。
String buildMultiPortConfigJson(
  List<ProxyNodeSpec> nodes, {
  int? directLocalPort,
}) {
  final List<Map<String, dynamic>> proxies =
      nodes.map((ProxyNodeSpec node) => node.rawProxy).toList();
  final List<Map<String, dynamic>> listeners = <Map<String, dynamic>>[
    if (directLocalPort != null)
      <String, dynamic>{
        'name': 'in-direct-$directLocalPort',
        'type': 'mixed',
        'port': directLocalPort,
        'listen': '127.0.0.1',
        'proxy': 'DIRECT',
      },
    ...nodes.map(
      (ProxyNodeSpec node) => <String, dynamic>{
        'name': 'in-${node.localPort}',
        'type': 'mixed',
        'port': node.localPort,
        'listen': '127.0.0.1',
        'proxy': node.name,
      },
    ),
  ];

  final Map<String, dynamic> config = <String, dynamic>{
    'allow-lan': false,
    'mode': 'rule',
    'log-level': 'warning',
    'ipv6': false,
    // 独立子内核使用真实 DNS，彻底避开 Clash Verge TUN 的 Fake-IP（198.18.x.x）。
    'dns': <String, dynamic>{
      'enable': true,
      'ipv6': false,
      'nameserver': const <String>['223.5.5.5', '119.29.29.29'],
    },
    'proxies': proxies,
    'listeners': listeners,
    'rules': const <String>['MATCH,DIRECT'],
  };
  return const JsonEncoder.withIndent('  ').convert(config);
}

/// 计算生成配置的 SHA-256 摘要，用于判断订阅是否发生实质变化。
String computeMultiPortConfigHash(String configJson) {
  return sha256.convert(utf8.encode(configJson)).toString();
}

/// 只读定位并读取 Clash Verge 当前激活订阅文件内容；绝不写回或修改 Clash Verge 目录。
Future<VergeProfileResolution?> resolveActiveVergeProfile({
  String? vergeDirPath,
}) async {
  final String dirPath = vergeDirPath ??
      '${Platform.environment['APPDATA'] ?? ''}\\io.github.clash-verge-rev.clash-verge-rev';
  if (dirPath.trim().isEmpty) {
    return null;
  }

  final Directory vergeDir = Directory(dirPath);
  if (!vergeDir.existsSync()) {
    return null;
  }

  final File profilesFile = File('${vergeDir.path}${Platform.pathSeparator}profiles.yaml');
  if (profilesFile.existsSync()) {
    try {
      final String profilesYaml = await profilesFile.readAsString();
      final dynamic plain = yamlToPlainDart(loadYaml(profilesYaml));
      if (plain is Map) {
        final String currentUid = (plain['current'] ?? '').toString().trim();
        final dynamic items = plain['items'];
        if (currentUid.isNotEmpty && items is List) {
          for (final dynamic entry in items) {
            if (entry is! Map) {
              continue;
            }
            if ((entry['uid'] ?? '').toString().trim() != currentUid) {
              continue;
            }
            final String fileName = (entry['file'] ?? '').toString().trim();
            final String name = (entry['name'] ?? fileName).toString().trim();
            if (fileName.isNotEmpty) {
              final File candidate = File(
                '${vergeDir.path}${Platform.pathSeparator}profiles${Platform.pathSeparator}$fileName',
              );
              if (candidate.existsSync()) {
                final String content = await candidate.readAsString();
                if (extractRealProxiesFromYaml(content).isNotEmpty) {
                  return VergeProfileResolution(
                    profileName: name.isEmpty ? currentUid : name,
                    profilePath: candidate.path,
                    yamlContent: content,
                  );
                }
              }
            }
          }
        }
      }
    } catch (e) {
      log.warning('MihomoPool: failed to parse profiles.yaml: $e');
    }
  }

  // 只读兜底：仅当 profiles.yaml 无法解析时尝试 clash-verge.yaml（只读）
  final File runtimeFile = File('${vergeDir.path}${Platform.pathSeparator}clash-verge.yaml');
  if (runtimeFile.existsSync()) {
    try {
      final String content = await runtimeFile.readAsString();
      if (extractRealProxiesFromYaml(content).isNotEmpty) {
        return VergeProfileResolution(
          profileName: 'clash-verge.yaml',
          profilePath: runtimeFile.path,
          yamlContent: content,
        );
      }
    } catch (e) {
      log.warning('MihomoPool: failed to read fallback clash-verge.yaml: $e');
    }
  }

  return null;
}

/// 真实 Windows 子进程控制器：在 `%APPDATA%\top.jtmonster\jhentai\proxy_pool` 下运行独立 Mihomo。
class MihomoProxyPoolProcess implements MihomoPoolController {
  MihomoProxyPoolProcess({
    this.poolDirOverride,
    this.mihomoBinaryOverride,
  });

  final String? poolDirOverride;
  final String? mihomoBinaryOverride;

  Process? _process;
  int? _pid;
  String? _configPath;
  String? _profileName;
  String? _lastConfigHash;
  int? _firstLocalPort;
  int? _directLocalPort;
  List<ProxyNodeSpec> _activeNodes = const <ProxyNodeSpec>[];
  bool _exited = true;
  IOSink? _logSink;
  StreamSubscription<List<int>>? _stdoutSub;
  StreamSubscription<List<int>>? _stderrSub;

  @override
  int? get pid => _pid;

  @override
  String? get configPath => _configPath;

  @override
  String? get profileName => _profileName;

  Directory get _poolDir {
    if (poolDirOverride != null && poolDirOverride!.isNotEmpty) {
      return Directory(poolDirOverride!);
    }
    final String appData = Platform.environment['APPDATA'] ?? '';
    return Directory('$appData\\top.jtmonster\\jhentai\\proxy_pool');
  }

  File get _pidFile => File('${_poolDir.path}\\mihomo.pid');
  File get _configFile => File('${_poolDir.path}\\config.yaml');
  File get _logFile => File('${_poolDir.path}\\mihomo.log');

  /// 按优先级定位本机已有 `verge-mihomo.exe` / `mihomo.exe`，无需额外下载二进制。
  Future<String?> findMihomoBinary() async {
    if (mihomoBinaryOverride != null && mihomoBinaryOverride!.isNotEmpty) {
      return File(mihomoBinaryOverride!).existsSync() ? mihomoBinaryOverride : null;
    }
    final String programData = Platform.environment['ProgramData'] ?? r'C:\ProgramData';
    final String localAppData = Platform.environment['LOCALAPPDATA'] ?? '';
    final String programFiles = Platform.environment['ProgramFiles'] ?? r'C:\Program Files';

    final List<String> candidates = <String>[
      '$programData\\clash-verge-service\\cores\\verge-mihomo.exe',
      if (localAppData.isNotEmpty) '$localAppData\\Programs\\clash-verge-rev\\verge-mihomo.exe',
      '$programFiles\\Clash Verge\\verge-mihomo.exe',
      if (localAppData.isNotEmpty) '$localAppData\\clash-verge-rev\\verge-mihomo.exe',
      '${_poolDir.path}\\mihomo.exe',
      '${_poolDir.path}\\verge-mihomo.exe',
    ];
    for (final String path in candidates) {
      if (File(path).existsSync()) {
        return path;
      }
    }
    return null;
  }

  @override
  Future<bool> isAlive() async {
    if (_process != null && !_exited && _firstLocalPort != null) {
      return _canConnectPort(_firstLocalPort!, timeout: const Duration(milliseconds: 500));
    }
    return false;
  }

  @override
  Future<MihomoPoolStartResult> ensureStarted({
    String? vergeDirPath,
    int basePort = 28100,
  }) async {
    if (!Platform.isWindows) {
      return const MihomoPoolStartResult(ok: false, error: '仅支持 Windows 多端口 Mihomo 代理池');
    }

    final VergeProfileResolution? profile = await resolveActiveVergeProfile(
      vergeDirPath: vergeDirPath,
    );
    if (profile == null) {
      return const MihomoPoolStartResult(
        ok: false,
        error: '未找到可用的 Clash Verge 订阅文件（已只读检查 profiles.yaml 与 clash-verge.yaml）',
      );
    }

    final List<ProxyNodeSpec> rawSpecs = extractRealProxiesFromYaml(
      profile.yamlContent,
      basePort: basePort,
    );
    if (rawSpecs.isEmpty) {
      return MihomoPoolStartResult(
        ok: false,
        profileName: profile.profileName,
        profilePath: profile.profilePath,
        error: '订阅「${profile.profileName}」中未提取到真实可用代理节点（暂不含可用 proxies 条目）',
      );
    }

    final String? mihomoExe = await findMihomoBinary();
    if (mihomoExe == null) {
      return const MihomoPoolStartResult(
        ok: false,
        error: '未找到 verge-mihomo.exe 内核文件',
      );
    }

    final String profileHash = computeMultiPortConfigHash(profile.yamlContent);

    // 若订阅内容未变且当前托管子进程仍存活监听，直接复用，避免无意义重启断开连接
    if (_lastConfigHash == profileHash &&
        _process != null &&
        !_exited &&
        _firstLocalPort != null &&
        _directLocalPort != null &&
        _activeNodes.isNotEmpty &&
        await _canConnectPort(_firstLocalPort!, timeout: const Duration(milliseconds: 500)) &&
        await _canConnectPort(_directLocalPort!, timeout: const Duration(milliseconds: 500))) {
      return MihomoPoolStartResult(
        ok: true,
        profileName: profile.profileName,
        profilePath: profile.profilePath,
        configPath: _configFile.path,
        mihomoExePath: mihomoExe,
        pid: _pid,
        configHash: profileHash,
        directPort: _directLocalPort,
        nodes: _activeNodes,
      );
    }

    final int initialPreferredStart = basePort == 27901 ? 28100 : basePort;
    final MihomoPoolStartResult firstAttempt = await _startWithPreferredBasePort(
      profile: profile,
      rawSpecs: rawSpecs,
      mihomoExe: mihomoExe,
      profileHash: profileHash,
      preferredStart: initialPreferredStart,
    );
    if (firstAttempt.ok) {
      return firstAttempt;
    }

    final String errText = (firstAttempt.error ?? '').toLowerCase();
    if (errText.contains('bind:') || errText.contains('access permissions') || errText.contains('forbidden')) {
      log.warning('MihomoPool: bind conflict on port range $initialPreferredStart, retrying from 38100');
      return _startWithPreferredBasePort(
        profile: profile,
        rawSpecs: rawSpecs,
        mihomoExe: mihomoExe,
        profileHash: profileHash,
        preferredStart: 38100,
      );
    }
    return firstAttempt;
  }

  Future<MihomoPoolStartResult> _startWithPreferredBasePort({
    required VergeProfileResolution profile,
    required List<ProxyNodeSpec> rawSpecs,
    required String mihomoExe,
    required String profileHash,
    required int preferredStart,
  }) async {
    await stop();
    await _cleanupStalePidFileProcess();

    final List<int> allocatedPorts = await allocateBindableLocalPorts(
      rawSpecs.length + 1,
      preferredStart: preferredStart,
    );
    final int directPort = allocatedPorts.first;
    final List<ProxyNodeSpec> nodes = assignPortsToSpecs(rawSpecs, allocatedPorts.sublist(1));
    final String configJson = buildMultiPortConfigJson(nodes, directLocalPort: directPort);

    if (!_poolDir.existsSync()) {
      _poolDir.createSync(recursive: true);
    }
    await _configFile.writeAsString(configJson);

    // 启动前用 mihomo -t 做配置预检，配置出错直接拦截
    final ProcessResult check = await Process.run(
      mihomoExe,
      <String>['-t', '-d', _poolDir.path, '-f', _configFile.path],
      runInShell: false,
    );
    if (check.exitCode != 0) {
      final String detail = '${check.stdout}\n${check.stderr}'.trim();
      return MihomoPoolStartResult(
        ok: false,
        profileName: profile.profileName,
        profilePath: profile.profilePath,
        configPath: _configFile.path,
        mihomoExePath: mihomoExe,
        error: 'Mihomo 多端口配置预检失败 (exit=${check.exitCode}): $detail',
      );
    }

    try {
      await _rotateLogIfNeeded();
      _logSink = _logFile.openWrite(mode: FileMode.write);

      final Process proc = await Process.start(
        mihomoExe,
        <String>['-d', _poolDir.path, '-f', _configFile.path],
        workingDirectory: _poolDir.path,
        runInShell: false,
      );
      _process = proc;
      _pid = proc.pid;
      _configPath = _configFile.path;
      _profileName = profile.profileName;
      _lastConfigHash = profileHash;
      _firstLocalPort = nodes.first.localPort;
      _directLocalPort = directPort;
      _activeNodes = nodes;
      _exited = false;

      _stdoutSub = proc.stdout.listen((List<int> data) {
        _logSink?.add(data);
      });
      _stderrSub = proc.stderr.listen((List<int> data) {
        _logSink?.add(data);
      });
      unawaited(
        proc.exitCode.then((int code) {
          _exited = true;
          log.info('MihomoPool: child pid=${proc.pid} exited with code=$code');
        }),
      );

      await _pidFile.writeAsString('${proc.pid}');

      final List<bool> readyList = await Future.wait<bool>(<Future<bool>>[
        _waitForPortReady(nodes.first.localPort, timeout: const Duration(seconds: 6)),
        _waitForPortReady(directPort, timeout: const Duration(seconds: 6)),
      ]);
      if (readyList.any((bool r) => !r)) {
        final String logTail = _readLogTail();
        await stop();
        return MihomoPoolStartResult(
          ok: false,
          profileName: profile.profileName,
          profilePath: profile.profilePath,
          configPath: _configFile.path,
          mihomoExePath: mihomoExe,
          error: 'Mihomo 多端口子进程启动超时，本地端口 $directPort / ${nodes.first.localPort} 未就绪'
              '${logTail.isNotEmpty ? '：$logTail' : ''}',
        );
      }

      log.info(
        'MihomoPool: started pid=${proc.pid} profile="${profile.profileName}" '
        'directPort=$directPort nodes=${nodes.length} ports=${nodes.first.localPort}..${nodes.last.localPort}',
      );
      return MihomoPoolStartResult(
        ok: true,
        profileName: profile.profileName,
        profilePath: profile.profilePath,
        configPath: _configFile.path,
        mihomoExePath: mihomoExe,
        pid: proc.pid,
        configHash: profileHash,
        directPort: directPort,
        nodes: nodes,
      );
    } catch (e, s) {
      log.error('MihomoPool: failed to launch mihomo process', e, s);
      await stop();
      return MihomoPoolStartResult(
        ok: false,
        profileName: profile.profileName,
        profilePath: profile.profilePath,
        configPath: _configFile.path,
        mihomoExePath: mihomoExe,
        error: '启动独立 Mihomo 子进程失败：$e',
      );
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _stdoutSub?.cancel();
      await _stderrSub?.cancel();
    } catch (_) {}
    _stdoutSub = null;
    _stderrSub = null;

    final Process? proc = _process;
    _process = null;
    if (proc != null && !_exited) {
      try {
        proc.kill();
      } catch (_) {}
    }

    try {
      await _logSink?.flush();
      await _logSink?.close();
    } catch (_) {}
    _logSink = null;

    _exited = true;
    _pid = null;
    _firstLocalPort = null;
    _directLocalPort = null;
    _activeNodes = const <ProxyNodeSpec>[];

    try {
      if (_pidFile.existsSync()) {
        _pidFile.deleteSync();
      }
    } catch (_) {}
  }

  /// 仅清理上次异常退出遗留的 JHenTai 托管 `proxy_pool` 进程；绝不碰 Clash Verge 自己的内核。
  Future<void> _cleanupStalePidFileProcess() async {
    if (!_pidFile.existsSync()) {
      return;
    }
    try {
      final int? oldPid = int.tryParse((await _pidFile.readAsString()).trim());
      if (oldPid == null || oldPid <= 0) {
        return;
      }
      final ProcessResult res = await Process.run(
        'powershell',
        <String>[
          '-NoProfile',
          '-Command',
          "(Get-CimInstance Win32_Process -Filter 'ProcessId=$oldPid').CommandLine",
        ],
        runInShell: false,
      );
      final String cmdLine = res.stdout.toString().toLowerCase();
      if (cmdLine.contains('proxy_pool') && cmdLine.contains('jhentai')) {
        Process.killPid(oldPid);
        log.info('MihomoPool: cleaned up stale managed mihomo pid=$oldPid');
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    } catch (_) {}
  }

  Future<bool> _waitForPortReady(int port, {required Duration timeout}) async {
    final DateTime deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (_exited) {
        return false;
      }
      if (await _canConnectPort(port, timeout: const Duration(milliseconds: 250))) {
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    return false;
  }

  Future<bool> _canConnectPort(int port, {required Duration timeout}) async {
    Socket? socket;
    try {
      socket = await Socket.connect('127.0.0.1', port, timeout: timeout);
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        socket?.destroy();
      } catch (_) {}
    }
  }

  Future<void> _rotateLogIfNeeded() async {
    try {
      if (_logFile.existsSync() && _logFile.lengthSync() > 1024 * 1024) {
        _logFile.deleteSync();
      }
    } catch (_) {}
  }

  String _readLogTail() {
    try {
      if (!_logFile.existsSync()) {
        return '';
      }
      final String content = _logFile.readAsStringSync();
      final List<String> lines =
          content.split('\n').where((String l) => l.trim().isNotEmpty).toList();
      if (lines.isEmpty) {
        return '';
      }
      return lines.skip(lines.length > 5 ? lines.length - 5 : 0).join(' | ');
    } catch (_) {
      return '';
    }
  }
}
