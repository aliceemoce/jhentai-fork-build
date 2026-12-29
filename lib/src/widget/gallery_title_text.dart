import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/string_extension.dart';
import 'package:jhentai/src/service/gallery_title_service.dart';

/// A [Text] that renders the gallery title in the preferred language
/// (Japanese by default) and rebuilds itself when a Japanese title is learned
/// or the preference is switched.
///
/// Keep this widget at the leaf of a card: it listens to
/// [GalleryTitleService.revision] only, so a late `gdata` title updates the
/// text without rebuilding the whole list.
class GalleryTitleText extends StatelessWidget {
  final int? gid;
  final String title;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;

  /// Insert zero-width spaces so long Latin titles wrap inside CJK layouts.
  final bool breakWord;

  const GalleryTitleText({
    Key? key,
    required this.gid,
    required this.title,
    this.style,
    this.maxLines,
    this.overflow,
    this.textAlign,
    this.breakWord = false,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      /// Depend on the revision so a learned title / toggled preference triggers
      /// a rebuild of this leaf only.
      galleryTitleService.revision.value;

      final String text = gid == null ? title : galleryTitleService.display(gid!, title);
      return Text(
        breakWord ? text.breakWord : text,
        style: style,
        maxLines: maxLines,
        overflow: overflow,
        textAlign: textAlign,
      );
    });
  }
}