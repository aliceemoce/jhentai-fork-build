import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/pages/base/base_page.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

void main() {
  testWidgets('list footer is idle after first page and must not run a loading ticker', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: buildLoadMoreLoadingIndicator(
            loadingState: LoadingState.idle,
            onRetry: () {},
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
  });

  testWidgets('list footer still shows loading animation while loading', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: buildLoadMoreLoadingIndicator(
            loadingState: LoadingState.loading,
            onRetry: () {},
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(SchedulerBinding.instance.transientCallbackCount, greaterThan(0));
  });
}