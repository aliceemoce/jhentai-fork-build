import 'dart:io';
import 'dart:math';

/// NeeView-compatible reading helpers ported from the local NeeView setup
/// (`neeview-scripts/Scripts/NextValidBook.nvjs` + NeeView `NScroll.cs`).

/// Scroll page ratio used by JHenTai's Space / Shift+Space and mouse wheel
/// (NeeView `NextScrollPage` / `PrevScrollPage`).
///
/// Mirrors the user's own NeeView setting
/// (`%LOCALAPPDATA%\NeeLaboratory\NeeView\UserSetting.json` →
/// `Commands.PrevScrollPage.Parameter` shared with `NextScrollPage`):
/// `ScrollType=Vertical`, `Scroll=0.9`, `PagesAsOne=true`, `EndMargin=10`.
const double neeViewScrollRate = 0.9;

/// NeeView `EndMargin` (px): remaining scroll smaller than this counts as "at
/// the end" and turns the page instead of scrolling.
const double neeViewEndMargin = 10;

/// NeeView `NextValidBook.nvjs` readability thresholds.
const int neeViewMinValidPages = 10;
const int neeViewMinValidImageBytes = 2048;
const int neeViewMaxScanFiles = 3000;

const Set<String> neeViewImageExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.bmp',
  '.webp',
  '.avif',
  '.heic',
  '.tif',
  '.tiff',
};

/// NeeView NScroll step for one NextScrollPage / PrevScrollPage press.
///
/// [remaining] is the still scrollable distance in the scroll direction and
/// [viewport] the viewport size along that axis. Returns null when the view is
/// considered to be at the end ([remaining] below [endMargin]) so the caller
/// should turn the page, otherwise the scroll delta to apply.
///
/// Mirrors `NScroll.GetNScrollVertical`: `n = (int)(dy / (viewSize * rate) + 0.9)`;
/// when `n > 1` the remaining distance is split into `n` equal steps so the
/// last presses do not leave a tiny tail.
double? computeNeeViewScrollStep({
  required double remaining,
  required double viewport,
  double rate = neeViewScrollRate,
  double endMargin = neeViewEndMargin,
}) {
  if (remaining <= 0 || remaining < endMargin) {
    return null;
  }
  if (viewport <= 0 || rate <= 0) {
    return remaining;
  }
  final int n = (remaining / (viewport * rate) + 0.9).toInt();
  if (n > 1) {
    return min(remaining / n, remaining);
  }
  return remaining;
}

bool isNeeViewImageExtension(String extension) {
  return neeViewImageExtensions.contains(extension.toLowerCase());
}

/// Counts valid image files in [dirPath] (extension whitelist + size > [minBytes]),
/// stopping early at [stopAt] images or after [maxScan] directory entries.
/// Returns 0 when the directory is missing or unreadable.
Future<int> countValidImagesInDirectory(
  String dirPath, {
  int stopAt = neeViewMinValidPages,
  int minBytes = neeViewMinValidImageBytes,
  int maxScan = neeViewMaxScanFiles,
}) async {
  final Directory dir = Directory(dirPath);
  try {
    if (!await dir.exists()) {
      return 0;
    }
  } catch (_) {
    return 0;
  }

  int valid = 0;
  int seen = 0;
  try {
    await for (final FileSystemEntity entity in dir.list(followLinks: false)) {
      seen++;
      if (entity is File) {
        final String name = entity.path;
        final int dot = name.lastIndexOf('.');
        final String ext = dot < 0 ? '' : name.substring(dot);
        if (isNeeViewImageExtension(ext)) {
          try {
            if (await entity.length() > minBytes) {
              valid++;
              if (valid >= stopAt) {
                return valid;
              }
            }
          } catch (_) {
            // File vanished or is unreadable: ignore it like NeeView does.
          }
        }
      }
      if (seen >= maxScan) {
        break;
      }
    }
  } catch (_) {
    return valid;
  }
  return valid;
}

/// Whether a gallery is readable on disk with NeeView's rule: at least
/// `min(10, pageCount)` valid images exist in [directoryPath].
bool isGalleryReadable(int pageCount, int validImageCount) {
  return pageCount > 0 && validImageCount >= min(neeViewMinValidPages, pageCount);
}

Future<bool> isGalleryReadableOnDisk({
  required String directoryPath,
  required int pageCount,
}) async {
  if (pageCount <= 0) {
    return false;
  }
  final int required = min(neeViewMinValidPages, pageCount);
  final int valid = await countValidImagesInDirectory(directoryPath, stopAt: required);
  return valid >= required;
}