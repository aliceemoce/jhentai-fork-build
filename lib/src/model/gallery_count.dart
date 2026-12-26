import 'package:get/get.dart';

import 'search_config.dart';

class GalleryCount {
  final String? count;
  final GalleryCountType type;

  /// EH said "Found about N results."
  final bool isAbout;

  const GalleryCount({
    this.count,
    required this.type,
    this.isAbout = false,
  });

  /// Site round numbers (100, 600, 53000…) are approximations — always resolve.
  static bool looksLikeSiteRoundedTotal(String? raw) {
    if (raw == null || raw.isEmpty) {
      return false;
    }
    final int? n = int.tryParse(raw.replaceAll(',', '').replaceAll('+', ''));
    return n != null && n >= 100 && n % 100 == 0;
  }

  /// Vague site wording — client should paginate for an exact total.
  bool needsExactResolve([SearchConfig? searchConfig]) {
    switch (type) {
      case GalleryCountType.hundreds:
      case GalleryCountType.thousands:
      case GalleryCountType.counting:
        return true;
      case GalleryCountType.atLeast:
        return false;
      case GalleryCountType.accurate:
        if (isAbout) {
          return true;
        }
        final String? raw = count;
        if (raw == null) {
          return false;
        }
        if (raw.endsWith('+')) {
          return true;
        }
        /// Round hundreds/thousands from EH (e.g. 600, 53,000) — always paginate.
        return looksLikeSiteRoundedTotal(raw);
    }
  }

  String toPrintString() {
    switch (type) {
      case GalleryCountType.accurate:
        return 'accurateCountTemplate'.trArgs([count!]);
      case GalleryCountType.atLeast:
        return 'accurateCountAtLeastTemplate'.trArgs([count!]);
      case GalleryCountType.counting:
        return 'countingResults'.tr;
      case GalleryCountType.hundreds:
        return 'hundredsOfCountTemplate'.tr;
      case GalleryCountType.thousands:
        return 'thousandsOfCountTemplate'.tr;
    }
  }

  @override
  String toString() {
    return 'GalleryCount{count: $count, type: $type, isAbout: $isAbout}';
  }
}

enum GalleryCountType {
  /// 1,465,200
  /// about 232,805
  /// 50,000+
  accurate,

  /// Resolved with page cap — at least N
  atLeast,

  /// Background pagination in progress
  counting,

  /// hundreds of
  hundreds,

  /// thousands of
  thousands,
  ;
}
