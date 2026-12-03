import 'dart:convert';

import 'package:sqflite/sqflite.dart' as mobile;
import 'package:sqflite_common/sqlite_api.dart' as sql;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';
import 'package:flutter/foundation.dart';

import 'api.dart';

class LocalCache {
  Future<sql.Database>? _database;

  Future<sql.Database> _open() async {
    final sql.DatabaseFactory factory;
    if (kIsWeb) {
      factory = databaseFactoryFfiWeb;
    } else if (defaultTargetPlatform == TargetPlatform.windows) {
      sqfliteFfiInit();
      factory = databaseFactoryFfi;
    } else {
      factory = mobile.databaseFactory;
    }
    final path = kIsWeb
        ? 'luna.sqlite'
        : '${await factory.getDatabasesPath()}/luna.sqlite';
    return factory.openDatabase(
      path,
      options: sql.OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) => db.execute(
          'CREATE TABLE snapshots(account TEXT PRIMARY KEY, body TEXT NOT NULL)',
        ),
      ),
    );
  }

  Future<sql.Database> get _db => _database ??= _open();

  Future<Json?> dashboard(String account) async {
    final rows = await (await _db).query(
      'snapshots',
      where: 'account = ?',
      whereArgs: [account],
    );
    if (rows.isEmpty) return null;
    return jsonDecode(rows.single['body'] as String) as Json;
  }

  Future<void> save(String account, Json data) async {
    final summary = {
      for (final name in [
        'display_name',
        'points',
        'streak',
        'completed_today',
        'timer',
      ])
        name: data[name],
    };
    await (await _db).insert('snapshots', {
      'account': account,
      'body': jsonEncode(summary),
    }, conflictAlgorithm: sql.ConflictAlgorithm.replace);
  }

  Future<void> clear(String account) async {
    await (await _db).delete(
      'snapshots',
      where: 'account = ?',
      whereArgs: [account],
    );
  }
}
