import 'dart:async';

/// Schedules cloud-direct (`gdrive:`) image downloads with bounded concurrency
/// and viewport-distance priority.
///
/// The reader builds roughly `preloadDistanceLocal` screens of list items at
/// once, so without a scheduler twenty or more Drive requests compete for the
/// same limited proxy bandwidth and the pages actually on screen can stay
/// pending for tens of seconds ("only the first image shows"). This scheduler:
/// - runs at most [maxConcurrent] reader ("foreground") downloads with a known
///   page index at the same time, closest to the current page first;
/// - keeps cover / preview ("background") downloads with `index == null` in a
///   separate lane (at most [maxBackgroundConcurrent] at once) that only runs
///   when there is no pending or running foreground task, so list covers and
///   detail previews can never starve the page the user is reading;
/// - lets an already queued task be raised in priority when the same image is
///   requested again with a known page index (e.g. thumbnail strip built first);
/// - lets a reader session cancel its own still-pending foreground tasks when
///   the reader is closed or switched to another gallery.
///
/// Pure Dart (no Flutter dependency), unit tested in
/// `test/cloud_image_load_scheduler_test.dart`.
class CloudImageLoadScheduler {
  CloudImageLoadScheduler({this.maxConcurrent = 3, this.maxBackgroundConcurrent = 1})
      : assert(maxConcurrent > 0),
        assert(maxBackgroundConcurrent > 0);

  /// Shared scheduler used by the reader's cloud image cache.
  static final CloudImageLoadScheduler instance = CloudImageLoadScheduler();

  final int maxConcurrent;
  final int maxBackgroundConcurrent;

  final List<_CloudImageLoadTask> _pending = <_CloudImageLoadTask>[];
  int _runningForeground = 0;
  int _runningBackground = 0;
  int _anchorIndex = 0;
  int _sequence = 0;
  int _readerSession = 0;

  /// Number of tasks waiting for a slot (foreground + background).
  int get pendingCount => _pending.length;

  /// Number of tasks currently running (foreground + background).
  int get runningCount => _runningForeground + _runningBackground;

  /// Number of foreground (reader page) tasks currently running.
  int get runningForegroundCount => _runningForeground;

  /// Number of background (cover/preview) tasks currently running.
  int get runningBackgroundCount => _runningBackground;

  /// Page index currently shown in the reader.
  int get anchorIndex => _anchorIndex;

  /// Starts a reader session and returns its id. Tasks scheduled with a page
  /// index while this session is active belong to it.
  int startReaderSession(int? initialIndex) {
    _readerSession++;
    _anchorIndex = _normalizeIndex(initialIndex);
    _pending.sort(_compareTasks);
    _pump();
    return _readerSession;
  }

  /// Ends [session] and cancels its still-pending foreground tasks. Background
  /// tasks are kept. When [session] is still the active session the reader
  /// anchor is reset.
  void endReaderSession(int? session) {
    if (session == null) {
      return;
    }
    final List<_CloudImageLoadTask> cancelled = <_CloudImageLoadTask>[];
    _pending.removeWhere((_CloudImageLoadTask task) {
      final bool match = task.index != null && task.session == session;
      if (match) {
        cancelled.add(task);
      }
      return match;
    });
    if (session == _readerSession) {
      _anchorIndex = 0;
    }
    for (final _CloudImageLoadTask task in cancelled) {
      task.fail(const CloudImageLoadCancelledException(), StackTrace.current);
    }
    _pump();
  }

  /// Updates the page index shown in the reader. Pending tasks closer to it
  /// run first; already running tasks are not interrupted.
  void setAnchorIndex(int? index) {
    final int next = _normalizeIndex(index);
    if (next == _anchorIndex) {
      return;
    }
    _anchorIndex = next;
    _pending.sort(_compareTasks);
  }

