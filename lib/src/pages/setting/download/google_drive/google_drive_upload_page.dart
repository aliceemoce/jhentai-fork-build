import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/service/google_drive_auth_service.dart';
import 'package:jhentai/src/service/google_drive_upload_service.dart';
import 'package:jhentai/src/setting/google_drive_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';

/// 设置 → 下载 → Google Drive 上传。
///
/// 提供 Google 登录（OAuth 授权码 + 本机 loopback 回调 / 导入本机已有授权）、
/// 自动上传开关、云端文件夹名、上传队列状态与手动同步入口。
class GoogleDriveUploadPage extends StatelessWidget {
  const GoogleDriveUploadPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text('googleDriveUpload'.tr),
      ),
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 24),
        children: [
          _buildEnableTile(),
          _buildDirectCloudTile(),
          _buildAccountTile(),
          _buildAuthButtons(),
          _buildPendingAuthTile(),
          _buildFolderTile(context),
          _buildMountRootTile(context),
          _buildStatusTile(),
          _buildSyncButtons(),
          _buildHintTile(),
        ],
      ).withListTileTheme(context),
    );
  }

  Widget _buildEnableTile() {
    return Obx(
      () => SwitchListTile(
        title: Text('googleDriveEnableAutoUpload'.tr),
        subtitle: Text('googleDriveEnableAutoUploadHint'.tr),
        value: googleDriveSetting.enableAutoUpload.value,
        onChanged: (bool value) => googleDriveSetting.saveEnableAutoUpload(value),
      ),
    );
  }

  Widget _buildDirectCloudTile() {
    return Obx(
      () => SwitchListTile(
        title: Text('googleDriveDirectCloudDownload'.tr),
        subtitle: Text('googleDriveDirectCloudDownloadHint'.tr),
        value: googleDriveSetting.enableDirectCloudDownload.value,
        onChanged: (bool value) => googleDriveSetting.saveEnableDirectCloudDownload(value),
      ),
    );
  }

  Widget _buildAccountTile() {
    return Obx(
      () => ListTile(
        leading: const Icon(Icons.cloud_outlined),
        title: Text('googleDriveAccount'.tr),
        subtitle: Text(
          googleDriveAuthService.isAuthorized.value
              ? (googleDriveAuthService.email.value.isEmpty ? 'googleDriveAuthorized'.tr : googleDriveAuthService.email.value)
              : 'googleDriveNotLoggedIn'.tr,
        ),
        trailing: Icon(
          googleDriveAuthService.isAuthorized.value ? Icons.check_circle_outline : Icons.error_outline,
          color: googleDriveAuthService.isAuthorized.value ? Colors.green : null,
        ),
      ),
    );
  }

  Widget _buildAuthButtons() {
    return Obx(() {
      final bool authorized = googleDriveAuthService.isAuthorized.value;
      final bool signingIn = googleDriveAuthService.signingIn.value;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (!authorized)
              FilledButton.icon(
                onPressed: signingIn ? null : _signIn,
                icon: signingIn ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.login),
                label: Text('googleDriveLogin'.tr),
              ),
            if (authorized)
              OutlinedButton.icon(
                onPressed: _signOut,
                icon: const Icon(Icons.logout),
                label: Text('googleDriveLogout'.tr),
              ),
            OutlinedButton.icon(
              onPressed: _importLocalCredential,
              icon: const Icon(Icons.file_download_outlined),
              label: Text('googleDriveImportLocalAuth'.tr),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildPendingAuthTile() {
    return Obx(() {
      final String? pendingUrl = googleDriveAuthService.pendingAuthUrl.value;
      if (pendingUrl == null || pendingUrl.isEmpty) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('googleDriveWaitingAuth'.tr),
            const SizedBox(height: 4),
            SelectableText(pendingUrl, style: const TextStyle(fontSize: 12)),
          ],
        ),
      );
    });
  }

  Widget _buildFolderTile(BuildContext context) {
    return Obx(
      () => ListTile(
        leading: const Icon(Icons.folder_outlined),
        title: Text('googleDriveFolderName'.tr),
        subtitle: Text(googleDriveSetting.folderName.value),
        trailing: const Icon(Icons.edit_outlined),
        onTap: () => _editFolderName(context),
      ),
    );
  }

  Widget _buildMountRootTile(BuildContext context) {
    return Obx(
      () => ListTile(
        leading: const Icon(Icons.storage_outlined),
        title: Text('googleDriveMountRootPath'.tr),
        subtitle: Text(googleDriveSetting.mountRootPath.value),
        trailing: const Icon(Icons.edit_outlined),
        onTap: () => _editMountRootPath(context),
      ),
    );
  }

  Widget _buildStatusTile() {
    return Obx(() {
      final GoogleDriveUploadService service = googleDriveUploadService;
      final List<Widget> lines = <Widget>[
        Text('googleDriveStatusSummary'.trParams({
          'uploaded': '${service.uploadedGalleryCount.value}',
          'failed': '${service.failedGalleryCount.value}',
          'pending': '${service.pendingGalleryCount.value}',
          'queued': '${service.queuedGalleryCount.value}',
        })),
        if (service.uploading.value && service.currentGallery.value.isNotEmpty)
          Text('googleDriveUploadingNow'.trParams({'gallery': service.currentGallery.value})),
        if (service.lastError.value != null && service.lastError.value!.isNotEmpty)
          Text(
            service.lastError.value!,
            style: const TextStyle(color: Colors.redAccent, fontSize: 12),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
      ];
      return ListTile(
        leading: const Icon(Icons.cloud_upload_outlined),
        title: Text('googleDriveUploadStatus'.tr),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: lines,
        ),
      );
    });
  }

  Widget _buildSyncButtons() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: _syncAllCompletedGalleries,
            icon: const Icon(Icons.sync),
            label: Text('googleDriveSyncAll'.tr),
          ),
          OutlinedButton.icon(
            onPressed: _retryFailed,
            icon: const Icon(Icons.refresh),
            label: Text('googleDriveRetryFailed'.tr),
          ),
        ],
      ),
    );
  }

  Widget _buildHintTile() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Text(
        'googleDriveLocalKeptHint'.tr,
        style: const TextStyle(fontSize: 12),
      ),
    );
  }

  Future<void> _signIn() async {
    try {
      await googleDriveAuthService.signIn(loginHint: googleDriveAuthService.email.value.isEmpty ? null : googleDriveAuthService.email.value);
      if (googleDriveAuthService.isAuthorized.value) {
        toast('googleDriveLoginSuccess'.tr);
      }
    } catch (e) {
      toast('googleDriveLoginFailed'.trParams({'error': e.toString()}));
    }
  }

  Future<void> _importLocalCredential() async {
    try {
      await googleDriveAuthService.importExistingCredential();
      toast('googleDriveImportSuccess'.tr);
    } catch (e) {
      toast('googleDriveImportFailed'.trParams({'error': e.toString()}));
    }
  }

  Future<void> _signOut() async {
    await googleDriveAuthService.signOut();
    toast('googleDriveLogout'.tr);
  }

  Future<void> _editFolderName(BuildContext context) async {
    final TextEditingController controller = TextEditingController(text: googleDriveSetting.folderName.value);
    final String? result = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text('googleDriveFolderName'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(hintText: GoogleDriveSetting.defaultFolderPath),
            ),
            const SizedBox(height: 8),
            Text('googleDriveFolderNameHint'.tr, style: const TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text('cancel'.tr)),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: Text('googleDriveSave'.tr),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null) {
      await googleDriveSetting.saveFolderName(result);
      toast('googleDriveFolderSaved'.tr);
    }
  }

  Future<void> _editMountRootPath(BuildContext context) async {
    final TextEditingController controller = TextEditingController(text: googleDriveSetting.mountRootPath.value);
    final String? result = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text('googleDriveMountRootPath'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(hintText: GoogleDriveSetting.defaultMountRootPath),
            ),
            const SizedBox(height: 8),
            Text('googleDriveMountRootPathHint'.tr, style: const TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text('cancel'.tr)),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: Text('googleDriveSave'.tr),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null) {
      await googleDriveSetting.saveMountRootPath(result);
      toast('googleDriveMountRootSaved'.tr);
    }
  }

  Future<void> _syncAllCompletedGalleries() async {
    if (!googleDriveAuthService.isAuthorized.value) {
      toast('googleDriveNeedLogin'.tr);
      return;
    }
    try {
      final int added = await googleDriveUploadService.syncAllCompletedGalleries();
      toast('googleDriveSyncAdded'.trParams({'count': '$added'}));
    } catch (e) {
      toast(e.toString());
    }
  }

  Future<void> _retryFailed() async {
    if (!googleDriveAuthService.isAuthorized.value) {
      toast('googleDriveNeedLogin'.tr);
      return;
    }
    try {
      final int count = await googleDriveUploadService.retryFailed();
      toast(count == 0 ? 'googleDriveNoFailed'.tr : 'googleDriveRetryAdded'.trParams({'count': '$count'}));
    } catch (e) {
      toast(e.toString());
    }
  }
}