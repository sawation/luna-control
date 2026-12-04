import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../bedtime/scheduler.dart';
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
      bedtime = BedtimeScheduler(db),
      _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  final UsageStore store;
  final BedtimeScheduler bedtime;
  static const _channel = MethodChannel('luna/usage');
  late final Future<void> _ready = initialize();
  final _bedtimeNotice = ValueNotifier<BedtimeWindow?>(null);
  ValueListenable<BedtimeWindow?> get bedtimeNotice => _bedtimeNotice;
  String? _bedtimeApp;
  ({String app, BedtimeWindow period})? _prompt;
  String? _lastBedtimeKey;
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
  static const _bedtimePrompt = MethodChannel('luna/windows_bedtime');

  Future<void> initialize() async {
    await store.initialize();
    await bedtime.initialize();
  }

  void start() {
    _bedtimePrompt.setMethodCallHandler(_handlePrompt);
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
      final bedtimeOn = (await bedtime.config()).enabled;
      if (_disposed) return;
      final trackingOn = settings['enabled'] == 1;
      if (!trackingOn && !bedtimeOn) {
        _clear();
        await _hidePrompt();
        return;
      }
      final app = await _channel.invokeMethod<String>('sample');
      final now = _clock().millisecondsSinceEpoch;
      final at = _previousAt;
      if (_disposed) return;
      if (trackingOn &&
          app != null &&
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
      lastSample = trackingOn ? now : null;
      final limitsOn = await store.limitEnabled();
      if (_disposed) return;
      final stamp = DateTime.fromMillisecondsSinceEpoch(now);
      if (trackingOn && limitsOn) {
        await _alert(app, stamp);
      } else {
        _notice.value = null;
      }
      if (_disposed) return;
      if (bedtimeOn) {
        await _alertBedtime(app, stamp);
      } else {
        _bedtimeNotice.value = null;
        _bedtimeApp = null;
        await _hidePrompt();
      }
    } catch (_) {
      if (!_disposed) {
        _clear();
        await _hidePrompt();
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _alertBedtime(String? app, DateTime at) async {
    final watched = app ?? _bedtimeApp;
    final period = watched == null
        ? null
        : await bedtime.restrictsWindow(
            watched,
            at,
            eligible: true,
            requireManaged: true,
          );
    if (_disposed) return;
    _bedtimeApp = period == null ? null : watched;
    _bedtimeNotice.value = period;
    if (period != null && app != null) {
      _prompt = (app: app, period: period);
      await _sendPrompt('show', {
        'app': app,
        'session': period.key,
        'ends': period.ends.millisecondsSinceEpoch,
      });
    } else {
      await _hidePrompt();
    }
    if (_disposed) return;
    if (period == null || _lastBedtimeKey == period.key) return;
    _lastBedtimeKey = period.key;
    try {
      await _reminders.invokeMethod<void>('show', {
        'title': 'Luna Control',
        'body': '已进入作息时段。打开 Luna 查看恢复时间与解除选项。',
        'kind': 'bedtime',
      });
    } on PlatformException {
      // Luna keeps its own prompt if the OS suppresses the toast.
    } on MissingPluginException {
      // The foreground channel is also used by local test environments.
    }
  }

  Future<void> _sendPrompt(String method, [Map<String, Object>? args]) async {
    try {
      await _bedtimePrompt.invokeMethod<void>(method, args);
    } on PlatformException {
      // Native presentation fails open. The Luna banner remains available.
    } on MissingPluginException {
      // Older runners still provide the Luna banner and tray notice.
    }
  }

  Future<void> _hidePrompt() async {
    if (_prompt == null) return;
    _prompt = null;
    await _sendPrompt('hide');
  }

  Future<Object?> _handlePrompt(MethodCall call) async {
    final args = call.arguments;
    final saved = _prompt;
    if (_disposed ||
        call.method != 'safetyExit' ||
        args is! Map ||
        saved == null ||
        args['app'] != saved.app ||
        args['session'] != saved.period.key ||
        args['ends'] != saved.period.ends.millisecondsSinceEpoch) {
      return false;
    }
    return safetyExitBedtime(saved.period);
  }

  Future<bool> safetyExitBedtime(BedtimeWindow expected) async {
    final app = _bedtimeApp;
    if (_disposed || _bedtimeNotice.value != expected || app == null) {
      return false;
    }
    final released = await bedtime.safetyExit(
      _clock(),
      expected: expected,
      managedApp: app,
    );
    if (!_disposed && released) {
      _bedtimeNotice.value = null;
      _bedtimeApp = null;
      await _hidePrompt();
    }
    return released;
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
    _bedtimeNotice.value = null;
    _bedtimeApp = null;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _bedtimePrompt.setMethodCallHandler(null);
    unawaited(_hidePrompt());
    _clear();
    _notice.dispose();
    _bedtimeNotice.dispose();
  }
}
