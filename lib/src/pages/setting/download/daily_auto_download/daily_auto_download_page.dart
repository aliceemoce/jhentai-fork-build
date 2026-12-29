import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/daily_auto_download_run_source.dart';
import 'package:jhentai/src/model/daily_auto_download_profile.dart';
import 'package:jhentai/src/model/daily_auto_download_search_filters.dart';
import 'package:jhentai/src/service/daily_auto_download_service.dart';
import 'package:jhentai/src/setting/daily_auto_download_setting.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';

/// Remote-control bridge: open keyword profile edit dialog when page is mounted.
class DailyAutoDownloadPageBridge {
  static Future<void> Function(int index)? openProfileEdit;
}

class DailyAutoDownloadPage extends StatefulWidget {
  const DailyAutoDownloadPage({super.key});

  @override
  State<DailyAutoDownloadPage> createState() => _DailyAutoDownloadPageState();
}

class _DailyAutoDownloadPageState extends State<DailyAutoDownloadPage> {
  final ScrollController scrollController = ScrollController();
  bool running = false;
  late final TextEditingController pageAtLeastController;
  late final TextEditingController pageAtMostController;

  @override
  void initState() {
    super.initState();
    pageAtLeastController = TextEditingController(
      text: dailyAutoDownloadSetting.pageAtLeast.value?.toString() ?? '',
    );
    pageAtMostController = TextEditingController(
      text: dailyAutoDownloadSetting.pageAtMost.value?.toString() ?? '',
    );
    DailyAutoDownloadPageBridge.openProfileEdit = _openProfileEditByIndex;
  }

  Future<void> _openProfileEditByIndex(int index) async {
    if (!mounted) {
      return;
    }
    final profiles = dailyAutoDownloadSetting.profiles;
    if (index < 0 || index >= profiles.length) {
      return;
    }
    await _showProfileDialog(profile: profiles[index], editIndex: index);
  }

  @override
  void dispose() {
    if (DailyAutoDownloadPageBridge.openProfileEdit == _openProfileEditByIndex) {
      DailyAutoDownloadPageBridge.openProfileEdit = null;
    }
    scrollController.dispose();
    pageAtLeastController.dispose();
    pageAtMostController.dispose();
    super.dispose();
  }

  String _profileKeyword(DailyAutoDownloadProfile profile) {
    if (profile.keyword?.trim().isNotEmpty == true) {
      return profile.keyword!.trim();
    }
    if (profile.tags.isNotEmpty) {
      return profile.tags.map((t) => '${t.namespace}:"${t.key}\$"').join('  ');
    }
    return profile.name;
  }

  bool _hasDuplicateKeyword(String keyword, {int? excludeIndex}) {
    final normalized = keyword.trim().toLowerCase();
    for (var i = 0; i < dailyAutoDownloadSetting.profiles.length; i++) {
      if (excludeIndex != null && i == excludeIndex) {
        continue;
      }
      if (_profileKeyword(dailyAutoDownloadSetting.profiles[i]).trim().toLowerCase() == normalized) {
        return true;
      }
    }
    return false;
  }

