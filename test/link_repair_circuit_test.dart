import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/link_repair_circuit.dart';

void main() {
  final DateTime t0 = DateTime(2026, 10, 19, 20, 56, 0);

  /// 模拟「一次修复」：进入 + 结束，返回是否放行了换节点。
  bool repair(LinkRepairCircuit c, DateTime at) {
    final bool rotate = c.shouldRotateNodes(at);
    c.markRepairCompleted(at);
    return rotate;
  }

  test('第一次故障放行换节点，计数保持 0', () {
    final LinkRepairCircuit c = LinkRepairCircuit();
    expect(c.shouldRotateNodes(t0), isTrue);
    c.markRepairCompleted(t0);
    expect(c.consecutiveFailures, 0);
    expect(c.isOpen, isFalse);
  });

  test('刚修完又坏算同一场故障，连续三次后熔断', () {
    final LinkRepairCircuit c = LinkRepairCircuit(threshold: 3);

    // 第 1 次：failures 0 → 放行
    expect(repair(c, t0), isTrue);
    expect(c.consecutiveFailures, 0);

    // 第 2 次（15 秒后）：刚修完又坏 → 1
    expect(repair(c, t0.add(const Duration(seconds: 15))), isTrue);
    expect(c.consecutiveFailures, 1);
    expect(c.isOpen, isFalse);

    // 第 3 次：→ 2，仍未熔断
    expect(repair(c, t0.add(const Duration(seconds: 30))), isTrue);
    expect(c.consecutiveFailures, 2);
    expect(c.isOpen, isFalse);

    // 第 4 次：→ 3，熔断
    expect(repair(c, t0.add(const Duration(seconds: 45))), isTrue);
    expect(c.consecutiveFailures, 3);
    expect(c.isOpen, isTrue);
    expect(c.retryAt, isNotNull);
  });

  test('熔断窗口内不再换节点', () {
    final LinkRepairCircuit c = LinkRepairCircuit(threshold: 3);
    for (int i = 0; i < 4; i++) {
      repair(c, t0.add(Duration(seconds: 15 * i)));
    }
    expect(c.isOpen, isTrue);

    // 第 4 次完成时 retryAt = 45s + 15s(backoff[0]) = 60s
    final DateTime inWindow = t0.add(const Duration(seconds: 55));
    expect(c.isInBackoffWindow(inWindow), isTrue);
    expect(c.shouldRotateNodes(inWindow), isFalse);
  });

  test('isInBackoffWindow 无副作用，反复查询不会把退避推后', () {
    final LinkRepairCircuit c = LinkRepairCircuit(threshold: 3);
    for (int i = 0; i < 4; i++) {
      repair(c, t0.add(Duration(seconds: 15 * i)));
    }
    final DateTime? retryAtAfterOpen = c.retryAt;
    expect(retryAtAfterOpen, t0.add(const Duration(seconds: 60)));

    // 反复查询（模拟每 15 秒被触发一次）不应改变计数或 retryAt
    for (int i = 0; i < 10; i++) {
      c.isInBackoffWindow(t0.add(Duration(seconds: 46 + i)));
    }
    expect(c.retryAt, retryAtAfterOpen);
    expect(c.consecutiveFailures, 3);

    // 退避到期后仍能正常放行
    expect(c.shouldRotateNodes(t0.add(const Duration(seconds: 61))), isTrue);
  });

  test('退避到期放行一次试探，之后退避时间变长', () {
    final LinkRepairCircuit c = LinkRepairCircuit(threshold: 3);
    for (int i = 0; i < 4; i++) {
      repair(c, t0.add(Duration(seconds: 15 * i)));
    }
    // 此时 failures=3，retryAt = t0+60s，backoff = 15s
    final DateTime afterBackoff = t0.add(const Duration(seconds: 61));
    expect(c.shouldRotateNodes(afterBackoff), isTrue);

    // 记录完成后 failures 变成 4，退避应变成 backoffSeconds[1] = 30s
    c.markRepairCompleted(afterBackoff);
    expect(c.consecutiveFailures, 4);
    expect(c.retryAt, afterBackoff.add(const Duration(seconds: 30)));
    expect(
      c.shouldRotateNodes(afterBackoff.add(const Duration(seconds: 10))),
      isFalse,
    );
  });

  test('退避时间封顶在最后一个值', () {
    final LinkRepairCircuit c = LinkRepairCircuit(
      threshold: 3,
      backoffSeconds: <int>[15, 30, 60],
    );
    expect(c.backoffFor(3).inSeconds, 15);
    expect(c.backoffFor(4).inSeconds, 30);
    expect(c.backoffFor(5).inSeconds, 60);
    expect(c.backoffFor(99).inSeconds, 60);
  });

  test('安静超过确认窗口后再出故障，计数清零（上次是真修好了）', () {
    final LinkRepairCircuit c = LinkRepairCircuit(threshold: 3);
    for (int i = 0; i < 4; i++) {
      repair(c, t0.add(Duration(seconds: 15 * i)));
    }
    expect(c.isOpen, isTrue);

    // 两小时后才再次出故障 → 上次是修好了的，重新计数
    final DateTime muchLater = t0.add(const Duration(hours: 2));
    expect(c.shouldRotateNodes(muchLater), isTrue);
    expect(c.consecutiveFailures, 0);
    expect(c.isOpen, isFalse);
  });

  test('reset 清空所有状态', () {
    final LinkRepairCircuit c = LinkRepairCircuit(threshold: 2);
    repair(c, t0);
    repair(c, t0.add(const Duration(seconds: 15)));
    repair(c, t0.add(const Duration(seconds: 30)));
    expect(c.isOpen, isTrue);

    c.reset();
    expect(c.consecutiveFailures, 0);
    expect(c.isOpen, isFalse);
    expect(c.retryAt, isNull);
  });

  test('toJson 暴露熔断状态与剩余等待秒数', () {
    final LinkRepairCircuit c = LinkRepairCircuit(threshold: 3);
    for (int i = 0; i < 4; i++) {
      repair(c, t0.add(Duration(seconds: 15 * i)));
    }
    final Map<String, dynamic> json = c.toJson(t0.add(const Duration(seconds: 50)));
    expect(json['open'], isTrue);
    expect(json['consecutiveFailures'], 3);
    expect(json['nextRetryInSeconds'], 10); // retryAt = t0+60s，now = t0+50s
  });
}
