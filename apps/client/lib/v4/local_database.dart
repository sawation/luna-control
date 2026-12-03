import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart' as mobile;
import 'package:sqflite_common/sqlite_api.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as desktop;
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

Future<Database> openLocalDatabase({
  DatabaseFactory? factory,
  String? path,
}) async {
  final selected = factory ?? _platformFactory();
  final String location;
  if (path != null) {
    location = path;
  } else if (kIsWeb) {
    location = 'luna_v4.sqlite';
  } else {
    location = '${await selected.getDatabasesPath()}/luna_v4.sqlite';
  }
  return selected.openDatabase(
    location,
    options: OpenDatabaseOptions(
      version: 1,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE local_preferences (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
        await db.execute('''
          CREATE TABLE legacy_archives (
            digest TEXT PRIMARY KEY,
            imported_at TEXT NOT NULL,
            body TEXT NOT NULL
          )
        ''');
      },
    ),
  );
}

DatabaseFactory _platformFactory() {
  if (kIsWeb) return databaseFactoryFfiWeb;
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
    case TargetPlatform.linux:
      desktop.sqfliteFfiInit();
      return desktop.databaseFactoryFfi;
    default:
      return mobile.databaseFactory;
  }
}

/// Stores the user's explicitly exported V1 data in an offline read-only archive.
/// Live V4 tables are not modified. The original installation can still open
/// its separate database. Only fields emitted by the V1 export are allowed.
class LegacyArchive {
  const LegacyArchive(this.db);
  final Database db;

  static const fields = <String, Set<String>>{
    'ai_personas': {'id', 'data'},
    'user_settings': {'id', 'data'},
    'tasks': {
      'id',
      'title',
      'description',
      'criteria',
      'category',
      'difficulty',
      'status',
      'points',
      'deadline',
      'created_at',
    },
    'task_submissions': {
      'id',
      'task_id',
      'attachment_id',
      'body',
      'created_at',
    },
    'task_reviews': {'id', 'submission_id', 'approved', 'note', 'created_at'},
    'points_ledger': {'id', 'delta', 'reason', 'created_at'},
    'timer_sessions': {'id', 'minutes', 'started_at', 'ends_at', 'stopped_at'},
    'devices': {'id', 'name', 'mode', 'battery', 'last_connected_at'},
    'device_logs': {'id', 'device_id', 'action', 'detail', 'created_at'},
    'messages': {'id', 'sender', 'kind', 'body', 'retracted', 'created_at'},
    'images': {'id', 'message_id'},
  };
  static const profileFields = {
    'name',
    'description',
    'prompt',
    'tone',
    'review_standard',
    'memory',
    'strictness',
    'gentleness',
    'initiative',
    'display_name',
    'theme',
    'notifications_enabled',
  };

  Future<bool> importJson(String raw) async {
    if (raw.length > 16 * 1024 * 1024) {
      throw const FormatException('第一阶段导出文件超过 16 MB。');
    }
    final parsed = jsonDecode(raw);
    if (parsed is! Map<String, dynamic> ||
        parsed['messages'] is! List ||
        parsed['ai_personas'] is! List ||
        parsed['tasks'] is! List) {
      throw const FormatException('请选择第一阶段的账号数据导出文件。');
    }
    final archive = <String, Object>{};
    for (final column in fields.entries) {
      final source = parsed[column.key];
      if (source == null) continue;
      if (source is! List ||
          source.any((row) => row is! Map<String, dynamic>)) {
        throw const FormatException('导出文件的记录格式有误。');
      }
      archive[column.key] = [
        for (final row in source.cast<Map<String, dynamic>>())
          {
            for (final key in column.value)
              if (row.containsKey(key))
                key: key == 'data' ? _profile(row[key]) : _scalar(row[key]),
          },
      ];
    }
    final body = jsonEncode(archive);
    return db.transaction((tx) async {
      final digest = sha256.convert(utf8.encode(body)).toString();
      final duplicate = await tx.query(
        'legacy_archives',
        columns: ['digest'],
        where: 'digest = ?',
        whereArgs: [digest],
        limit: 1,
      );
      if (duplicate.isNotEmpty) return false;
      final now = DateTime.now().toUtc().toIso8601String();
      await tx.insert('legacy_archives', {
        'digest': digest,
        'imported_at': now,
        'body': body,
      });
      return true;
    });
  }

  Map<String, Object?> _profile(Object? value) {
    if (value is! Map<String, dynamic>) return {};
    return {
      for (final key in profileFields)
        if (value.containsKey(key)) key: _scalar(value[key]),
    };
  }

  Object? _scalar(Object? value) =>
      value is String || value is num || value is bool ? value : null;

  Future<List<Map<String, Object?>>> list() => db.query(
    'legacy_archives',
    columns: ['digest', 'imported_at'],
    orderBy: 'imported_at DESC',
  );

  Future<String> read(String id) async {
    final rows = await db.query(
      'legacy_archives',
      columns: ['body'],
      where: 'digest = ?',
      whereArgs: [id],
    );
    return rows.single['body'] as String;
  }
}
