import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/gallery_download/cloud_image_load_scheduler.dart';

void main() {
  group('CloudImageLoadScheduler', () {
    test('bounds concurrent downloads and frees slots on completion', () async {
      final CloudImageLoadScheduler scheduler = CloudImageLoadScheduler(maxConcurrent: 2);
      final List<String> started = <String>[];
      final Map<String, Completer<void>> completers = <String, Completer<void>>{};
      final List<Future<void>> futures = <Future<void>>[];

      for (int i = 0; i < 5; i++) {
        final String key = 'k$i';
        final Completer<void> completer = Completer<void>();
        completers[key] = completer;
        futures.add(scheduler.schedule<void>(
          key: key,
          index: i,
          action: () {
            started.add(key);
            return completer.future;
          },
        ));
      }

      expect(started, <String>['k0', 'k1']);
      expect(scheduler.runningCount, 2);
      expect(scheduler.pendingCount, 3);

      completers['k0']!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(started, <String>['k0', 'k1', 'k2']);
      expect(scheduler.runningCount, 2);
      expect(scheduler.pendingCount, 2);

      completers['k1']!.complete();
      completers['k2']!.complete();
      completers['k3']!.complete();
      completers['k4']!.complete();
      await Future.wait(futures);
      expect(started, <String>['k0', 'k1', 'k2', 'k3', 'k4']);
      expect(scheduler.runningCount, 0);
      expect(scheduler.pendingCount, 0);
    });

    test('pending downloads run in order of distance to the reader anchor', () async {
      final CloudImageLoadScheduler scheduler = CloudImageLoadScheduler(maxConcurrent: 1);
      final List<String> started = <String>[];
      final Completer<void> blocker = Completer<void>();
      final List<Future<void>> futures = <Future<void>>[];

      futures.add(scheduler.schedule<void>(
        key: 'blocker',
        index: 0,
        action: () {
          started.add('blocker');
          return blocker.future;
        },
      ));
      scheduler.setAnchorIndex(10);
      for (final int index in <int>[100, 30, 12, 11]) {
        futures.add(scheduler.schedule<void>(
          key: 'p$index',
          index: index,
          action: () {
            started.add('p$index');
            return Future<void>.value();
          },
        ));
      }
      futures.add(scheduler.schedule<void>(
        key: 'cover',
        action: () {
          started.add('cover');
          return Future<void>.value();
        },
      ));

      blocker.complete();
      await Future.wait(futures);
      expect(started, <String>['blocker', 'p11', 'p12', 'p30', 'p100', 'cover']);
    });

    test('setAnchorIndex reorders pending tasks', () async {
      final CloudImageLoadScheduler scheduler = CloudImageLoadScheduler(maxConcurrent: 1);
      final List<String> started = <String>[];
      final Completer<void> blocker = Completer<void>();
      final List<Future<void>> futures = <Future<void>>[];

      futures.add(scheduler.schedule<void>(
        key: 'blocker',
        index: 0,
        action: () {
          started.add('blocker');
          return blocker.future;
        },
      ));
      for (final int index in <int>[50, 60, 5]) {
        futures.add(scheduler.schedule<void>(
          key: 'p$index',
          index: index,
          action: () {
            started.add('p$index');
            return Future<void>.value();
          },
        ));
      }

      scheduler.setAnchorIndex(100);
      expect(scheduler.anchorIndex, 100);
      blocker.complete();
      await Future.wait(futures);
      expect(started, <String>['blocker', 'p60', 'p50', 'p5']);
    });

    test('updatePendingIndex raises priority of an already queued task', () async {
      final CloudImageLoadScheduler scheduler = CloudImageLoadScheduler(maxConcurrent: 1);
      final List<String> started = <String>[];
      final Completer<void> blocker = Completer<void>();
      final List<Future<void>> futures = <Future<void>>[];

      futures.add(scheduler.schedule<void>(
        key: 'blocker',
        index: 0,
        action: () {
          started.add('blocker');
          return blocker.future;
        },
      ));
      futures.add(scheduler.schedule<void>(
        key: 'cover',
        action: () {
          started.add('cover');
          return Future<void>.value();
        },
      ));
      futures.add(scheduler.schedule<void>(
        key: 'p10',
        index: 10,
        action: () {
          started.add('p10');
          return Future<void>.value();
        },
      ));

      scheduler.updatePendingIndex('cover', 1);
      blocker.complete();
      await Future.wait(futures);
      expect(started, <String>['blocker', 'cover', 'p10']);
    });

    test('failed download completes with error and frees its slot', () async {
      final CloudImageLoadScheduler scheduler = CloudImageLoadScheduler(maxConcurrent: 1);
      final Completer<void> blocker = Completer<void>();

      final Future<void> first = scheduler.schedule<void>(
        key: 'blocker',
        index: 0,
        action: () => blocker.future,
      );
      final Future<String> failing = scheduler.schedule<String>(
        key: 'bad',
        index: 1,
        action: () async => throw StateError('boom'),
      );
      final Future<String> after = scheduler.schedule<String>(
        key: 'good',
        index: 2,
        action: () async => 'ok',
      );

      expect(scheduler.pendingCount, 2);
      blocker.complete();
      await first;
      await expectLater(failing, throwsA(isA<StateError>()));
      expect(await after, 'ok');
      expect(scheduler.runningCount, 0);
      expect(scheduler.pendingCount, 0);
    });

    test('background downloads never occupy foreground reader slots', () async {
      final CloudImageLoadScheduler scheduler = CloudImageLoadScheduler(maxConcurrent: 2, maxBackgroundConcurrent: 1);
      final List<String> started = <String>[];
      final Completer<void> cover = Completer<void>();
      final Completer<void> p1 = Completer<void>();
      final Completer<void> p2 = Completer<void>();
      final List<Future<void>> futures = <Future<void>>[];

      futures.add(scheduler.schedule<void>(
        key: 'cover',
        action: () {
          started.add('cover');
          return cover.future;
        },
      ));
      expect(started, <String>['cover']);
      expect(scheduler.runningBackgroundCount, 1);

      scheduler.setAnchorIndex(0);
      futures.add(scheduler.schedule<void>(
        key: 'p1',
        index: 1,
        action: () {
          started.add('p1');
          return p1.future;
        },
      ));
      futures.add(scheduler.schedule<void>(
        key: 'p2',
        index: 2,
        action: () {
          started.add('p2');
          return p2.future;
        },
      ));
      futures.add(scheduler.schedule<void>(
        key: 'p3',
        index: 3,
        action: () {
          started.add('p3');
          return Future<void>.value();
        },
      ));

      expect(started, <String>['cover', 'p1', 'p2']);
      expect(scheduler.runningForegroundCount, 2);
      expect(scheduler.runningBackgroundCount, 1);

      p1.complete();
      await Future<void>.delayed(Duration.zero);
      expect(started, <String>['cover', 'p1', 'p2', 'p3']);

      p2.complete();
      cover.complete();
      await Future.wait(futures);
      expect(scheduler.runningCount, 0);
    });

    test('background downloads wait until no foreground task is pending or running', () async {
      final CloudImageLoadScheduler scheduler = CloudImageLoadScheduler(maxConcurrent: 1, maxBackgroundConcurrent: 1);
      final List<String> started = <String>[];
      final Completer<void> blocker = Completer<void>();
      final List<Future<void>> futures = <Future<void>>[];

      futures.add(scheduler.schedule<void>(
        key: 'blocker',
        index: 0,
        action: () {
          started.add('blocker');
          return blocker.future;
        },
      ));
      futures.add(scheduler.schedule<void>(
        key: 'p1',
        index: 1,
        action: () {
          started.add('p1');
          return Future<void>.value();
        },
      ));
      futures.add(scheduler.schedule<void>(
        key: 'cover',
        action: () {
          started.add('cover');
          return Future<void>.value();
        },
      ));

      expect(started, <String>['blocker']);
      expect(scheduler.runningBackgroundCount, 0);
      blocker.complete();
      await Future.wait(futures);
      expect(started, <String>['blocker', 'p1', 'cover']);
    });

    test('endReaderSession cancels pending foreground tasks but keeps background ones', () async {
      final CloudImageLoadScheduler scheduler = CloudImageLoadScheduler(maxConcurrent: 1, maxBackgroundConcurrent: 1);
      final int session = scheduler.startReaderSession(0);
      final List<String> started = <String>[];
      final Completer<void> blocker = Completer<void>();

      final Future<void> running = scheduler.schedule<void>(
        key: 'p0',
        index: 0,
        action: () {
          started.add('p0');
          return blocker.future;
        },
      );
      final Future<void> pendingForeground = scheduler.schedule<void>(
        key: 'p1',
        index: 1,
        action: () {
          started.add('p1');
          return Future<void>.value();
        },
      );
      final Future<void> background = scheduler.schedule<void>(
        key: 'cover',
        action: () {
          started.add('cover');
          return Future<void>.value();
        },
      );

      expect(started, <String>['p0']);
      final Future<void> cancelledExpectation = expectLater(pendingForeground, throwsA(isA<CloudImageLoadCancelledException>()));
      scheduler.endReaderSession(session);
      await cancelledExpectation;

      blocker.complete();
      await running;
      await background;
      expect(started, <String>['p0', 'cover']);
      expect(scheduler.runningCount, 0);
      expect(scheduler.pendingCount, 0);
    });
  });
}