  Future<void> _showProfileDialog({DailyAutoDownloadProfile? profile, int? editIndex}) async {
    final isEdit = profile != null && editIndex != null;
    final nameController = TextEditingController(text: profile?.name ?? '');
    final keywordController = TextEditingController(text: profile != null ? _profileKeyword(profile) : '');
    final draftFilters = isEdit ? profile.filters.copy() : dailyAutoDownloadSetting.getDefaultFilters().copy();
    final dialogPageAtLeast = TextEditingController(text: draftFilters.pageAtLeast?.toString() ?? '');
    final dialogPageAtMost = TextEditingController(text: draftFilters.pageAtMost?.toString() ?? '');
    var workingFilters = draftFilters;
    String? errorText;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            void updateFilters(DailyAutoDownloadSearchFilters next) {
              setDialogState(() => workingFilters = next);
            }

            return AlertDialog(
              title: Text(isEdit ? 'dailyAutoDownloadEditProfile'.tr : 'dailyAutoDownloadAddProfile'.tr),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextField(
                        controller: nameController,
                        decoration: InputDecoration(
                          labelText: 'dailyAutoDownloadProfileName'.tr,
                        ),
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: keywordController,
                        decoration: InputDecoration(
                          labelText: 'dailyAutoDownloadKeyword'.tr,
                          errorText: errorText,
                        ),
                        minLines: 1,
                        maxLines: 3,
                      ),
                      const Divider(height: 24),
                      Text(
                        'dailyAutoDownloadProfileFilters'.tr,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 8),
                      _buildPageRangeRow(
                        context: context,
                        atLeastController: dialogPageAtLeast,
                        atMostController: dialogPageAtMost,
                        onAtLeastChanged: (value) {
                          final parsed = value.isEmpty ? null : int.tryParse(value);
                          updateFilters(
                            workingFilters.copyWith(
                              pageAtLeast: parsed,
                              clearPageAtLeast: parsed == null,
                            ),
                          );
                        },
                        onAtMostChanged: (value) {
                          final parsed = value.isEmpty ? null : int.tryParse(value);
                          updateFilters(
                            workingFilters.copyWith(
                              pageAtMost: parsed,
                              clearPageAtMost: parsed == null,
                            ),
                          );
                        },
                      ),
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('minimumRating'.tr),
                        trailing: SizedBox(
                          width: 50,
                          child: DropdownButton<int>(
                            value: workingFilters.minimumRating,
                            elevation: 4,
                            onChanged: (int? newValue) {
                              if (newValue != null) {
                                updateFilters(workingFilters.copyWith(minimumRating: newValue));
                              }
                            },
                            items: const [
                              DropdownMenuItem(child: Text('1'), value: 1),
                              DropdownMenuItem(child: Text('2'), value: 2),
                              DropdownMenuItem(child: Text('3'), value: 3),
                              DropdownMenuItem(child: Text('4'), value: 4),
                              DropdownMenuItem(child: Text('5'), value: 5),
                            ],
                          ),
                        ),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('onlySearchExpungedGalleries'.tr),
                        value: workingFilters.onlySearchExpungedGalleries,
                        onChanged: (v) =>
                            updateFilters(workingFilters.copyWith(onlySearchExpungedGalleries: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('onlyShowGalleriesWithTorrents'.tr),
                        value: workingFilters.onlyShowGalleriesWithTorrents,
                        onChanged: (v) =>
                            updateFilters(workingFilters.copyWith(onlyShowGalleriesWithTorrents: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('onlySingleParody'.tr),
                        value: workingFilters.onlySingleParody,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(onlySingleParody: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('disableFilterForUploader'.tr),
                        value: workingFilters.disableFilterForUploader,
                        onChanged: (v) =>
                            updateFilters(workingFilters.copyWith(disableFilterForUploader: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('disableFilterForTags'.tr),
                        value: workingFilters.disableFilterForTags,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(disableFilterForTags: v)),
                      ),
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('category'.tr),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Doujinshi'),
                        value: workingFilters.includeDoujinshi,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeDoujinshi: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Manga'),
                        value: workingFilters.includeManga,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeManga: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Artist CG'),
                        value: workingFilters.includeArtistCG,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeArtistCG: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Game CG'),
                        value: workingFilters.includeGameCg,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeGameCg: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Western'),
                        value: workingFilters.includeWestern,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeWestern: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Non-H'),
                        value: workingFilters.includeNonH,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeNonH: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Image Set'),
                        value: workingFilters.includeImageSet,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeImageSet: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Cosplay'),
                        value: workingFilters.includeCosplay,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeCosplay: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Asian Porn'),
                        value: workingFilters.includeAsianPorn,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeAsianPorn: v)),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Misc'),
                        value: workingFilters.includeMisc,
                        onChanged: (v) => updateFilters(workingFilters.copyWith(includeMisc: v)),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: Text('cancel'.tr),
                ),
                TextButton(
                  onPressed: () {
                    final keyword = keywordController.text.trim();
                    if (keyword.isEmpty) {
                      setDialogState(() => errorText = 'dailyAutoDownloadKeywordRequired'.tr);
                      return;
                    }
                    if (_hasDuplicateKeyword(keyword, excludeIndex: editIndex)) {
                      setDialogState(() => errorText = 'dailyAutoDownloadDuplicateKeyword'.tr);
                      return;
                    }
                    final atLeast = dialogPageAtLeast.text.isEmpty ? null : int.tryParse(dialogPageAtLeast.text);
                    final atMost = dialogPageAtMost.text.isEmpty ? null : int.tryParse(dialogPageAtMost.text);
                    workingFilters = workingFilters.copyWith(
                      pageAtLeast: atLeast,
                      pageAtMost: atMost,
                      clearPageAtLeast: atLeast == null,
                      clearPageAtMost: atMost == null,
                    );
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

    if (saved != true || !mounted) {
      nameController.dispose();
      keywordController.dispose();
      dialogPageAtLeast.dispose();
      dialogPageAtMost.dispose();
      return;
    }

    final keyword = keywordController.text.trim();
    final name = nameController.text.trim().isNotEmpty ? nameController.text.trim() : keyword;
    nameController.dispose();
    keywordController.dispose();
    dialogPageAtLeast.dispose();
    dialogPageAtMost.dispose();

    final updated = List<DailyAutoDownloadProfile>.from(dailyAutoDownloadSetting.profiles);
    final newProfile = DailyAutoDownloadProfile(
      name: name,
      keyword: keyword,
      filters: workingFilters.copy(),
    );
    if (isEdit) {
      updated[editIndex] = newProfile;
    } else {
      updated.add(newProfile);
    }
    await dailyAutoDownloadSetting.saveProfiles(updated);
  }

  Future<void> _deleteProfile(int index) async {
    final profile = dailyAutoDownloadSetting.profiles[index];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => EHDialog(
        title: 'dailyAutoDownloadDeleteProfile'.tr,
        content: '${profile.name}\n${_profileKeyword(profile)}',
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final updated = List<DailyAutoDownloadProfile>.from(dailyAutoDownloadSetting.profiles)..removeAt(index);
    await dailyAutoDownloadSetting.saveProfiles(updated);
  }

  Future<void> _runNow() async {
    if (running) {
      return;
    }
    setState(() => running = true);
    // Manual UI must not wait for the download queue (that wait is for scheduled/headless).
    // Waiting here keeps running=true for hours and freezes/whites out the window.
    final result = await dailyAutoDownloadService.runDailyAutoDownload(
      force: true,
      runSource: DailyAutoDownloadRunSource.manual,
      persistLastRun: false,
      waitForDownloads: false,
    );
    if (!mounted) {
      return;
    }
    setState(() => running = false);
    final msg = 'dailyAutoDownloadRunResult'
        .trArgs([result.searchedCount.toString(), result.queuedNewCount.toString(), result.queuedUpdateCount.toString()]);
    snack('dailyAutoDownload'.tr, msg, isShort: false);
  }

  Future<void> _onPageAtLeastChanged(String value) async {
    final parsed = value.isEmpty ? null : int.tryParse(value);
    await dailyAutoDownloadSetting.savePageAtLeast(parsed);
  }

  Future<void> _onPageAtMostChanged(String value) async {
    final parsed = value.isEmpty ? null : int.tryParse(value);
    await dailyAutoDownloadSetting.savePageAtMost(parsed);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('dailyAutoDownload'.tr),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: 'dailyAutoDownloadAddProfile'.tr,
            onPressed: () => _showProfileDialog(),
          ),
        ],
      ),
      body: Obx(
        () => EHWheelSpeedController(
          controller: scrollController,
          child: ListView(
            controller: scrollController,
            children: [
              SwitchListTile(
                title: Text('enableDailyAutoDownload'.tr),
                subtitle: Text('enableDailyAutoDownloadHint'.tr),
                value: dailyAutoDownloadSetting.enabled.value,
                onChanged: dailyAutoDownloadSetting.saveEnabled,
              ),
              ListTile(
                title: Text('dailyAutoDownloadScheduledTaskHint'.tr),
                subtitle: Text(
                  '${'dailyAutoDownloadTime'.tr}: ${dailyAutoDownloadSetting.scheduleTimeLocal.value}\n${'dailyAutoDownloadTimeHint'.tr}',
                ),
                isThreeLine: true,
              ),
              ListTile(
                title: Text('dailyAutoDownloadTime'.tr),
                subtitle: Text(
                  '${dailyAutoDownloadSetting.scheduleTimeLocal.value}\n${'dailyAutoDownloadTimeHint'.tr}',
                ),
                isThreeLine: true,
                trailing: const Icon(Icons.access_time),
                onTap: () async {
                  final parts = dailyAutoDownloadSetting.scheduleTimeLocal.value.split(':');
                  final initial = TimeOfDay(
                    hour: parts.isNotEmpty ? (int.tryParse(parts[0]) ?? TimeOfDay.now().hour) : TimeOfDay.now().hour,
                    minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? TimeOfDay.now().minute) : TimeOfDay.now().minute,
                  );
                  final picked = await showTimePicker(context: context, initialTime: initial);
                  if (picked == null) {
                    return;
                  }
                  final h = picked.hour.toString().padLeft(2, '0');
                  final m = picked.minute.toString().padLeft(2, '0');
                  await dailyAutoDownloadSetting.saveScheduleTimeLocal('$h:$m');
                  if (mounted) {
                    toast('dailyAutoDownloadTimeHint'.tr);
                  }
                },
              ),
              SwitchListTile(
                title: Text('dailyAutoDownloadWaitComplete'.tr),
                subtitle: Text('dailyAutoDownloadWaitCompleteHint'.tr),
                value: dailyAutoDownloadSetting.waitForDownloadsComplete.value,
                onChanged: dailyAutoDownloadSetting.saveWaitForDownloadsComplete,
              ),
              SwitchListTile(
                title: Text('dailyAutoDownloadCheckUpdates'.tr),
                subtitle: Text('dailyAutoDownloadCheckUpdatesHint'.tr),
                value: dailyAutoDownloadSetting.checkUpdatesForExisting.value,
                onChanged: dailyAutoDownloadSetting.saveCheckUpdatesForExisting,
              ),
              const Divider(),
              ListTile(
                title: Text('dailyAutoDownloadDefaultSettings'.tr),
                subtitle: Text('dailyAutoDownloadDefaultSettingsHint'.tr),
              ),
              _buildPageRangeSelector(),
              _buildRatingSelector(),
              SwitchListTile(
                dense: true,
                title: Text('onlySearchExpungedGalleries'.tr),
                value: dailyAutoDownloadSetting.onlySearchExpungedGalleries.value,
                onChanged: dailyAutoDownloadSetting.saveOnlySearchExpungedGalleries,
              ),
              SwitchListTile(
                dense: true,
                title: Text('onlyShowGalleriesWithTorrents'.tr),
                value: dailyAutoDownloadSetting.onlyShowGalleriesWithTorrents.value,
                onChanged: dailyAutoDownloadSetting.saveOnlyShowGalleriesWithTorrents,
              ),
              SwitchListTile(
                dense: true,
                title: Text('disableFilterForUploader'.tr),
                value: dailyAutoDownloadSetting.disableFilterForUploader.value,
                onChanged: dailyAutoDownloadSetting.saveDisableFilterForUploader,
              ),
              SwitchListTile(
                dense: true,
                title: Text('disableFilterForTags'.tr),
                value: dailyAutoDownloadSetting.disableFilterForTags.value,
                onChanged: dailyAutoDownloadSetting.saveDisableFilterForTags,
              ),
              ListTile(
                dense: true,
                title: Text('category'.tr),
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Doujinshi'),
                value: dailyAutoDownloadSetting.includeDoujinshi.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeDoujinshi,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Manga'),
                value: dailyAutoDownloadSetting.includeManga.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeManga,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Artist CG'),
                value: dailyAutoDownloadSetting.includeArtistCG.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeArtistCG,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Game CG'),
                value: dailyAutoDownloadSetting.includeGameCg.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeGameCg,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Western'),
                value: dailyAutoDownloadSetting.includeWestern.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeWestern,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Non-H'),
                value: dailyAutoDownloadSetting.includeNonH.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeNonH,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Image Set'),
                value: dailyAutoDownloadSetting.includeImageSet.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeImageSet,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Cosplay'),
                value: dailyAutoDownloadSetting.includeCosplay.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeCosplay,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Asian Porn'),
                value: dailyAutoDownloadSetting.includeAsianPorn.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeAsianPorn,
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Misc'),
                value: dailyAutoDownloadSetting.includeMisc.value,
                onChanged: dailyAutoDownloadSetting.saveIncludeMisc,
              ),
              const Divider(),
              ListTile(
                title: Text('dailyAutoDownloadProfiles'.tr),
                subtitle: Text('dailyAutoDownloadProfilesHint'.tr),
                trailing: IconButton(
                  icon: const Icon(Icons.add),
                  tooltip: 'dailyAutoDownloadAddProfile'.tr,
                  onPressed: () => _showProfileDialog(),
                ),
              ),
              ...dailyAutoDownloadSetting.profiles.asMap().entries.map(
                (entry) {
                  final index = entry.key;
                  final p = entry.value;
                  return ListTile(
                    dense: true,
                    title: Text(p.name),
                    subtitle: Text(_profileKeyword(p)),
                    onTap: () => _showProfileDialog(profile: p, editIndex: index),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 20),
                          tooltip: 'dailyAutoDownloadEditProfile'.tr,
                          onPressed: () => _showProfileDialog(profile: p, editIndex: index),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, size: 20),
                          tooltip: 'dailyAutoDownloadDeleteProfile'.tr,
                          onPressed: dailyAutoDownloadSetting.profiles.length <= 1
                              ? null
                              : () => _deleteProfile(index),
                        ),
                      ],
                    ),
                  );
                },
              ),
              ListTile(
                title: Text('dailyAutoDownloadLastRun'.tr),
                subtitle: Text(
                  dailyAutoDownloadSetting.lastRunDateUtc.value.isEmpty
                      ? 'never'.tr
                      : '${dailyAutoDownloadSetting.lastRunDateUtc.value}\n${dailyAutoDownloadSetting.lastRunSummary.value}',
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton.icon(
                  onPressed: running ? null : _runNow,
                  icon: const Icon(Icons.play_arrow),
                  label: Text(running ? 'running'.tr : 'dailyAutoDownloadRunNow'.tr),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPageRangeRow({
    required BuildContext context,
    required TextEditingController atLeastController,
    required TextEditingController atMostController,
    required ValueChanged<String> onAtLeastChanged,
    required ValueChanged<String> onAtMostChanged,
  }) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('pagesBetween'.tr),
          GestureDetector(
            child: const Icon(Icons.help, size: 15).marginOnly(left: 4),
            onTap: () => toast('pageRangeSelectHint'.tr, isShort: false),
          ),
        ],
      ),
      trailing: SizedBox(
        width: 120,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            SizedBox(
              width: 44,
              child: CupertinoTextField(
                controller: atLeastController,
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'\d'))],
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).textTheme.bodyLarge?.color),
                onChanged: onAtLeastChanged,
              ),
            ),
            Text('to'.tr),
            SizedBox(
              width: 44,
              child: CupertinoTextField(
                controller: atMostController,
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'\d'))],
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).textTheme.bodyLarge?.color),
                onChanged: onAtMostChanged,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPageRangeSelector() {
    return _buildPageRangeRow(
      context: context,
      atLeastController: pageAtLeastController,
      atMostController: pageAtMostController,
      onAtLeastChanged: _onPageAtLeastChanged,
      onAtMostChanged: _onPageAtMostChanged,
    );
  }

  Widget _buildRatingSelector() {
    return ListTile(
      dense: true,
      title: Text('minimumRating'.tr),
      trailing: SizedBox(
        width: 50,
        child: DropdownButton<int>(
          value: dailyAutoDownloadSetting.minimumRating.value,
          elevation: 4,
          onChanged: (int? newValue) {
            if (newValue != null) {
              dailyAutoDownloadSetting.saveMinimumRating(newValue);
            }
          },
          items: const [
            DropdownMenuItem(child: Text('1'), value: 1),
            DropdownMenuItem(child: Text('2'), value: 2),
            DropdownMenuItem(child: Text('3'), value: 3),
            DropdownMenuItem(child: Text('4'), value: 4),
            DropdownMenuItem(child: Text('5'), value: 5),
          ],
        ),
      ),
    );
  }
}
