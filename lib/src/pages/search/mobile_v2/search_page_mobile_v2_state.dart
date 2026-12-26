import 'package:flutter/material.dart';

import '../../../routes/routes.dart';
import '../../base/base_page_state.dart';
import '../mixin/search_page_state_mixin.dart';

class SearchPageMobileV2State extends BasePageState with SearchPageStateMixin {
  final GlobalKey<ScaffoldState> quickSearchScaffoldKey = GlobalKey<ScaffoldState>();

  @override
  String get route => Routes.mobileV2Search;
}
