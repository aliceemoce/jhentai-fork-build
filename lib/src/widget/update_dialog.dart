import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/self_update_service.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/windows_single_instance.dart';
import 'package:url_launcher/url_launcher_string.dart';

/// F121：更新弹窗。Windows 上点击「下载并重启更新」走自更新链路：
/// 后台下载 → SHA256 校验 → 解压到独立版本目录 → 切 `current.json` 指针 →
/// 释放单实例互斥并启动新版本 → 新版本首帧就绪后旧进程退出；失败自动回滚，旧进程继续可用。
class UpdateDialog extends StatefulWidget {
  final String currentVersion;
  final SelfUpdateManifest manifest;

  const UpdateDialog({Key? key, required this.currentVersion, required this.manifest}) : super(key: key);

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  SelfUpdateStage? _stage;
  double _progress = 0;
  bool _restarting = false;
  String? _error;

  bool get _busy => _stage != null;

  String get _latestVersion => 'v${widget.manifest.version}';

  String _progressLabel() {
    if (_restarting) {
      return 'selfUpdateRestarting'.tr;
    }
    switch (_stage) {
      case SelfUpdateStage.downloading:
        return 'selfUpdateDownloading'.tr;
      case SelfUpdateStage.verifying:
        return 'selfUpdateVerifying'.tr;
      case SelfUpdateStage.extracting:
        return 'selfUpdateExtracting'.tr;
      case SelfUpdateStage.ready:
        return 'selfUpdateRestarting'.tr;
      case null:
        return 'selfUpdateDownloadRestart'.tr;
    }
  }

  Future<void> _startSelfUpdate() async {
    if (_busy) {
      return;
    }
    setState(() {
      _stage = SelfUpdateStage.downloading;
      _progress = 0;
      _error = null;
    });
    try {
      final SelfUpdateCurrent installed = await selfUpdateService.downloadAndInstall(
        widget.manifest,
        onStage: (SelfUpdateStage stage, double progress) {
          if (!mounted) {
            return;
          }
          setState(() {
            _stage = stage;
            _progress = progress;
          });
        },
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _restarting = true;
      });
      final bool ok = await selfUpdateService.relaunchToInstalledVersion(
        installed,
        args: stripSelfUpdateHandoffArg(List<String>.from(launchArguments)),
        beforeSpawn: releaseWindowsSingleInstanceForHandoff,
      );
      if (ok) {
        exit(0);
      }
      // 交接失败：旧进程还在跑，重新拿回单实例互斥，提示失败
      acquireWindowsSingleInstance();
      if (!mounted) {
        return;
      }
      setState(() {
        _restarting = false;
        _stage = null;
        _progress = 0;
        _error = 'selfUpdateFailed'.tr;
      });
    } on SelfUpdateException catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _restarting = false;
        _stage = null;
        _progress = 0;
        _error = '${'selfUpdateFailed'.tr}: ${e.message}';
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _restarting = false;
        _stage = null;
        _progress = 0;
        _error = '${'selfUpdateFailed'.tr}: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool canSelfUpdate = Platform.isWindows;
    return AlertDialog(
      title: Text('availableUpdate'.tr),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[Text('${'CurrentVersion'.tr}:'), const SizedBox(height: 6), Text('${'LatestVersion'.tr}:')],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[Text(widget.currentVersion), const SizedBox(height: 6), Text(_latestVersion)],
                ),
              ),
            ],
          ),
          if (widget.manifest.notes.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: SingleChildScrollView(child: Text(widget.manifest.notes.trim(), style: Theme.of(context).textTheme.bodySmall)),
            ),
          ],
          if (_busy) ...<Widget>[
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                Expanded(
                  child: _restarting
                      ? const LinearProgressIndicator()
                      : LinearProgressIndicator(
                          value: _stage == SelfUpdateStage.downloading ? _progress : null,
                        ),
                ),
                const SizedBox(width: 10),
                Text(
                  _stage == SelfUpdateStage.downloading ? '${_progressLabel()} ${(_progress * 100).clamp(0, 100).toStringAsFixed(0)}%' : _progressLabel(),
                ),
              ],
            ),
          ],
          if (_error != null) ...<Widget>[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy
              ? null
              : () {
                  localConfigService.write(configKey: ConfigEnum.dismissVersion, value: _latestVersion);
                  backRoute();
                },
          child: Text('dismiss'.tr),
        ),
        if (!canSelfUpdate)
          TextButton(
            child: Text('check'.tr + ' ->'),
            onPressed: () {
              backRoute();
              launchUrlString(selfUpdateReleasesPageUrl, mode: LaunchMode.externalApplication);
            },
          )
        else
          TextButton(
            child: Text(_progressLabel()),
            onPressed: _busy ? null : _startSelfUpdate,
          ),
      ],
      actionsPadding: const EdgeInsets.only(left: 16, right: 16, top: 8, bottom: 12),
    );
  }
}