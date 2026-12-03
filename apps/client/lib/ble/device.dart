import 'dart:async';

class NearbyDevice {
  final String id;
  final String name;
  final int? rssi;

  const NearbyDevice(this.id, this.name, {this.rssi});
}

abstract interface class BluetoothDeviceAdapter {
  String get mode;
  Stream<String> get disconnected;
  Future<List<NearbyDevice>> discover();
  Future<void> connect(String deviceId);
  Future<int?> readBattery(String deviceId);
  Future<void> disconnect(String deviceId);
  Future<void> dispose();
}

class DemoBluetoothAdapter implements BluetoothDeviceAdapter {
  static const device = NearbyDevice('demo-lockbox', '模拟锁盒');
  String? _active;

  @override
  String get mode => 'simulated';

  @override
  Stream<String> get disconnected => const Stream.empty();

  @override
  Future<List<NearbyDevice>> discover() async => const [device];

  @override
  Future<void> connect(String deviceId) async {
    if (deviceId != device.id) throw StateError('模拟设备不存在');
    _active = deviceId;
  }

  @override
  Future<int?> readBattery(String deviceId) async =>
      _active == deviceId ? 78 : null;

  @override
  Future<void> disconnect(String deviceId) async {
    if (_active == deviceId) _active = null;
  }

  @override
  Future<void> dispose() async {
    _active = null;
  }
}
