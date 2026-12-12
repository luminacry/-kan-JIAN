import 'dart:convert';
import 'dart:math' show max;

import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';

const readerDiagnostics = bool.fromEnvironment('READER_DIAGNOSTICS');

enum ReaderMetric {
  comic('漫画章节'),
  novel('小说正文'),
  layout('小说分页'),
  prefetch('图片预取'),
  encode('存储编码'),
  save('存储提交');

  const ReaderMetric(this.label);
  final String label;

  T measure<T>(T Function() action) {
    if (!readerDiagnostics) return action();
    final watch = Stopwatch()..start();
    try {
      return action();
    } finally {
      ReaderMetrics._record(this, watch.elapsedMicroseconds);
    }
  }

  Future<T> track<T>(Future<T> Function() action) {
    if (!readerDiagnostics) return action();
    final watch = Stopwatch()..start();
    return action().then((result) {
      ReaderMetrics._record(this, watch.elapsedMicroseconds, failed: result == false);
      return result;
    }, onError: (Object error, StackTrace stack) {
      ReaderMetrics._record(this, watch.elapsedMicroseconds, failed: true);
      Error.throwWithStackTrace(error, stack);
    });
  }
}

class _Sample {
  int count = 0;
  int total = 0;
  int peak = 0;
  int errors = 0;

  void add(int micros, bool failed) {
    count++;
    total += micros;
    peak = max(peak, micros);
    if (failed) errors++;
  }
}

abstract final class ReaderMetrics {
  static final _samples = <ReaderMetric, _Sample>{};
  static int _readers = 0;
  static int _frames = 0;
  static int _over8 = 0;
  static int _over16 = 0;
  static int _bytes = 0;

  static void _record(ReaderMetric metric, int micros, {bool failed = false}) {
    (_samples[metric] ??= _Sample()).add(micros, failed);
  }

  static void addPayload(String value) => _bytes += utf8.encode(value).length;

  static void enter() {
    if (readerDiagnostics && _readers++ == 0) SchedulerBinding.instance.addTimingsCallback(_timings);
  }

  static void exit() {
    if (readerDiagnostics && --_readers == 0) SchedulerBinding.instance.removeTimingsCallback(_timings);
  }

  static void _timings(List<FrameTiming> timings) {
    for (final timing in timings) {
      final longest = max(timing.buildDuration.inMicroseconds, timing.rasterDuration.inMicroseconds);
      _frames++;
      if (longest > 8333) _over8++;
      if (longest > 16667) _over16++;
    }
  }

  static String report() {
    final cache = PaintingBinding.instance.imageCache;
    return [
      '阅读帧 $_frames · 单阶段超 8.33 ms $_over8 帧，超 16.67 ms $_over16 帧',
      for (final entry in _samples.entries)
        '${entry.key.label} ${entry.value.count} 次 · 均值 ${(entry.value.total / entry.value.count / 1000).toStringAsFixed(2)} ms'
        ' · 峰值 ${(entry.value.peak / 1000).toStringAsFixed(2)} ms${entry.value.errors == 0 ? '' : ' · 失败 ${entry.value.errors} 次'}',
      '提交给存储插件 $_bytes B',
      '当前图片缓存 ${cache.currentSize} 张 · ${(cache.currentSizeBytes / 1048576).toStringAsFixed(1)} MiB',
    ].join('\n');
  }
}
