/// 「链路修复」熔断器。
///
/// 背景：`ClashBridgeService.handleNetworkFailure` 是「EH/EX 请求连不上」时的恢复路径。
/// 它原来的成功判据是 `refreshHomeFeed()` —— 而首页 logic 未注册时该方法直接空转返回，
/// 于是**无论修没修好都算成功**。加上节点冷却只有 10 秒、进入节流是 15 秒，冷却刚过期
/// 节点又回到候选池，20 个节点转一圈约 200 秒后从头再来 —— 实测日志里
/// 72 秒换了 10 次节点、换出重复节点，永不停止，每次换节点都要给 20 多个节点测速。
///
/// 这里把「到底修好了没有」的判断补上：
/// - 修复完成后再出故障，间隔短于 [confirmWindow] → 上一次根本没修好，失败计数 +1
/// - 间隔够长 → 上一次是修好了的，这是新故障，计数清零
/// - 连续失败达到 [threshold] → 熔断：不再换节点（换节点对「链路断」本来就无效），
///   改为按 [backoffSeconds] 指数退避，到点只放行一次试探
///
/// 抽成独立类是为了能单测 —— 真实断网没法按需复现，而这套状态机正是抖动的病根。
class LinkRepairCircuit {
  LinkRepairCircuit({
    this.threshold = 3,
    this.confirmWindow = const Duration(seconds: 120),
    List<int>? backoffSeconds,
  }) : backoffSeconds = backoffSeconds ?? const <int>[15, 30, 60, 120, 300];

  /// 连续失败达到这个次数就熔断。
  final int threshold;

  /// 「修复完成后多久内又出故障」算同一场故障。
  final Duration confirmWindow;

  /// 熔断后每次试探的间隔（秒），超出长度后取最后一个值。
  final List<int> backoffSeconds;

  int _consecutiveFailures = 0;
  DateTime? _lastCompletedAt;
  DateTime? _retryAt;

  /// 连续失败次数（0 表示上一次修复之后没再坏过）。
  int get consecutiveFailures => _consecutiveFailures;

  /// 是否已熔断（达到阈值）。
  bool get isOpen => _consecutiveFailures >= threshold;

  /// 熔断中下次允许试探的时刻；未熔断为 null。
  DateTime? get retryAt => _retryAt;

  /// 是否处于熔断退避窗口内。**无副作用**，可用于提前静默返回。
  ///
  /// 必须有这个无副作用的查询：[shouldRotateNodes] 会递增失败计数，
  /// 如果为了「先看一眼要不要跳过」而调它，会把计数刷爆、退避时间被反复推后，
  /// 结果永远等不到试探时刻。
  bool isInBackoffWindow(DateTime now) {
    if (!isOpen) {
      return false;
    }
    final DateTime? retryAt = _retryAt;
    return retryAt != null && now.isBefore(retryAt);
  }

  /// 进入一次修复流程，返回**是否允许换节点**。
  ///
  /// 返回 false 表示当前处于熔断退避窗口内：调用方应当只做廉价动作
  /// （例如确认 Clash 进程还在），不要测速、不要换节点、不要刷首页。
  ///
  /// 注意：**只有返回 true 的那次才应当调 [markRepairCompleted]**。
  /// 熔断窗口内调它会把 `retryAt` 一次次往后推，退避就永远走不到了。
  bool shouldRotateNodes(DateTime now) {
    final DateTime? last = _lastCompletedAt;
    if (last != null) {
      if (now.difference(last) < confirmWindow) {
        // 刚修完又坏 → 上次没修好
        _consecutiveFailures++;
      } else {
        // 上次修好之后安静了很久 → 这是新故障
        _consecutiveFailures = 0;
      }
    }

    return !isInBackoffWindow(now);
  }

  /// 一次修复流程结束（仅在 [shouldRotateNodes] 返回 true 时调用）。
  void markRepairCompleted(DateTime now) {
    _lastCompletedAt = now;
    if (isOpen) {
      _retryAt = now.add(backoffFor(_consecutiveFailures));
    } else {
      _retryAt = null;
    }
  }

  /// 失败 [failures] 次后应等待多久再试探。
  Duration backoffFor(int failures) {
    if (backoffSeconds.isEmpty) {
      return Duration.zero;
    }
    // 第 threshold 次失败对应 backoffSeconds[0]
    final int idx = (failures - threshold).clamp(0, backoffSeconds.length - 1);
    return Duration(seconds: backoffSeconds[idx]);
  }

  /// 强制复位（例如用户手动点了「重连」）。
  void reset() {
    _consecutiveFailures = 0;
    _lastCompletedAt = null;
    _retryAt = null;
  }

  Map<String, dynamic> toJson(DateTime now) {
    final DateTime? retryAt = _retryAt;
    return <String, dynamic>{
      'consecutiveFailures': _consecutiveFailures,
      'open': isOpen,
      'threshold': threshold,
      'nextRetryInSeconds': isOpen && retryAt != null
          ? (retryAt.isAfter(now) ? retryAt.difference(now).inSeconds : 0)
          : 0,
    };
  }
}
