import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/utils/account_language_filter_util.dart';

/// 账号 `/uconfig.php`「Excluded Languages」全部档位都勾选（Japanese 只有 translated、
/// rewrite 可勾）：仅允许日语原版与无语言标签画廊。
final Set<int> _excludeAllLanguagesMasks = <int>{
  1, 1025, 2049, // English
  10, 1034, 2058, // Chinese
  20, 1044, 2068, // Dutch
  30, 1054, 2078, // French
  40, 1064, 2088, // German
  50, 1074, 2098, // Hungarian
  60, 1084, 2108, // Italian
  70, 1094, 2118, // Korean
  80, 1104, 2128, // Polish
  90, 1114, 2138, // Portuguese
  100, 1124, 2148, // Russian
  110, 1134, 2158, // Spanish
  120, 1144, 2168, // Thai
  130, 1154, 2178, // Vietnamese
  255, 1279, 2303, // Other
  1024, 2048, // Japanese Translated / Rewrite
};

void main() {
  group('account excluded languages filter', () {
    test('keeps japanese original and untagged galleries when all languages are excluded', () {
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['japanese'], _excludeAllLanguagesMasks), isFalse);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>[], _excludeAllLanguagesMasks), isFalse);
    });

    test('excludes non-japanese original and translated/rewrite galleries when all languages are excluded', () {
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['english'], _excludeAllLanguagesMasks), isTrue);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['chinese'], _excludeAllLanguagesMasks), isTrue);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['chinese', 'translated'], _excludeAllLanguagesMasks), isTrue);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'translated'], _excludeAllLanguagesMasks), isTrue);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'rewrite'], _excludeAllLanguagesMasks), isTrue);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['korean'], _excludeAllLanguagesMasks), isTrue);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['swedish'], _excludeAllLanguagesMasks), isTrue);
    });

    test('excludes galleries carrying multiple language tags when any language is excluded', () {
      expect(
        isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'chinese'], _excludeAllLanguagesMasks),
        isTrue,
      );
      expect(
        isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'chinese', 'translated'], _excludeAllLanguagesMasks),
        isTrue,
      );
      expect(
        isLanguageTagKeysExcludedByAccountFilter(
            <String>['chinese', 'english', 'japanese', 'translated'], _excludeAllLanguagesMasks),
        isTrue,
      );
      expect(
        isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'translated', 'rewrite'], _excludeAllLanguagesMasks),
        isTrue,
      );
      expect(
        isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'english'], <int>{1}),
        isTrue,
      );
      expect(
        isLanguageTagKeysExcludedByAccountFilter(<String>['japanese'], _excludeAllLanguagesMasks),
        isFalse,
      );
    });

    test('translated/rewrite excludes when either matching mask is checked', () {
      const Set<int> japaneseTranslatedOnly = <int>{1024};
      expect(
        isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'translated', 'rewrite'], japaneseTranslatedOnly),
        isTrue,
      );
      const Set<int> japaneseRewriteOnly = <int>{2048};
      expect(
        isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'translated', 'rewrite'], japaneseRewriteOnly),
        isTrue,
      );
      expect(
        isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'translated'], japaneseRewriteOnly),
        isFalse,
      );
    });

    test('honors individual language/translated/rewrite masks', () {
      const Set<int> chineseOriginalOnly = <int>{10};
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['chinese'], chineseOriginalOnly), isTrue);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['chinese', 'translated'], chineseOriginalOnly), isFalse);

      const Set<int> englishOriginalAndTranslated = <int>{1, 1025};
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['english', 'translated'], englishOriginalAndTranslated), isTrue);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['english', 'rewrite'], englishOriginalAndTranslated), isFalse);
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['japanese', 'translated'], englishOriginalAndTranslated), isFalse);
    });

    test('empty masks never exclude', () {
      expect(isLanguageTagKeysExcludedByAccountFilter(<String>['english'], <int>{}), isFalse);
    });
  });
}
