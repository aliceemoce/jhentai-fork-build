import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/download_completion_tracker.dart';

void main() {
  group('DownloadCompletionTracker', () {
    test('重复回调不会重复计数', () {
      final List<bool> hasDownloaded = List<bool>.filled(3, false);
      expect(DownloadCompletionTracker.markSerialDownloaded(hasDownloaded, 1), isTrue);
      expect(DownloadCompletionTracker.markSerialDownloaded(hasDownloaded, 1), isFalse);
      expect(hasDownloaded.where((bool e) => e).length, 1);
    });

    test('越界序号不修改进度', () {
      final List<bool> hasDownloaded = List<bool>.filled(2, false);
      expect(DownloadCompletionTracker.markSerialDownloaded(hasDownloaded, -1), isFalse);
      expect(DownloadCompletionTracker.markSerialDownloaded(hasDownloaded, 2), isFalse);
      expect(hasDownloaded.every((bool e) => !e), isTrue);
    });

    test('必须所有页都完成才算完整，计数虚高但缺页不算完成', () {
      expect(
        DownloadCompletionTracker.isComplete(
          curCount: 3,
          totalCount: 3,
          hasDownloaded: <bool>[true, true, true],
        ),
        isTrue,
      );
      expect(
        DownloadCompletionTracker.isComplete(
          curCount: 3,
          totalCount: 3,
          hasDownloaded: <bool>[true, false, true],
        ),
        isFalse,
      );
      expect(
        DownloadCompletionTracker.isComplete(
          curCount: 2,
          totalCount: 3,
          hasDownloaded: <bool>[true, true, true],
        ),
        isFalse,
      );
      expect(
        DownloadCompletionTracker.isComplete(
          curCount: 0,
          totalCount: 0,
          hasDownloaded: <bool>[],
        ),
        isFalse,
      );
    });
  });
}