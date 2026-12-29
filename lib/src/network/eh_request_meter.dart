import 'dart:collection';

/// In-memory counters for real outbound Dio traffic to EH/EX hosts.
/// Used by remote `network.request_summary` — not a UI feature.
class EHRequestMeter {
  EHRequestMeter._();

  static final EHRequestMeter instance = EHRequestMeter._();

  static const String extraCategoryKey = 'eh_meter_category';
  static const String extraStartedAtKey = 'eh_meter_started_at';
  static const Duration window = Duration(seconds: 60);

  static const List<String> categories = <String>[
    'listPage',
    'exactCount',
    'gdata',
    'galleryHtml',
    'image',
    'archive',
    'other',
  ];

  /// Outbound that competes with browsing/search UI; exactCount must yield to these.
  static const List<String> foregroundCategories = <String>[
    'listPage',
    'gdata',
    'galleryHtml',
    'image',
  ];

  final Map<String, int> totalByCategory = {for (final c in categories) c: 0};
  final Map<String, int> inFlightByCategory = {for (final c in categories) c: 0};
  final Map<String, int> byHost = <String, int>{};
  final Map<String, int> errorsByCode = <String, int>{};
  final Queue<_TimedHit> _windowHits = Queue<_TimedHit>();

  int peakInFlight = 0;
  int currentInFlight = 0;
  DateTime? lastBannedAt;
  String? lastBannedSnippet;
  DateTime? lastErrorAt;
  String? lastErrorCode;
  final Queue<Map<String, String>> recentRequests = Queue<Map<String, String>>();

  void reset() {
    for (final c in categories) {
      totalByCategory[c] = 0;
      inFlightByCategory[c] = 0;
    }
    byHost.clear();
    errorsByCode.clear();
    _windowHits.clear();
    recentRequests.clear();
    peakInFlight = 0;
    currentInFlight = 0;
    lastBannedAt = null;
    lastBannedSnippet = null;
    lastErrorAt = null;
    lastErrorCode = null;
  }

  String classify({
    required Uri uri,
    required String method,
    Object? data,
    String? forcedCategory,
    Map<String, dynamic>? headers,
  }) {
    if (forcedCategory != null && categories.contains(forcedCategory)) {
      return forcedCategory;
    }

    final hostHeader = headers?['host']?.toString() ?? headers?['Host']?.toString();
    final host = (hostHeader ?? uri.host).toLowerCase().split(':').first;
    final path = uri.path.toLowerCase();
    final query = uri.query.toLowerCase();

    if (_looksLikeGdata(uri, data)) {
      return 'gdata';
    }

    if (path.contains('archiver.php') || path.contains('/archive/')) {
      return 'archive';
    }

    if (_looksLikeImage(host, path, method)) {
      return 'image';
    }

    if (RegExp(r'/g/\d+/').hasMatch(path) || path.contains('/mpv/')) {
      return 'galleryHtml';
    }

    if (_looksLikeListPage(host, path, query)) {
      return 'listPage';
    }

    return 'other';
  }

  bool _looksLikeGdata(Uri uri, Object? data) {
    final path = uri.path.toLowerCase();
    if (!path.endsWith('api.php') && !path.contains('/api.php')) {
      return false;
    }
    final text = data?.toString().toLowerCase() ?? '';
    return text.contains('gdata') || text.contains("'method': 'gdata'") || text.contains('"method":"gdata"');
  }

  bool _looksLikeImage(String host, String path, String method) {
    if (host.contains('ehgt.org') ||
        host.contains('hath.network') ||
        host.startsWith('s.') ||
        host.contains('gt0.') ||
        host.contains('ul.') ||
        path.endsWith('.jpg') ||
        path.endsWith('.jpeg') ||
        path.endsWith('.png') ||
        path.endsWith('.gif') ||
        path.endsWith('.webp')) {
      return true;
    }
    if (path.startsWith('/s/') || path.contains('/fullimg') || path.contains('/h/') || path.contains('/om/')) {
      return true;
    }
    // Many H@H nodes are bare IPs.
    if (RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(host)) {
      return true;
    }
    return false;
  }

