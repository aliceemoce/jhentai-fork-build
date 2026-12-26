import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/speed_computer.dart';

/// 复刻 GalleryDownloadSpeedComputer 的关键行为：测速用只增不减的接收量，
/// 进度用的 downloadedBytes 仍会在失败重试时被扣回。
class _MonotonicComputer extends SpeedComputer {
  int received = 0;

  @override
  int get speedSampleBytes => received;

  void add(int delta) {
    downloadedBytes += delta;
    received += delta;
    ensureRunning();
  }

  void rollback(int bytes) {
    downloadedBytes -= bytes;
  }
}

void main() {
  test('有字节时速度必须大于 0，空闲停表后仍能被唤醒', () async {
    final SpeedComputer sc = SpeedComputer();
    sc.start();

    sc.downloadedBytes = 120000;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    // ignore: avoid_print
    print('T1 speed=${sc.speed} bps=${sc.bytesPerSecond} timer=${sc.timer}');
    expect(sc.speed, isNot('0 B/s'), reason: '本秒有 120KB 字节，显示不应是 0');
    expect(sc.bytesPerSecond, greaterThan(0));

    await Future<void>.delayed(const Duration(milliseconds: 2500));
    // ignore: avoid_print
    print('T2 speed=${sc.speed} bps=${sc.bytesPerSecond} timer=${sc.timer}');
    expect(sc.timer, isNull, reason: '连续两次 0 之后应当停表');

    sc.downloadedBytes += 80000;
    sc.ensureRunning();
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    // ignore: avoid_print
    print('T3 speed=${sc.speed} bps=${sc.bytesPerSecond} timer=${sc.timer}');
    expect(sc.bytesPerSecond, greaterThan(0), reason: '停表后收到新字节应恢复速度');
  });

  test('旧口径：失败回扣字节会把这一秒的速度抹成 0', () async {
    final SpeedComputer sc = SpeedComputer();
    sc.start();

    sc.downloadedBytes = 200000;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    // ignore: avoid_print
    print('R1 speed=${sc.speed} bps=${sc.bytesPerSecond}');

    // 模拟 resetProgress：把这张图已计的字节扣回去
    sc.downloadedBytes -= 200000;
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    // ignore: avoid_print
    print('R2 speed=${sc.speed} bps=${sc.bytesPerSecond}');
    expect(sc.bytesPerSecond, 0, reason: '回扣后本秒差值为负，速度归零');
  });

  test('新口径：回扣之后仍有新字节，速度不应归零', () async {
    final _MonotonicComputer sc = _MonotonicComputer();
    sc.start();

    sc.add(200000);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    // ignore: avoid_print
    print('M1 speed=${sc.speed} bps=${sc.bytesPerSecond}');
    expect(sc.bytesPerSecond, greaterThan(0));

    sc.rollback(200000);
    sc.add(50000);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    // ignore: avoid_print
    print('M2 speed=${sc.speed} bps=${sc.bytesPerSecond}');
    expect(sc.bytesPerSecond, greaterThan(0), reason: '回扣不再抹掉已收字节，速度应保留');
  });
}
