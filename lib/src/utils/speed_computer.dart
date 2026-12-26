import 'dart:async';

import 'package:flutter/material.dart';

class SpeedComputer {
  Timer? timer;

  String speed = '0 B/s';

  /// Bytes transferred during the last completed 1s window (for aggregation).
  int bytesPerSecond = 0;

  int downloadedBytesLastTime = 0;
  int downloadedBytes = 0;

  /// 测速采样值。
  ///
  /// 默认就是 [downloadedBytes]；画廊下载把它换成只增不减的接收字节，
  /// 这样单张图失败重试把已计字节扣回去时，速度不会被一起抹成 0。
  int get speedSampleBytes => downloadedBytes;

  VoidCallback? updateCallback;

  SpeedComputer({this.updateCallback});

  static String formatBytes(int bytes) {
    if (bytes <= 0) {
      return '0 B';
    }
    double value = 0.0 + bytes;
    if (value < 1024) {
      return '${value.toInt()} B';
    }
    value /= 1024;
    if (value < 1024) {
      return '${value.toStringAsFixed(1)} KB';
    }
    value /= 1024;
    if (value < 1024) {
      return '${value.toStringAsFixed(1)} MB';
    }
    value /= 1024;
    return '${value.toStringAsFixed(2)} GB';
  }

  static String formatBytesPerSecond(int bytesPerSecond) {
    double difference = 0.0 + bytesPerSecond;
    if (difference <= 0) {
      return '0 B/s';
    }
    if (difference < 1024) {
      return '${difference.toInt()} B/s';
    }
    difference /= 1024;
    if (difference < 1024) {
      return '${difference.toInt()} KB/s';
    }
    difference /= 1024;
    if (difference < 1024) {
      return '${difference.toStringAsFixed(1)} MB/s';
    }
    difference /= 1024;
    return '${difference.toStringAsFixed(2)} GB/s';
  }

  bool isActive() {
    return timer?.isActive ?? false;
  }

  void start() {
    if (isActive()) {
      return;
    }
    timer = Timer.periodic(const Duration(seconds: 1), (_) => computeAndUpdateSpeed());
  }

  void computeAndUpdateSpeed() {
    final int prevBytesPerSecond = bytesPerSecond;
    final int sample = speedSampleBytes;
    final int prevSample = downloadedBytesLastTime;
    downloadedBytesLastTime = sample;

    double difference = 0.0 + sample - prevSample;
    bytesPerSecond = difference <= 0 ? 0 : difference.toInt();
    final String newSpeed = formatBytesPerSecond(bytesPerSecond);
    // Queued "downloading" tasks stay at 0 B/s; skip UI notify and stop the timer
    // until [ensureRunning] / byte progress wakes it again.
    if (bytesPerSecond == 0 && prevBytesPerSecond == 0 && speed == '0 B/s') {
      timer?.cancel();
      timer = null;
      return;
    }
    speed = newSpeed;
    updateCallback?.call();
  }

  /// Restart the 1Hz timer if it was stopped while idle at 0 B/s.
  void ensureRunning() {
    start();
  }

  void resetDownloadedBytes(int bytes) {
    downloadedBytes = bytes;
    downloadedBytesLastTime = bytes;
    bytesPerSecond = 0;
  }

  void pause() {
    timer?.cancel();
    bytesPerSecond = 0;
    speed = '0 B/s';
  }

  void dispose() {
    timer?.cancel();
  }
}
