import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/exception/eh_image_exception.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';

/// 下载路径实际用的是 `GalleryDownloadService.imageData2Exception`，
/// 和 EHImageExceptionMatcher 是两份实现，这里单独验证同一段原文。
const String _ipBanPage =
    'This IP address has been temporarily banned due to an excessive request rate. '
    'This probably means you are using automated mirroring/harvesting software or share '
    'the IP address with someone who does. The ban expires in 54 minutes and 24 seconds';

void main() {
  test('下载路径：IP 限流页判为换节点', () {
    final EHImageException? e = GalleryDownloadService.imageData2Exception(_ipBanPage);
    expect(e, isNotNull);
    expect(e!.operation, EHImageExceptionAfterOperation.switchNode);
  });

  test('下载路径：GP 不足仍然暂停，不被 IP 限流规则抢走', () {
    final EHImageException? e = GalleryDownloadService.imageData2Exception(
      'Downloading original files of this gallery requires GP, and you do not have enough.',
    );
    expect(e!.operation, EHImageExceptionAfterOperation.pause);
  });

  test('下载路径：动画配额用尽仍然暂停全部', () {
    final EHImageException? e = GalleryDownloadService.imageData2Exception(
      'You have reached the image limit, and do not have sufficient GP to buy a download quota.',
    );
    expect(e!.operation, EHImageExceptionAfterOperation.pauseAll);
  });
}
