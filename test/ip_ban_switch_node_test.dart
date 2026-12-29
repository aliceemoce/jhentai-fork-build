import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/exception/eh_image_exception.dart';
import 'package:jhentai/src/service/gallery_download/eh_image_exception_matcher.dart';
import 'package:jhentai/src/utils/eh_limit_cooldown_parser.dart';

/// 站点对图片的限流原文（来自运行日志 2026-11-20 04:19:03）。
const String _ipBanPage =
    'This IP address has been temporarily banned due to an excessive request rate. '
    'This probably means you are using automated mirroring/harvesting software or share '
    'the IP address with someone who does. The ban expires in 54 minutes and 24 seconds';

void main() {
  test('IP 限流页必须判为「换节点」，不能判成「暂停整个画廊」', () {
    final EHImageException? e = EHImageExceptionMatcher.match(_ipBanPage);
    expect(e, isNotNull);
    expect(e!.operation, EHImageExceptionAfterOperation.switchNode);
    expect(e.operation, isNot(EHImageExceptionAfterOperation.pause));
    expect(e.operation, isNot(EHImageExceptionAfterOperation.pauseAll));
  });

  test('限流原文里的剩余时间要能解析出来，用于冷却当前节点', () {
    final Duration? d = parseEhLimitCooldown(_ipBanPage);
    expect(d, isNotNull);
    expect(d!.inSeconds, 54 * 60 + 24);
  });

  test('复合封禁时间（如 1 hours and 59 minutes）按单位桶累加不丢分钟', () {
    expect(
      parseEhLimitCooldown('The ban expires in 1 hours and 59 minutes')?.inSeconds,
      1 * 3600 + 59 * 60,
    );
    expect(
      parseEhLimitCooldown('The ban expires in 16 hours and 5 minutes')?.inSeconds,
      16 * 3600 + 5 * 60,
    );
    expect(
      parseEhLimitCooldown('2小时30分15秒')?.inSeconds,
      2 * 3600 + 30 * 60 + 15,
    );
    expect(
      parseEhLimitCooldown('1天2小时30分')?.inSeconds,
      86400,
    );
  });

  test('普通 H@H 错误页仍然走重新解析，不受本次改动影响', () {
    final EHImageException? e = EHImageExceptionMatcher.match('An error has occurred');
    expect(e!.operation, EHImageExceptionAfterOperation.reParse);
  });

  test('完全未知的页面仍走旧的兜底分支（暂停），说明只放宽了 IP 限流这一种', () {
    final EHImageException? e = EHImageExceptionMatcher.match('<html>something unexpected</html>');
    expect(e!.operation, EHImageExceptionAfterOperation.pause);
  });
}
