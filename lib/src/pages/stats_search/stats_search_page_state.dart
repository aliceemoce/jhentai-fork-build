import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:jhentai/src/model/gallery_engagement_stats.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

enum StatsSearchBodyType { suggestionAndHistory, ranked }

/// How much of the candidate set actually got engagement counts.
enum StatsSearchCoverage {
  none,
  running,
  /// fetchedCount reached totalToFetch (or no candidates).
  completed,
  /// User cancelled / interrupted before all candidates got counts.
  cancelledIncomplete,
}

class StatsSearchPageState {
  String get route => Routes.statsSearch;

  SearchConfig searchConfig = SearchConfig();

  StatsRankMetric metric = StatsRankMetric.favoriteCount;
  StatsRankTimePreset timePreset = StatsRankTimePreset.unlimited;
  DateTime? customPublishedAfter;
  DateTime? customPublishedBefore;
  /// Jump/Seek start point — same as other search pages.
  DateTime? seek;

  List<RankedGallery> rankedGallerys = [];
  StatsRankProgress? progress;

  /// 已取到次数的画廊数 —— 与列表长度恒等，界面上唯一的「画廊数」。
  int counted = 0;

  /// 重试后仍失败的画廊数。
  int failed = 0;
  StatsSearchCoverage coverage = StatsSearchCoverage.none;
  LoadingState loadingState = LoadingState.idle;
  String? error;
  CancelToken? cancelToken;

  StatsSearchBodyType bodyType = StatsSearchBodyType.suggestionAndHistory;

  bool enableSearchHistoryTranslation = true;
  Completer<void> enableSearchHistoryTranslationCompleter = Completer();

  bool hideSearchHistory = false;
  bool inDeleteSearchHistoryMode = false;

  List<TagAutoCompletionMatch> suggestions = [];

  final ScrollController scrollController = ScrollController();
  final FocusNode searchFieldFocusNode = FocusNode();
}
