class DailyAutoDownloadResult {
  final bool success;
  final String runDateUtc;
  final int searchedCount;
  final int queuedNewCount;
  final int queuedUpdateCount;
  final int skippedCount;
  final int blockedCount;
  final List<String> errors;
  final List<int> queuedGids;

  const DailyAutoDownloadResult({
    required this.success,
    required this.runDateUtc,
    this.searchedCount = 0,
    this.queuedNewCount = 0,
    this.queuedUpdateCount = 0,
    this.skippedCount = 0,
    this.blockedCount = 0,
    this.errors = const [],
    this.queuedGids = const [],
  });

  Map<String, dynamic> toJson() => {
        'success': success,
        'runDateUtc': runDateUtc,
        'searchedCount': searchedCount,
        'queuedNewCount': queuedNewCount,
        'queuedUpdateCount': queuedUpdateCount,
        'skippedCount': skippedCount,
        'blockedCount': blockedCount,
        'errors': errors,
        'queuedGids': queuedGids,
      };
}