  bool _looksLikeListPage(String host, String path, String query) {
    if (!(host.contains('e-hentai.org') || host.contains('exhentai.org'))) {
      return false;
    }
    if (path.contains('favorites.php') || path.startsWith('/watched')) {
      return true;
    }
    // Other *.php pages (home/news/uconfig/…) are not gallery list pages.
    if (path.contains('.php')) {
      return false;
    }
    if (path == '/' ||
        path.isEmpty ||
        path == '/popular' ||
        query.contains('f_search') ||
        query.contains('next=') ||
        query.contains('prev=') ||
        query.contains('seek=')) {
      return true;
    }
    // Tag / category browse without file extension
    if (!path.contains('.') && path != '/g' && !path.startsWith('/g/')) {
      return true;
    }
    return false;
  }

  void onRequestStart(String category, String host, {String? url}) {
    totalByCategory[category] = (totalByCategory[category] ?? 0) + 1;
    inFlightByCategory[category] = (inFlightByCategory[category] ?? 0) + 1;
    byHost[host] = (byHost[host] ?? 0) + 1;
    currentInFlight += 1;
    if (currentInFlight > peakInFlight) {
      peakInFlight = currentInFlight;
    }
    final now = DateTime.now();
    _windowHits.add(_TimedHit(now, category));
    _pruneWindow(now);
    if (url != null) {
      recentRequests.addLast({'category': category, 'host': host, 'url': url.length > 160 ? url.substring(0, 160) : url});
      while (recentRequests.length > 30) {
        recentRequests.removeFirst();
      }
    }
  }

  void onRequestEnd(String category) {
    final v = (inFlightByCategory[category] ?? 0) - 1;
    inFlightByCategory[category] = v < 0 ? 0 : v;
    currentInFlight = currentInFlight > 0 ? currentInFlight - 1 : 0;
  }

  /// True while list/gdata/detail/image requests are in flight (not exactCount).
  bool get hasForegroundInFlight {
    for (final String c in foregroundCategories) {
      if ((inFlightByCategory[c] ?? 0) > 0) {
        return true;
      }
    }
    return false;
  }

  /// True if any foreground category hit within the rolling window.
  bool get hasRecentForegroundWindow {
    final DateTime now = DateTime.now();
    _pruneWindow(now);
    for (final _TimedHit hit in _windowHits) {
      if (foregroundCategories.contains(hit.category)) {
        return true;
      }
    }
    return false;
  }

  void onErrorCode(String code, {String? bannedSnippet}) {
    errorsByCode[code] = (errorsByCode[code] ?? 0) + 1;
    lastErrorAt = DateTime.now();
    lastErrorCode = code;
    if (bannedSnippet != null && bannedSnippet.isNotEmpty) {
      lastBannedAt = lastErrorAt;
      lastBannedSnippet = bannedSnippet.length > 160 ? bannedSnippet.substring(0, 160) : bannedSnippet;
    }
  }

  void _pruneWindow(DateTime now) {
    while (_windowHits.isNotEmpty && now.difference(_windowHits.first.at) > window) {
      _windowHits.removeFirst();
    }
  }

  Map<String, dynamic> snapshot({bool resetAfter = false}) {
    final now = DateTime.now();
    _pruneWindow(now);
    final windowByCategory = {for (final c in categories) c: 0};
    for (final hit in _windowHits) {
      windowByCategory[hit.category] = (windowByCategory[hit.category] ?? 0) + 1;
    }
    final total = totalByCategory.values.fold<int>(0, (a, b) => a + b);
    final windowTotal = _windowHits.length;
    final result = <String, dynamic>{
      'ok': true,
      'total': total,
      'inFlight': currentInFlight,
      'peakInFlight': peakInFlight,
      'windowSeconds': window.inSeconds,
      'windowTotal': windowTotal,
      'windowPerSecond': window.inSeconds == 0 ? 0 : (windowTotal / window.inSeconds),
      'byCategory': Map<String, int>.from(totalByCategory),
      'inFlightByCategory': Map<String, int>.from(inFlightByCategory),
      'windowByCategory': windowByCategory,
      'byHost': Map<String, int>.from(byHost),
      'errorsByCode': Map<String, int>.from(errorsByCode),
      'lastErrorAt': lastErrorAt?.toIso8601String(),
      'lastErrorCode': lastErrorCode,
      'lastBannedAt': lastBannedAt?.toIso8601String(),
      'lastBannedSnippet': lastBannedSnippet,
      'recentRequests': recentRequests.toList(growable: false),
    };
    if (resetAfter) {
      reset();
    }
    return result;
  }
}

class _TimedHit {
  final DateTime at;
  final String category;

  _TimedHit(this.at, this.category);
}
