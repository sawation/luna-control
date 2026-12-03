import 'dart:async';

import 'package:flutter/services.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'store.dart';

/// Polling only while Luna runs. Adjacent samples must agree before counting
/// the interval. Gaps after sleep or scheduler load do not accrue usage.
class WindowsUsageMonitor {
  WindowsUsageMonitor(Database db, {DateTime Function()? clock})
    : store = UsageStore(db),
      _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  final UsageStore store;
  static const _channel = MethodChannel('luna/usage');
  late final Future<void> _ready = store.initialize();
  Timer? _timer;
  bool _disposed = false;
  bool _busy = false;
  String? _previous;
  int? _previousAt;
  int? lastSample;
  String? _alertDay;
  final _alertedPools = <Object?>{};
  static const _reminders = MethodChannel('luna/reminders');

  void start() {
    _timer ??= Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(sample()),
    );
  }

  Future<void> sample() async {
    if (_disposed || _busy) return;
    _busy = true;
    try {
      await _ready;
      final settings = await store.settings();
      if (settings['enabled'] != 1) {
        _clear();
        return;
      }
      final app = await _channel.invokeMethod<String>('sample');
      final now = _clock().millisecondsSinceEpoch;
      final at = _previousAt;
      if (_disposed) return;
      if (app != null &&
          app == _previous &&
          at != null &&
          now > at &&
          now - at <= 4000 &&
          at >= (settings['cursor'] as int)) {
        await store.ingest(at, now, [
          {'id': app, 'start': at, 'end': now},
        ]);
      }
      _previous = app;
      _previousAt = now;
      lastSample = now;
      if (app != null && await store.limitEnabled()) {
        await _alert(app, DateTime.fromMillisecondsSinceEpoch(now));
      }
    } catch (_) {
      _clear();
    } finally {
      _busy = false;
    }
  }

  Future<void> _alert(String app, DateTime now) async {
    final day = await store.today(now);
    if (day != _alertDay) {
      _alertDay = day;
      _alertedPools.clear();
    }
    final pool = await store.exhaustedPool(app, now);
    if (_disposed || pool == null || !_alertedPools.add(pool['id'])) return;
    try {
      await _reminders.invokeMethod<void>('show', {
        'title': 'Luna Control',
        'body': "${pool['name']} 的今日额度已用完。打开应用可申请时间或手动解除。",
      });
    } on PlatformException {
      // The OS can suppress notifications. The quota remains visible in Luna.
    } on MissingPluginException {
      // A runner without the tray bridge still records local usage.
    }
  }

  void _clear() {
    _previous = null;
    _previousAt = null;
    lastSample = null;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _clear();
  }
}
