import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'device.dart';

@JS('navigator.bluetooth')
external _Bluetooth? get _bluetooth;

extension type _Bluetooth(JSObject _) implements JSObject {
  external JSPromise<_Device> requestDevice(JSObject options);
}

extension type _Device(JSObject _) implements web.EventTarget {
  external String get id;
  external String? get name;
  external _Gatt? get gatt;
}

extension type _Gatt(JSObject _) implements JSObject {
  external bool get connected;
  external JSPromise<_Gatt> connect();
  external void disconnect();
  external JSPromise<_Service> getPrimaryService(String uuid);
}

extension type _Service(JSObject _) implements JSObject {
  external JSPromise<_Characteristic> getCharacteristic(String uuid);
}

extension type _Characteristic(JSObject _) implements JSObject {
  external JSPromise<_Value> readValue();
}

extension type _Value(JSObject _) implements JSObject {
  external int get byteLength;
  external int getUint8(int index);
}

BluetoothDeviceAdapter createBluetoothAdapter() => BrowserBluetoothAdapter();

class BrowserBluetoothAdapter implements BluetoothDeviceAdapter {
  final _devices = <String, _Device>{};
  final _subscriptions = <String, JSFunction>{};
  final _disconnects = StreamController<String>.broadcast();

  @override
  String get mode => 'ble';

  @override
  Stream<String> get disconnected => _disconnects.stream;

  @override
  Future<List<NearbyDevice>> discover() async {
    final bluetooth = _bluetooth;
    if (bluetooth == null || !web.window.isSecureContext) {
      throw StateError(
        '请在支持 Web Bluetooth 的 Chrome 或 Edge 中通过 HTTPS 或 localhost 打开',
      );
    }
    try {
      final request =
          {
                'acceptAllDevices': true,
                'optionalServices': ['battery_service'],
              }.jsify()
              as JSObject;
      final device = await bluetooth.requestDevice(request).toDart;
      final id = device.id;
      _devices[id] = device;
      _subscriptions.putIfAbsent(id, () {
        final listener = ((web.Event _) => _disconnects.add(id)).toJS;
        device.addEventListener('gattserverdisconnected', listener);
        return listener;
      });
      return [NearbyDevice(id, device.name ?? '蓝牙设备')];
    } catch (_) {
      throw StateError('未选择设备，或浏览器拒绝蓝牙访问');
    }
  }

  @override
  Future<void> connect(String deviceId) async {
    final gatt = _devices[deviceId]?.gatt;
    if (gatt == null) throw StateError('所选设备不支持 GATT 连接');
    final pending = gatt.connect().toDart;
    try {
      await pending.timeout(const Duration(seconds: 15));
    } on TimeoutException {
      unawaited(
        pending
            .then<void>((link) => link.disconnect())
            .catchError((Object _) {}),
      );
      rethrow;
    }
  }

  @override
  Future<int?> readBattery(String deviceId) async {
    final gatt = _devices[deviceId]?.gatt;
    if (gatt == null || !gatt.connected) return null;
    try {
      final service = await gatt
          .getPrimaryService('battery_service')
          .toDart
          .timeout(const Duration(seconds: 4));
      final characteristic = await service
          .getCharacteristic('battery_level')
          .toDart
          .timeout(const Duration(seconds: 3));
      final value = await characteristic.readValue().toDart.timeout(
        const Duration(seconds: 3),
      );
      if (value.byteLength == 0) return null;
      final battery = value.getUint8(0);
      return battery > 100 ? null : battery;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> disconnect(String deviceId) async {
    _devices[deviceId]?.gatt?.disconnect();
  }

  @override
  Future<void> dispose() async {
    for (final entry in _devices.entries) {
      entry.value.removeEventListener(
        'gattserverdisconnected',
        _subscriptions[entry.key],
      );
      entry.value.gatt?.disconnect();
    }
    await _disconnects.close();
  }
}
