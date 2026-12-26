import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery_torrent.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';

void main() {
  group('torrentPage2GalleryTorrent 真实页面回归', () {
    test('解析 ex.moonchan.xyz 返回的真实种子页（gallery 1545654）', () {
      final String html = File('test/fixtures/gallerytorrents_1545654.html').readAsStringSync();
      final List<GalleryTorrent> torrents = EHSpiderParser.torrentPage2GalleryTorrent(Headers(), html);

      expect(torrents, hasLength(1));
      final GalleryTorrent t = torrents.first;
      expect(t.title, contains('リムル先生に性教育'));
      expect(t.postTime, '2020-01-03 10:34');
      expect(t.size, '59.76 MiB');
      expect(t.seeds, 3);
      expect(t.peers, 0);
      expect(t.downloads, 3839);
      expect(t.uploader, 'milannews');
      expect(t.outdated, isFalse);
      expect(
        t.torrentUrl,
        endsWith('/torrent/1545654/q7kqmhf58w4ju0fk0q/08c759607334749efd2d1193ada0ab80b576fce5.torrent'),
      );
      expect(Uri.parse(t.torrentUrl).host, anyOf('e-hentai.org', 'exhentai.org'));
      expect(t.magnetUrl, 'magnet:?xt=urn:btih:08c759607334749efd2d1193ada0ab80b576fce5');
    });

    test('无种子的真实种子页返回空列表', () {
      final String html = File('test/fixtures/gallerytorrents_4412217_empty.html').readAsStringSync();
      expect(EHSpiderParser.torrentPage2GalleryTorrent(Headers(), html), isEmpty);
    });

    test('跳过无种子链接的 expunged 条目，识别红色的 outdated 标记', () {
      const String html = '''
<html><body><div id="torrentinfo"><div>
<form method="post" action="/gallerytorrents.php?gid=1&amp;t=x">
  <table><tr>
    <td><span style="font-weight:bold">Posted:</span> <span style="color:red">2019-01-01 00:00</span></td>
    <td><span style="font-weight:bold">Size:</span> 10 MiB</td>
    <td><span style="font-weight:bold">Seeds:</span> 0</td>
    <td><span style="font-weight:bold">Peers:</span> 2</td>
    <td><span style="font-weight:bold">Downloads:</span> 7</td>
  </tr><tr><td colspan="5">Uploader: someone</td></tr>
  <tr><td><a href="/torrent/1/tok/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA.torrent">old.zip</a></td></tr></table>
</form>
<form method="post" action="/gallerytorrents.php?gid=1&amp;t=x">
  <table><tr><td>Expunged</td></tr></table>
</form>
</div></div></body></html>
''';
      final List<GalleryTorrent> torrents = EHSpiderParser.torrentPage2GalleryTorrent(Headers(), html);
      expect(torrents, hasLength(1));
      expect(torrents.single.outdated, isTrue);
      expect(torrents.single.seeds, 0);
      expect(torrents.single.peers, 2);
      expect(torrents.single.uploader, 'someone');
      expect(torrents.single.magnetUrl, 'magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');
    });
  });
}
