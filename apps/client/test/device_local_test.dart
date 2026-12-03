import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/ble/controller.dart';
import 'package:luna_control/ble/device.dart';
import 'package:luna_control/ble/history.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class InterruptibleAdapter extends DemoBluetoothAdapter {
  final events = StreamController<String>.broadcast(sync: true);
  int connections = 0;
  bool outOfRange = false;
  @override
  Stream<String> get disconnected => events.stream;
  @override
  Future<void> connect(String deviceId) async {
    connections++;
    if (outOfRange) throw StateError('设备不在范围内');
    await super.connect(deviceId);
  }

  Future<void> signalLoss() async {
    await super.disconnect(DemoBluetoothAdapter.device.id);
    events.add(DemoBluetoothAdapter.device.id);
  }

  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

void main() {
  sqfliteFfiInit();
  late Database db;
  late InterruptibleAdapter adapter;
  late DeviceController controller;
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    adapter = InterruptibleAdapter();
    controller = DeviceController(
      DeviceHistoryStore(db),
      demo: adapter,
      retryDelay: const Duration(milliseconds: 10),
    );
    await controller.discover(simulate: true);
    await controller.connect(controller.nearby.single);
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  test(
    'device workflow persists only local records and clears radio state',
    () async {
      await controller.readBattery();
      await controller.disconnect();
      expect(controller.active, isNull);
      expect(controller.battery, isNull);
      final history = await DeviceHistoryStore(db).snapshot();
      expect((history['items'] as List).single['mode'], 'simulated');
      expect((history['logs'] as List).map((row) => row['action']), [
        'disconnected',
        'battery_read',
        'connected',
      ]);
    },
  );

  test(
    'lost connection reconnects only with current session consent',
    () async {
      controller.setAutoReconnect(true);
      final reconnected = Completer<void>();
      controller.addListener(() {
        if (adapter.connections == 2 &&
            controller.active != null &&
            !controller.busy &&
            !reconnected.isCompleted) {
          reconnected.complete();
        }
      });
      await adapter.signalLoss();
      await reconnected.future.timeout(const Duration(seconds: 2));
      expect(controller.active?.id, DemoBluetoothAdapter.device.id);
      await controller.disconnect();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(adapter.connections, 2);
    },
  );

  test(
    'loss stops after three failed attempts and never claims connected',
    () async {
      adapter.outOfRange = true;
      controller.setAutoReconnect(true);
      final exhausted = Completer<void>();
      controller.addListener(() {
        if (adapter.connections == 4 &&
            !controller.busy &&
            !exhausted.isCompleted) {
          exhausted.complete();
        }
      });
      await adapter.signalLoss();
      await exhausted.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(adapter.connections, 4);
      expect(controller.active, isNull);
      expect(controller.error, contains('范围'));
    },
  );

  test('default never retries a lost or previously known device', () async {
    final logged = Completer<void>();
    controller.addListener(() {
      final logs = controller.history['logs'] as List?;
      if (logs != null &&
          logs.isNotEmpty &&
          logs.first['action'] == 'connection_lost' &&
          !logged.isCompleted) {
        logged.complete();
      }
    });
    await adapter.signalLoss();
    await logged.future.timeout(const Duration(seconds: 2));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(adapter.connections, 1);
    expect(controller.active, isNull);
  });
}
