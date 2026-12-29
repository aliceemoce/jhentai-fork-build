import 'package:flutter/material.dart';

/// Offline stand-in for a gallery cover.
///
/// Galleries that were only queued (never downloaded a single image) have no
/// local cover file and no `gdata` cache entry, so the card would otherwise be
/// an empty grey box. This draws a stable, per-gallery coloured tile carrying
/// the first character of the title, so the download grid always looks filled
/// in even when the site is unreachable.
class GalleryCoverPlaceholder extends StatelessWidget {
  final String? title;
  final int gid;
  final double fontSize;

  const GalleryCoverPlaceholder({
    Key? key,
    required this.gid,
    this.title,
    this.fontSize = 34,
  }) : super(key: key);

  static const List<int> _hues = <int>[8, 28, 48, 152, 188, 212, 262, 292, 328];

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final int hue = _hues[gid.abs() % _hues.length];
    final HSLColor base = HSLColor.fromAHSL(1, hue.toDouble(), 0.34, isDark ? 0.30 : 0.86);
    final HSLColor end = HSLColor.fromAHSL(1, ((hue + 22) % 360).toDouble(), 0.30, isDark ? 0.20 : 0.74);

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[base.toColor(), end.toColor()],
        ),
      ),
      child: Center(
        child: Text(
          _initial(title),
          maxLines: 1,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            color: (isDark ? Colors.white : Colors.black).withValues(alpha: 0.45),
          ),
        ),
      ),
    );
  }

  /// First visible character of the title, ignoring markdown-ish prefixes such
  /// as `[Circle] ` so different galleries do not all show `[`.
  static String _initial(String? title) {
    final String text = (title ?? '').trim();
    if (text.isEmpty) {
      return '?';
    }
    int index = 0;
    while (index < text.length && (text[index] == '[' || text[index] == '(' || text[index] == ' ')) {
      final int close = text.indexOf(text[index] == '[' ? ']' : ')', index);
      if (close <= index) {
        break;
      }
      index = close + 1;
      while (index < text.length && text[index] == ' ') {
        index++;
      }
    }
    if (index >= text.length) {
      return String.fromCharCode(text.runes.first).toUpperCase();
    }
    return String.fromCharCode(text.substring(index).runes.first).toUpperCase();
  }
}