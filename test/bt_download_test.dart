import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/bt_task_state.dart';
import 'package:jhentai/src/model/gallery_torrent.dart';
import 'package:jhentai/src/service/aria2_client.dart';
import 'package:jhentai/src/service/github_bt_relay_service.dart';
import 'package:jhentai/src/setting/bt_download_setting.dart';
import 'package:jhentai/src/utils/bt_torrent_utils.dart';

GalleryTorrent _torrent({
  String title = 't',
  int seeds = 1,
  int peers = 0,
  int downloads = 0,
  String torrentUrl = 'https://exhentai.org/torrent/1/h.torrent',
  String magnetUrl = 'magnet:?xt=urn:btih:abc',
  bool outdated = false,
}) {
  return GalleryTorrent(
    title: title,
    postTime: '2026-12-17 00:00',
    size: '1 MB',
    seeds: seeds,
    peers: peers,
    downloads: downloads,
    uploader: 'u',
    torrentUrl: torrentUrl,
    magnetUrl: magnetUrl,
    outdated: outdated,
  );
}

void main() {
  group('selectBestTorrent', () {
    test('picks the non-outdated torrent with most seeds', () {
      final GalleryTorrent? picked = selectBestTorrent(<GalleryTorrent>[
        _torrent(title: 'low', seeds: 2),
        _torrent(title: 'best', seeds: 30, downloads: 5),
        _torrent(title: 'old', seeds: 99, outdated: true),
      ]);
      expect(picked?.title, 'best');
    });

    test('breaks seed ties by downloads', () {
      final GalleryTorrent? picked = selectBestTorrent(<GalleryTorrent>[
        _torrent(title: 'a', seeds: 5, downloads: 10),
        _torrent(title: 'b', seeds: 5, downloads: 50),
      ]);
      expect(picked?.title, 'b');
    });

    test('keeps non-outdated torrents even when current seeders are 0 (timeout handles fallback)', () {
      final GalleryTorrent? picked = selectBestTorrent(<GalleryTorrent>[_torrent(seeds: 0)]);
      expect(picked?.title, 't');
    });

    test('prefers torrents with seeders over zero-seed torrents', () {
      final GalleryTorrent? picked = selectBestTorrent(<GalleryTorrent>[
        _torrent(title: 'zero', seeds: 0, downloads: 999),
        _torrent(title: 'seeded', seeds: 1, downloads: 1),
      ]);
      expect(picked?.title, 'seeded');
    });

    test('ignores torrents without magnet or torrent url', () {
      expect(selectBestTorrent(<GalleryTorrent>[_torrent(magnetUrl: '', torrentUrl: '')]), isNull);
    });

    test('returns null for empty list', () {
      expect(selectBestTorrent(<GalleryTorrent>[]), isNull);
    });
  });

  group('isBtImageFile', () {
    test('accepts common image extensions case-insensitively', () {
      expect(isBtImageFile('/tmp/a/1.jpg'), isTrue);
      expect(isBtImageFile('C:\\tmp\\a\\2.JPEG'), isTrue);
      expect(isBtImageFile('3.png'), isTrue);
      expect(isBtImageFile('4.GIF'), isTrue);
      expect(isBtImageFile('5.webp'), isTrue);
      expect(isBtImageFile('6.bmp'), isTrue);
      expect(isBtImageFile('7.avif'), isTrue);
    });

    test('rejects non-images and hidden files', () {
      expect(isBtImageFile('1.jpg.aria2'), isFalse);
      expect(isBtImageFile('readme.txt'), isFalse);
      expect(isBtImageFile('noext'), isFalse);
      expect(isBtImageFile('.hidden.jpg'), isFalse);
      expect(isBtImageFile(''), isFalse);
    });
  });

  group('sortBtImagePaths', () {
    test('sorts page numbers naturally', () {
      expect(
        sortBtImagePaths(<String>['10.jpg', '2.jpg', '1.jpg', '21.jpg', '3.png']),
        <String>['1.jpg', '2.jpg', '3.png', '10.jpg', '21.jpg'],
      );
    });

    test('sorts nested directories naturally', () {
      expect(
        sortBtImagePaths(<String>['ch2/1.jpg', 'ch1/10.jpg', 'ch1/2.jpg', 'ch1/1.jpg']),
        <String>['ch1/1.jpg', 'ch1/2.jpg', 'ch1/10.jpg', 'ch2/1.jpg'],
      );
    });

    test('treats leading zeros and backslashes as equal paths', () {
      expect(compareBtNaturalPath('01.jpg', '1.jpg'), 0);
      expect(compareBtNaturalPath('dir\\1.JPG', 'dir/1.jpg'), 0);
      expect(compareBtNaturalPath('2.jpg', '10.jpg'), lessThan(0));
    });
  });

  group('BtTaskState', () {
    test('json roundtrip keeps all fields', () {
      final BtTaskState state = BtTaskState(
        gid: 123,
        title: 'gallery',
        torrentTitle: 'torrent',
        magnetUrl: 'magnet:?xt=urn:btih:abc',
        torrentUrl: 'https://exhentai.org/torrent/1/h.torrent',
        stagingDir: r'C:\downloads\123 - gallery\.bt_staging',
        rpcGid: 'gid-1',
        startedAtMs: 1000,
        completedBytes: 50,
        totalBytes: 100,
        downloadSpeed: 10,
        statusText: 'active',
      );
      final BtTaskState restored = BtTaskState.fromJson(state.toJson());
      expect(restored.gid, 123);
      expect(restored.title, 'gallery');
      expect(restored.torrentTitle, 'torrent');
      expect(restored.magnetUrl, state.magnetUrl);
      expect(restored.torrentUrl, state.torrentUrl);
      expect(restored.stagingDir, state.stagingDir);
      expect(restored.rpcGid, 'gid-1');
      expect(restored.startedAtMs, 1000);
      expect(restored.completedBytes, 50);
      expect(restored.totalBytes, 100);
      expect(restored.downloadSpeed, 10);
      expect(restored.statusText, 'active');
      expect(restored.progress, 0.5);
    });

    test('isExpired uses 1 day / 3 day windows', () {
      final DateTime start = DateTime.fromMillisecondsSinceEpoch(1000);
      final BtTaskState state = BtTaskState(
        gid: 1,
        title: 't',
        torrentTitle: 't',
        magnetUrl: 'm',
        torrentUrl: '',
        stagingDir: 's',
        rpcGid: 'g',
        startedAtMs: 1000,
      );
      expect(state.isExpired(start.add(const Duration(days: 1) - const Duration(milliseconds: 1)), 1), isFalse);
      expect(state.isExpired(start.add(const Duration(days: 1)), 1), isTrue);
      expect(state.isExpired(start.add(const Duration(days: 2)), 3), isFalse);
      expect(state.isExpired(start.add(const Duration(days: 3)), 3), isTrue);
      // 非法天数按 1 天兜底
      expect(state.isExpired(start.add(const Duration(days: 1)), 0), isTrue);
    });

    test('progress is 0 when total unknown and clamps to 1', () {
      final BtTaskState state = BtTaskState(
        gid: 1,
        title: 't',
        torrentTitle: 't',
        magnetUrl: 'm',
        torrentUrl: '',
        stagingDir: 's',
        rpcGid: 'g',
        startedAtMs: 0,
      );
      expect(state.progress, 0);
      state.totalBytes = 10;
      state.completedBytes = 20;
      expect(state.progress, 1);
    });
  });

  group('Aria2Client.decodeRpcResponse', () {
    test('returns result on success', () {
      expect(
        Aria2Client.decodeRpcResponse('{"jsonrpc":"2.0","id":"x","result":"gid123"}'),
        'gid123',
      );
      final Map<String, dynamic> version = Aria2Client.decodeRpcResponse(
        '{"jsonrpc":"2.0","id":"x","result":{"version":"1.37.0","enabledFeatures":["BitTorrent"]}}',
      ) as Map<String, dynamic>;
      expect(version['version'], '1.37.0');
    });

    test('throws Aria2RpcException with code and message on error', () {
      expect(
        () => Aria2Client.decodeRpcResponse('{"jsonrpc":"2.0","id":"x","error":{"code":1,"message":"Unauthorized"}}'),
        throwsA(isA<Aria2RpcException>()
            .having((Aria2RpcException e) => e.code, 'code', 1)
            .having((Aria2RpcException e) => e.message, 'message', 'Unauthorized')),
      );
    });

    test('throws Aria2RpcException on invalid or unexpected response', () {
      expect(() => Aria2Client.decodeRpcResponse('not-json'), throwsA(isA<Aria2RpcException>()));
      expect(() => Aria2Client.decodeRpcResponse('[]'), throwsA(isA<Aria2RpcException>()));
    });
  });

  group('Aria2Client loopback transport', () {
    test('reaches local aria2 RPC even when global HttpOverrides forces a proxy', () async {
      final io.HttpServer server = await io.HttpServer.bind(io.InternetAddress.loopbackIPv4, 0);
      int? receivedContentLength;
      String? receivedTransferEncoding;
      server.listen((io.HttpRequest request) async {
        receivedContentLength = request.contentLength;
        receivedTransferEncoding = request.headers.value(io.HttpHeaders.transferEncodingHeader);
        final String body = await utf8.decoder.bind(request).join();
        final Map<String, dynamic> rpc = jsonDecode(body) as Map<String, dynamic>;
        request.response.headers.contentType = io.ContentType.json;
        request.response.write(jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': rpc['id'],
          'result': <String, dynamic>{'version': '1.37.0'},
        }));
        await request.response.close();
      });
      try {
        final String version = await io.HttpOverrides.runWithHttpOverrides<Future<String>>(() async {
          final Aria2Client client = Aria2Client(port: server.port, secret: 'secret');
          try {
            return await client.getVersion();
          } finally {
            client.close();
          }
        }, _ProxyLikeHttpOverrides());
        expect(version, '1.37.0');
        expect(receivedTransferEncoding, isNull, reason: 'aria2 RPC server rejects chunked request bodies');
        expect(receivedContentLength, greaterThan(0));
      } finally {
        await server.close(force: true);
      }
    });
  });

  group('BtDownloadSetting.normalizeFallbackDays', () {
    test('accepts only 1 and 3', () {
      expect(BtDownloadSetting.normalizeFallbackDays(1), 1);
      expect(BtDownloadSetting.normalizeFallbackDays(3), 3);
      expect(BtDownloadSetting.normalizeFallbackDays('3'), 3);
      expect(BtDownloadSetting.normalizeFallbackDays(2), 1);
      expect(BtDownloadSetting.normalizeFallbackDays(0), 1);
      expect(BtDownloadSetting.normalizeFallbackDays('abc'), 1);
      expect(BtDownloadSetting.normalizeFallbackDays(null), 1);
    });
  });

  group('BtDownloadSetting.normalizeMaxStagingGB', () {
    test('accepts only the allowed staging caps and defaults to 20', () {
      expect(BtDownloadSetting.normalizeMaxStagingGB(0), 0);
      expect(BtDownloadSetting.normalizeMaxStagingGB(10), 10);
      expect(BtDownloadSetting.normalizeMaxStagingGB(20), 20);
      expect(BtDownloadSetting.normalizeMaxStagingGB('50'), 50);
      expect(BtDownloadSetting.normalizeMaxStagingGB(100), 100);
      expect(BtDownloadSetting.normalizeMaxStagingGB(15), BtDownloadSetting.defaultMaxStagingGB);
      expect(BtDownloadSetting.normalizeMaxStagingGB(-1), BtDownloadSetting.defaultMaxStagingGB);
      expect(BtDownloadSetting.normalizeMaxStagingGB('abc'), BtDownloadSetting.defaultMaxStagingGB);
      expect(BtDownloadSetting.normalizeMaxStagingGB(null), BtDownloadSetting.defaultMaxStagingGB);
    });
  });

  group('isBtStagingOverBudget', () {
    test('treats 0 as unlimited', () {
      expect(isBtStagingOverBudget(stagingBytes: 999 * btStagingBytesPerGB, maxStagingGB: 0), isFalse);
    });

    test('triggers at or above the configured cap only', () {
      expect(isBtStagingOverBudget(stagingBytes: 19 * btStagingBytesPerGB, maxStagingGB: 20), isFalse);
      expect(isBtStagingOverBudget(stagingBytes: 20 * btStagingBytesPerGB, maxStagingGB: 20), isTrue);
      expect(isBtStagingOverBudget(stagingBytes: 21 * btStagingBytesPerGB, maxStagingGB: 20), isTrue);
    });
  });

  group('parseBtTorrentSizeBytes', () {
    test('parses binary and decimal units from torrent listing', () {
      expect(parseBtTorrentSizeBytes('192.9 MiB'), (192.9 * 1024 * 1024).round());
      expect(parseBtTorrentSizeBytes('4.69 GiB'), (4.69 * 1024 * 1024 * 1024).round());
      expect(parseBtTorrentSizeBytes('1.2 GB'), 1200000000);
      expect(parseBtTorrentSizeBytes('512 KiB'), 512 * 1024);
    });

    test('returns null for unparseable size text', () {
      expect(parseBtTorrentSizeBytes(''), isNull);
      expect(parseBtTorrentSizeBytes('unknown'), isNull);
      expect(parseBtTorrentSizeBytes('1.0 ZB'), isNull);
    });
  });

  group('findOrphanBtStagingGids', () {
    test('returns only positive numeric dirs not tracked by tasks', () {
      expect(
        findOrphanBtStagingGids(
          directoryNames: <String>['100', '200', '300', 'notes', '0', '-5', ' 400 '],
          trackedGids: <int>{100, 400},
        ),
        <int>{200, 300},
      );
    });

    test('returns empty when every dir is tracked', () {
      expect(
        findOrphanBtStagingGids(directoryNames: <String>['1', '2'], trackedGids: <int>{1, 2}),
        isEmpty,
      );
    });
  });

  group('F88 GitHub relay', () {
    test('cloud relay fields round-trip through BtTaskState json', () {
      final BtTaskState state = BtTaskState(
        gid: 123,
        title: 'gallery',
        torrentTitle: 't',
        magnetUrl: 'magnet:?xt=urn:btih:abc',
        torrentUrl: 'https://exhentai.org/torrent/123/h/abc.torrent',
        stagingDir: '',
        rpcGid: 'gh:999',
        startedAtMs: 1000,
        statusText: 'queued',
        cloudRelay: true,
        githubRunId: 999,
        githubJobTag: '123-1000',
      );
      final BtTaskState restored = BtTaskState.fromJson(jsonDecode(jsonEncode(state.toJson())) as Map<String, dynamic>);
      expect(restored.cloudRelay, isTrue);
      expect(restored.githubRunId, 999);
      expect(restored.githubJobTag, '123-1000');
    });

    test('legacy state defaults cloud relay off', () {
      final BtTaskState restored = BtTaskState.fromJson(<String, dynamic>{
        'gid': 1,
        'title': 't',
        'stagingDir': '/tmp/1',
        'rpcGid': 'abc',
        'startedAtMs': 1,
      });
      expect(restored.cloudRelay, isFalse);
      expect(restored.githubRunId, isNull);
      expect(restored.githubJobTag, '');
    });

    test('GitHubBtRelayRun status mapping', () {
      expect(const GitHubBtRelayRun(id: 1, status: 'queued').isCompleted, isFalse);
      expect(const GitHubBtRelayRun(id: 1, status: 'in_progress').isFailed, isFalse);
      expect(const GitHubBtRelayRun(id: 1, status: 'completed', conclusion: 'success').isSuccess, isTrue);
      expect(const GitHubBtRelayRun(id: 1, status: 'completed', conclusion: 'failure').isFailed, isTrue);
      expect(const GitHubBtRelayRun(id: 1, status: 'completed', conclusion: 'cancelled').displayStatus, 'completed/cancelled');
    });
  });
}

/// 模拟 flutter_socks_proxy 注入的全局 `HttpOverrides`：普通 `HttpClient()` 会被劫持，
/// aria2 本地 RPC 必须走 `createRawHttpClient()` 才能稳定连通 127.0.0.1。
class _ProxyLikeHttpOverrides extends io.HttpOverrides {
  @override
  io.HttpClient createHttpClient(io.SecurityContext? context) {
    throw StateError('global HttpOverrides must not intercept aria2 loopback RPC');
  }
}