import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';

/// 阅读页把图页直链改写成镜像图片代理的地址规则（与下载链路同一份实现）。
void main() {
  const MirrorSiteConfig moonchan = MirrorSiteConfig(
    id: 'moonchan',
    name: '月岛镜像',
    baseUrl: 'https://ex.moonchan.xyz',
    enabled: true,
    useProxy: false,
  );

  group('buildMirrorImageProxyUrl', () {
    test('带端口的 H@H 直链被包成镜像代理地址，host 与 schema 都带上', () {
      expect(
        MirrorDownloadService.buildMirrorImageProxyUrl(
          'https://xchxkyb.eqsqujawsrtq.hath.network:9001/h/3000aa-61820/101.webp',
          moonchan,
        ),
        'https://proxy.moonchan.xyz/h/3000aa-61820/101.webp?proxy_host=xchxkyb.eqsqujawsrtq.hath.network%3A9001&proxy_scheme=https',
      );
    });

    test('未带端口的 H@H 直链同样被包装，proxy_host 只带主机名', () {
      expect(
        MirrorDownloadService.buildMirrorImageProxyUrl('https://abc.hath.network/h/x-1/2.webp', moonchan),
        'https://proxy.moonchan.xyz/h/x-1/2.webp?proxy_host=abc.hath.network&proxy_scheme=https',
      );
    });
  });

  group('resolveImageUrl', () {
    test('镜像图页里的相对 /h/... 补成镜像自己的域', () {
      expect(MirrorDownloadService.resolveImageUrl('/h/abc-1/2.webp', 'https://ex.moonchan.xyz/'),
          'https://ex.moonchan.xyz/h/abc-1/2.webp');
    });

    test('绝对地址原样返回', () {
      const String abs = 'https://freeimage.host/i/abc';
      expect(MirrorDownloadService.resolveImageUrl(abs, 'https://ex.moonchan.xyz'), abs);
    });
  });
}