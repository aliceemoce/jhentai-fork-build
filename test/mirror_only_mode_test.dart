import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/setting/mirror_download_setting.dart';

void main() {
  test('direct mirror-only mode requires browse+download, no origin fallback, and all enabled mirrors direct', () {
    final MirrorDownloadSetting setting = MirrorDownloadSetting();
    expect(setting.isDirectMirrorOnlyMode, isTrue);

    setting.fallbackToOriginOnFailure.value = true;
    expect(setting.isDirectMirrorOnlyMode, isFalse);
    setting.fallbackToOriginOnFailure.value = false;

    setting.enableMirrorDownload.value = false;
    expect(setting.isDirectMirrorOnlyMode, isFalse);
    setting.enableMirrorDownload.value = true;

    setting.enableMirrorBrowse.value = false;
    expect(setting.isDirectMirrorOnlyMode, isFalse);
    setting.enableMirrorBrowse.value = true;

    setting.mirrors.value = const <MirrorSiteConfig>[
      MirrorSiteConfig(
        id: 'proxy-mirror',
        name: 'proxy mirror',
        baseUrl: 'https://proxy.example',
        enabled: true,
        useProxy: true,
      ),
    ];
    expect(setting.isDirectMirrorOnlyMode, isFalse);

    setting.mirrors.value = const <MirrorSiteConfig>[
      MirrorSiteConfig(
        id: 'disabled-mirror',
        name: 'disabled mirror',
        baseUrl: 'https://disabled.example',
        enabled: false,
      ),
    ];
    expect(setting.isDirectMirrorOnlyMode, isFalse);

    setting.mirrors.value = const <MirrorSiteConfig>[
      MirrorSiteConfig(
        id: 'direct-mirror',
        name: 'direct mirror',
        baseUrl: 'https://direct.example',
        enabled: true,
        useProxy: false,
      ),
    ];
    expect(setting.isDirectMirrorOnlyMode, isTrue);
  });
}