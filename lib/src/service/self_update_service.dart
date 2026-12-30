import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/utils/archive_util.dart';
import 'package:path/path.dart' as p;

/// F121：自更新（无感更新 + 无感重启）的数据与文件层。
///
/// 方案见 `.agents/程序规划/自更新.md`：
/// 后台下载 → SHA256 校验 → 解压到独立版本目录 `versions/<版本号>/` →
/// `current.json` 原子指针切换 → 新旧进程交接（无感重启）→ 失败回滚。
/// 不原地覆盖运行中的文件。
const String selfUpdateRepo = 'aliceemoce/jhentai-fork-build';
const String selfUpdateManifestUrl = 'https://github.com/$selfUpdateRepo/releases/latest/download/latest.json';
const String selfUpdateReleasesPageUrl = 'https://github.com/$selfUpdateRepo/releases';
const String selfUpdateCurrentFileName = 'current.json';
const String selfUpdateCurrentPrevFileName = 'current.json.prev';
const String selfUpdateVersionsDirName = 'versions';
const String selfUpdateStagingDirName = 'updates/staging';
const String selfUpdateWindowsExeName = 'jhentai.exe';
const String selfUpdateHandoffArgPrefix = '--self-update-handoff=';

/// 自更新数据根目录（应用数据目录，Windows 上为 `%APPDATA%\top.jtmonster\jhentai`）。
///
/// 早期启动（WidgetsFlutterBinding 之前）也要读 `current.json` 与交接标记，
/// 不能依赖 path_provider，所以这里直接按平台环境变量解析；支持 `JHENTAI_DATA_DIR` 覆盖。
String? defaultSelfUpdateDataDir() {
  final String envDir = Platform.environment['JHENTAI_DATA_DIR']?.trim() ?? '';
  if (envDir.isNotEmpty) {
    return envDir;
  }
  if (Platform.isWindows) {
    final String appData = Platform.environment['APPDATA']?.trim() ?? '';
    if (appData.isNotEmpty) {
      return p.join(appData, 'top.jtmonster', 'jhentai');
    }
  }
  return null;
}

bool sameFilePath(String a, String b) {
  if (a.isEmpty || b.isEmpty) {
    return false;
  }
  try {
    final String na = p.normalize(p.absolute(a));
    final String nb = p.normalize(p.absolute(b));
    String ca = na;
    String cb = nb;
    try {
      ca = p.canonicalize(na);
      cb = p.canonicalize(nb);
    } catch (_) {}
    return p.equals(ca, cb);
  } catch (_) {
    return false;
  }
}

Future<String> sha256FileHex(String path) async {
  final Digest digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
}

String sha256BytesHex(List<int> bytes) => sha256.convert(bytes).toString();

enum SelfUpdateStage {
  downloading,
  verifying,
  extracting,
  ready,
}

class SelfUpdateException implements Exception {
  final String message;

  const SelfUpdateException(this.message);

  @override
  String toString() => 'SelfUpdateException: $message';
}

/// 公开构建仓 GitHub Release 资产 `latest.json`。
class SelfUpdateManifest {
  final String version;
  final int build;
  final String sha256;
  final String url;
  final String notes;

  const SelfUpdateManifest({
    required this.version,
    required this.build,
    required this.sha256,
    required this.url,
    this.notes = '',
  });

  static SelfUpdateManifest? tryParse(String text) {
    try {
      final dynamic decoded = jsonDecode(text);
      if (decoded is! Map) {
        return null;
      }
      final String version = (decoded['version'] ?? '').toString().trim();
      final dynamic rawBuild = decoded['build'];
      final int? build = rawBuild is int ? rawBuild : int.tryParse('${rawBuild ?? ''}');
      final String sha = (decoded['sha256'] ?? '').toString().trim().toLowerCase();
      final String url = (decoded['url'] ?? '').toString().trim();
      if (version.isEmpty || build == null || build <= 0 || sha.length != 64 || url.isEmpty) {
        return null;
      }
      return SelfUpdateManifest(
        version: version,
        build: build,
        sha256: sha,
        url: url,
        notes: (decoded['notes'] ?? '').toString(),
      );
    } catch (_) {
      return null;
    }
  }

