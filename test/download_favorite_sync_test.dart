import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/download_favorite_sync.dart';

void main() {
  group('DownloadFavoriteSync.favoriteResponseError', () {
    test('accepts normal favorite popup html', () {
      expect(DownloadFavoriteSync.favoriteResponseError('<html><body>Added to favorites</body></html>'), isNull);
    });

    test('rejects EH 200 error body', () {
      expect(
        DownloadFavoriteSync.favoriteResponseError('<html><body>Key missing, or incorrect key provided.</body></html>'),
        contains('Key missing'),
      );
      expect(DownloadFavoriteSync.favoriteResponseError('This gallery has been removed'), isNotNull);
    });

    test('rejects login form and empty body', () {
      expect(
        DownloadFavoriteSync.favoriteResponseError('<form><input name="UserName"><input name="PassWord"></form>'),
        contains('login form'),
      );
      expect(DownloadFavoriteSync.favoriteResponseError(''), 'empty response');
      expect(DownloadFavoriteSync.favoriteResponseError(null), 'empty response');
    });
  });

  group('DownloadFavoriteSync.mergePendingOps', () {
    test('latest op for same gid replaces previous op', () {
      const FavoriteSyncOp add = FavoriteSyncOp(op: 'add', gid: 100, galleryUrl: 'url', favIndex: 0, at: 't1');
      const FavoriteSyncOp remove = FavoriteSyncOp(op: 'remove', gid: 100, galleryUrl: 'url', favIndex: 0, at: 't2');
      const FavoriteSyncOp other = FavoriteSyncOp(op: 'add', gid: 200, galleryUrl: 'url2', favIndex: 1, at: 't3');

      final List<FavoriteSyncOp> merged = DownloadFavoriteSync.mergePendingOps(<FavoriteSyncOp>[add, other], remove);
      expect(merged.length, 2);
      expect(merged.firstWhere((e) => e.gid == 100).op, 'remove');
      expect(merged.firstWhere((e) => e.gid == 100).at, 't2');
      expect(merged.firstWhere((e) => e.gid == 200).op, 'add');
    });
  });

  group('FavoriteSyncOp json', () {
    test('round trips', () {
      const FavoriteSyncOp op = FavoriteSyncOp(op: 'remove', gid: 123, galleryUrl: 'https://exhentai.org/g/123/abcdef1234/', favIndex: 3, at: 'now');
      final FavoriteSyncOp decoded = FavoriteSyncOp.fromJson(op.toJson());
      expect(decoded.op, 'remove');
      expect(decoded.gid, 123);
      expect(decoded.galleryUrl, op.galleryUrl);
      expect(decoded.favIndex, 3);
      expect(decoded.at, 'now');
    });
  });
}