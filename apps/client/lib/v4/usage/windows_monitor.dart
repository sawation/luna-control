import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'store.dart';

typedef WindowsLimitNotice = ({
  String app,
  String pool,
  String title,
  String day,
});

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
  final _alertedPools = <String>{};
  final _notice = ValueNotifier<WindowsLimitNotice?>(null);
  ValueListenable<WindowsLimitNotice?> get notice => _notice;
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
      if (_disposed) return;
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
      if (_disposed) return;
      _previous = app;
      _previousAt = now;
      lastSample = now;
      final limitsOn = await store.limitEnabled();
      if (_disposed) return;
      if (limitsOn) {
        await _alert(app, DateTime.fromMillisecondsSinceEpoch(now));
      } else {
        _notice.value = null;
      }
    } catch (_) {
      if (!_disposed) _clear();
    } finally {
      _busy = false;
    }
  }

  Future<void> _alert(String? app, DateTime now) async {
    final day = await store.today(now);
    if (_disposed) return;
    if (day != _alertDay) {
      _alertDay = day;
      _alertedPools.clear();
      _notice.value = null;
    }
    final shown = _notice.value;
    if (shown != null) {
      final current = await store.exhaustedPool(shown.app, now);
      if (_disposed) return;
      if (_notice.value == shown && current?['id'] != shown.pool) {
        _notice.value = null;
      }
    }
    if (app == null) return;
    final pool = await store.exhaustedPool(app, now);
    if (_disposed || pool == null) return;
    final poolId = pool['id'] as String;
    final title = pool['name'] as String;
    if (!_alertedPools.add(poolId)) return;
    _notice.value = (app: app, pool: poolId, title: title, day: day);
    try {
      await _reminders.invokeMethod<void>('show', {
        'title': 'Luna Control',
        'body': '$title 的今日额度已用完。打开应用可申请时间或手动解除。',
        'kind': 'quota',
      });
    } on PlatformException {
      // The OS can suppress notifications. The quota remains visible in Luna.
    } on MissingPluginException {
      // A runner without the tray bridge still records local usage.
    }
  }

  void dismiss(WindowsLimitNotice shown) {
    if (!_disposed && _notice.value == shown) _notice.value = null;
  }

  Future<bool> release(WindowsLimitNotice shown) async {
    if (_disposed || _notice.value != shown) return false;
    final released = await store.overrideToday(
      shown.pool,
      _clock(),
      expectedDay: shown.day,
      expectedApp: shown.app,
    );
    dismiss(shown);
    return released;
  }

  void _clear() {
    _previous = null;
    _previousAt = null;
    lastSample = null;
    _notice.value = null;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _clear();
    _notice.dispose();
  }
}
