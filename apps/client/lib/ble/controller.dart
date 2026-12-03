import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api.dart';
import 'device.dart';
import 'native.dart' if (dart.library.js_interop) 'browser.dart';

class DeviceController extends ChangeNotifier {
  DeviceController(this.api);

  final LunaApi api;
  final _demo = DemoBluetoothAdapter();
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
  Json history = {};

  BluetoothDeviceAdapter get _adapter =>
      simulated ? _demo : (_physical ??= createBluetoothAdapter());

  void _notify() {
    if (!disposed) notifyListeners();
  }

  Future<void> reload() async {
    try {
      history = await api.request('/devices') as Json;
      _notify();
    } catch (failure) {
      error = '$failure';
      _notify();
    }
  }

  Future<void> discover({required bool simulate}) => _run(() async {
    if (active != null) await _disconnect();
    if (disposed) return;
    simulated = simulate;
    nearby = [];
    nearby = await _adapter.discover();
  });

  Future<void> connect(NearbyDevice selected) => _run(() async {
    if (active != null) await _disconnect();
    if (disposed) return;
    final adapter = _adapter;
    await adapter.connect(selected.id);
    if (disposed) {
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
    try {
      battery = await adapter.readBattery(selected.id);
    } catch (_) {
      battery = null;
    }
    if (active == selected) await _log(selected, adapter, 'connected');
  });

  Future<void> readBattery() => _run(() async {
    final device = active;
    final adapter = _activeAdapter;
    if (device == null || adapter == null) return;
    battery = await adapter.readBattery(device.id);
    if (active == device) await _log(device, adapter, 'battery_read');
  });

  Future<void> disconnect() => _run(_disconnect);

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
    _notify();
    try {
      await _log(device, adapter, 'disconnected');
    } catch (failure) {
      error = '$failure';
    } finally {
      battery = null;
      _notify();
    }
  }

  Future<void> _log(
    NearbyDevice device,
    BluetoothDeviceAdapter adapter,
    String action,
  ) async {
    if (disposed) return;
    await api.request(
      '/devices/actions',
      method: 'POST',
      data: {
        'client_key': device.id,
        'name': device.name,
        'mode': adapter.mode,
        'battery': battery,
        'action': action,
      },
    );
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
    unawaited(_connectionEvents?.cancel());
    unawaited(_demo.dispose());
    unawaited(_physical?.dispose());
    super.dispose();
  }
}
