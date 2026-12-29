import 'package:flutter/widgets.dart';

enum TabBarIconNameEnum {
  home,
  search,
  popular,
  ranklist,
  watched,
  favorite,
  history,
  download,
  setting,
  /// Appended at end so existing saved defaultTab indices stay valid.
  autoDownload,
  statsSearch,
  thumbnailSearch,
  mirrorDownload,
}

class TabBarIcon {
  final TabBarIconNameEnum name;
  final String routeName;
  final Icon selectedIcon;
  final Icon unselectedIcon;
  final ValueGetter<Widget> page;
  final ValueGetter<ScrollController>? scrollController;
  bool shouldRender;
  bool enterNewRoute;
  /// Desktop: occupy the whole content area (no blank right column).
  final bool fullWidth;

  TabBarIcon({
    required this.name,
    required this.routeName,
    required this.selectedIcon,
    required this.unselectedIcon,
    required this.page,
    this.scrollController,
    required this.shouldRender,
    this.enterNewRoute = false,
    this.fullWidth = false,
  });
}
