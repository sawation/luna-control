import 'dart:async';

import 'package:flutter/foundation.dart';

import 'history.dart';
import 'device.dart';
import 'native.dart' if (dart.library.js_interop) 'browser.dart';

class DeviceController extends ChangeNotifier {
  DeviceController(
    this.store, {
    BluetoothDeviceAdapter? demo,
    this.retryDelay = const Duration(seconds: 3),
  }) : _demo = demo ?? DemoBluetoothAdapter();

  final DeviceHistory store;
  final BluetoothDeviceAdapter _demo;
  final Duration retryDelay;
  bool autoReconnect = false;
  Timer? _retry;
  int _selection = 0;
  int _attempts = 0;
  BluetoothDeviceAdapter? _physical;
  BluetoothDeviceAdapter? _activeAdapter;
  StreamSubscription<String>? _connectionEvents;
  NearbyDevice? active;
  List<NearbyDevice> nearby = [];
  int? battery;
  bool busy = false;
  bool disposed = false;
  bool simulated = false;
  String? error;
  Map<String, Object?> history = {};

  BluetoothDeviceAdapter get _adapter =>
      simulated ? _demo : (_physical ??= createBluetoothAdapter());

  void _notify() {
    if (!disposed) notifyListeners();
  }

  Future<void> reload() async {
    try {
      history = await store.snapshot();
      _notify();
    } catch (failure) {
      error = '$failure';
      _notify();
    }
  }

  void setAutoReconnect(bool value) {
    autoReconnect = value;
    if (!value) _cancelRetry();
    _notify();
  }

  void _cancelRetry() {
    _retry?.cancel();
    _retry = null;
    _selection++;
    _attempts = 0;
  }

  Future<void> discover({required bool simulate}) => _run(() async {
    _cancelRetry();
    if (active != null) await _disconnect();
    if (disposed) return;
    simulated = simulate;
    nearby = [];
    nearby = await _adapter.discover();
  });

  Future<void> connect(NearbyDevice selected) => _run(() async {
    _cancelRetry();
    if (!nearby.any((d) => d.id == selected.id)) {
      throw StateError('请先扫描并选择设备');
    }
    if (active != null) await _disconnect();
    if (!disposed) await _connect(selected, _adapter);
  });

  Future<void> _connect(
    NearbyDevice selected,
    BluetoothDeviceAdapter adapter,
  ) async {
    final generation = _selection;
    await adapter.connect(selected.id);
    if (disposed || generation != _selection) {
      await adapter.disconnect(selected.id);
      return;
    }
    active = selected;
    _activeAdapter = adapter;
    battery = null;
    await _connectionEvents?.cancel();
    _connectionEvents = adapter.disconnected.listen((id) {
      if (active?.id == id) unawaited(_lostConnection());
    });
    _notify();
    int? reading;
    try {
      reading = await adapter.readBattery(selected.id);
    } catch (_) {
      reading = null;
    }
    if (active != selected) return;
    battery = reading;
    _attempts = 0;
    await _log(selected, adapter, 'connected');
  }

  Future<void> readBattery() => _run(() async {
    final device = active;
    final adapter = _activeAdapter;
    if (device == null || adapter == null) return;
    final reading = await adapter.readBattery(device.id);
    if (active == device) {
      battery = reading;
      await _log(device, adapter, 'battery_read');
    }
  });

  Future<void> disconnect() {
    _cancelRetry();
    return _run(_disconnect);
  }

  Future<void> _disconnect() async {
    final device = active;
    final adapter = _activeAdapter;
    if (device == null || adapter == null) return;
    await _connectionEvents?.cancel();
    try {
      await adapter.disconnect(device.id);
    } catch (_) {
      _connectionEvents = adapter.disconnected.listen((id) {
        if (active?.id == id) unawaited(_lostConnection());
      });
      rethrow;
    }
    active = null;
    _activeAdapter = null;
    _notify();
    await _log(device, adapter, 'disconnected');
    battery = null;
  }

  Future<void> _lostConnection() async {
    final device = active;
    final adapter = _activeAdapter;
    if (device == null || adapter == null) return;
    active = null;
    _activeAdapter = null;
    battery = null;
    final generation = _selection;
    _notify();
    try {
      await _log(device, adapter, 'connection_lost');
    } catch (failure) {
      error = '$failure';
    }
    _notify();
    _scheduleRetry(device, adapter, generation);
  }

  void _scheduleRetry(
    NearbyDevice device,
    BluetoothDeviceAdapter adapter,
    int generation,
  ) {
    if (disposed ||
        !autoReconnect ||
        generation != _selection ||
        _attempts >= 3 ||
        active != null) {
      return;
    }
    _retry = Timer(retryDelay, () async {
      if (disposed || !autoReconnect || generation != _selection) return;
      if (!busy) {
        _attempts++;
        await _run(() => _connect(device, adapter));
      }
      if (active == null) _scheduleRetry(device, adapter, generation);
    });
  }

  Future<void> _log(
    NearbyDevice device,
    BluetoothDeviceAdapter adapter,
    String action,
  ) async {
    if (disposed) return;
    await store.record(device, adapter.mode, action, battery);
    await reload();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy || disposed) return;
    busy = true;
    error = null;
    _notify();
    try {
      await action();
    } catch (failure) {
      final text = '$failure';
      error = text.startsWith('Bad state: ') ? text.substring(11) : text;
    } finally {
      busy = false;
      _notify();
    }
  }

  @override
  void dispose() {
    disposed = true;
    _cancelRetry();
    unawaited(_connectionEvents?.cancel());
    unawaited(_demo.dispose());
    unawaited(_physical?.dispose());
    super.dispose();
  }
}
