import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/service/clash_bridge_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';

import '../../../routes/routes.dart';
import '../../../utils/route_util.dart';
import '../../../utils/snack_util.dart';
import '../../../utils/text_input_formatter.dart';
import '../../../utils/toast_util.dart';

class SettingNetworkPage extends StatelessWidget {
  final TextEditingController proxyAddressController = TextEditingController(text: networkSetting.proxyAddress.value);

  SettingNetworkPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(centerTitle: true, title: Text('networkSetting'.tr)),
      body: Obx(() => ListView(
            padding: const EdgeInsets.only(top: 16),
            children: [
              _buildEnableDomainFronting(),
              _buildProxyAddress(),
              _buildPageCacheMaxAge(),
              _buildCacheImageExpireDuration(),
              _buildTimeoutTile(
                context: context,
                title: 'connectTimeout'.tr,
                value: networkSetting.connectTimeout,
                onSave: networkSetting.saveConnectTimeout,
              ),
              _buildTimeoutTile(
                context: context,
                title: 'receiveTimeout'.tr,
                value: networkSetting.receiveTimeout,
                onSave: networkSetting.saveReceiveTimeout,
              ),
              // 多端口代理池是 Windows 桌面端专属能力（读取 Clash Verge 订阅、拉起 mihomo）。
              // Android 等平台没有也不可能有该代理池，不展示入口，避免点进去只看到「仅支持 Windows」。
              if (GetPlatform.isWindows) _buildLocalLinkEntry(context),
              if (GetPlatform.isWindows) _buildNodeStatusEntry(context),
            ],
          ).withListTileTheme(context)),
    );
  }

  Widget _buildEnableDomainFronting() {
    return SwitchListTile(
      title: Text('enableDomainFronting'.tr),
      subtitle: Text('bypassSNIBlocking'.tr),
      value: networkSetting.enableDomainFronting.value,
      onChanged: networkSetting.saveEnableDomainFronting,
    );
  }

  Widget _buildProxyAddress() {
    return ListTile(
      title: Text('proxyAddress'.tr),
      trailing: const Icon(Icons.keyboard_arrow_right).marginOnly(right: 4),
      onTap: () => toRoute(Routes.proxy),
    );
  }

  Widget _buildPageCacheMaxAge() {
    return ListTile(
      title: Text('pageCacheMaxAge'.tr),
      subtitle: Text('pageCacheMaxAgeHint'.tr),
      trailing: DropdownButton<Duration>(
        value: networkSetting.pageCacheMaxAge.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (Duration? newValue) => networkSetting.savePageCacheMaxAge(newValue!),
        items: [
          DropdownMenuItem(child: Text('1m'.tr), value: const Duration(minutes: 1)),
          DropdownMenuItem(child: Text('10m'.tr), value: const Duration(minutes: 10)),
          DropdownMenuItem(child: Text('1h'.tr), value: const Duration(hours: 1)),
          DropdownMenuItem(child: Text('1d'.tr), value: const Duration(days: 1)),
          DropdownMenuItem(child: Text('3d'.tr), value: const Duration(days: 3)),
        ],
      ),
    );
  }

  Widget _buildCacheImageExpireDuration() {
    return ListTile(
      title: Text('cacheImageExpireDuration'.tr),
      subtitle: Text('cacheImageExpireDurationHint'.tr),
      trailing: DropdownButton<Duration>(
        value: networkSetting.cacheImageExpireDuration.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (Duration? newValue) => networkSetting.saveCacheImageExpireDuration(newValue!),
        items: [
          DropdownMenuItem(child: Text('1d'.tr), value: const Duration(days: 1)),
          DropdownMenuItem(child: Text('2d'.tr), value: const Duration(days: 2)),
          DropdownMenuItem(child: Text('3d'.tr), value: const Duration(days: 3)),
          DropdownMenuItem(child: Text('5d'.tr), value: const Duration(days: 5)),
          DropdownMenuItem(child: Text('7d'.tr), value: const Duration(days: 7)),
          DropdownMenuItem(child: Text('14d'.tr), value: const Duration(days: 14)),
          DropdownMenuItem(child: Text('30d'.tr), value: const Duration(days: 30)),
        ],
      ),
    );
  }

  Widget _buildTimeoutTile({
    required BuildContext context,
    required String title,
    required RxInt value,
    required Future<void> Function(int) onSave,
  }) {
    return Obx(
      () => ListTile(
        title: Text(title),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${value.value} ms', style: UIConfig.settingPageListTileTrailingTextStyle(context)),
            const Icon(Icons.keyboard_arrow_right).marginOnly(left: 4),
          ],
        ),
        onTap: () async {
          int? result = await showDialog<int>(
            context: context,
            builder: (context) => _TimeoutSettingDialog(title: title, initialValue: value.value),
          );
          if (result != null) {
            await onSave(result);
            toast('saveSuccess'.tr);
          }
        },
      ),
    );
  }

  /// Clash Bridge 状态显示 + 手动配置入口
  Widget _buildLocalLinkEntry(BuildContext context) {
    return ListenableBuilder(
      listenable: clashBridgeService.notifier,
      builder: (BuildContext context, _) {
        final bool configured = clashBridgeService.configured;
        final String? node = clashBridgeService.currentNode;
        final int? port = clashBridgeService.lastMixedPort;
        final String? transport = clashBridgeService.lastTransport;

        // 状态图标
        final IconData icon;
        final Color iconColor;
        if (configured) {
          icon = Icons.check_circle;
          iconColor = Colors.green;
        } else if (clashBridgeService.lastTransport != null) {
          icon = Icons.warning;
          iconColor = Colors.orange;
        } else {
          icon = Icons.link_off;
          iconColor = Colors.grey;
        }

        // 副标题
        final String? exitIp = clashBridgeService.currentExitIp;
        final int uniqueIps = clashBridgeService.uniqueExitIpCount;
        String subtitle;
        if (configured && node != null) {
          subtitle = '多端口代理池 · 端口 $port · ${_truncate(node, 18)}'
              '${exitIp != null ? ' · IP $exitIp' : ''}'
              '${uniqueIps > 0 ? ' ($uniqueIps 独立IP)' : ''}';
        } else if (port != null) {
          subtitle = '多端口代理池 · 端口 $port · 当前无可用出口（点此重测）';
        } else {
          subtitle = '点击只读加载订阅并启动独立 Mihomo 多端口代理池';
        }

        return ListTile(
          leading: Icon(icon, color: iconColor),
          title: Text('localLinkSetting'.tr),
          subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
          trailing: IconButton(
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => _onTapLocalLink(context),
          ),
          onTap: () => _onTapLocalLink(context),
        );
      },
    );
  }

  String _truncate(String s, int maxLen) {
    if (s.length <= maxLen) return s;
    return '${s.substring(0, maxLen)}…';
  }

  Future<void> _onTapLocalLink(BuildContext context) async {
    // 先刷新状态为“配置中”
    snack('localLinkSetting'.tr, '正在配置...', isShort: true);
    final Map<String, dynamic> result = await clashBridgeService.setupJhentaiOnly();

    if (result['ok'] == true) {
      final String mixedPort = result['mixedPort'].toString();
      final String? node = result['dedicatedNow']?.toString();
      final StringBuffer buf = StringBuffer();
      buf.writeln('localLinkSetupSuccess'.tr);
      buf.writeln();
      buf.writeln('多端口本地端口：$mixedPort');
      buf.writeln('订阅配置：${result['dedicatedGroup']}');
      if (node != null) {
        buf.writeln('当前节点：${_truncate(node, 30)}');
      }
      if (result['exitIp'] != null) {
        buf.writeln('真实出口 IP：${result['exitIp']}');
      }
      if (result['uniqueExitIpCount'] != null && result['nodeCount'] != null) {
        buf.writeln('节点/独立IP：${result['nodeCount']} 节点 / ${result['uniqueExitIpCount']} 独立出口IP');
      }
      snack('success', buf.toString(), isShort: false);
      return;
    }
    final String detail = result['error']?.toString() ?? result.toString();
    snack('localLinkSetupFailed'.tr, detail, isShort: false);
  }

  /// 查看全部代理节点真实可用性、延迟与缓冲恢复时间入口
  Widget _buildNodeStatusEntry(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.speed),
      title: const Text('多端口代理池真实可用测试与状态'),
      subtitle: const Text('并行按当前站点(EX/EH)实测各独立端口真实出口IP、可用性与恢复时间', style: TextStyle(fontSize: 12)),
      trailing: const Icon(Icons.keyboard_arrow_right).marginOnly(right: 4),
      onTap: () => _showNodeStatusDialog(context),
    );
  }

  Future<void> _showNodeStatusDialog(BuildContext context) async {
    Future<Map<String, dynamic>> future = clashBridgeService.probeAllNodesUsability();
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (BuildContext ctx, void Function(VoidCallback) setDialogState) {
            return AlertDialog(
              title: Row(
                children: [
                  const Expanded(child: Text('多端口代理池真实可用测试', style: TextStyle(fontSize: 16))),
                  TextButton.icon(
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('重新实测'),
                    onPressed: () {
                      setDialogState(() {
                        future = clashBridgeService.probeAllNodesUsability();
                      });
                    },
                  ),
                ],
              ),
              content: SizedBox(
                width: 600,
                height: 480,
                child: FutureBuilder<Map<String, dynamic>>(
                  future: future,
                  builder: (BuildContext _, AsyncSnapshot<Map<String, dynamic>> snap) {
                    if (snap.connectionState == ConnectionState.waiting) {
                      return const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(),
                            SizedBox(height: 12),
                            Text('正在并行通过独立端口实测真实出口 IP 与目标站点可用性...'),
                          ],
                        ),
                      );
                    }
                    final Map<String, dynamic> ns = snap.data ?? const <String, dynamic>{};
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
                    final String siteUrl = (ns['siteUrl'] ?? '').toString();
                    final String current = (ns['current'] ?? '').toString();
                    final int? earliestSec = ns['earliestRecoverSeconds'] as int?;
                    final String earliestNode = (ns['earliestRecoverNode'] ?? '').toString();
                    final List<dynamic> rawNodes = (ns['nodes'] as List?) ?? const <dynamic>[];
                    final List<Map<String, dynamic>> realNodes = rawNodes
                        .whereType<Map>()
                        .map((Map m) => Map<String, dynamic>.from(m))
                        .where((Map<String, dynamic> m) => m['isRealNode'] == true)
                        .toList();

                    if (real == 0) {
                      return const Center(child: Text('代理池中暂无真实节点（可能 Clash Verge 订阅为空或未找到内核）。'));
                    }

                    final List<String> summaryParts = <String>[
                      '真可用 $avail节点/$availIps IP',
                      if (unverified > 0) '待验 $unverified',
                      'Sad Panda $sadPanda',
                      'error $err',
                      '缓冲中 $buffering节点/$bufferingIps IP',
                    ];

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (siteUrl.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              '实测站点：$siteUrl（点击真可用节点可直接切换端口）',
                              style: const TextStyle(fontSize: 12, color: Colors.grey),
                            ),
                          ),
                        Text(
                          '${summaryParts.join(' · ')}（共 $real 节点 / $uniqueIps 个独立出口 IP）',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (allUnavailable)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              '当前所有 $real 节点($uniqueIps 个独立出口 IP)均不可用（全在 Sad Panda、缓冲或 error）'
                              '${(earliestSec != null && earliestSec > 0) ? '｜最早恢复「$earliestNode」剩 ${_formatRemaining(earliestSec)}' : ''}',
                              style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                            ),
                          )
                        else if (earliestSec != null && earliestSec > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              '最早恢复缓冲节点：「$earliestNode」剩 ${_formatRemaining(earliestSec)}',
                              style: const TextStyle(fontSize: 12, color: Colors.orange),
                            ),
                          ),
                        const Divider(height: 16),
                        Expanded(
                          child: ListView.separated(
                            itemCount: realNodes.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, int index) {
                              final Map<String, dynamic> item = realNodes[index];
                              final String name = (item['name'] ?? '').toString();
                              final int? localPort = item['localPort'] as int?;
                              final String? exitIp = item['exitIp']?.toString();
                              final String protocol = (item['protocol'] ?? '').toString();
                              final String state = (item['state'] ?? 'unknown').toString();
                              final int delayMs = (item['delayMs'] as int?) ?? -1;
                              final int remSec = (item['recoverRemainingSeconds'] as int?) ?? 0;
                              final String? recoverUntilIso = item['recoverUntil']?.toString();
                              final bool isCurrent = name == current;

                              final String stateText;
                              final Color stateColor;
                              if (state == 'buffering') {
                                stateText = '缓冲中 剩${_formatRemaining(remSec)} (${_formatClock(recoverUntilIso)})';
                                stateColor = Colors.orange;
                              } else if (state == 'sad_panda') {
                                stateText = 'Sad Panda (不可用)';
                                stateColor = Colors.deepOrange;
                              } else if (state == 'error') {
                                stateText = 'error (不可达)';
                                stateColor = Colors.redAccent;
                              } else if (state == 'available') {
                                stateText = '真可用 (${delayMs}ms)';
                                stateColor = Colors.green;
                              } else if (state == 'unverified') {
                                stateText = '待验';
                                stateColor = Colors.blueGrey;
                              } else {
                                stateText = '未探测';
                                stateColor = Colors.grey;
                              }

                              final String metaLine = <String>[
                                if (localPort != null) ':$localPort',
                                if (protocol.isNotEmpty) protocol,
                                if (exitIp != null && exitIp.isNotEmpty) '出口 $exitIp' else '出口IP未解析',
                              ].join(' · ');

                              return ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                                leading: Icon(
                                  isCurrent ? Icons.radio_button_checked : Icons.circle_outlined,
                                  size: 18,
                                  color: isCurrent ? Theme.of(ctx).colorScheme.primary : stateColor,
                                ),
                                title: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                                  ),
                                ),
                                subtitle: metaLine.isNotEmpty
                                    ? Text(metaLine, style: const TextStyle(fontSize: 11, color: Colors.grey))
                                    : null,
                                trailing: Text(
                                  stateText,
                                  style: TextStyle(fontSize: 12, color: stateColor),
                                ),
                                onTap: state == 'available'
                                    ? () async {
                                        final bool ok = await clashBridgeService.selectNodeByName(name);
                                        if (ok) {
                                          setDialogState(() {
                                            future = clashBridgeService.buildNodeStates(refreshDelays: false);
                                          });
                                          snack('success', '已切换到 $name (:$localPort)', isShort: true);
                                        }
                                      }
                                    : null,
                              );
                            },
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: Navigator.of(dialogContext).pop,
                  child: Text('OK'.tr),
                ),
              ],
            );
          },
        );
      },
    );
  }

  static String _formatRemaining(int totalSeconds) {
    if (totalSeconds <= 0) {
      return '0秒';
    }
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

  static String _formatClock(String? iso) {
    if (iso == null || iso.isEmpty) {
      return '--:--';
    }
    final DateTime? dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) {
      return '--:--';
    }
    final String hh = dt.hour.toString().padLeft(2, '0');
    final String mm = dt.minute.toString().padLeft(2, '0');
    final String ss = dt.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }
}

