/// F58 BT 种子优先下载：单个画廊的 aria2 任务状态。
///
/// 纯 Dart 模型（不依赖 Flutter/GetX），持久化到 `visibleDir/bt_download_state.json`，
/// 应用重启后凭 [magnetUrl] / [torrentUrl] 在同一个 [stagingDir] 里续下。
class BtTaskState {
  final int gid;
  final String title;

  /// 选中的种子标题（仅日志/状态页展示）。
  final String torrentTitle;

  /// 磁力链（含 btih），用于 aria2 `addUri` 与重启续下。
  final String magnetUrl;

  /// `.torrent` 文件地址（可选，优先用它喂给 `addTorrent`）。
  final String torrentUrl;

  /// aria2 暂存目录（画廊目录下的 `.bt_staging`）。
  final String stagingDir;

  /// aria2 返回的下载 GID；aria2 重启后失效，会重新添加并更新。
  String rpcGid;

  /// 任务首次开始时间（毫秒时间戳），用于判断 1 天 / 3 天超时回退。
  final int startedAtMs;

  int completedBytes;
  int totalBytes;
  int downloadSpeed;

  /// aria2 的 status 字符串：active / waiting / paused / complete / error / removed。
  String statusText;

  /// F88：是否由 GitHub Actions 中转下载（true 时本机不启动 aria2、不占 bt_staging）。
  bool cloudRelay;

  /// F88：GitHub Actions run id（cloudRelay=true 时有效）。
  int? githubRunId;

  /// F88：本次触发的唯一 job tag（匹配 workflow run）。
  String githubJobTag;

  BtTaskState({
    required this.gid,
    required this.title,
    required this.torrentTitle,
    required this.magnetUrl,
    required this.torrentUrl,
    required this.stagingDir,
    required this.rpcGid,
    required this.startedAtMs,
    this.completedBytes = 0,
    this.totalBytes = 0,
    this.downloadSpeed = 0,
    this.statusText = 'active',
    this.cloudRelay = false,
    this.githubRunId,
    this.githubJobTag = '',
  });

  bool isExpired(DateTime now, int fallbackDays) {
    final int days = fallbackDays < 1 ? 1 : fallbackDays;
    return now.millisecondsSinceEpoch - startedAtMs >= days * 24 * 60 * 60 * 1000;
  }

  double get progress {
    if (totalBytes <= 0) {
      return 0;
    }
    return (completedBytes / totalBytes).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toJson() {
    return {
      'gid': gid,
      'title': title,
      'torrentTitle': torrentTitle,
      'magnetUrl': magnetUrl,
      'torrentUrl': torrentUrl,
      'stagingDir': stagingDir,
      'rpcGid': rpcGid,
      'startedAtMs': startedAtMs,
      'completedBytes': completedBytes,
      'totalBytes': totalBytes,
      'downloadSpeed': downloadSpeed,
      'statusText': statusText,
      'cloudRelay': cloudRelay,
      'githubRunId': githubRunId,
      'githubJobTag': githubJobTag,
    };
  }

  factory BtTaskState.fromJson(Map<String, dynamic> json) {
    return BtTaskState(
      gid: (json['gid'] as num).toInt(),
      title: json['title'] as String? ?? '',
      torrentTitle: json['torrentTitle'] as String? ?? '',
      magnetUrl: json['magnetUrl'] as String? ?? '',
      torrentUrl: json['torrentUrl'] as String? ?? '',
      stagingDir: json['stagingDir'] as String? ?? '',
      rpcGid: json['rpcGid'] as String? ?? '',
      startedAtMs: (json['startedAtMs'] as num?)?.toInt() ?? 0,
      completedBytes: (json['completedBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      downloadSpeed: (json['downloadSpeed'] as num?)?.toInt() ?? 0,
      statusText: json['statusText'] as String? ?? 'active',
      cloudRelay: json['cloudRelay'] == true,
      githubRunId: (json['githubRunId'] as num?)?.toInt(),
      githubJobTag: json['githubJobTag'] as String? ?? '',
    );
  }
}
