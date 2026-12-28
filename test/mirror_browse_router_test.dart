import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/service/mirror_browse_router.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';

void main() {
  group('isBrowseableOriginPath', () {
    test('公共页面允许镜像接管', () {
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/')),
          isTrue);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/?f_search=test')),
          isTrue);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/g/4381169/bd698c8136/')),
          isTrue);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/s/abcdef1234/1-2')),
          isTrue);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/tag/female%3Aanal')),
          isTrue);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/popular')),
          isTrue);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://e-hentai.org/toplist.php?tl=15')),
          isTrue);
      expect(
        MirrorBrowseRouter.isBrowseableOriginPath(
            Uri.parse('https://exhentai.org/uploader/someone')),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.isBrowseableOriginPath(
            Uri.parse('https://exhentai.org/gallerytorrents.php?gid=1545654&t=fd713ba7b1')),
        isTrue,
      );
    });

    test('登录态页面必须留在原站', () {
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/favorites.php')),
          isFalse);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/watched')),
          isFalse);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/mytags')),
          isFalse);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://e-hentai.org/home.php')),
          isFalse);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://e-hentai.org/uconfig.php')),
          isFalse);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://e-hentai.org/hathperks.php')),
          isFalse);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://exhentai.org/api.php')),
          isFalse);
    });

    test('非 E 站域名不参与镜像路由', () {
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://example.com/g/1/x/')),
          isFalse);
      expect(
          MirrorBrowseRouter.isBrowseableOriginPath(
              Uri.parse('https://ex.moonchan.xyz/g/1/x/')),
          isFalse);
    });
  });

  group('buildMirrorUrl', () {
    test('保留路径与原站 query（镜像支持 ?next / ?f_search / inline_set）', () {
      expect(
        MirrorBrowseRouter.buildMirrorUrl(
            Uri.parse('https://exhentai.org/g/4381169/bd698c8136/'),
            'https://ex.moonchan.xyz/'),
        'https://ex.moonchan.xyz/g/4381169/bd698c8136/',
      );
      expect(
        MirrorBrowseRouter.buildMirrorUrl(
            Uri.parse('https://exhentai.org/?f_search=test'),
            'https://ex.moonchan.xyz'),
        'https://ex.moonchan.xyz/?f_search=test',
      );
      expect(
        MirrorBrowseRouter.buildMirrorUrl(
          Uri.parse('https://exhentai.org/?f_search=test&inline_set=dm_e'),
          'https://ex.moonchan.xyz',
        ),
        'https://ex.moonchan.xyz/?f_search=test&inline_set=dm_e',
      );
    });

    test('通用反代基址按原站 Host 改写 proxy_host：EX 走 exhentai.org，EH 保持 e-hentai.org', () {
      expect(
        MirrorBrowseRouter.buildMirrorUrl(
          Uri.parse('https://exhentai.org/?f_search=test&inline_set=ts_l'),
          'https://proxy.4545810.xyz/?proxy_host=e-hentai.org&proxy_scheme=https',
        ),
        'https://proxy.4545810.xyz/?proxy_host=exhentai.org&proxy_scheme=https&f_search=test&inline_set=ts_l',
      );
      expect(
        MirrorBrowseRouter.buildMirrorUrl(
          Uri.parse('https://exhentai.org/g/4189443/01f3f0c373/?p=57'),
          'https://proxy.4545810.xyz/?proxy_host=e-hentai.org&proxy_scheme=https',
        ),
        'https://proxy.4545810.xyz/g/4189443/01f3f0c373/?proxy_host=exhentai.org&proxy_scheme=https&p=57',
      );
      expect(
        MirrorBrowseRouter.buildMirrorUrl(
          Uri.parse('https://e-hentai.org/g/4189443/01f3f0c373/'),
          'https://proxy.moonchan.xyz/?proxy_host=e-hentai.org&proxy_scheme=https',
        ),
        'https://proxy.moonchan.xyz/g/4189443/01f3f0c373/?proxy_host=e-hentai.org&proxy_scheme=https',
      );
    });

    test('通用反代保留全部搜索/翻页/展示参数，不丢任一筛选项', () {
      final Uri origin = Uri.parse(
        'https://exhentai.org/?f_search=foo&f_cats=1016&f_sh=on&f_sto=on&f_spf=15&f_spt=120'
        '&f_srdd=4&f_sfl=on&f_sfu=on&f_sft=on&favcat=0&inline_set=dm_e&prev=100&next=99&seek=2026-01-02',
      );
      final Uri mirrored = Uri.parse(MirrorBrowseRouter.buildMirrorUrl(
        origin,
        'https://proxy.moonchan.xyz/?proxy_host=e-hentai.org&proxy_scheme=https',
      ));
      final Map<String, String> actual = mirrored.queryParameters;
      expect(mirrored.host, 'proxy.moonchan.xyz');
      expect(mirrored.path, '/');
      expect(actual['proxy_host'], 'exhentai.org');
      expect(actual['proxy_scheme'], 'https');
      for (final MapEntry<String, String> entry in origin.queryParameters.entries) {
        expect(actual[entry.key], entry.value, reason: '镜像改写丢失参数 ${entry.key}');
      }
      expect(actual.length, origin.queryParameters.length + 2);
    });

    test('/gallerytorrents.php 与 /torrent/*.torrent 也能拼出镜像地址', () {
      expect(
        MirrorBrowseRouter.buildMirrorUrl(
          Uri.parse('https://exhentai.org/gallerytorrents.php?gid=1545654&t=fd713ba7b1'),
          'https://ex.moonchan.xyz',
        ),
        'https://ex.moonchan.xyz/gallerytorrents.php?gid=1545654&t=fd713ba7b1',
      );
      expect(
        MirrorBrowseRouter.buildMirrorUrl(
          Uri.parse('https://exhentai.org/torrent/1545654/dc2u7hjhto3o80fk0p/08c759607334749efd2d1193ada0ab80b576fce5.torrent'),
          'https://proxy.moonchan.xyz/?proxy_host=e-hentai.org&proxy_scheme=https',
        ),
        'https://proxy.moonchan.xyz/torrent/1545654/dc2u7hjhto3o80fk0p/08c759607334749efd2d1193ada0ab80b576fce5.torrent?proxy_host=exhentai.org&proxy_scheme=https',
      );
    });
  });

  group('looksLikeValidPage', () {
    final Uri detail = Uri.parse('https://exhentai.org/g/4381169/bd698c8136/');
    final Uri list = Uri.parse('https://exhentai.org/?f_search=test');
    final Uri imagePage = Uri.parse('https://exhentai.org/s/abcdef1234/1-2');

    test('真正的 E 站页面判为有效', () {
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
            '<html><h1 id="gn">title</h1><table id="gdt"></table></html>',
            detail),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          '<html><div class="searchtext">Found 3,387 results.</div><a href="/g/1/x/">a</a></html>',
          list,
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
            '<html><img id="img" src="https://x.hath.network/a.jpg"></html>',
            imagePage),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          '<html><div id="torrentinfo"><form action="/gallerytorrents.php?gid=1&amp;t=x"></form></div></html>',
          Uri.parse('https://exhentai.org/gallerytorrents.php?gid=1&t=x'),
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          '<html><div id="torrentinfo"><div>There are no torrents for this gallery.</div></div></html>',
          Uri.parse('https://exhentai.org/gallerytorrents.php?gid=1&t=x'),
        ),
        isTrue,
      );
    });

    test('种子页的镜像 SPA 外壳或限流页判为无效', () {
      final Uri torrentPage = Uri.parse('https://exhentai.org/gallerytorrents.php?gid=1&t=x');
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          '<html><link href="/_app/immutable/assets/0.css"><div id="app-loading"></div></html>',
          torrentPage,
        ),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          '<html>Your IP address has been temporarily banned (1 hour)</html>',
          torrentPage,
        ),
        isFalse,
      );
    });

    test('镜像 SPA 外壳判为无效', () {
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          '<html><link href="/_app/immutable/assets/0.css"><div id="app-loading"></div></html>',
          detail,
        ),
        isFalse,
      );
    });

    test('限流页 / Cloudflare 页判为无效', () {
      expect(
          MirrorBrowseRouter.looksLikeValidPage(
              '<html>Sad Panda</html>', detail),
          isFalse);
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
            '<html>Your IP address has been temporarily banned (1 hour)</html>',
            list),
        isFalse,
      );
      expect(
          MirrorBrowseRouter.looksLikeValidPage(
              '<html>Just a moment...</html>', list),
          isFalse);
      expect(MirrorBrowseRouter.looksLikeValidPage('', list), isFalse);
    });
  });

  group('absolutizeHrefs', () {
    test('镜像的相对条目链接补成原站绝对地址，才能被解析器识别', () {
      final String html = MirrorBrowseRouter.absolutizeHrefs(
        '<div class="gl1t"><a href="/g/4381541/42885e37d7/">名称</a>'
        '<a href="/tag/female%3Aanal">tag</a>'
        '<img src="https://ehgt.org/w/02/853/a.webp"></div>',
      );

      expect(html.contains('href="https://exhentai.org/g/4381541/42885e37d7/"'),
          isTrue);
      expect(html.contains('href="https://exhentai.org/tag/female%3Aanal"'),
          isTrue);
      expect(html.contains('src="https://ehgt.org/w/02/853/a.webp"'), isFalse);
      /// 代理域按「放行该目标域」挑：ehgt 走默认代理，不再固定给页镜像。
      expect(html.contains('src="https://proxy.moonchan.xyz/w/02/853/a.webp'),
          isTrue);
      expect(html.contains('proxy_host=ehgt.org&proxy_scheme=https'), isTrue);
      expect(
          GalleryUrl.parse('https://exhentai.org/g/4381541/42885e37d7/').token,
          '42885e37d7');
    });

    test('已是绝对地址的 href 不会被二次改写', () {
      const String origin =
          '<a href="https://exhentai.org/g/1/abcdef1234/">x</a>';
      expect(MirrorBrowseRouter.absolutizeHrefs(origin), origin);
    });
  });

  group('cooldown', () {
    test('失败后进入冷却，可按 key 清除', () {
      final Uri uri = Uri.parse('https://exhentai.org/g/1/abcdef1234/');
      final String key =
          MirrorBrowseRouter.cooldownKey(uri, 'https://exhentai.org');
      expect(MirrorBrowseRouter.isCoolingDown(key), isFalse);
      MirrorBrowseRouter.markFailure(key);
      expect(MirrorBrowseRouter.isCoolingDown(key), isTrue);
      MirrorBrowseRouter.clearFailure(key);
      expect(MirrorBrowseRouter.isCoolingDown(key), isFalse);
    });

    test('镜像整站故障冷却按归一化 baseUrl 标记并清除', () {
      const String base = 'https://ex.moonchan.xyz';
      expect(MirrorBrowseRouter.isMirrorCoolingDown('$base/'), isFalse);
      MirrorBrowseRouter.markMirrorOutage('$base/');
      expect(MirrorBrowseRouter.isMirrorCoolingDown(base), isTrue);
      expect(
        MirrorBrowseRouter.mirrorOutageCooldown.inSeconds,
        greaterThanOrEqualTo(30),
      );
      MirrorBrowseRouter.clearMirrorFailure(base);
      expect(MirrorBrowseRouter.isMirrorCoolingDown('$base/'), isFalse);
    });

    test('Cloudflare 520–524 判定为源站故障，其余状态不算', () {
      for (final int code in <int>[520, 521, 522, 523, 524]) {
        expect(MirrorBrowseRouter.isCloudflareOriginOutage(code), isTrue);
      }
      for (final int code in <int>[200, 403, 500, 503, 525]) {
        expect(MirrorBrowseRouter.isCloudflareOriginOutage(code), isFalse);
      }
    });
  });

  group('origin ban page', () {
    test('识别反代出口 IP 被 E 站限流的 ban 页', () {
      expect(
        MirrorBrowseRouter.isOriginBanPage(
          'This IP address has been temporarily banned due to an excessive request rate.',
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.isOriginBanPage(
          'Your IP address has been temporarily banned for excessive pageloads.',
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.isOriginBanPage('<div id="gn">gallery</div>'),
        isFalse,
      );
      expect(MirrorBrowseRouter.isOriginBanPage(''), isFalse);
    });

    test('ban 冷却为 5 分钟级，长于普通镜像故障冷却', () {
      expect(
        MirrorBrowseRouter.mirrorOriginBanCooldown.inMinutes,
        greaterThanOrEqualTo(5),
      );
      expect(
        MirrorBrowseRouter.mirrorOriginBanCooldown >
            MirrorBrowseRouter.mirrorOutageCooldown,
        isTrue,
      );
    });
  });

  group('orderMirrorsByHealth', () {
    const MirrorSiteConfig a = MirrorSiteConfig(
      id: 'a',
      name: 'A',
      baseUrl: 'https://a.example',
      enabled: true,
    );
    const MirrorSiteConfig b = MirrorSiteConfig(
      id: 'b',
      name: 'B',
      baseUrl: 'https://b.example',
      enabled: true,
      lastStatus: MirrorProbeStatus.available,
    );
    const MirrorSiteConfig c = MirrorSiteConfig(
      id: 'c',
      name: 'C',
      baseUrl: 'https://c.example',
      enabled: true,
    );

    test('未成功过时：持久化可用优先，其余保持配置顺序', () {
      final List<MirrorSiteConfig> ordered =
          MirrorBrowseRouter.orderMirrorsByHealth(
              <MirrorSiteConfig>[a, b, c]);
      expect(ordered.map((MirrorSiteConfig e) => e.id).toList(),
          <String>['b', 'a', 'c']);
    });

    test('本次运行最近成功过的镜像排最前', () {
      MirrorBrowseRouter.noteMirrorSuccess(c.baseUrl);
      final List<MirrorSiteConfig> ordered =
          MirrorBrowseRouter.orderMirrorsByHealth(
              <MirrorSiteConfig>[a, b, c]);
      expect(ordered.map((MirrorSiteConfig e) => e.id).toList(),
          <String>['c', 'b', 'a']);
      MirrorBrowseRouter.noteMirrorSuccess(a.baseUrl);
      final List<MirrorSiteConfig> ordered2 =
          MirrorBrowseRouter.orderMirrorsByHealth(
              <MirrorSiteConfig>[a, b, c]);
      expect(ordered2.first.id, 'a');
    });
  });
}
