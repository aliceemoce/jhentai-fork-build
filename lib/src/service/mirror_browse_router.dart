import 'package:jhentai/src/setting/mirror_download_setting.dart';

/// 浏览链路（首页 / 搜索 / 标签 / 详情 / 缩略图 / 图页 / 排行榜）的镜像路由规则。
///
/// 只做纯字符串 / Uri 判定，不发起请求，供 [EHRequest] 的 GET 统一入口调用：
/// - 公共页面才允许交给镜像；
/// - 登录态页面（收藏、关注、我的标签、设置、上传、配额、论坛、归档）永远留在原站，
///   避免把 EX/EH 登录 Cookie 泄漏给第三方镜像；
/// - 收到镜像自己的 SPA 外壳或错误页时判定为无效，由调用方回退原站。
class MirrorBrowseRouter {
  MirrorBrowseRouter._();

  static const Set<String> loginOnlyPathPrefixes = <String>{
    '/favorites.php',
    '/watched',
    '/mytags',
    '/uconfig',
    '/settings',
    '/upload',
    '/exchange',
    '/hathperks',
    '/news',
    '/forums',
    '/home.php',
    '/archiver.php',
    '/api.php',
    '/login',
    '/register',
    '/manage',
  };

  static bool isOriginSiteHost(String host) =>
      host == 'exhentai.org' || host == 'e-hentai.org';

  static bool isBrowseableOriginPath(Uri uri) {
    if (!isOriginSiteHost(uri.host)) {
      return false;
    }
    final String path = uri.path.isEmpty ? '/' : uri.path;
    for (final String prefix in loginOnlyPathPrefixes) {
      if (path == prefix ||
          path.startsWith('$prefix/') ||
          path.startsWith('$prefix.')) {
        return false;
      }
    }
    if (path == '/' ||
        path == '/popular' ||
        path == '/toplist.php' ||
        path == '/gallerytorrents.php') {
      return true;
    }
    return path.startsWith('/g/') ||
        path.startsWith('/s/') ||
        path.startsWith('/tag/') ||
        path.startsWith('/uploader/');
  }

  /// 必须带登录态、且只能走原站路径的页面/接口。
  ///
  /// 普通镜像没有登录 Cookie 不可用；但通用反代（`proxy_host=exhentai.org`）在携带
  /// App 的 EX Cookie 时可以正常读取甚至转发 POST（实测收藏页 176KB 完整列表、
  /// gallerypopups addfav 弹窗页、addfav POST 均返回原站真实响应），
  /// 所以在镜像模式下这些路径交给通用反代，而不是在没代理的手机上直连被墙的原站。
  static const Set<String> reverseProxyLoginPaths = <String>{
    '/favorites.php',
    '/gallerypopups.php',

    /// 账号 My Tags（Hidden 标签即账号侧屏蔽规则）：镜像模式下用于把账号规则同步到
    /// 本地 `site_hidden_sync/*`。只允许带 EX Cookie 的通用反代，普通镜像仍不支持登录态。
    '/mytags',
  };

  static bool isReverseProxyLoginPath(Uri uri) {
    if (!isOriginSiteHost(uri.host)) {
      return false;
    }
    final String path = uri.path.isEmpty ? '/' : uri.path;
    return reverseProxyLoginPaths.contains(path);
  }

  /// 登录态页面（收藏列表 / 收藏弹窗）经通用反代返回后是否确实是 E 站原站 HTML。
  static bool looksLikeValidLoginPage(String body, Uri originUri) {
    if (body.trim().isEmpty) {
      return false;
    }
    if (isChallengePage(body)) {
      return false;
    }
    if (body.contains('_app/immutable') && !body.contains('id="nb"')) {
      return false;
    }
    final String lower = body.toLowerCase();
    if (lower.contains('sad panda') || lower.contains('temporarily banned')) {
      return false;
    }
    final String path = originUri.path.isEmpty ? '/' : originUri.path;
    if (path == '/favorites.php') {
      // 正常收藏页（无论收藏夹是否为空）都有收藏夹选择框或收藏页表单，且是 E 站页面壳。
      return body.contains('id="favsel"') ||
          (body.contains('id="nb"') && body.contains('/favorites.php'));
    }
    if (path == '/gallerypopups.php') {
      return body.contains('favcat') || body.contains('apply');
    }
    if (path == '/mytags') {
      // 真实 My Tags 页面含标签集下拉与用户标签容器；登录页/匿名跳转页/ban 页都不含。
      return body.contains('id="usertags_outer"') || body.contains('id="tagset_outer"');
    }
    return body.contains('id="nb"') || body.contains('<title>');
  }

