import '../../../routes/routes.dart';
import '../../base/base_page_state.dart';
import '../mixin/search_page_state_mixin.dart';

class DesktopThumbnailSearchPageTabState extends BasePageState with SearchPageStateMixin {
  @override
  String get route => Routes.desktopThumbnailSearch;

  DesktopThumbnailSearchPageTabState() {
    /// First tab opens as gallery body; new tabs may switch to suggestion in onReady when not loading.
    bodyType = SearchPageBodyType.galleries;
    hasSearched = true;
  }
}
