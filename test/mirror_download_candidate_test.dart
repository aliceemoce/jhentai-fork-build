import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';

void main() {
  group('unwrapMirrorImageProxyUrl', () {
    test('反解 H@H 代理地址时保留目标 host:port、path 与原始查询串', () {
      const String proxied =
          'https://proxy.4545810.xyz/h/1ace4cff-167500-1024-1024-wbp/keystamp=1798652400-8973e4558c;fileindex=260416741;xres=1280/1.webp'
          '?proxy_host=msckxzb.lfqhszcuuxig.hath.network%3A8443&proxy_scheme=https';
      expect(
        MirrorDownloadService.unwrapMirrorImageProxyUrl(proxied),
        'https://msckxzb.lfqhszcuuxig.hath.network:8443/h/1ace4cff-167500-1024-1024-wbp/keystamp=1798652400-8973e4558c;fileindex=260416741;xres=1280/1.webp',
      );
    });

    test('非代理原地址返回 null', () {
      expect(
        MirrorDownloadService.unwrapMirrorImageProxyUrl(
            'https://abc.hath.network/h/x/1.webp'),
        isNull,
      );
    });
  });

  group('imageDownloadCandidateUrls', () {
    const MirrorSiteConfig moonchan = MirrorSiteConfig(
      id: 'moonchan',
      name: '月岛镜像',
      baseUrl: 'https://ex.moonchan.xyz',
      enabled: true,
      useProxy: false,
    );
    const MirrorSiteConfig moonchan4545 = MirrorSiteConfig(
      id: 'moonchan_4545',
      name: '月岛镜像2',
      baseUrl: 'https://ex.4545810.xyz',
      enabled: true,
      useProxy: false,
    );

    setUp(() {
      mirrorDownloadSetting.enableMirrorDownload.value = true;
      mirrorDownloadSetting.enableMirrorBrowse.value = true;
      mirrorDownloadSetting.mirrors.value = <MirrorSiteConfig>[
        moonchan,
        moonchan4545,
      ];
    });

    test('旧库存代理地址：第一候选必须是原始 H@H 直链，其次是放行 H@H 的镜像代理', () {
      mirrorDownloadService.noteServingMirror(4371996, 'moonchan');
      const String proxied =
          'https://proxy.4545810.xyz/h/abc-1/51.jpg?proxy_host=node.hath.network%3A1410&proxy_scheme=https';
      final List<String> candidates =
          mirrorDownloadService.imageDownloadCandidateUrls(4371996, proxied);
      expect(candidates.first, startsWith('https://node.hath.network:1410/h/abc-1/51.jpg'));
      expect(candidates, contains(proxied));
      expect(
        candidates.any((String u) => Uri.parse(u).host == 'proxy.4545810.xyz'),
        isTrue,
      );
      expect(
        candidates.any((String u) => Uri.parse(u).host == 'proxy.moonchan.xyz'),
        isFalse,
      );
    });

    test('原始 H@H 地址：直链优先并追加镜像代理回退', () {
      const String origin = 'https://abc.hath.network/h/x/1.webp';
      final List<String> candidates =
          mirrorDownloadService.imageDownloadCandidateUrls(4371996, origin);
      expect(candidates.first, origin);
      expect(candidates.length, greaterThan(1));
      expect(candidates[1], contains('proxy.4545810.xyz'));
    });

    test('关闭代理候选时只返回原始直链', () {
      const String proxied =
          'https://proxy.4545810.xyz/h/abc-1/51.jpg?proxy_host=node.hath.network%3A1410&proxy_scheme=https';
      final List<String> candidates = mirrorDownloadService
          .imageDownloadCandidateUrls(4371996, proxied, allowProxy: false);
      expect(candidates, <String>['https://node.hath.network:1410/h/abc-1/51.jpg']);
    });

    test('镜像自托管图片不包装代理', () {
      const String hosted = 'https://ex.4545810.xyz/h/x/1.webp';
      expect(
        mirrorDownloadService.imageDownloadCandidateUrls(4371996, hosted),
        <String>[hosted],
      );
    });

    test('展示图 gid=0 同样原始直链优先并提供镜像回退', () {
      const String proxied =
          'https://proxy.4545810.xyz/t/abc.webp?proxy_host=ehgt.org&proxy_scheme=https';
      final List<String> candidates =
          mirrorDownloadService.imageDownloadCandidateUrls(0, proxied);
      expect(candidates.first, 'https://ehgt.org/t/abc.webp');
      expect(candidates, contains(proxied));
    });
  });

  group('isOrphanDownloadSlot', () {
    test('downloading/paused 之外的非完成状态且无任务判为孤儿', () {
      expect(
        GalleryDownloadService.isOrphanDownloadSlot(
          status: DownloadStatus.downloading,
          hasActiveTask: false,
        ),
        isTrue,
      );
      expect(
        GalleryDownloadService.isOrphanDownloadSlot(
          status: null,
          hasActiveTask: false,
        ),
        isTrue,
      );
    });

    test('还有在途任务或已终态不算孤儿', () {
      expect(
        GalleryDownloadService.isOrphanDownloadSlot(
          status: DownloadStatus.downloading,
          hasActiveTask: true,
        ),
        isFalse,
      );
      expect(
        GalleryDownloadService.isOrphanDownloadSlot(
          status: DownloadStatus.downloaded,
          hasActiveTask: false,
        ),
        isFalse,
      );
      expect(
        GalleryDownloadService.isOrphanDownloadSlot(
          status: DownloadStatus.downloadFailed,
          hasActiveTask: false,
        ),
        isFalse,
      );
    });
  });
}