  /// 登录态写入（addfav / favdel）经通用反代返回的响应是否来自原站而不是反代错误页。
  static bool looksLikeValidLoginPostResponse(String body) {
    final String trimmed = body.trim();
    if (trimmed.isEmpty) {
      return false;
    }
    if (isChallengePage(trimmed)) {
      return false;
    }
    final String lower = trimmed.toLowerCase();
    if (lower.contains('sad panda') ||
        lower.startsWith('your ip address') ||
        lower.startsWith('this ip address') ||
        lower.contains('bad gateway') ||
        lower.contains('origin is unreachable')) {
      return false;
    }
    if (trimmed.contains('_app/immutable')) {
      return false;
    }
    return true;
  }

  static String buildMirrorUrl(Uri originUri, String mirrorBaseUrl) {
    final String base = MirrorSiteConfig.normalizeBaseUrl(mirrorBaseUrl);
    final Uri baseUri = Uri.parse(base);
    final String path = originUri.path.isEmpty ? '/' : originUri.path;
    final Map<String, String> query =
        Map<String, String>.from(baseUri.queryParameters)
          ..addAll(originUri.queryParameters);
    applyReverseProxyTarget(query, originUri);
    return Uri(
      scheme: baseUri.scheme,
      host: baseUri.host,
      port: baseUri.hasPort ? baseUri.port : null,
      path: path,
      queryParameters: query.isEmpty ? null : query,
    ).toString();
  }

  /// 通用反代入口（基址带 `proxy_host`）必须按浏览器实际打开的目标站改写
  /// `proxy_host`：EX 画廊 Host 是 `exhentai.org`，不能沿用基址默认的
  /// `e-hentai.org`，否则反代会去 EH 找这本 EX 画廊并返回 Gallery Not Available。
  static void applyReverseProxyTarget(Map<String, String> query, Uri originUri) {
    if (!query.containsKey('proxy_host')) {
      return;
    }
    if (!isOriginSiteHost(originUri.host)) {
      return;
    }
    query['proxy_host'] = originUri.host;
    query['proxy_scheme'] = originUri.scheme;
  }

  /// 镜像返回的 HTML 用的是站内相对链接（`href="/g/{gid}/{token}/"`），
  /// 而解析器（[GalleryUrl.parse]）只认绝对的原站地址，列表页会整体解析失败。
  /// 这里把相对 href 补成原站绝对地址，后续点击仍按路由规则决定走镜像还是原站。
  ///
  /// [mirrorBaseUrl] 是给这一页的镜像：封面的图片代理必须用**它自己**的 proxy 域，
  /// 不能用别家镜像的代理去取它给出的图。
  static String absolutizeHrefs(String html, {String? mirrorBaseUrl}) {
    final String absolutized = html.replaceAllMapped(
      RegExp(r'href="/(?!/)'),
      (Match match) => 'href="https://exhentai.org/',
    );
    return rewriteThumbSrcToMirrorProxy(absolutized,
        mirrorBaseUrl: mirrorBaseUrl);
  }

  /// 封面和缩略图的 `src` 仍是 E 站图片域（ehgt.org / *.exhentai.org），
  /// 直接交给图片组件会走系统代理/E 站出口，既耗 IP 又经常 403 断图。
  /// 统一改写成该镜像自带的图片代理（`proxy.<镜像域>`），图片请求不再碰 E 站链路。
  static const String imageProxyBase = 'https://proxy.moonchan.xyz';

  static final RegExp _thumbSrcPattern = RegExp(
    r'(src|data-src)="(https?://(?:ehgt\.org|(?:[a-z0-9-]+\.)?exhentai\.org|(?:[a-z0-9-]+\.)?e-hentai\.org)/[^"]+)"',
    caseSensitive: false,
  );

  /// 取这一页该用的图片代理域：优先用给页镜像自己的 `proxy.<镜像域>`；
  /// 该镜像没有可用代理域时，只有启用了月岛系镜像才回落 `proxy.moonchan.xyz`
  /// （fangliding / nmbyd2 没有可用代理，硬改写会整屏断图，此时保留原始 src）。
  static String? _proxyBaseFor(String? mirrorBaseUrl) {
    final String? ownProxy = mirrorBaseUrl == null
        ? null
        : imageProxyBaseForMirrorBaseUrl(mirrorBaseUrl);
    if (ownProxy != null) {
      return ownProxy;
    }
    final bool hasMoonchan = mirrorDownloadSetting.enabledMirrors
        .any((MirrorSiteConfig m) => m.baseUrl.contains('moonchan'));
    return hasMoonchan ? imageProxyBase : null;
  }

