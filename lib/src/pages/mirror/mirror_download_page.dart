import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/download_storage_banner.dart';

class MirrorDownloadPage extends StatefulWidget {
  const MirrorDownloadPage({super.key});

  @override
  State<MirrorDownloadPage> createState() => _MirrorDownloadPageState();
}

class _MirrorDownloadPageState extends State<MirrorDownloadPage> {
  bool _probingAll = false;

  String? _sampleGalleryUrl() {
    if (galleryDownloadService.galleries.isEmpty) {
      return null;
    }
    for (final gallery in galleryDownloadService.galleries) {
      if (gallery.galleryUrl.isNotEmpty) {
        return gallery.galleryUrl;
      }
    }
    return null;
  }

  Future<void> _probeAll() async {
    if (_probingAll) {
      return;
    }
    setState(() => _probingAll = true);
    try {
      await mirrorDownloadService.probeAllMirrors(sampleGalleryUrl: _sampleGalleryUrl());
      toast('镜像站全部实测完成');
    } finally {
      if (mounted) {
        setState(() => _probingAll = false);
      }
    }
  }

  Future<void> _showMirrorEditor({MirrorSiteConfig? existing}) async {
    final bool isEdit = existing != null;
    final TextEditingController nameCtrl = TextEditingController(text: existing?.name ?? '');
    final TextEditingController urlCtrl = TextEditingController(text: existing?.baseUrl ?? '');
    bool enabled = existing?.enabled ?? true;
    bool useProxy = existing?.useProxy ?? false;
    String? errorText;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (BuildContext context, void Function(void Function()) setDialogState) {
            return AlertDialog(
              title: Text(isEdit ? '编辑镜像站' : '添加镜像站'),
              content: SizedBox(
                width: 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: '名称（可选）',
                        hintText: '例如：月岛镜像',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: urlCtrl,
                      decoration: InputDecoration(
                        labelText: '镜像地址 (URL)',
                        hintText: 'https://ex.moonchan.xyz',
                        border: const OutlineInputBorder(),
                        errorText: errorText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('直连镜像（不走代理池）'),
                      subtitle: const Text('推荐开启，直接访问可免占代理出口额度'),
                      value: !useProxy,
                      onChanged: (bool direct) => setDialogState(() => useProxy = !direct),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('立即启用'),
                      value: enabled,
                      onChanged: (bool val) => setDialogState(() => enabled = val),
                    ),
                  ],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: Text('cancel'.tr),
                ),
                FilledButton(
                  onPressed: () {
                    final String normalized = MirrorSiteConfig.normalizeBaseUrl(urlCtrl.text);
                    final Uri? uri = Uri.tryParse(normalized);
                    if (uri == null ||
                        !(uri.scheme == 'http' || uri.scheme == 'https') ||
                        uri.host.isEmpty) {
                      setDialogState(() {
                        errorText = '请输入合法的 http:// 或 https:// 镜像域名';
                      });
                      return;
                    }
                    Navigator.of(dialogContext).pop(true);
                  },
                  child: Text('OK'.tr),
                ),
              ],
            );
          },
        );
      },
    );

    if (confirmed != true) {
      return;
    }

    final String normalizedUrl = MirrorSiteConfig.normalizeBaseUrl(urlCtrl.text);
    final String finalName = nameCtrl.text.trim().isNotEmpty
        ? nameCtrl.text.trim()
        : (Uri.tryParse(normalizedUrl)?.host ?? normalizedUrl);

    if (isEdit) {
      await mirrorDownloadSetting.updateMirror(
        existing.copyWith(
          name: finalName,
          baseUrl: normalizedUrl,
          enabled: enabled,
          useProxy: useProxy,
          lastStatus: normalizedUrl != existing.baseUrl ? MirrorProbeStatus.untested : null,
          clearLatency: normalizedUrl != existing.baseUrl,
          clearDetail: normalizedUrl != existing.baseUrl,
          clearCheckedAt: normalizedUrl != existing.baseUrl,
        ),
      );
    } else {
      await mirrorDownloadSetting.addMirror(
        name: finalName,
        baseUrl: normalizedUrl,
        enabled: enabled,
        useProxy: useProxy,
      );
    }
  }

  Future<void> _confirmDelete(MirrorSiteConfig mirror) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('删除镜像站'),
        content: Text('确定删除「${mirror.name}」(${mirror.baseUrl}) 吗？'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await mirrorDownloadSetting.deleteMirror(mirror.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('mirrorDownload'.tr),
        actions: <Widget>[
          TextButton.icon(
            onPressed: _probingAll ? null : _probeAll,
            icon: _probingAll
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.network_check),
            label: Text(_probingAll ? '实测中...' : '一键实测全部'),
          ),
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: () => _showMirrorEditor(),
              icon: const Icon(Icons.add),
              label: const Text('添加镜像'),
            ),
          ),
        ],
      ),
      body: Obx(() {
        final bool globalEnabled = mirrorDownloadSetting.enableMirrorDownload.value;
        final bool fallbackEnabled = mirrorDownloadSetting.fallbackToOriginOnFailure.value;
        final List<MirrorSiteConfig> mirrors = mirrorDownloadSetting.mirrors.toList();
        final int hits = mirrorDownloadService.mirrorHits.value;
        final int fallbacks = mirrorDownloadService.mirrorFallbacks.value;
        final String? activeName = mirrorDownloadService.lastUsedMirrorName.value;
        final String? lastErr = mirrorDownloadService.lastError.value;

        return ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            const DownloadStorageBanner(),
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(Icons.info_outline, size: 18, color: theme.colorScheme.primary),
                          const SizedBox(width: 8),
                          const Expanded(
                            child: Text(
                              '开启后：第 1、2 步（画廊目录与单页取链）通过独立真直连通道直接请求镜像站（绕开 Clash TUN/Fake-IP），零原站流量与频率消耗；\n'
                              '第 3 步（*.hath.network 图片）本身无 E 站 IP 限制：先走真直连，直连不上的海外高端口自动走可达代理节点加速，'
                              '若单个 H@H 节点坏掉直接回镜像用 ?nl= 换下一个图源。默认关闭「回退原站」，全程不碰 ExHentai 配额与 IP 限制。',
                              style: TextStyle(fontSize: 13),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SwitchListTile(
                      title: const Text('全局启用镜像优先下载'),
                      subtitle: const Text('仅作用于画廊下载流程（先读镜像目录与图页，再直连下载图片）'),
                      value: globalEnabled,
                      onChanged: (bool v) => mirrorDownloadSetting.saveEnableMirrorDownload(v),
                    ),
                    SwitchListTile(
                      title: const Text('镜像不可用时自动回退原站'),
                      subtitle: const Text('所有已启用镜像超时/拦截/404 时无缝回退 E-Hentai/ExHentai 原通道'),
                      value: fallbackEnabled,
                      onChanged: (bool v) => mirrorDownloadSetting.saveFallbackToOriginOnFailure(v),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          Chip(
                            avatar: const Icon(Icons.bolt, size: 16),
                            label: Text('镜像命中：$hits'),
                          ),
                          Chip(
                            avatar: const Icon(Icons.alt_route, size: 16),
                            label: Text('回退原站：$fallbacks'),
                          ),
                          if (activeName != null && activeName.isNotEmpty)
                            Chip(
                              avatar: const Icon(Icons.check_circle_outline, size: 16),
                              label: Text('最近使用：$activeName'),
                            ),
                        ],
                      ),
                    ),
                    if (lastErr != null && lastErr.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text(
                          '最近镜像提示：$lastErr',
                          style: TextStyle(color: theme.colorScheme.error, fontSize: 12),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Text(
                '镜像站列表（按从上到下优先级依次尝试，绝不发送原站账号 Cookie）',
                style: theme.textTheme.titleSmall,
              ),
            ),
            if (mirrors.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('暂无镜像站，请点击右上角「添加镜像」')),
                ),
              ),
            for (int i = 0; i < mirrors.length; i++)
              _buildMirrorCard(context, mirrors[i], i, mirrors.length),
          ],
        );
      }),
    );
  }

  Widget _buildMirrorCard(
    BuildContext context,
    MirrorSiteConfig mirror,
    int index,
    int totalCount,
  ) {
    final ThemeData theme = Theme.of(context);
    final _StatusVisual badge = _statusVisual(context, mirror);
    final String? checkedStr = mirror.lastCheckedAt == null
        ? null
        : DateFormat('HH:mm:ss').format(mirror.lastCheckedAt!.toLocal());

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '#${index + 1}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        mirror.name,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      SelectableText(
                        mirror.baseUrl,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: badge.bg,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    badge.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: badge.fg,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Switch(
                  value: mirror.enabled,
                  onChanged: (bool val) => mirrorDownloadSetting.toggleMirrorEnabled(mirror.id, val),
                ),
              ],
            ),
            if ((mirror.lastDetail ?? '').isNotEmpty || checkedStr != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '${mirror.lastDetail ?? ''}${checkedStr != null ? ' · 探测于 $checkedStr' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                ActionChip(
                  avatar: Icon(
                    mirror.useProxy ? Icons.vpn_lock : Icons.public,
                    size: 16,
                  ),
                  label: Text(mirror.useProxy ? '通道：走活跃代理端口' : '通道：直连（免占代理）'),
                  onPressed: () =>
                      mirrorDownloadSetting.toggleMirrorUseProxy(mirror.id, !mirror.useProxy),
                ),
                OutlinedButton.icon(
                  onPressed: mirror.lastStatus == MirrorProbeStatus.probing
                      ? null
                      : () => mirrorDownloadService.probeMirror(
                            mirror,
                            sampleGalleryUrl: _sampleGalleryUrl(),
                          ),
                  icon: const Icon(Icons.speed, size: 16),
                  label: const Text('真可用实测'),
                ),
                IconButton(
                  tooltip: '上移优先级',
                  onPressed: index > 0 ? () => mirrorDownloadSetting.moveMirror(index, index - 1) : null,
                  icon: const Icon(Icons.arrow_upward, size: 18),
                ),
                IconButton(
                  tooltip: '下移优先级',
                  onPressed: index < totalCount - 1
                      ? () => mirrorDownloadSetting.moveMirror(index, index + 1)
                      : null,
                  icon: const Icon(Icons.arrow_downward, size: 18),
                ),
                IconButton(
                  tooltip: '编辑',
                  onPressed: () => _showMirrorEditor(existing: mirror),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                ),
                IconButton(
                  tooltip: '删除',
                  onPressed: () => _confirmDelete(mirror),
                  icon: const Icon(Icons.delete_outline, size: 18),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  _StatusVisual _statusVisual(BuildContext context, MirrorSiteConfig mirror) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    switch (mirror.lastStatus) {
      case MirrorProbeStatus.available:
        final String lat = mirror.lastLatencyMs != null ? ' · ${mirror.lastLatencyMs}ms' : '';
        return _StatusVisual(
          label: '真可用$lat',
          bg: Colors.green.withValues(alpha: 0.16),
          fg: Colors.green.shade800,
        );
      case MirrorProbeStatus.probing:
        return _StatusVisual(
          label: '探测中...',
          bg: cs.primaryContainer,
          fg: cs.onPrimaryContainer,
        );
      case MirrorProbeStatus.challenge:
        return _StatusVisual(
          label: 'Cloudflare 拦截',
          bg: Colors.orange.withValues(alpha: 0.18),
          fg: Colors.orange.shade900,
        );
      case MirrorProbeStatus.invalid:
        return _StatusVisual(
          label: '非有效镜像',
          bg: Colors.deepOrange.withValues(alpha: 0.16),
          fg: Colors.deepOrange.shade900,
        );
      case MirrorProbeStatus.error:
        return _StatusVisual(
          label: '连接失败',
          bg: cs.errorContainer,
          fg: cs.onErrorContainer,
        );
      case MirrorProbeStatus.untested:
        return _StatusVisual(
          label: '未测试',
          bg: cs.surfaceContainerHighest,
          fg: cs.onSurfaceVariant,
        );
    }
  }
}

class _StatusVisual {
  const _StatusVisual({
    required this.label,
    required this.bg,
    required this.fg,
  });

  final String label;
  final Color bg;
  final Color fg;
}
