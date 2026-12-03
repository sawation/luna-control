import 'dart:async';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' as ble;
import 'package:flutter/foundation.dart';

import 'device.dart';

BluetoothDeviceAdapter createBluetoothAdapter() => NativeBluetoothAdapter();

class NativeBluetoothAdapter implements BluetoothDeviceAdapter {
  final _manager = ble.CentralManager();
  final _peripherals = <String, ble.Peripheral>{};
  final _active = <String>{};
  static final _batteryService = ble.UUID.fromString(
    '0000180f-0000-1000-8000-00805f9b34fb',
  );
  static final _batteryLevel = ble.UUID.fromString(
    '00002a19-0000-1000-8000-00805f9b34fb',
  );

  @override
  String get mode => 'ble';

  @override
  Stream<String> get disconnected => _manager.connectionStateChanged
      .where((event) => event.state == ble.ConnectionState.disconnected)
      .map((event) {
        final id = event.peripheral.uuid.toString();
        _active.remove(id);
        return id;
      });

  Future<ble.BluetoothLowEnergyState> _state() async {
    final state = _manager.state;
    if (state != ble.BluetoothLowEnergyState.unknown) return state;
    return _manager.stateChanged
        .firstWhere(
          (event) => event.state != ble.BluetoothLowEnergyState.unknown,
        )
        .timeout(const Duration(seconds: 4))
        .then((event) => event.state);
  }

  @override
  Future<List<NearbyDevice>> discover() async {
    var state = await _state();
    if (state == ble.BluetoothLowEnergyState.unauthorized &&
        defaultTargetPlatform == TargetPlatform.android) {
      final allowed = await _manager.authorize();
      if (!allowed) throw StateError('请在系统设置中允许附近设备访问');
      state = await _state();
    }
    if (state != ble.BluetoothLowEnergyState.poweredOn) {
      throw StateError('蓝牙不可用，请打开系统蓝牙并检查权限');
    }
    final found = <String, NearbyDevice>{};
    final subscription = _manager.discovered.listen((event) {
      final id = event.peripheral.uuid.toString();
      final name = event.advertisement.name ?? '蓝牙设备';
      _peripherals[id] = event.peripheral;
      found[id] = NearbyDevice(
        id,
        name.isEmpty ? '蓝牙设备' : name,
        rssi: event.rssi,
      );
    });
    try {
      await _manager.startDiscovery();
      await Future<void>.delayed(const Duration(seconds: 4));
    } finally {
      try {
        await _manager.stopDiscovery();
      } finally {
        await subscription.cancel();
      }
    }
    return found.values.toList()..sort((a, b) => b.rssi!.compareTo(a.rssi!));
  }

  @override
  Future<void> connect(String deviceId) async {
    final peripheral = _peripherals[deviceId];
    if (peripheral == null) throw StateError('请重新扫描设备');
    final pending = _manager.connect(peripheral);
    try {
      await pending.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      unawaited(
        pending
            .then((_) => _manager.disconnect(peripheral))
            .catchError((Object _) {}),
      );
      rethrow;
    }
    _active.add(deviceId);
  }

  @override
  Future<int?> readBattery(String deviceId) async {
    final peripheral = _peripherals[deviceId];
    if (peripheral == null || !_active.contains(deviceId)) return null;
    final services = await _manager
        .discoverGATT(peripheral)
        .timeout(const Duration(seconds: 5));
    for (final service in services.where(
      (entry) => entry.uuid == _batteryService,
    )) {
      for (final characteristic in service.characteristics.where(
        (entry) => entry.uuid == _batteryLevel,
      )) {
        final bytes = await _manager
            .readCharacteristic(peripheral, characteristic)
            .timeout(const Duration(seconds: 5));
        return bytes.isEmpty || bytes.first > 100 ? null : bytes.first;
      }
    }
    return null;
  }

  @override
  Future<void> disconnect(String deviceId) async {
    final target = _peripherals[deviceId];
    if (target == null || !_active.contains(deviceId)) return;
    await _manager.disconnect(target).timeout(const Duration(seconds: 10));
    _active.remove(deviceId);
  }

  @override
  Future<void> dispose() async {
    for (final id in _active.toList()) {
      try {
        await disconnect(id);
      } catch (_) {}
    }
  }
}