  /// 按**这张图自己的目标域**选代理域：反代的白名单互不相同，
  /// `proxy.moonchan.xyz` 对 `*.hath.network` 直接 403（EX small 缩略图整片裂图），
  /// 所以先看默认代理放不放行（`ehgt.org` / `s.exhentai.org` 这类要带 Cookie
  /// 的缩略图保持原有出口），再退到给页镜像代理与其它镜像代理；
  /// 全都不放行则保留原 src。
  static String? _proxyBaseForTarget(String? mirrorBaseUrl, String targetHost) {
    if (imageProxyAllowsTargetHost(imageProxyBase, targetHost)) {
      return imageProxyBase;
    }
    final String? ownProxy = mirrorBaseUrl == null
        ? null
        : imageProxyBaseForMirrorBaseUrl(mirrorBaseUrl);
    if (ownProxy != null &&
        imageProxyAllowsTargetHost(ownProxy, targetHost)) {
      return ownProxy;
    }
    for (final MirrorSiteConfig mirror in mirrorDownloadSetting.enabledMirrors) {
      final String? base = imageProxyBaseForMirrorBaseUrl(mirror.baseUrl);
      if (base == null || !imageProxyAllowsTargetHost(base, targetHost)) {
        continue;
      }
      return base;
    }
    return null;
  }

  static String rewriteThumbSrcToMirrorProxy(String html,
      {String? mirrorBaseUrl}) {
    if (mirrorDownloadSetting.enableMirrorBrowse.value == false) {
      return html;
    }
    if (_proxyBaseFor(mirrorBaseUrl) == null) {
      return html;
    }
    return html.replaceAllMapped(_thumbSrcPattern, (Match match) {
      final String attr = match.group(1)!;
      final Uri? uri = Uri.tryParse(match.group(2)!);
      if (uri == null) {
        return match.group(0)!;
      }
      final String? proxyBase = _proxyBaseForTarget(mirrorBaseUrl, uri.host);
      if (proxyBase == null) {
        return match.group(0)!;
      }
      final String hostWithPort =
          uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
      final StringBuffer proxyUrl = StringBuffer(proxyBase)..write(uri.path);
      proxyUrl.write(
          '?proxy_host=${Uri.encodeComponent(hostWithPort)}&proxy_scheme=${uri.scheme}');
      if (uri.query.isNotEmpty) {
        proxyUrl.write('&${uri.query}');
      }
      return '$attr="$proxyUrl"';
    });
  }

  /// 校验收到的页面确实是 E 站 HTML，而不是镜像的 SPA 外壳或错误页。
  static bool looksLikeValidPage(String body, Uri originUri) {
    if (body.trim().isEmpty) {
      return false;
    }
    if (body.contains('_app/immutable') &&
        !body.contains('id="gn"') &&
        !body.contains('id="img"')) {
      return false;
    }
    final String lower = body.toLowerCase();
    if (lower.contains('sad panda') || lower.contains('temporarily banned')) {
      return false;
    }

    /// Cloudflare 只有「Just a moment / 浏览器验证」这一类**拦截页**才算无效内容。
    /// 正常页面尾部的 `cloudflareinsights.com/beacon.min.js` 统计脚本同样带 cloudflare 字样，
    /// 早先「含 cloudflare 且 <10KB 即判无效」的规则把 4KB 左右的图页 `/s/...` 全判死了：
    /// 在线阅读每一页都报 `Mirror unavailable: all enabled mirrors failed for /s/...`，
    /// 而下载链路用的是另一套 `classifyMirrorResponse`，所以同样的地址下载一直正常。
    if (isChallengePage(body)) {
      return false;
    }
    final String path = originUri.path.isEmpty ? '/' : originUri.path;
    if (path.startsWith('/g/')) {
      return body.contains('id="gn"') || body.contains('id="gd1"');
    }
    if (path.startsWith('/s/')) {
      return body.contains('id="img"') || body.contains('id="i3"');
    }

    /// 合法零结果列表页（如搜索 `character:"robin$" dockgirl` 无命中）仍是
    /// E 站正常页面，镜像站会返回“什么也没有”/“No hits found”/“No unfiltered results”；
    /// 不能把它当镜像故障，否则每日自动下载会报 `Mirror unavailable` 并反复重试。
    final bool noResultsPage = body.contains('什么也没有') ||
        lower.contains('no hits found') ||
        lower.contains('no unfiltered results');
    if (path.startsWith('/tag/') || path.startsWith('/uploader/')) {
      return noResultsPage ||
          body.contains('/g/') ||
          body.contains('class="itg"') ||
          body.contains('searchtext');
    }
    if (path == '/popular' || path == '/toplist.php') {
      return noResultsPage || body.contains('/g/') || body.contains('class="itg"');
    }

    /// 画廊种子页（`/gallerytorrents.php?gid=...&t=...`）：有大有小，但无论
    /// 「There are no torrents」还是种子列表页都带 `id="torrentinfo"` 容器。
    if (path == '/gallerytorrents.php') {
      return body.contains('id="torrentinfo"');
    }
    // 首页 / 搜索列表
    return noResultsPage ||
        body.contains('searchtext') ||
        body.contains('class="itg"') ||
        RegExp(r'Found(?: about)? [\d,]+ results').hasMatch(body) ||
        body.contains('/g/');
  }