class _TimeoutSettingDialog extends StatefulWidget {
  final String title;
  final int initialValue;

  const _TimeoutSettingDialog({Key? key, required this.title, required this.initialValue}) : super(key: key);

  @override
  State<_TimeoutSettingDialog> createState() => _TimeoutSettingDialogState();
}

class _TimeoutSettingDialogState extends State<_TimeoutSettingDialog> {
  static const int min = 0;
  static const int max = 60000;
  static const int step = 500;

  late int value;
  late final TextEditingController controller;

  @override
  void initState() {
    super.initState();
    value = widget.initialValue.clamp(min, max);
    controller = TextEditingController(text: value.toString());
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text('$value', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
                const SizedBox(width: 4),
                Text('ms', style: TextStyle(fontSize: 14, color: Theme.of(context).hintColor)),
              ],
            ),
            Slider(
              value: value.toDouble(),
              min: min.toDouble(),
              max: max.toDouble(),
              divisions: (max - min) ~/ step,
              label: '$value ms',
              onChanged: (double v) => _setValue(v.round()),
            ),
            TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                IntRangeTextInputFormatter(minValue: min, maxValue: max),
              ],
              decoration: InputDecoration(
                isDense: true,
                suffixText: 'ms',
                errorText: _hasError() ? 'invalid'.tr : null,
              ),
              onSubmitted: (String text) => _confirm(),
              onChanged: (String text) {
                int? parsed = _parse();
                if (parsed != null) {
                  setState(() => value = parsed);
                }
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: backRoute, child: Text('cancel'.tr)),
        TextButton(onPressed: _confirm, child: Text('OK'.tr)),
      ],
    );
  }

  int? _parse() {
    int? parsed = int.tryParse(controller.text);
    if (parsed == null || parsed < min || parsed > max) {
      return null;
    }
    return parsed;
  }

  bool _hasError() => controller.text.isNotEmpty && _parse() == null;

  void _setValue(int newValue) {
    setState(() {
      value = newValue;
      controller.text = newValue.toString();
    });
  }

  void _confirm() {
    int? parsed = _parse();
    if (parsed == null) {
      return;
    }
    backRoute(result: parsed);
  }
}
