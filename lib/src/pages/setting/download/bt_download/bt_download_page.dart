import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/model/bt_task_state.dart';
import 'package:jhentai/src/service/bt_download_service.dart';
import 'package:jhentai/src/setting/bt_download_setting.dart';

/// 设置 → 下载 → BT 种子优先下载（F58）。
///
/// 提供：种子优先开关、未完成回退天数（1 天 / 3 天）、aria2 引擎状态与当前 BT 任务进度。
class BtDownloadPage extends StatelessWidget {
  const BtDownloadPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text('btDownload'.tr),
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 24),
        children: [
          _buildEnableTile(),
          _buildFallbackDaysTile(),
          _buildMaxStagingTile(),
          _buildGitHubRelayTile(context),
          _buildEngineStatusTile(),
          _buildActiveTasksTile(),
          _buildHintTile(),
        ],
      ).withListTileTheme(context),
    );
  }

  Widget _buildEnableTile() {
    return Obx(
      () => SwitchListTile(
        title: Text('btEnableTorrentFirst'.tr),
        subtitle: Text('btEnableTorrentFirstHint'.tr),
        value: btDownloadSetting.enableTorrentFirst.value,
        onChanged: (bool value) => btDownloadSetting.saveEnableTorrentFirst(value),
      ),
    );
  }

  Widget _buildFallbackDaysTile() {
    return Obx(
      () => ListTile(
        leading: const Icon(Icons.timer_outlined),
        title: Text('btFallbackDays'.tr),
        subtitle: Text('btFallbackDaysHint'.tr),
        trailing: DropdownButton<int>(
          value: btDownloadSetting.fallbackDays.value,
          underline: const SizedBox.shrink(),
          items: BtDownloadSetting.allowedFallbackDays
              .map((int days) => DropdownMenuItem<int>(
                    value: days,
                    child: Text(days == 1 ? 'btFallback1Day'.tr : 'btFallback3Days'.tr),
                  ))
              .toList(),
          onChanged: (int? days) {
            if (days != null) {
              btDownloadSetting.saveFallbackDays(days);
            }
          },
        ),
      ),
    );
  }

  Widget _buildMaxStagingTile() {
    return Obx(
      () => ListTile(
        leading: const Icon(Icons.sd_storage_outlined),
        title: Text('btMaxStaging'.tr),
        subtitle: Text('btMaxStagingHint'.tr),
        trailing: DropdownButton<int>(
          value: btDownloadSetting.maxStagingGB.value,
          underline: const SizedBox.shrink(),
          items: BtDownloadSetting.allowedMaxStagingGB
              .map((int gb) => DropdownMenuItem<int>(
                    value: gb,
                    child: Text(gb == 0 ? 'btMaxStagingUnlimited'.tr : '$gb GB'),
                  ))
              .toList(),
          onChanged: (int? gb) {
            if (gb != null) {
              btDownloadSetting.saveMaxStagingGB(gb);
            }
          },
        ),
      ),
    );
  }

  Widget _buildGitHubRelayTile(BuildContext context) {
    return Obx(
      () => Column(
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.cloud_sync_outlined),
            title: Text('btGitHubRelay'.tr),
            subtitle: Text('btGitHubRelayHint'.tr),
            value: btDownloadSetting.enableGitHubBtRelay.value,
            onChanged: (bool value) => btDownloadSetting.saveEnableGitHubBtRelay(value),
          ),
          if (btDownloadSetting.enableGitHubBtRelay.value) ...[
            _buildEditableSetting(
              context,
              icon: Icons.code,
              title: 'btGitHubRelayRepo'.tr,
              value: btDownloadSetting.githubRelayRepo.value,
              onSave: btDownloadSetting.saveGitHubRelayRepo,
            ),
            _buildEditableSetting(
              context,
              icon: Icons.account_tree_outlined,
              title: 'btGitHubRelayWorkflow'.tr,
              value: btDownloadSetting.githubRelayWorkflow.value,
              onSave: btDownloadSetting.saveGitHubRelayWorkflow,
            ),
            _buildEditableSetting(
              context,
              icon: Icons.call_split,
              title: 'btGitHubRelayRef'.tr,
              value: btDownloadSetting.githubRelayRef.value,
              onSave: btDownloadSetting.saveGitHubRelayRef,
            ),
            _buildEditableSetting(
              context,
              icon: Icons.key_outlined,
              title: 'btGitHubRelayToken'.tr,
              value: btDownloadSetting.githubRelayToken.value,
              obscure: true,
              onSave: btDownloadSetting.saveGitHubRelayToken,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEditableSetting(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String value,
    required Future<void> Function(String) onSave,
    bool obscure = false,
  }) {
    return ListTile(
      dense: true,
      leading: Icon(icon, size: 20),
      title: Text(title, style: const TextStyle(fontSize: 14)),
      subtitle: Text(
        obscure && value.isNotEmpty ? '••••••••' : (value.isEmpty ? '-' : value),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: const Icon(Icons.edit_outlined, size: 18),
      onTap: () => _showEditSettingDialog(context, title, value, onSave, obscure: obscure),
    );
  }

  Future<void> _showEditSettingDialog(
    BuildContext context,
    String title,
    String initialValue,
    Future<void> Function(String) onSave, {
    bool obscure = false,
  }) async {
    final TextEditingController controller = TextEditingController(text: initialValue);
    final String? result = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          obscureText: obscure,
          decoration: InputDecoration(hintText: title),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null) {
      await onSave(result);
    }
  }

  Widget _buildEngineStatusTile() {
    return Obx(() {
      final bool running = btDownloadService.aria2Running.value;
      final String version = btDownloadService.aria2Version.value;
      final String? error = btDownloadService.lastError.value;
      return ListTile(
        leading: Icon(
          running ? Icons.check_circle_outline : Icons.power_settings_new,
          color: running ? Colors.green : null,
        ),
        title: Text('btEngineStatus'.tr),
        subtitle: Text(
          running
              ? 'btEngineReady'.trParams({'version': version})
              : (error == null ? 'btEngineIdle'.tr : 'btEngineIdle'.tr + '\n$error'),
        ),
      );
    });
  }

  Widget _buildActiveTasksTile() {
    return Obx(() {
      // 订阅刷新信号
      btDownloadService.progressRevision.value;
      final List<BtTaskState> tasks = btDownloadService.tasks.values.toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            leading: const Icon(Icons.swap_vert_circle_outlined),
            title: Text('btActiveTasks'.tr),
            subtitle: Text(tasks.isEmpty ? 'btNoActiveTask'.tr : '${tasks.length}'),
          ),
          for (final BtTaskState task in tasks)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 32, right: 16),
              title: Text(task.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${task.statusText} · ${(task.progress * 100).toStringAsFixed(1)}% · ${_formatBytes(task.downloadSpeed)}/s'
                ' · ${(task.totalBytes > 0 ? _formatBytes(task.completedBytes) : '-')}/${task.totalBytes > 0 ? _formatBytes(task.totalBytes) : '-'}',
              ),
            ),
        ],
      );
    });
  }

  Widget _buildHintTile() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Text(
        'btHint'.tr,
        style: const TextStyle(fontSize: 12, color: Colors.grey),
      ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) {
      return '$bytes B';
    }
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}