  /// 同一「镜像 + 路径」连续失败后短期跳过该镜像，避免每次都先等一次超时；
  /// 但只跳过失败的这个镜像，其余镜像照常尝试（不因单点失败切回原站）。
  static final Map<String, DateTime> _cooldownUntil = <String, DateTime>{};

  /// 冷却只是「短暂不再排在最前面」，不是「镜像判死」。
  /// 镜像前置 Cloudflare 的挑战页是瞬时的，冷却过长会出现「明明能用却一直报镜像不可用」。
  static const Duration cooldown = Duration(seconds: 6);

  /// 冷却按「镜像 + 路径」记录：一个镜像在这个路径上失败，只跳过它自己，
  /// 其余镜像继续尝试，绝不因为单个镜像失败就直接改走原站/代理链。
  static String cooldownKey(Uri originUri, String mirrorBaseUrl) {
    final String path = originUri.path.isEmpty ? '/' : originUri.path;
    final String site = MirrorSiteConfig.normalizeBaseUrl(mirrorBaseUrl);
    if (path.startsWith('/g/')) {
      final List<String> segs = originUri.pathSegments;
      return '$site|${segs.length >= 3 ? '/g/${segs[1]}/${segs[2]}' : path}';
    }

    /// 列表页的翻页/搜索都挂在 `/` 上，只按 path 记冷却会让一次失败连带挡掉
    /// `?next=` / `?f_search=` 的后续请求，所以带 query 的列表页单独成键。
    final String query = originUri.hasQuery ? '?${originUri.query}' : '';
    return '$site|$path$query';
  }

  static bool isCoolingDown(String key) {
    final DateTime? until = _cooldownUntil[key];
    if (until == null) {
      return false;
    }
    if (DateTime.now().isAfter(until)) {
      _cooldownUntil.remove(key);
      return false;
    }
    return true;
  }

  static void markFailure(String key) {
    _cooldownUntil[key] = DateTime.now().add(cooldown);
  }

  static void clearFailure(String key) {
    _cooldownUntil.remove(key);
  }

  /// 镜像站级别冷却：整个镜像连不上（DNS / TLS / 连接超时）时短期不再尝试，
  /// 避免每个页面都要先等一次超时再换下一个。
  static final Map<String, DateTime> _mirrorCooldownUntil =
      <String, DateTime>{};
  static const Duration mirrorCooldown = Duration(seconds: 30);

  /// 整站级故障（Cloudflare 520–524、其他 5xx、接收超时）：源站挂掉时动态页面
  /// 会一直无首字节直到超时，冷却期内全部路径直接跳过，避免每次打开详情页
  /// 都重新等两轮超时。
  static const Duration mirrorOutageCooldown = Duration(seconds: 60);

  /// Cloudflare 5xx 里的「源站错误」：521 源站拒绝连接、522 源站连接超时、
  /// 523 源站不可达、524 源站响应超时、520 未知源站错误。
  /// 这类错误与客户端 Cookie 无关，不需要再用无 Cookie 请求复测。
  static bool isCloudflareOriginOutage(int statusCode) =>
      statusCode >= 520 && statusCode <= 524;

  static bool isMirrorCoolingDown(String baseUrl) {
    final String key = MirrorSiteConfig.normalizeBaseUrl(baseUrl);
    final DateTime? until = _mirrorCooldownUntil[key];
    if (until == null) {
      return false;
    }
    if (DateTime.now().isAfter(until)) {
      _mirrorCooldownUntil.remove(key);
      return false;
    }
    return true;
  }

  static void markMirrorFailure(String baseUrl, {Duration? cooldown}) {
    final String key = MirrorSiteConfig.normalizeBaseUrl(baseUrl);
    _mirrorCooldownUntil[key] = DateTime.now().add(cooldown ?? mirrorCooldown);
  }

  static void markMirrorOutage(String baseUrl) {
    markMirrorFailure(baseUrl, cooldown: mirrorOutageCooldown);
  }

