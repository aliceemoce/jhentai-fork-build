import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/utils/uuid_util.dart';
import 'package:path/path.dart' as p;

/// Backend-only marker of in-app manual deletes.
/// Used so auto-clear never treats "not manually deleted" tasks as removable.
/// Also upserts upstream-style gid block rule so searches filter the gallery.
ManualDeleteRecordService manualDeleteRecordService = ManualDeleteRecordService();

class ManualDeleteRecordService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const String fileName = 'manual_delete_records.jsonl';

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService, log, localBlockRuleService];

  String get filePath => p.join(pathService.getVisibleDir().path, fileName);

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> recordManualDelete({
    required String kind,
    required int gid,
    required String title,
    String? galleryUrl,
    required bool deleteLocalFiles,
    bool writeBlockRule = true,
    String source = 'ui_manual',
  }) async {
    try {
      final File file = File(filePath);
      if (!file.existsSync()) {
        file.createSync(recursive: true);
      }
      final Map<String, dynamic> row = {
        'at': DateTime.now().toIso8601String(),
        'kind': kind,
        'gid': gid,
        'title': title,
        if (galleryUrl != null && galleryUrl.isNotEmpty) 'galleryUrl': galleryUrl,
        'deleteLocalFiles': deleteLocalFiles,
        'manual': source == 'ui_manual',
        'source': source,
        'writeBlockRule': writeBlockRule,
      };
      await file.writeAsString('${jsonEncode(row)}\n', mode: FileMode.append, flush: true);
      log.info('Manual delete recorded: kind=$kind gid=$gid title=$title writeBlockRule=$writeBlockRule');
      if (writeBlockRule) {
        await _ensureGidBlocked(gid);
      }
    } catch (e, s) {
      log.error('Failed to record manual delete gid=$gid', e, s);
    }
  }

  /// Reuse upstream detail-page blockGallery shape; skip if identical gid rule exists.
  Future<void> _ensureGidBlocked(int gid) async {
    try {
      final String expression = gid.toString();
      final List<LocalBlockRule> existing = await localBlockRuleService.getBlockRules();
      final bool already = existing.any(
        (LocalBlockRule r) =>
            r.target == LocalBlockTargetEnum.gallery &&
            r.attribute == LocalBlockAttributeEnum.gid &&
            r.pattern == LocalBlockPatternEnum.equal &&
            r.expression == expression,
      );
      if (already) {
        log.info('Manual delete gid=$gid already in block rules, skip upsert');
        return;
      }
      await localBlockRuleService.upsertBlockRule(
        LocalBlockRule(
          groupId: newUUID(),
          target: LocalBlockTargetEnum.gallery,
          attribute: LocalBlockAttributeEnum.gid,
          pattern: LocalBlockPatternEnum.equal,
          expression: expression,
        ),
      );
      log.info('Manual delete wrote gid block rule: $gid');
    } catch (e, s) {
      log.error('Failed to upsert gid block rule for manual delete gid=$gid', e, s);
    }
  }

  /// 解除屏蔽时清掉该 gid 的手动删除台账（gallery/archive 都清），
  /// 否则 wasManuallyDeleted 仍会让自动入队与磁盘恢复继续跳过这本书。
  Future<bool> clearManualDelete(int gid, {String? kind}) async {
    try {
      final File file = File(filePath);
      if (!file.existsSync()) {
        return false;
      }
      final List<String> lines = await file.readAsLines();
      final List<String> kept = <String>[];
      bool removed = false;
      for (final String line in lines) {
        if (line.trim().isEmpty) {
          continue;
        }
        try {
          final dynamic decoded = jsonDecode(line);
          if (decoded is Map &&
              decoded['gid'] == gid &&
              (kind == null || (decoded['kind']?.toString() ?? 'gallery') == kind)) {
            removed = true;
            continue;
          }
        } catch (_) {}
        kept.add(line);
      }
      if (!removed) {
        return false;
      }
      await file.writeAsString(kept.isEmpty ? '' : '${kept.join('\n')}\n', flush: true);
      log.info('Manual delete record cleared gid=$gid');
      return true;
    } catch (e, s) {
      log.error('Failed to clear manual delete record gid=$gid', e, s);
      return false;
    }
  }

  /// Only in-app UI delete counts. Auto-cleanup off-list rows must not block restore/download.
  bool wasManuallyDeleted(int gid, {String kind = 'gallery'}) {
    try {
      final File file = File(filePath);
      if (!file.existsSync()) {
        return false;
      }
      final List<String> lines = file.readAsLinesSync();
      final Map<String, int> countBySecond = {};
      for (final String line in lines) {
        if (line.trim().isEmpty) {
          continue;
        }
        final Map<String, dynamic> row = jsonDecode(line) as Map<String, dynamic>;
        final String at = row['at']?.toString() ?? '';
        if (at.length >= 19) {
          final String sec = at.substring(0, 19);
          countBySecond[sec] = (countBySecond[sec] ?? 0) + 1;
        }
      }
      for (final String line in lines) {
        if (line.trim().isEmpty) {
          continue;
        }
        final Map<String, dynamic> row = jsonDecode(line) as Map<String, dynamic>;
        if (row['gid'] != gid || (row['kind']?.toString() ?? 'gallery') != kind) {
          continue;
        }
        final String? source = row['source']?.toString();
        if (source != null) {
          if (source == 'ui_manual') {
            return true;
          }
          continue;
        }
        final String at = row['at']?.toString() ?? '';
        if (at.length >= 19 && (countBySecond[at.substring(0, 19)] ?? 0) >= 2) {
          continue;
        }
        if (row['manual'] == false) {
          continue;
        }
        return true;
      }
    } catch (_) {}
    return false;
  }
}
