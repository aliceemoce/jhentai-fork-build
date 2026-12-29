import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';

DeletedDownloadRecordService deletedDownloadRecordService = DeletedDownloadRecordService();

class DeletedDownloadRecord {
  final int gid;
  final String title;
  final String? galleryUrl;
  final String deletedAt;

  const DeletedDownloadRecord({
    required this.gid,
    required this.title,
    this.galleryUrl,
    required this.deletedAt,
  });

  Map<String, dynamic> toJson() => {
        'gid': gid,
        'title': title,
        if (galleryUrl != null) 'galleryUrl': galleryUrl,
        'deletedAt': deletedAt,
      };

  factory DeletedDownloadRecord.fromJson(Map<String, dynamic> map) {
    return DeletedDownloadRecord(
      gid: map['gid'] as int,
      title: map['title'] as String? ?? '',
      galleryUrl: map['galleryUrl'] as String?,
      deletedAt: map['deletedAt'] as String? ?? '',
    );
  }
}

/// 已删下载记录的标题/时间元数据（仅用于「已删下载记录」页展示与撤销入口）。
/// 屏蔽只由 `block_rule` 表的 gallery/gid=equal 规则负责（ManualDeleteRecordService 写入，
/// LocalBlockRuleService 统一执行与解除），这里不再作为第二套过滤源。
class DeletedDownloadRecordService with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  final RxList<DeletedDownloadRecord> records = <DeletedDownloadRecord>[].obs;

  @override
  ConfigEnum get configEnum => ConfigEnum.deletedDownloadRecords;

  @override
  void applyBeanConfig(String configString) {
    List list = jsonDecode(configString);
    records.value = list.map((e) => DeletedDownloadRecord.fromJson(Map<String, dynamic>.from(e as Map))).toList();
  }

  @override
  String toConfigString() {
    return jsonEncode(records.map((e) => e.toJson()).toList());
  }

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> recordDeleted({
    required int gid,
    required String title,
    String? galleryUrl,
  }) async {
    records.removeWhere((e) => e.gid == gid);
    records.insert(
      0,
      DeletedDownloadRecord(
        gid: gid,
        title: title,
        galleryUrl: galleryUrl,
        deletedAt: DateTime.now().toIso8601String(),
      ),
    );
    log.info('Record deleted download gid=$gid title=$title');
    await saveBeanConfig();
  }

  Future<void> removeRecord(int gid) async {
    records.removeWhere((e) => e.gid == gid);
    log.info('Remove deleted download record gid=$gid (allow search again)');
    await saveBeanConfig();
  }

  bool containsGid(int gid) => records.any((e) => e.gid == gid);
}