  bool isNewerThanBuild(int currentBuild) => build > currentBuild;
}

/// `current.json` 内容：当前生效版本目录的原子指针。
class SelfUpdateCurrent {
  final String version;
  final int build;
  final String directory;
  final String sha256;
  final String installedAt;
  final String? previousDirectory;

  const SelfUpdateCurrent({
    required this.version,
    required this.build,
    required this.directory,
    required this.sha256,
    required this.installedAt,
    this.previousDirectory,
  });

  static SelfUpdateCurrent? tryParse(String text) {
    try {
      final dynamic decoded = jsonDecode(text);
      if (decoded is! Map) {
        return null;
      }
      final String version = (decoded['version'] ?? '').toString().trim();
      final dynamic rawBuild = decoded['build'];
      final int? build = rawBuild is int ? rawBuild : int.tryParse('${rawBuild ?? ''}');
      final String directory = (decoded['directory'] ?? '').toString().trim();
      if (version.isEmpty || build == null || directory.isEmpty) {
        return null;
      }
      return SelfUpdateCurrent(
        version: version,
        build: build,
        directory: directory,
        sha256: (decoded['sha256'] ?? '').toString(),
        installedAt: (decoded['installedAt'] ?? '').toString(),
        previousDirectory: (decoded['previousDirectory'] ?? '').toString().trim().isEmpty
            ? null
            : (decoded['previousDirectory'] ?? '').toString().trim(),
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': version,
        'build': build,
        'directory': directory,
        'sha256': sha256,
        'installedAt': installedAt,
        'previousDirectory': previousDirectory,
      };
}

class SelfUpdateService {
  SelfUpdateService({String? rootPath}) : _rootOverride = rootPath;

  final String? _rootOverride;

  String get rootPath => _rootOverride ?? defaultSelfUpdateDataDir() ?? '';

  bool get isAvailable => rootPath.isNotEmpty;

  File get currentFile => File(p.join(rootPath, selfUpdateCurrentFileName));

  File get currentPrevFile => File(p.join(rootPath, selfUpdateCurrentPrevFileName));

  Directory get versionsDir => Directory(p.join(rootPath, selfUpdateVersionsDirName));

  Directory get stagingDir => Directory(p.join(rootPath, selfUpdateStagingDirName));

  Future<SelfUpdateManifest?> fetchManifest() async {
    try {
      final String text = await ehRequest.get<String>(
        url: selfUpdateManifestUrl,
        options: Options(responseType: ResponseType.plain),
        parser: (Headers headers, dynamic data) => data?.toString() ?? '',
      );
      return SelfUpdateManifest.tryParse(text);
    } catch (e) {
      log.info('selfUpdate fetchManifest failed: $e');
      return null;
    }
  }

  SelfUpdateCurrent? readCurrent() {
    try {
      if (!isAvailable || !currentFile.existsSync()) {
        return null;
      }
      return SelfUpdateCurrent.tryParse(currentFile.readAsStringSync());
    } catch (_) {
      return null;
    }
  }

  /// 写指针前先把旧指针备份到 `current.json.prev`，供失败回滚恢复。
  Future<void> writeCurrent(SelfUpdateCurrent current) async {
    if (!isAvailable) {
      throw const SelfUpdateException('self-update data dir unavailable');
    }
    currentFile.parent.createSync(recursive: true);
    if (currentFile.existsSync()) {
      try {
        currentFile.copySync(currentPrevFile.path);
      } catch (_) {}
    }
    final File tmp = File('${currentFile.path}.tmp-$pid');
    await tmp.writeAsString(jsonEncode(current.toJson()), flush: true);
    tmp.renameSync(currentFile.path);
  }

  /// 把指针恢复到上一次切换前的版本（无备份时返回 false）。
  Future<bool> rollback() async {
    try {
      if (!isAvailable || !currentPrevFile.existsSync()) {
        return false;
      }
      final File tmp = File('${currentFile.path}.tmp-$pid');
      currentPrevFile.copySync(tmp.path);
      tmp.renameSync(currentFile.path);
      return true;
    } catch (e) {
      log.info('selfUpdate rollback failed: $e');
      return false;
    }
  }

  /// 下载 → 校验 → 解压到 `versions/<version>/` → 原子切指针 → 清理旧版本。
  ///
  /// 任意一步失败都抛 [SelfUpdateException]，不写 `current.json`，不影响当前运行版本。
  Future<SelfUpdateCurrent> downloadAndInstall(
    SelfUpdateManifest manifest, {
    void Function(SelfUpdateStage stage, double progress)? onStage,
  }) async {
    if (!isAvailable) {
      throw const SelfUpdateException('self-update data dir unavailable');
    }
    if (manifest.version.contains('..') ||
        manifest.version.contains('/') ||
        manifest.version.contains('\\') ||
        manifest.version.contains(':')) {
      throw const SelfUpdateException('invalid version name');
    }

    final Directory targetDir = Directory(p.join(versionsDir.path, manifest.version));
    final File targetExe = File(p.join(targetDir.path, selfUpdateWindowsExeName));
    final SelfUpdateCurrent? existingCurrent = readCurrent();
    if (targetExe.existsSync() && existingCurrent != null && existingCurrent.version == manifest.version && sameFilePath(existingCurrent.directory, targetDir.path)) {
      onStage?.call(SelfUpdateStage.ready, 1);
      return existingCurrent;
    }

    stagingDir.createSync(recursive: true);
    final String zipPath = p.join(stagingDir.path, 'JHenTai-fork-${manifest.version}-windows.zip');
    final String partPath = '$zipPath.part';
    final File partFile = File(partPath);
    final File zipFile = File(zipPath);
    try {
      if (partFile.existsSync()) {
        partFile.deleteSync();
      }
      onStage?.call(SelfUpdateStage.downloading, 0);
      await ehRequest.downloadToFile(
        url: manifest.url,
        savePath: partPath,
        onReceiveProgress: (int received, int total) {
          if (total > 0) {
            onStage?.call(SelfUpdateStage.downloading, (received / total).clamp(0.0, 1.0).toDouble());
          }
        },
      );

      onStage?.call(SelfUpdateStage.verifying, 1);
      final String actualSha = await sha256FileHex(partPath);
      if (actualSha.toLowerCase() != manifest.sha256.toLowerCase()) {
        throw const SelfUpdateException('sha256 mismatch');
      }
      if (zipFile.existsSync()) {
        zipFile.deleteSync();
      }
      partFile.renameSync(zipPath);

      onStage?.call(SelfUpdateStage.extracting, 0);
      final Directory extractTmp = Directory(p.join(versionsDir.path, '.extract-${manifest.version}-$pid'));
      if (extractTmp.existsSync()) {
        extractTmp.deleteSync(recursive: true);
      }
      extractTmp.createSync(recursive: true);
      final bool extracted = await extractZipArchive(zipPath, extractTmp.path);
      final String? extractedRoot = _resolveExtractedRoot(extractTmp.path);
      if (!extracted || extractedRoot == null) {
        if (extractTmp.existsSync()) {
          extractTmp.deleteSync(recursive: true);
        }
        throw const SelfUpdateException('extract failed');
      }
      versionsDir.createSync(recursive: true);
      if (targetDir.existsSync()) {
        targetDir.deleteSync(recursive: true);
      }
      Directory(extractedRoot).renameSync(targetDir.path);
      if (!targetExe.existsSync()) {
        throw const SelfUpdateException('extracted package has no jhentai.exe');
      }

      final String previousDir = existingCurrent?.directory ?? p.dirname(Platform.resolvedExecutable);
      final SelfUpdateCurrent next = SelfUpdateCurrent(
        version: manifest.version,
        build: manifest.build,
        directory: targetDir.path,
        sha256: manifest.sha256,
        installedAt: DateTime.now().toIso8601String(),
        previousDirectory: sameFilePath(previousDir, targetDir.path) ? existingCurrent?.previousDirectory : previousDir,
      );
      await writeCurrent(next);
      await cleanupOldVersions(keepDirectories: <String>[targetDir.path, if (next.previousDirectory != null) next.previousDirectory!]);
      try {
        if (zipFile.existsSync()) {
          zipFile.deleteSync();
        }
      } catch (_) {}
      onStage?.call(SelfUpdateStage.ready, 1);
      return next;
    } on SelfUpdateException {
      try {
        if (partFile.existsSync()) {
          partFile.deleteSync();
        }
      } catch (_) {}
      rethrow;
    } catch (e) {
      try {
        if (partFile.existsSync()) {
          partFile.deleteSync();
        }
      } catch (_) {}
      throw SelfUpdateException('$e');
    }
  }

  String? _resolveExtractedRoot(String dirPath) {
    if (File(p.join(dirPath, selfUpdateWindowsExeName)).existsSync()) {
      return dirPath;
    }
    try {
      for (final FileSystemEntity entity in Directory(dirPath).listSync()) {
        if (entity is Directory && File(p.join(entity.path, selfUpdateWindowsExeName)).existsSync()) {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> cleanupOldVersions({required List<String> keepDirectories}) async {
    final Set<String> keepNames = <String>{
      for (final String dir in keepDirectories)
        if (dir.isNotEmpty && sameFilePath(p.dirname(dir), versionsDir.path)) p.basename(dir),
    };
    try {
      if (!versionsDir.existsSync()) {
        return;
      }
      for (final FileSystemEntity entity in versionsDir.listSync()) {
        if (entity is Directory) {
          final String name = p.basename(entity.path);
          if (name.startsWith('.extract-')) {
            try {
              entity.deleteSync(recursive: true);
            } catch (_) {}
            continue;
          }
          if (keepNames.contains(name)) {
            continue;
          }
          // 正在运行进程所在目录不能删（Windows 会失败），静默跳过即可
          try {
            entity.deleteSync(recursive: true);
          } catch (_) {}
        } else if (entity is File && entity.path.endsWith('.part')) {
          try {
            entity.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 启动交接后的新版本：释放互斥 → detach 启动目标版本 → 等新进程首帧写 ready 标记。
  /// 新进程在超时时间内没起来就回滚指针并清理该版本目录，返回 false（旧进程继续运行）。
  Future<bool> relaunchToInstalledVersion(
    SelfUpdateCurrent installed, {
    List<String> args = const <String>[],
    void Function()? beforeSpawn,
  }) async {
    final String targetDir = installed.directory;
    final File exe = File(p.join(targetDir, selfUpdateWindowsExeName));
    if (!exe.existsSync()) {
      return false;
    }
    if (sameFilePath(p.dirname(Platform.resolvedExecutable), targetDir)) {
      return true;
    }
    final File readyFile = File(p.join(rootPath, 'update_handoff_$pid.ready'));
    try {
      if (readyFile.existsSync()) {
        readyFile.deleteSync();
      }
    } catch (_) {}

    beforeSpawn?.call();
    try {
      await Process.start(
        exe.path,
        <String>[...args, '$selfUpdateHandoffArgPrefix$pid'],
        workingDirectory: targetDir,
        mode: ProcessStartMode.detached,
      );
    } catch (e) {
      log.warning('selfUpdate relaunch start failed: $e');
      await _rollbackFailedInstall(installed);
      return false;
    }

    final DateTime deadline = DateTime.now().add(const Duration(seconds: 25));
    while (DateTime.now().isBefore(deadline)) {
      if (readyFile.existsSync()) {
        try {
          readyFile.deleteSync();
        } catch (_) {}
        return true;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    log.warning('selfUpdate relaunch timeout: new version did not report ready in 25s; rollback');
    await _rollbackFailedInstall(installed);
    return false;
  }

  Future<void> _rollbackFailedInstall(SelfUpdateCurrent installed) async {
    await rollback();
    try {
      final String dir = installed.directory;
      if (dir.isNotEmpty && !sameFilePath(dir, p.dirname(Platform.resolvedExecutable))) {
        final Directory d = Directory(dir);
        if (d.existsSync()) {
          d.deleteSync(recursive: true);
        }
      }
    } catch (_) {}
  }
}

SelfUpdateService selfUpdateService = SelfUpdateService();

/// 交接就绪标记：新版本首帧画出后写，旧进程轮询到后退出。
File selfUpdateReadyFile(String rootPath, int oldPid) => File(p.join(rootPath, 'update_handoff_$oldPid.ready'));

void writeSelfUpdateReadyMarker(String? rootPath, int oldPid) {
  if (rootPath == null || rootPath.isEmpty) {
    return;
  }
  try {
    selfUpdateReadyFile(rootPath, oldPid).writeAsStringSync(DateTime.now().toIso8601String());
  } catch (_) {}
}

class SelfUpdateHandoff {
  final int oldPid;

  const SelfUpdateHandoff(this.oldPid);
}

SelfUpdateHandoff? parseSelfUpdateHandoffArg(List<String> args) {
  for (final String arg in args) {
    if (arg.startsWith(selfUpdateHandoffArgPrefix)) {
      final int? oldPid = int.tryParse(arg.substring(selfUpdateHandoffArgPrefix.length));
      if (oldPid != null && oldPid > 0) {
        return SelfUpdateHandoff(oldPid);
      }
    }
  }
  return null;
}

List<String> stripSelfUpdateHandoffArg(List<String> args) {
  return args.where((String arg) => !arg.startsWith(selfUpdateHandoffArgPrefix)).toList();
}

/// 固定入口 exe 以 headless CLI 参数（如 --daily-auto-download）启动时，把参数转交给
/// current.json 指向的版本 exe 并等待其退出，返回子进程退出码；未发生转交返回 null。
Future<int?> forwardCliToCurrentSelfUpdateVersion(List<String> args, {String? dataRoot}) async {
  if (!Platform.isWindows) {
    return null;
  }
  try {
    final SelfUpdateService service = SelfUpdateService(rootPath: dataRoot);
    final SelfUpdateCurrent? current = service.readCurrent();
    if (current == null) {
      return null;
    }
    final String dir = current.directory.trim();
    if (dir.isEmpty) {
      return null;
    }
    if (sameFilePath(p.dirname(Platform.resolvedExecutable), dir)) {
      return null;
    }
    final String targetExe = p.join(dir, selfUpdateWindowsExeName);
    if (!File(targetExe).existsSync()) {
      return null;
    }
    try {
      final Process process = await Process.start(
        targetExe,
        args,
        workingDirectory: dir,
        mode: ProcessStartMode.detachedWithStdio,
      );
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      return await process.exitCode;
    } catch (e) {
      /// 已确认应转发但启动目标版本失败：返回非 0，避免旧入口副本继续跑过期 CLI 逻辑。
      log.warning('Self-update CLI forward failed: $targetExe ($e)');
      return 1;
    }
  } catch (_) {
    return null;
  }
}

/// 固定入口 exe 启动时读 `current.json`：指向别的版本目录就把参数原样交给那个版本的 exe。
/// 返回 true 表示已经转交，调用方应直接退出。
Future<bool> dispatchToCurrentSelfUpdateVersion(List<String> args, {String? dataRoot}) async {
  if (!Platform.isWindows) {
    return false;
  }
  try {
    final SelfUpdateService service = SelfUpdateService(rootPath: dataRoot);
    final SelfUpdateCurrent? current = service.readCurrent();
    if (current == null) {
      return false;
    }
    final String dir = current.directory.trim();
    if (dir.isEmpty) {
      return false;
    }
    if (sameFilePath(p.dirname(Platform.resolvedExecutable), dir)) {
      return false;
    }
    final String targetExe = p.join(dir, selfUpdateWindowsExeName);
    if (!File(targetExe).existsSync()) {
      return false;
    }
    await Process.start(
      targetExe,
      args,
      workingDirectory: dir,
      mode: ProcessStartMode.detached,
    );
    return true;
  } catch (_) {
    return false;
  }
}