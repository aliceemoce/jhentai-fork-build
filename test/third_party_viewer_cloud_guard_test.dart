import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/google_drive_cloud_path.dart';

void main() {
  group('hasOnlyLocalGalleryImagePaths', () {
    test('local-only gallery is eligible for third-party viewer', () {
      expect(
        hasOnlyLocalGalleryImagePaths(<String?>['4171623 - title/0.webp', '4171623 - title/1.webp']),
        isTrue,
      );
    });

    test('cloud-direct gallery (gdrive paths) never uses third-party viewer', () {
      expect(
        hasOnlyLocalGalleryImagePaths(<String?>['gdrive:11BeOjAUpxBLiaL4Kao9l89HzgkIbTfco/0.jpg']),
        isFalse,
      );
    });

    test('mixed local and cloud images fall back to built-in reader', () {
      expect(
        hasOnlyLocalGalleryImagePaths(<String?>['4171623 - title/0.webp', 'gdrive:11BeOjAUpxBLiaL4Kao9l89HzgkIbTfco/1.jpg']),
        isFalse,
      );
    });

    test('empty or blank paths have no local images', () {
      expect(hasOnlyLocalGalleryImagePaths(<String?>[]), isFalse);
      expect(hasOnlyLocalGalleryImagePaths(<String?>[null, '']), isFalse);
    });
  });
}