import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/mirror_browse_router.dart';

/// 镜像页面有效性判定。
///
/// 2026-12-15 实机事故：图页 `/s/...` 只有约 4KB，页面尾部带镜像站自己的
/// `static.cloudflareinsights.com/beacon.min.js` 统计脚本。旧规则「含 cloudflare 且 <10KB 即无效」
/// 把**每一张**图页都判成无效，在线阅读一直停在「解析URL中」并报
/// `Mirror unavailable: all enabled mirrors failed for /s/...`；同一地址走下载链路
/// （另一套 classifyMirrorResponse）却一直正常。
void main() {
  final Uri imagePageUri = Uri.parse('https://exhentai.org/s/2c401353c6/4406755-1');
  final Uri listPageUri = Uri.parse('https://exhentai.org/');

  const String cfBeacon =
      '<script defer src="https://static.cloudflareinsights.com/beacon.min.js/v833ccba57c9e4d2798f2e76cebdd09a11778172276447"></script>';

  group('looksLikeValidPage', () {
    test('4KB 图页即使带 cloudflare 统计脚本也必须是有效页', () {
      final String body = '<!DOCTYPE html><html lang="en"><head><title>gallery title</title>'
          '$cfBeacon</head><body>'
          '<img id="img" src="https://proxy.moonchan.xyz/h/abc?proxy_host=x.hath.network&proxy_scheme=https">'
          '<div id="i3"></div>'
          '${'x' * 3200}'
          '</body></html>';
      expect(body.length, lessThan(10000));
      expect(MirrorBrowseRouter.looksLikeValidPage(body, imagePageUri), isTrue);
    });

    test('Cloudflare 浏览器验证拦截页仍然判无效', () {
      final String body = '<!DOCTYPE html><html><head><title>Just a moment...</title>'
          '<script src="/cdn-cgi/challenge-platform/h/b/orchestrate/jsch/v1"></script>'
          '</head><body>Enable JavaScript and cookies to continue</body></html>';
      expect(MirrorBrowseRouter.looksLikeValidPage(body, imagePageUri), isFalse);
    });

    test('图页缺少 img/i3 节点判无效（防止把壳页当正文）', () {
      final String body = '<!DOCTYPE html><html><head><title>x</title>$cfBeacon</head>'
          '<body>${'x' * 4200}</body></html>';
      expect(MirrorBrowseRouter.looksLikeValidPage(body, imagePageUri), isFalse);
    });

    test('列表页带 cloudflare 统计脚本仍算有效页', () {
      final String body = '<!DOCTYPE html><html><head>$cfBeacon</head><body>'
          '<table class="itg"></table><a href="https://exhentai.org/g/1/abc/">g</a>'
          '</body></html>';
      expect(MirrorBrowseRouter.looksLikeValidPage(body, listPageUri), isTrue);
    });

    test('搜索零结果的“什么也没有”/No hits found 页面算有效页而不是镜像故障', () {
      final Uri searchUri =
          Uri.parse('https://exhentai.org/?f_search=character%3A%22robin%24%22+dockgirl');
      final String zhEmpty = '<!DOCTYPE html><html lang="zh-hans"><head>$cfBeacon</head><body>'
          '<div id="searchbox"></div>'
          '<div style="position:relative; z-index:2"><p style="text-align:center; font-style:italic; '
          'margin-bottom:10px">什么也没有</p></div></body></html>';
      final String enEmpty = '<!DOCTYPE html><html><head>$cfBeacon</head><body>'
          '<div id="searchbox"></div>'
          '<p>No unfiltered results in this page.</p></body></html>';
      expect(MirrorBrowseRouter.looksLikeValidPage(zhEmpty, listPageUri), isTrue);
      expect(MirrorBrowseRouter.looksLikeValidPage(zhEmpty, searchUri), isTrue);
      expect(MirrorBrowseRouter.looksLikeValidPage(enEmpty, searchUri), isTrue);
    });

    test('详情页/图页不会仅凭零结果字样被误判为有效页', () {
      final String emptyText = '<!DOCTYPE html><html><head>$cfBeacon</head><body>'
          '<p>什么也没有</p>${'x' * 4200}</body></html>';
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          emptyText,
          Uri.parse('https://exhentai.org/g/1/abc/'),
        ),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          emptyText,
          Uri.parse('https://exhentai.org/s/abc/1-1'),
        ),
        isFalse,
      );
    });

    test('Spa 外壳与 Sad Panda 仍然判无效', () {
      final String spaShell = '<!DOCTYPE html><html><head>'
          '<script type="module" src="/_app/immutable/entry/start.js"></script></head>'
          '<body>${'x' * 4200}</body></html>';
      expect(MirrorBrowseRouter.looksLikeValidPage(spaShell, imagePageUri), isFalse);
      expect(
        MirrorBrowseRouter.looksLikeValidPage(
          '<html><body>Sad Panda is here. ${'x' * 4200}</body></html>',
          imagePageUri,
        ),
        isFalse,
      );
    });
  });
}