  static void clearMirrorFailure(String baseUrl) {
    _mirrorCooldownUntil.remove(MirrorSiteConfig.normalizeBaseUrl(baseUrl));
  }

  /// 镜像出口 IP 被源站限流/封禁：通用反代返回 200 + `This IP address has been
  /// temporarily banned due to an excessive request rate.` 之类的纯文本页，或镜像
  /// 自己返回同类 IP ban 页。这不是单个路径坏了，而是该镜像整站出口被 E 站临时封，
  /// 短冷却内重试仍会被 ban；每个页面都先打它一次只会白等一轮再切下一个镜像。
  static const Duration mirrorOriginBanCooldown = Duration(minutes: 5);

  static bool isOriginBanPage(String body) {
    if (body.isEmpty) {
      return false;
    }
    final String lower = body.toLowerCase();
    return lower.contains('temporarily banned due to an excessive request rate') ||
        lower.contains('has been temporarily banned');
  }

  /// 本次运行中每个镜像最近一次成功取到有效页面的时间：用于把「刚验证可用」的镜像
  /// 排到队首，而不是每次请求都先撞一个已失效/被限流的出口。
  static final Map<String, DateTime> _mirrorLastSuccessAt =
      <String, DateTime>{};

  static void noteMirrorSuccess(String baseUrl) {
    _mirrorLastSuccessAt[MirrorSiteConfig.normalizeBaseUrl(baseUrl)] =
        DateTime.now();
  }

  static DateTime? mirrorLastSuccessAt(String baseUrl) =>
      _mirrorLastSuccessAt[MirrorSiteConfig.normalizeBaseUrl(baseUrl)];

  /// 运行期健康度排序：本次运行成功过的镜像优先（最近成功的最前），
  /// 其余保持「持久化探测可用优先、原配置顺序兜底」。
  static List<MirrorSiteConfig> orderMirrorsByHealth(
      List<MirrorSiteConfig> candidates) {
    final Map<String, int> originalIndex = <String, int>{
      for (int i = 0; i < candidates.length; i++) candidates[i].id: i,
    };
    final List<MirrorSiteConfig> result = List<MirrorSiteConfig>.of(candidates);
    result.sort((MirrorSiteConfig a, MirrorSiteConfig b) {
      final DateTime? sa = mirrorLastSuccessAt(a.baseUrl);
      final DateTime? sb = mirrorLastSuccessAt(b.baseUrl);
      if (sa != null && sb != null) {
        final int c = sb.compareTo(sa);
        if (c != 0) {
          return c;
        }
      } else if (sa != null) {
        return -1;
      } else if (sb != null) {
        return 1;
      }
      final int ra = a.lastStatus == MirrorProbeStatus.available ? 0 : 1;
      final int rb = b.lastStatus == MirrorProbeStatus.available ? 0 : 1;
      if (ra != rb) {
        return ra.compareTo(rb);
      }
      return (originalIndex[a.id] ?? 0).compareTo(originalIndex[b.id] ?? 0);
    });
    return result;
  }

  /// 镜像前置 Cloudflare 的人机验证页：status 200、体积很小、含 `just a moment` 等特征。
  /// 这类响应是瞬时的，应当短退避后重试，不能当成「镜像不可用」直接判死。
  static bool isChallengePage(String body) {
    if (body.trim().isEmpty || body.length > 20000) {
      return false;
    }
    final String lower = body.toLowerCase();
    return lower.contains('just a moment') ||
        lower.contains('cf-browser-verification') ||
        lower.contains('challenge-platform') ||
        lower.contains('enable javascript and cookies to continue');
  }

  /// 镜像页面短期缓存：同一 URL 90s 内复用，避免切页/回退时重复打镜像，
  /// 把请求量压到 Cloudflare 触发挑战页的阈值以下。
  static const int _pageCacheCapacity = 160;
  static const Duration _pageCacheTtl = Duration(seconds: 90);
  static final Map<String, ({String html, DateTime at})> _pageCache =
      <String, ({String html, DateTime at})>{};

  static String? getCachedPage(String url) {
    final ({String html, DateTime at})? entry = _pageCache[url];
    if (entry == null) {
      return null;
    }
    if (DateTime.now().difference(entry.at) > _pageCacheTtl) {
      _pageCache.remove(url);
      return null;
    }
    return entry.html;
  }

  static void putCachedPage(String url, String html) {
    if (_pageCache.length >= _pageCacheCapacity) {
      _pageCache.remove(_pageCache.keys.first);
    }
    _pageCache[url] = (html: html, at: DateTime.now());
  }

  static void clearPageCache() => _pageCache.clear();
}
