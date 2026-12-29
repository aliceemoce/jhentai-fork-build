import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/mirror_browse_router.dart';

/// F73 附带的 Android 收藏修复：登录态页面/写入经通用反代（proxy_host=exhentai.org）。
void main() {
  group('isReverseProxyLoginPath', () {
    test('收藏列表与收藏弹窗在 EX / EH 原站主机上命中', () {
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://exhentai.org/favorites.php?favcat=0')),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(
          Uri.parse('https://exhentai.org/gallerypopups.php?gid=1&t=abc&act=addfav'),
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://e-hentai.org/favorites.php')),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://exhentai.org/mytags?tagset=1')),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://e-hentai.org/mytags?tagset=1')),
        isTrue,
      );
    });

    test('镜像自身域名、其它登录页与非收藏路径不命中', () {
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://proxy.moonchan.xyz/favorites.php')),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://exhentai.org/home.php')),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://exhentai.org/g/123/abc/')),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://exhentai.org/favorites.php2')),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://exhentai.org/mytags2')),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.isReverseProxyLoginPath(Uri.parse('https://proxy.moonchan.xyz/mytags')),
        isFalse,
      );
    });
  });

  group('looksLikeValidLoginPage', () {
    final Uri favoritesUri = Uri.parse('https://exhentai.org/favorites.php?favcat=0');
    final Uri popupUri = Uri.parse('https://exhentai.org/gallerypopups.php?gid=1&t=abc&act=addfav');

    test('收藏页含 favsel / nb 判有效', () {
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><head><title>ExHentai.org</title></head><body><div id="nb"></div>'
          '<select id="favsel"><option value="0">Favorites</option></select></body></html>',
          favoritesUri,
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><body><div id="nb"></div><a href="/favorites.php?favcat=0">Favorites</a></body></html>',
          favoritesUri,
        ),
        isTrue,
      );
    });

    test('收藏页为空、挑战页、SPA 壳页、sad panda 判无效', () {
      expect(MirrorBrowseRouter.looksLikeValidLoginPage('', favoritesUri), isFalse);
      expect(MirrorBrowseRouter.looksLikeValidLoginPage('   ', favoritesUri), isFalse);
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><head><title>Just a moment...</title>'
          '<script src="/cdn-cgi/challenge-platform/h/b/orchestrate/jsch/v1"></script></head>'
          '<body>Enable JavaScript and cookies to continue</body></html>',
          favoritesUri,
        ),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><body><script src="/_app/immutable/entry.js"></script></body></html>',
          favoritesUri,
        ),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><body>Sad Panda... This gallery has been removed.</body></html>',
          favoritesUri,
        ),
        isFalse,
      );
    });

    test('收藏弹窗含 favcat 或 apply 判有效', () {
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><body><form><select name="favcat"><option value="0">Favorites</option></select>'
          '<input type="submit" name="apply" value="Apply"></form></body></html>',
          popupUri,
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><body><input type="submit" name="apply" value="Apply"></body></html>',
          popupUri,
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage('<html><body>error</body></html>', popupUri),
        isFalse,
      );
    });

    test('我的标签页只认含 usertags_outer / tagset_outer 的真实页面', () {
      final Uri myTagsUri = Uri.parse('https://exhentai.org/mytags?tagset=1');
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><head><title>ExHentai.org</title></head><body>'
          '<div id="outer"><div id="tagset_outer"></div><div id="usertags_outer"></div></div></body></html>',
          myTagsUri,
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><head><title>ExHentai.org</title></head><body>'
          '<div id="tagset_outer"><select><option value="1">Tagset #1</option></select></div></body></html>',
          myTagsUri,
        ),
        isTrue,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage('<html><head><title>ExHentai.org</title></head><body>login</body></html>', myTagsUri),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          'This IP address has been temporarily banned due to an excessive request rate.',
          myTagsUri,
        ),
        isFalse,
      );
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPage(
          '<html><head><title>月岛 - 匿名版</title></head><body>anonymous</body></html>',
          myTagsUri,
        ),
        isFalse,
      );
    });
  });

  group('looksLikeValidLoginPostResponse', () {
    test('原站真实响应判有效（包括收藏夹已满 / key 错误等原站文本）', () {
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('"Key missing, or incorrect key provided."'), isTrue);
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('Added to Favorites'), isTrue);
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('<html><body>OK</body></html>'), isTrue);
    });

    test('空响应、挑战页、sad panda、反代错误页、SPA 壳判无效', () {
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse(''), isFalse);
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('  \n '), isFalse);
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPostResponse(
          '<html><head><title>Just a moment...</title>'
          '<script src="/cdn-cgi/challenge-platform/h/b/orchestrate/jsch/v1"></script></head>'
          '<body>Enable JavaScript and cookies to continue</body></html>',
        ),
        isFalse,
      );
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('<html><body>Sad Panda</body></html>'), isFalse);
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('Your IP address has been temporarily banned'), isFalse);
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('This IP address has been temporarily banned'), isFalse);
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('<html>502 Bad Gateway</html>'), isFalse);
      expect(MirrorBrowseRouter.looksLikeValidLoginPostResponse('Origin is unreachable'), isFalse);
      expect(
        MirrorBrowseRouter.looksLikeValidLoginPostResponse('<html><script src="/_app/immutable/a.js"></script></html>'),
        isFalse,
      );
    });
  });
}