import 'package:sqflite_common/sqlite_api.dart';

import 'device.dart';

abstract interface class DeviceHistory {
  Future<Map<String, Object?>> snapshot();
  Future<void> record(NearbyDevice device, String mode, String action, int? battery);
}

/// Device metadata and connection events stay on this installation.
class DeviceHistoryStore implements DeviceHistory {
  DeviceHistoryStore(this.db);
  final Database db;
  late final Future<void> _ready = ensureSchema(db);

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ble_devices (
        mode TEXT NOT NULL, client_key TEXT NOT NULL, name TEXT NOT NULL,
        battery INTEGER CHECK (battery BETWEEN 0 AND 100),
        last_connected_at TEXT NOT NULL, PRIMARY KEY(mode, client_key)
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ble_events (
        id INTEGER PRIMARY KEY, mode TEXT NOT NULL, client_key TEXT NOT NULL,
        action TEXT NOT NULL, detail TEXT NOT NULL, created_at TEXT NOT NULL
      )''');
  }

  @override
  Future<Map<String, Object?>> snapshot() async {
    await _ready;
    return db.transaction((txn) async => {
      'items': await txn.query('ble_devices', orderBy: 'last_connected_at DESC'),
      'logs': await txn.query('ble_events', orderBy: 'id DESC', limit: 100),
    });
  }

  @override
  Future<void> record(
    NearbyDevice device,
    String mode,
    String action,
    int? battery,
  ) async {
    await _ready;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      if (action == 'connected') {
        await txn.insert('ble_devices', {
          'mode': mode,
          'client_key': device.id,
          'name': device.name,
          'battery': battery,
          'last_connected_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } else if (action == 'battery_read') {
        await txn.update('ble_devices', {'battery': battery},
            where: 'mode = ? AND client_key = ?', whereArgs: [mode, device.id]);
      }
      await txn.insert('ble_events', {
        'mode': mode, 'client_key': device.id, 'action': action,
        'detail': device.name, 'created_at': now,
      });
    });
  }
}
