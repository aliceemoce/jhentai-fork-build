/// 画廊下载完成判定辅助：保证每页只计数一次，且所有页都确实下载完成。
class DownloadCompletionTracker {
  /// 标记 [serialNo] 页已下载；返回是否首次标记（重复回调返回 false）。
  static bool markSerialDownloaded(List<bool> hasDownloaded, int serialNo) {
    if (serialNo < 0 || serialNo >= hasDownloaded.length) {
      return false;
    }
    if (hasDownloaded[serialNo]) {
      return false;
    }
    hasDownloaded[serialNo] = true;
    return true;
  }

  /// 只有页数大于 0、计数达到总页数且每一页都已下载时才算完整完成。
  static bool isComplete({
    required int curCount,
    required int totalCount,
    required List<bool> hasDownloaded,
  }) {
    return totalCount > 0 &&
        curCount >= totalCount &&
        hasDownloaded.length == totalCount &&
        hasDownloaded.every((bool done) => done);
  }
}