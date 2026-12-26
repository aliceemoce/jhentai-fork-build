import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/service/deleted_download_record_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/utils/toast_util.dart';

/// Low-profile page to review / undo permanent delete-search blocks.
class DeletedDownloadRecordPage extends StatelessWidget {
  const DeletedDownloadRecordPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text('deletedDownloadRecords'.tr, style: const TextStyle(fontSize: 16)),
      ),
      body: Obx(() {
        final list = deletedDownloadRecordService.records;
        if (list.isEmpty) {
          return Center(child: Text('deletedDownloadRecordsEmpty'.tr, style: TextStyle(color: Colors.grey.shade600, fontSize: 13)));
        }
        return ListView.separated(
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: list.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final record = list[index];
            return ListTile(
              dense: true,
              title: Text(record.title.isEmpty ? record.gid.toString() : record.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text('gid ${record.gid} · ${record.deletedAt}', style: const TextStyle(fontSize: 11)),
              trailing: TextButton(
                onPressed: () async {
                  await localBlockRuleService.removeGalleryGidBlockRule(record.gid);
                  toast('success'.tr);
                },
                child: Text('allowSearchAgain'.tr, style: const TextStyle(fontSize: 12)),
              ),
            );
          },
        ).withListTileTheme(context);
      }),
    );
  }
}
