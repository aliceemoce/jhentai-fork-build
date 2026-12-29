import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/service/gallery_download_service.dart';
import 'package:jhentai/src/service/mirror_download_service.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

void main() {
  test('rewriteDetailUrl 与 rewriteImagePageUrl 正确改写全路径、相对路径与分页/nl参数', () {
    expect(
      MirrorDownloadService.rewriteDetailUrl(
        'https://exhentai.org/g/4138070/39a91f6be8/',
        'https://ex.moonchan.xyz/',
      ),
      'https://ex.moonchan.xyz/g/4138070/39a91f6be8/',
    );
    expect(
      MirrorDownloadService.rewriteDetailUrl(
        'https://e-hentai.org/g/4138070/39a91f6be8/?nw=always',
        'https://ex.moonchan.xyz',
        thumbnailsPageIndex: 2,
      ),
      'https://ex.moonchan.xyz/g/4138070/39a91f6be8/?nw=always&p=2',
    );
    expect(
      MirrorDownloadService.rewriteImagePageUrl(
        '/s/83613e0dd4/4138070-1',
        'https://ex.moonchan.xyz',
        reloadKey: '51360-498976',
      ),
      'https://ex.moonchan.xyz/s/83613e0dd4/4138070-1?nl=51360-498976',
    );
    expect(
      MirrorDownloadService.rewriteImagePageUrl(
        'https://exhentai.org/s/83613e0dd4/4138070-1',
        'https://ex.moonchan.xyz/',
      ),
      'https://ex.moonchan.xyz/s/83613e0dd4/4138070-1',
    );
    expect(
      MirrorDownloadService.resolveImageUrl(
        'https://hath.network/h/abc/test.jpg',
        'https://ex.moonchan.xyz',
      ),
      'https://hath.network/h/abc/test.jpg',
    );
    expect(
      MirrorDownloadService.resolveImageUrl(
        '/h/abc/test.jpg',
        'https://ex.moonchan.xyz/',
      ),
      'https://ex.moonchan.xyz/h/abc/test.jpg',
    );
  });

  test('classifyMirrorResponse 准确区分真可用、Cloudflare 拦截、停服壳页与限流错误', () {
    final MirrorProbeResult available =
        MirrorDownloadService.classifyMirrorResponse(
      statusCode: 200,
      headers: <String, List<String>>{},
      body:
          '<html><body><div class="gtb"><p class="gpc">Showing 1 - 20 of 20 images</p></div>'
          '<div id="gdt" class="gt200"></div></body></html>',
      latencyMs: 320,
    );
    expect(available.status, MirrorProbeStatus.available);
    expect(available.latencyMs, 320);

    final MirrorProbeResult challenge =
        MirrorDownloadService.classifyMirrorResponse(
      statusCode: 403,
      headers: <String, List<String>>{
        'server': <String>['cloudflare'],
        'cf-mitigated': <String>['challenge'],
      },
      body: '<html><title>Just a moment...</title></html>',
      latencyMs: 180,
    );
    expect(challenge.status, MirrorProbeStatus.challenge);

    final MirrorProbeResult invalid =
        MirrorDownloadService.classifyMirrorResponse(
      statusCode: 200,
      headers: <String, List<String>>{},
      body:
          '<html><body><script src="https://d.delivery.consentmanager.net/"></script></body></html>',
      latencyMs: 250,
    );
    expect(invalid.status, MirrorProbeStatus.invalid);

    final MirrorProbeResult banned =
        MirrorDownloadService.classifyMirrorResponse(
      statusCode: 200,
      headers: <String, List<String>>{},
      body:
          'Your IP address has been temporarily banned due to an excessive request rate.',
      latencyMs: 110,
    );
    expect(banned.status, MirrorProbeStatus.error);
  });

  test('EHSpiderParser 可解析镜像站返回的相对 /s/... 缩略图与图页 DOM 且规范化为标准 EX URL', () {
    const String mirrorDetailHtml = '''
<html><body>
  <div class="gtb"><p class="gpc">Showing 1 - 2 of 2 images</p></div>
  <table class="ptt"><tbody><tr>
    <td>&lt;</td>
    <td class="ptds"><a href="/g/4138070/39a91f6be8/">1</a></td>
    <td><a href="/g/4138070/39a91f6be8/?p=0">1</a></td>
    <td>&gt;</td>
  </tr></tbody></table>
  <div id="gdt" class="gt200">
    <a href="/s/83613e0dd4/4138070-1">
      <div style="width:200px;height:282px;background:transparent url(https://s.exhentai.org/t/1.jpg) 0px 0px no-repeat"></div>
    </a>
    <a href="/s/abcdef1234/4138070-2">
      <div style="width:200px;height:282px;background:transparent url(https://s.exhentai.org/t/2.jpg) 0px 0px no-repeat"></div>
    </a>
  </div>
</body></html>
''';
    final DetailPageInfo info = EHSpiderParser.detailPage2RangeAndThumbnails(
      Headers(),
      mirrorDetailHtml,
    );
    expect(info.imageNoFrom, 0);
    expect(info.imageNoTo, 1);
    expect(info.thumbnails.length, 2);
    expect(
        info.thumbnails[0].href, 'https://exhentai.org/s/83613e0dd4/4138070-1');
    expect(
        info.thumbnails[1].href, 'https://exhentai.org/s/abcdef1234/4138070-2');

    const String mirrorImageHtml = '''
<html><body>
  <img id="img" src="https://test.hath.network/h/deadbeef/key/01.jpg" style="height:1020px;width:1024px" />
  <div id="i6">
    <div><a href="/?f_shash=0123456789abcdef">Show all</a></div>
  </div>
  <a id="loadfail" onclick="return nl('51360-498976')">reload</a>
</body></html>
''';
    final GalleryImage img = EHSpiderParser.imagePage2GalleryImage(
      Headers(),
      mirrorImageHtml,
    );
    expect(img.url, 'https://test.hath.network/h/deadbeef/key/01.jpg');
    expect(img.width, 1024);
    expect(img.height, 1020);
    expect(img.reloadKey, '51360-498976');
    expect(img.imageHash, '0123456789abcdef');
  });

  test('MirrorSiteConfig JSON 往返序列化保持字段完整', () {
    final DateTime checked = DateTime.utc(2026, 12, 4, 0, 10);
    final MirrorSiteConfig cfg = MirrorSiteConfig(
      id: 'moonchan',
      name: '月岛镜像',
      baseUrl: 'https://ex.moonchan.xyz/',
      enabled: true,
      useProxy: false,
      lastStatus: MirrorProbeStatus.available,
      lastLatencyMs: 410,
      lastDetail: 'ok',
      lastCheckedAt: checked,
    );
    final MirrorSiteConfig roundTrip = MirrorSiteConfig.fromJson(cfg.toJson());
    expect(roundTrip.id, 'moonchan');
    expect(roundTrip.name, '月岛镜像');
    expect(roundTrip.baseUrl, 'https://ex.moonchan.xyz');
    expect(roundTrip.enabled, isTrue);
    expect(roundTrip.useProxy, isFalse);
    expect(roundTrip.lastStatus, MirrorProbeStatus.available);
    expect(roundTrip.lastLatencyMs, 410);
    expect(roundTrip.lastDetail, 'ok');
    expect(roundTrip.lastCheckedAt, checked);
  });

  test('isMirrorHostedImageUrl 正确识别镜像站图片与独立 H@H 节点图片', () {
    expect(
      MirrorDownloadService.isMirrorHostedImageUrl(
        'https://ex.moonchan.xyz/h/deadbeef/01.jpg',
        'https://ex.moonchan.xyz/',
      ),
      isTrue,
    );
    expect(
      MirrorDownloadService.isMirrorHostedImageUrl(
        'https://zbaiwkd.eqsqujawsrtq.hath.network/h/deadbeef/01.jpg',
        'https://ex.moonchan.xyz/',
      ),
      isFalse,
    );
    expect(
      MirrorDownloadService.isMirrorHostedImageUrl(
        'https://127.0.0.1:443/h/abc.jpg',
        'https://ex.moonchan.xyz',
      ),
      isFalse,
    );
  });

  test('buildMirrorImageProxyUrl 用图页所属镜像自己的图片代理域，未知镜像才回落月岛', () {
    const MirrorSiteConfig moon = MirrorSiteConfig(
      id: 'moonchan',
      name: '月岛镜像',
      baseUrl: 'https://ex.moonchan.xyz',
      enabled: true,
    );
    const MirrorSiteConfig moon2 = MirrorSiteConfig(
      id: 'moonchan_4545',
      name: '月岛镜像2',
      baseUrl: 'https://ex.4545810.xyz',
      enabled: true,
    );
    const MirrorSiteConfig fangliding = MirrorSiteConfig(
      id: 'fangliding',
      name: 'Fangliding',
      baseUrl: 'https://ex.fangliding.eu.org',
      enabled: false,
    );

    expect(MirrorDownloadService.imageProxyBaseForMirror(moon),
        'https://proxy.moonchan.xyz');
    expect(MirrorDownloadService.imageProxyBaseForMirror(moon2),
        'https://proxy.4545810.xyz');
    expect(MirrorDownloadService.imageProxyBaseForMirror(fangliding), isNull);

    expect(
      MirrorDownloadService.buildMirrorImageProxyUrl(
        'https://n1.hath.network/h/abc/01.webp',
        moon2,
      ),
      'https://proxy.4545810.xyz/h/abc/01.webp?proxy_host=n1.hath.network&proxy_scheme=https',
    );
    expect(
      MirrorDownloadService.buildMirrorImageProxyUrl(
        'https://n1.hath.network/h/abc/01.webp',
        fangliding,
      ),
      'https://proxy.moonchan.xyz/h/abc/01.webp?proxy_host=n1.hath.network&proxy_scheme=https',
    );
  });

  test('GalleryDownloadService.isExpiredHathImageUrl 准确识别历史过期 keystamp', () {
    final DateTime now = DateTime.fromMillisecondsSinceEpoch(1796317000 * 1000);
    expect(
      GalleryDownloadService.isExpiredHathImageUrl(
        'https://test.hath.network/h/hash/keystamp=1792555800-abcdef;fileindex=1/01.jpg',
        now: now,
      ),
      isTrue,
    );
    expect(
      GalleryDownloadService.isExpiredHathImageUrl(
        'https://test.hath.network/h/hash/keystamp=1796317300-abcdef;fileindex=1/01.jpg',
        now: now,
      ),
      isFalse,
    );
    expect(
      GalleryDownloadService.isExpiredHathImageUrl(
        'https://test.hath.network/h/hash/keystamp=1796316950-abcdef;fileindex=1/01.jpg',
        now: now,
      ),
      isFalse,
    );
    expect(
      GalleryDownloadService.isExpiredHathImageUrl(
        'https://exhentai.org/img/blank.gif',
        now: now,
      ),
      isFalse,
    );
  });

  test('MirrorDownloadSetting 默认启用新域名 ex.4545810.xyz，死域名单已清空', () {
    final MirrorDownloadSetting setting = MirrorDownloadSetting();
    expect(setting.fallbackToOriginOnFailure.value, isFalse);
    expect(deadMirrorHosts, isEmpty);
    final MirrorSiteConfig moon2 = setting.mirrors.firstWhere(
      (MirrorSiteConfig m) => m.baseUrl == 'https://ex.4545810.xyz',
    );
    expect(moon2.enabled, isTrue);
    expect(moon2.useProxy, isFalse);
  });

  test('Schema v3：被死域规则误关的 ex.4545810.xyz 升级补回启用，其它镜像的用户选择不动', () {
    final MirrorDownloadSetting setting = MirrorDownloadSetting();
    setting.applyBeanConfig('''
{
  "schemaVersion": 2,
  "enableMirrorDownload": true,
  "fallbackToOriginOnFailure": true,
  "mirrors": [
    {"id": "moonchan", "name": "月岛镜像", "baseUrl": "https://ex.moonchan.xyz", "enabled": false, "useProxy": false},
    {"id": "moonchan_4545", "name": "月岛镜像2", "baseUrl": "https://ex.4545810.xyz", "enabled": false, "useProxy": true},
    {"id": "fangliding", "name": "Fangliding", "baseUrl": "https://ex.fangliding.eu.org", "enabled": false, "useProxy": false}
  ]
}
''');
    // v2 之后用户手动打开的原站回退要尊重，不再被升级覆盖
    expect(setting.fallbackToOriginOnFailure.value, isTrue);
    // Schema v4 新增 proxy4545810，v5 新增第二个通用反代 proxyMoonchan；
    // 两个反代都排在最前，避免先等已挂主站超时。
    expect(setting.mirrors.length, 5);
    expect(setting.mirrors[0].id, 'proxy4545810');
    expect(
        setting.mirrors[0].baseUrl, MirrorDownloadSetting.proxy4545810BaseUrl);
    expect(setting.mirrors[0].enabled, isTrue);
    expect(setting.mirrors[0].name, '4545810 反代');
    expect(setting.mirrors[1].id, 'proxyMoonchan');
    expect(setting.mirrors[1].baseUrl,
        MirrorDownloadSetting.proxyMoonchanBaseUrl);
    expect(setting.mirrors[1].enabled, isTrue);
    expect(setting.mirrors[2].id, 'moonchan');
    expect(setting.mirrors[2].enabled, isFalse);
    expect(setting.mirrors[3].baseUrl, 'https://ex.4545810.xyz');
    expect(setting.mirrors[3].enabled, isTrue);
    expect(setting.mirrors[3].useProxy, isFalse);
    expect(setting.mirrors[4].enabled, isFalse);
  });

  test('Schema v3：旧配置里没有该镜像时补一条并启用', () {
    final MirrorDownloadSetting setting = MirrorDownloadSetting();
    setting.applyBeanConfig('''
{
  "schemaVersion": 2,
  "mirrors": [
    {"id": "moonchan", "name": "月岛镜像", "baseUrl": "https://ex.moonchan.xyz", "enabled": true, "useProxy": false}
  ]
}
''');
    expect(setting.mirrors.length, 4);
    expect(setting.mirrors[0].id, 'proxy4545810');
    expect(setting.mirrors[1].id, 'proxyMoonchan');
    expect(setting.mirrors[2].id, 'moonchan');
    expect(setting.mirrors[3].baseUrl, 'https://ex.4545810.xyz');
    expect(setting.mirrors[3].enabled, isTrue);
  });

  test('Schema v4：v3 旧配置升级时把两个通用反代插到最前且不改用户其它选择', () {
    final MirrorDownloadSetting setting = MirrorDownloadSetting();
    setting.applyBeanConfig('''
{
  "schemaVersion": 3,
  "mirrors": [
    {"id": "moonchan", "name": "月岛镜像", "baseUrl": "https://ex.moonchan.xyz", "enabled": false, "useProxy": false},
    {"id": "moonchan_4545", "name": "月岛镜像2", "baseUrl": "https://ex.4545810.xyz", "enabled": true, "useProxy": false}
  ]
}
''');
    expect(setting.mirrors.length, 4);
    expect(setting.mirrors[0].id, 'proxy4545810');
    expect(setting.mirrors[1].id, 'proxyMoonchan');
    expect(setting.mirrors[2].id, 'moonchan');
    expect(setting.mirrors[2].enabled, isFalse);
    expect(setting.mirrors[3].id, 'moonchan_4545');
  });

  test('Schema v5：v4 配置升级补入 proxy.moonchan 反代并更新旧反代名称', () {
    final MirrorDownloadSetting setting = MirrorDownloadSetting();
    setting.applyBeanConfig('''
{
  "schemaVersion": 4,
  "mirrors": [
    {"id": "proxy4545810", "name": "4545810 反代 (e-hentai.org)", "baseUrl": "https://proxy.4545810.xyz/?proxy_host=e-hentai.org&proxy_scheme=https", "enabled": true, "useProxy": false},
    {"id": "moonchan", "name": "月岛镜像", "baseUrl": "https://ex.moonchan.xyz", "enabled": true, "useProxy": false}
  ]
}
''');
    expect(setting.mirrors.length, 3);
    expect(setting.mirrors[0].id, 'proxy4545810');
    expect(setting.mirrors[0].name, '4545810 反代');
    expect(setting.mirrors[1].id, 'proxyMoonchan');
    expect(setting.mirrors[1].enabled, isTrue);
    expect(setting.mirrors[1].useProxy, isFalse);
    expect(setting.mirrors[2].id, 'moonchan');
    expect(MirrorSiteConfig.isReverseProxyBaseUrl(
        MirrorDownloadSetting.proxyMoonchanBaseUrl), isTrue);
    expect(MirrorSiteConfig.isReverseProxyBaseUrl('https://ex.moonchan.xyz'),
        isFalse);
  });

  test('通用反代按来源 Host 改写 proxy_host，保留基址其它参数', () {
    const String base = MirrorDownloadSetting.proxy4545810BaseUrl;
    final String detail = MirrorDownloadService.rewriteDetailUrl(
      'https://exhentai.org/g/4189443/01f3f0c373/?p=57',
      base,
      thumbnailsPageIndex: 57,
    );
    final Uri detailUri = Uri.parse(detail);
    expect(detailUri.host, 'proxy.4545810.xyz');
    expect(detailUri.path, '/g/4189443/01f3f0c373/');
    expect(detailUri.queryParameters['proxy_host'], 'exhentai.org');
    expect(detailUri.queryParameters['proxy_scheme'], 'https');
    expect(detailUri.queryParameters['p'], '57');

    final String imagePage = MirrorDownloadService.rewriteImagePageUrl(
      'https://exhentai.org/s/3671d0d071/4189443-1150',
      base,
    );
    final Uri imagePageUri = Uri.parse(imagePage);
    expect(imagePageUri.host, 'proxy.4545810.xyz');
    expect(imagePageUri.queryParameters['proxy_host'], 'exhentai.org');
    expect(imagePageUri.queryParameters['proxy_scheme'], 'https');

    final Uri ehUri = Uri.parse(MirrorDownloadService.rewriteDetailUrl(
      'https://e-hentai.org/g/4189443/01f3f0c373/',
      MirrorDownloadSetting.proxyMoonchanBaseUrl,
    ));
    expect(ehUri.host, 'proxy.moonchan.xyz');
    expect(ehUri.queryParameters['proxy_host'], 'e-hentai.org');
  });

  test('Schema v1 升级仍然关掉原站回退', () {
    final MirrorDownloadSetting setting = MirrorDownloadSetting();
    setting.applyBeanConfig('''
{
  "enableMirrorDownload": true,
  "fallbackToOriginOnFailure": true,
  "mirrors": [
    {"id": "moonchan", "name": "月岛镜像", "baseUrl": "https://ex.moonchan.xyz", "enabled": true, "useProxy": false}
  ]
}
''');
    expect(setting.fallbackToOriginOnFailure.value, isFalse);
  });

  test('镜像 HTML 页时限兜底不低于 12 秒，用户设更长则沿用用户值', () {
    expect(MirrorDownloadService.htmlPageTimeout(6000),
        const Duration(seconds: 12));
    expect(MirrorDownloadService.htmlPageTimeout(12000),
        const Duration(seconds: 12));
    expect(MirrorDownloadService.htmlPageTimeout(30000),
        const Duration(seconds: 30));
  });

  test('isConnectionStageFailure 只把连接阶段失败算瞬时，HTTP 错误与取消不算', () {
    final RequestOptions ro = RequestOptions(path: 'https://ex.moonchan.xyz/');
    expect(
      MirrorDownloadService.isConnectionStageFailure(
        DioException(
            requestOptions: ro, type: DioExceptionType.connectionTimeout),
      ),
      isTrue,
    );
    expect(
      MirrorDownloadService.isConnectionStageFailure(
        DioException(
            requestOptions: ro, type: DioExceptionType.connectionError),
      ),
      isTrue,
    );
    expect(
      MirrorDownloadService.isConnectionStageFailure(
        DioException(requestOptions: ro, type: DioExceptionType.receiveTimeout),
      ),
      isTrue,
    );
    expect(
      MirrorDownloadService.isConnectionStageFailure(
        DioException(requestOptions: ro, type: DioExceptionType.badResponse),
      ),
      isFalse,
    );
    expect(
      MirrorDownloadService.isConnectionStageFailure(
        DioException(requestOptions: ro, type: DioExceptionType.cancel),
      ),
      isFalse,
    );
    expect(
      MirrorDownloadService.isConnectionStageFailure(
        DioException(
          requestOptions: ro,
          type: DioExceptionType.unknown,
          error: HandshakeException('Connection terminated during handshake'),
        ),
      ),
      isTrue,
    );
    expect(
      MirrorDownloadService.isConnectionStageFailure(
        DioException(
          requestOptions: ro,
          type: DioExceptionType.unknown,
          error: 'HandshakeException: Connection terminated during handshake',
        ),
      ),
      isTrue,
    );
  });

  test('mirrorFailureMessage 只在有确定性失败时才说「所有已启用镜像站均不可用」', () {
    final String timeoutOnly = MirrorDownloadService.mirrorFailureMessage(
      '月岛镜像2 (ex.4545810.xyz): The request connection took longer than 0:00:06.000000',
      false,
    );
    expect(timeoutOnly, contains('镜像连接超时'));
    expect(timeoutOnly, isNot(contains('均不可用')));

    final String realFailure = MirrorDownloadService.mirrorFailureMessage(
      '月岛镜像 (ex.moonchan.xyz): HTTP 403',
      true,
    );
    expect(realFailure, contains('所有已启用镜像站均不可用'));
    expect(realFailure, contains('HTTP 403'));
  });
}
