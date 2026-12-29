import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';

/// 展示链路（详情页/缩略图页缩略图、封面）选镜像图片代理的规则。
///
/// 背景（2026-12-25 实测）：`proxy.moonchan.xyz` 对 `*.hath.network` 返回
/// `403 Proxy Error: target host "..." is not allowed`，而 EX 画廊的 small 缩略图
/// 全部落在该域；此前无条件偏好 moonchan，详情页缩略图整片裂图。
void main() {
  group('imageProxyAllowsTargetHost', () {
    test('moonchan 反代拒绝 H@H 图床（含子域）', () {
      expect(
        imageProxyAllowsTargetHost(
            'https://proxy.moonchan.xyz', 'zoycbewnml.hath.network'),
        isFalse,
      );
      expect(imageProxyAllowsTargetHost('https://proxy.moonchan.xyz', 'hath.network'),
          isFalse);
    });

    test('moonchan 反代放行 E 站图床', () {
      expect(imageProxyAllowsTargetHost('https://proxy.moonchan.xyz', 'ehgt.org'),
          isTrue);
      expect(
        imageProxyAllowsTargetHost(
            'https://proxy.moonchan.xyz', 's.exhentai.org'),
        isTrue,
      );
    });

    test('4545810 反代放行 H@H 图床', () {
      expect(
        imageProxyAllowsTargetHost(
            'https://proxy.4545810.xyz', 'zoycbewnml.hath.network'),
        isTrue,
      );
    });
  });

  group('buildImageProxyUrlForBase', () {
    test('缩略图直链按指定代理域包装，目标域与协议进查询串', () {
      expect(
        MirrorDownloadService.buildImageProxyUrlForBase(
          'https://zoycbewnml.hath.network/c2/b32yzd31d176no1ark/4199496-0.webp',
          'https://proxy.4545810.xyz',
        ),
        'https://proxy.4545810.xyz/c2/b32yzd31d176no1ark/4199496-0.webp'
        '?proxy_host=zoycbewnml.hath.network&proxy_scheme=https',
      );
    });

    test('原地址自带查询串时原样带到末尾', () {
      expect(
        MirrorDownloadService.buildImageProxyUrlForBase(
          'https://abc.hath.network/h/x/1.webp?keystamp=1-abc',
          'https://proxy.4545810.xyz',
        ),
        'https://proxy.4545810.xyz/h/x/1.webp?proxy_host=abc.hath.network'
        '&proxy_scheme=https&keystamp=1-abc',
      );
    });
  });

  group('resolveDisplayImageUrl', () {
    setUp(() {
      mirrorDownloadSetting.enableMirrorBrowse.value = true;
      mirrorDownloadSetting.mirrors.value =
          List<MirrorSiteConfig>.from(MirrorDownloadSetting.defaultMirrors());
    });

    test('H@H 缩略图不会被改写到拒绝该目标域的 moonchan 代理', () {
      final String url = mirrorDownloadService.resolveDisplayImageUrl(
        'https://zoycbewnml.hath.network/c2/b32yzd31d176no1ark/4199496-0.webp',
      );
      expect(Uri.parse(url).host, 'proxy.4545810.xyz');
      expect(url, contains('proxy_host=zoycbewnml.hath.network'));
    });

    test('ehgt 封面仍被改写到放行它的代理', () {
      final String url = mirrorDownloadService.resolveDisplayImageUrl(
        'https://ehgt.org/w/02/659/55003-oyrvelii.webp',
      );
      expect(url, contains('proxy_host=ehgt.org'));
      expect(Uri.parse(url).host, isNot('ehgt.org'));
    });

    test('带 gid 时 H@H 仍落到放行它的给页镜像代理', () {
      mirrorDownloadService.noteServingMirror(4199496, 'moonchan_4545');
      final String url = mirrorDownloadService.resolveDisplayImageUrl(
        'https://abc.hath.network/h/x/1.webp',
        gid: 4199496,
      );
      expect(Uri.parse(url).host, 'proxy.4545810.xyz');
    });

    test('已是代理地址或镜像自托管图不二次包装', () {
      const String proxied =
          'https://proxy.moonchan.xyz/w/01/1.webp?proxy_host=ehgt.org&proxy_scheme=https';
      expect(mirrorDownloadService.resolveDisplayImageUrl(proxied), proxied);
      expect(
        mirrorDownloadService.resolveDisplayImageUrl(
            'https://ex.4545810.xyz/h/x/1.webp'),
        'https://ex.4545810.xyz/h/x/1.webp',
      );
    });

    test('所有启用代理都不放行目标域时保持原地址，不改写成必然 403', () {
      mirrorDownloadSetting.mirrors.value = <MirrorSiteConfig>[
        const MirrorSiteConfig(
          id: 'proxyMoonchan',
          name: '月岛反代',
          baseUrl: MirrorDownloadSetting.proxyMoonchanBaseUrl,
          enabled: true,
          useProxy: false,
        ),
      ];
      const String origin = 'https://abc.hath.network/h/x/1.webp';
      expect(mirrorDownloadService.resolveDisplayImageUrl(origin), origin);
    });

    test('关闭镜像浏览时原样返回', () {
      mirrorDownloadSetting.enableMirrorBrowse.value = false;
      const String origin = 'https://zoycbewnml.hath.network/c2/b32/1.webp';
      expect(mirrorDownloadService.resolveDisplayImageUrl(origin), origin);
      mirrorDownloadSetting.enableMirrorBrowse.value = true;
    });
  });

  group('rewriteToMirrorImageUrlForReading', () {
    setUp(() {
      mirrorDownloadSetting.enableMirrorBrowse.value = true;
      mirrorDownloadSetting.enableMirrorDownload.value = true;
      mirrorDownloadSetting.mirrors.value =
          List<MirrorSiteConfig>.from(MirrorDownloadSetting.defaultMirrors());
    });

    test('给页镜像是 ex.moonchan.xyz 时，H@H 图改走放行它的 4545810 代理而不是 moonchan', () {
      mirrorDownloadService.noteServingMirror(4420284, 'moonchan');
      final String url = mirrorDownloadService.rewriteToMirrorImageUrlForReading(
        4420284,
        'https://abc.hath.network/h/x/1.webp',
      );
      expect(Uri.parse(url).host, 'proxy.4545810.xyz');
      expect(url, contains('proxy_host=abc.hath.network'));
    });

    test('给页镜像是 ex.moonchan.xyz 时，ehgt 图仍走 moonchan 代理', () {
      mirrorDownloadService.noteServingMirror(4420285, 'moonchan');
      final String url = mirrorDownloadService.rewriteToMirrorImageUrlForReading(
        4420285,
        'https://ehgt.org/w/02/1.webp',
      );
      expect(Uri.parse(url).host, 'proxy.moonchan.xyz');
      expect(url, contains('proxy_host=ehgt.org'));
    });

    test('已是镜像代理地址或镜像自托管图不二次包装', () {
      mirrorDownloadService.noteServingMirror(4420286, 'moonchan');
      const String proxied =
          'https://proxy.moonchan.xyz/h/x/1.webp?proxy_host=abc.hath.network&proxy_scheme=https';
      expect(
        mirrorDownloadService.rewriteToMirrorImageUrlForReading(
            4420286, proxied),
        proxied,
      );
      const String hosted = 'https://ex.4545810.xyz/h/x/1.webp';
      expect(
        mirrorDownloadService.rewriteToMirrorImageUrlForReading(
            4420286, hosted),
        hosted,
      );
    });
  });
}
