import 'dart:async';
import 'dart:collection';

import 'package:extended_image/extended_image.dart';

/// Caps concurrent cover prefetch so a full list page does not stampede image downloads.
class CoverPreloadLimiter {
  CoverPreloadLimiter._();

  static final CoverPreloadLimiter instance = CoverPreloadLimiter._();

  static const int maxInFlight = 2;

  int _generation = 0;
  int _inFlight = 0;
  final Queue<String> _queue = Queue<String>();

  /// Drop pending URLs (e.g. list cleared / new search). In-flight fetches finish harmlessly.
  void clear() {
    _generation++;
    _queue.clear();
  }

  void enqueueUrls(Iterable<String> urls) {
    for (final String url in urls) {
      if (url.isEmpty) {
        continue;
      }
      _queue.add(url);
    }
    _pump();
  }

  void _pump() {
    while (_inFlight < maxInFlight && _queue.isNotEmpty) {
      final String url = _queue.removeFirst();
      final int gen = _generation;
      _inFlight++;
      unawaited(() async {
        try {
          await getNetworkImageData(url, useCache: true);
        } catch (_) {
          /// Prefetch failures must not surface; visible cards load on their own.
        } finally {
          _inFlight--;
          if (gen == _generation) {
            _pump();
          }
        }
      }());
    }
  }
}