  /// Schedules [action] for [key]. [index] is the page index of the image in
  /// the current gallery, or null when unknown (covers, previews): null tasks
  /// run in the background lane and never delay indexed reader pages.
  Future<T> schedule<T>({
    required String key,
    int? index,
    required Future<T> Function() action,
  }) {
    final Completer<T> completer = Completer<T>();
    final _CloudImageLoadTask task = _CloudImageLoadTask(
      key: key,
      index: index,
      session: index == null ? null : _readerSession,
      sequence: _sequence++,
      action: () async => await action(),
      complete: (dynamic value) {
        if (!completer.isCompleted) {
          completer.complete(value as T);
        }
      },
      fail: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    _pending.add(task);
    _pending.sort(_compareTasks);
    _pump();
    return completer.future;
  }

  /// Raises the priority of a pending task for [key] when its page index
  /// becomes known. No-op when the task is already running or not queued.
  void updatePendingIndex(String key, int? index) {
    if (index == null) {
      return;
    }
    bool changed = false;
    for (final _CloudImageLoadTask task in _pending) {
      if (task.key == key && task.index != index) {
        task.index = index;
        task.session = _readerSession;
        changed = true;
        break;
      }
    }
    if (changed) {
      _pending.sort(_compareTasks);
      _pump();
    }
  }

  int _normalizeIndex(int? index) {
    if (index == null) {
      return 0;
    }
    return index < 0 ? 0 : index;
  }

  int _priorityDistance(_CloudImageLoadTask task) {
    final int? index = task.index;
    if (index == null) {
      return 1 << 30;
    }
    return (index - _anchorIndex).abs();
  }

  int _compareTasks(_CloudImageLoadTask a, _CloudImageLoadTask b) {
    final int distanceA = _priorityDistance(a);
    final int distanceB = _priorityDistance(b);
    if (distanceA != distanceB) {
      return distanceA.compareTo(distanceB);
    }
    final int indexA = a.index ?? (1 << 30);
    final int indexB = b.index ?? (1 << 30);
    if (indexA != indexB) {
      return indexA.compareTo(indexB);
    }
    return a.sequence.compareTo(b.sequence);
  }

  void _pump() {
    while (_runningForeground < maxConcurrent) {
      _pending.sort(_compareTasks);
      final int index = _pending.indexWhere((_CloudImageLoadTask task) => task.index != null);
      if (index < 0) {
        break;
      }
      _start(_pending.removeAt(index), background: false);
    }

    final bool hasPendingForeground = _pending.any((_CloudImageLoadTask task) => task.index != null);
    if (_runningForeground == 0 && !hasPendingForeground) {
      while (_runningBackground < maxBackgroundConcurrent) {
        _pending.sort(_compareTasks);
        final int index = _pending.indexWhere((_CloudImageLoadTask task) => task.index == null);
        if (index < 0) {
          break;
        }
        _start(_pending.removeAt(index), background: true);
      }
    }
  }

  void _start(_CloudImageLoadTask task, {required bool background}) {
    if (background) {
      _runningBackground++;
    } else {
      _runningForeground++;
    }
    Future<dynamic>.sync(task.action).then(
      (dynamic value) {
        if (background) {
          _runningBackground--;
        } else {
          _runningForeground--;
        }
        task.complete(value);
        _pump();
      },
      onError: (Object error, StackTrace stackTrace) {
        if (background) {
          _runningBackground--;
        } else {
          _runningForeground--;
        }
        task.fail(error, stackTrace);
        _pump();
      },
    );
  }
}

/// Thrown for foreground tasks removed by [CloudImageLoadScheduler.endReaderSession].
class CloudImageLoadCancelledException implements Exception {
  const CloudImageLoadCancelledException();

  @override
  String toString() => 'CloudImageLoadCancelledException';
}

class _CloudImageLoadTask {
  _CloudImageLoadTask({
    required this.key,
    required this.index,
    required this.session,
    required this.sequence,
    required this.action,
    required this.complete,
    required this.fail,
  });

  final String key;
  int? index;
  int? session;
  final int sequence;
  final Future<dynamic> Function() action;
  final void Function(dynamic value) complete;
  final void Function(Object error, StackTrace stackTrace) fail;
}