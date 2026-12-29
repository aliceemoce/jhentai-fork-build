import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// One-shot import of desktop settings on Android.
///
/// Reads `<external files dir>/jhentai_desktop_import.json` written over adb,
/// replaces local_config settings / eh cookies / block rules, then renames the
/// file to `*.done` so the import happens only once.
class DesktopSettingsImporter {
  static const String fileName = 'jhentai_desktop_import.json';

  static Future<void> importIfNeeded() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      final Directory? dir = await getExternalStorageDirectory();
      if (dir == null) {
        return;
      }
      final File file = File(p.join(dir.path, fileName));
      if (!await file.exists()) {
        return;
      }

      final Map<String, dynamic> data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final List<dynamic> configs = data['configs'] as List<dynamic>? ?? const <dynamic>[];
      final List<dynamic> rules = data['blockRules'] as List<dynamic>? ?? const <dynamic>[];
      final String now = DateTime.now().toIso8601String();

      await appDb.transaction(() async {
        for (final dynamic raw in configs) {
          final Map<String, dynamic> item = raw as Map<String, dynamic>;
          final String key = item['config_key'] as String;
          final String subKey = (item['sub_config_key'] as String?) ?? '';
          final String value = item['value'] as String;
          final String utime = (item['utime'] as String?) ?? now;
          await appDb.customStatement(
            'INSERT OR REPLACE INTO local_config (config_key, sub_config_key, value, utime) VALUES (?, ?, ?, ?)',
            <Object?>[key, subKey, value, utime],
          );
        }

        await appDb.customStatement('DELETE FROM block_rule');
        await appDb.batch((Batch batch) {
          for (final dynamic raw in rules) {
            final Map<String, dynamic> rule = raw as Map<String, dynamic>;
            batch.insert(
              appDb.blockRule,
              BlockRuleCompanion.insert(
                groupId: rule['group_id'] as String,
                target: rule['target'] as int,
                attribute: rule['attribute'] as int,
                pattern: rule['pattern'] as int,
                expression: rule['expression'] as String,
              ),
            );
          }
        });
      });

      await file.rename('${file.path}.done');
      debugPrint('DesktopSettingsImporter: imported ${configs.length} configs, ${rules.length} block rules');
    } catch (e, s) {
      debugPrint('DesktopSettingsImporter failed: $e\n$s');
    }
  }
}