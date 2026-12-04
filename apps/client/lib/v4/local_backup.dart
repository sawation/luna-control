import 'dart:convert';
import 'dart:typed_data';

import 'package:sqflite_common/sqlite_api.dart';

import '../ble/history.dart';
import 'chat/store.dart';
import 'legacy_importer.dart';
import 'rp/engine.dart';
import 'tasks/schema.dart';
import 'tasks/store.dart' show StudyStore;
import 'usage/store.dart';
import 'vault/vault_crypto.dart';

/// Portable, encrypted backup for the ordinary local database. Table names are
/// versioned in application code; SQL and credentials never travel in the file.
class LocalBackup {
  const LocalBackup(this.db);
  final Database db;

  static const _header = 'LUNA-DATA-1\n';
  static const limit = 16 * 1024 * 1024;

  // Order matters for foreign keys on restore.
  static const tables = [
    'legacy_archives',
    'legacy_migrations',
    'v4_chat_settings',
    'v4_chat_personas',
    'v4_chat_art',
    'v4_chat_threads',
    'v4_chat_messages',
    'rp_settings',
    'rp_feedback',
    'rp_examples',
    'rp_model_style',
    'v4_chat_images',
    'v4_chat_memories',
    'v4_chat_reminder_runs',
    'task_template',
    'task_day',
    'local_task',
    'task_proof',
    'task_reward',
    'legacy_task_review',
    'legacy_point_entry',
    'task_badge',
    'task_plan',
    'task_plan_suggestion',
    'study_item',
    'study_audio',
    'study_attempt',
    'study_exam',
    'study_exam_item',
    'usage_settings',
    'usage_pool',
    'usage_app',
    'usage_daily',
    'usage_adjustment',
    'usage_override',
    'usage_request',
    'ble_devices',
    'ble_events',
  ];
  static const _optionalTables = {
    'legacy_migrations',
    'legacy_task_review',
    'legacy_point_entry',
    'rp_settings',
    'rp_feedback',
    'rp_examples',
    'rp_model_style',
    'study_audio',
    'study_exam',
    'study_exam_item',
  };
  static const _blobs = {
    'v4_chat_art': 'image',
    'v4_chat_images': 'image',
    'task_proof': 'photo',
    'study_audio': 'wav',
  };

  Future<void> _prepare() async {
    await ChatStore(db).initialize();
    await RoleplayStore(db).initialize();
    await UsageStore(db).initialize();
    await db.transaction((tx) async {
      for (final statement in taskSchema) {
        await tx.execute(statement);
      }
      await DeviceHistoryStore.ensureSchema(tx);
      await LegacyImporter.prepare(tx);
    });
  }

  Future<Uint8List> export(String password) async {
    await _prepare();
    final json = await db.transaction((tx) async {
      final snapshot = <String, Object>{};
      var length = 1024;
      for (final table in tables) {
        final blob = _blobs[table];
        if (blob != null) {
          final size =
              (await tx.rawQuery(
                    'SELECT COALESCE(SUM(length($blob)),0) AS total FROM $table',
                  )).single['total']
                  as int;
          if (size > limit - length) {
            throw const FormatException('普通备份超过 16 MiB 上限。');
          }
        }
        final encoded = jsonEncode([
          for (final row in await tx.query(table))
            if (_isPortable(table, row))
              _sanitize(table, row).map(
                (key, value) => MapEntry(
                  key,
                  value is Uint8List ? base64Encode(value) : value,
                ),
              ),
        ]);
        length += utf8.encode(encoded).length;
        if (length > limit - 256) {
          throw const FormatException('普通备份超过 16 MiB 上限。');
        }
        snapshot[table] = jsonDecode(encoded);
      }
      return utf8.encode(jsonEncode({'version': 1, 'tables': snapshot}));
    });
    return sealBackup(json, password, header: _header);
  }

  static bool _isPortable(String table, Map<String, Object?> row) =>
      table != 'v4_chat_settings' ||
      const {'provider', 'persona', 'reminders'}.contains(row['key']);

  static Map<String, Object?> _sanitize(
    String table,
    Map<String, Object?> row,
  ) {
    if (table == 'usage_settings') {
      // A portable backup cannot authorize tracking on another installation.
      return {...row, 'enabled': 0, 'cursor': 0};
    }
    return row;
  }

  Future<void> restore(Uint8List bytes, String password) async {
    if (bytes.length > limit) {
      throw const FormatException('普通备份超过 16 MiB 上限。');
    }
    final document = jsonDecode(
      utf8.decode(await openBackup(bytes, password, header: _header)),
    );
    if (document is! Map<String, dynamic> ||
        document['version'] != 1 ||
        document['tables'] is! Map<String, dynamic>) {
      throw const FormatException('普通备份格式无效。');
    }
    final input = document['tables'] as Map<String, dynamic>;
    if (input.keys.any((table) => !tables.contains(table)) ||
        tables.any(
          (table) =>
              input[table] is! List &&
              !(_optionalTables.contains(table) && !input.containsKey(table)),
        )) {
      throw const FormatException('普通备份数据不完整。');
    }
    await _prepare();
    await db.transaction((tx) async {
      await _requireFresh(tx);
      for (final table in tables.reversed) {
        await tx.delete(table);
      }
      final audioQuestions = <int>{};
      for (final table in tables) {
        final allowed = (await tx.rawQuery('PRAGMA table_info($table)'))
            .map((column) => column['name'])
            .toSet();
        for (final entry in input[table] as List? ?? []) {
          if (entry is! Map<String, dynamic> ||
              entry.keys.any((name) => !allowed.contains(name))) {
            throw const FormatException('普通备份字段无效。');
          }
          final row = <String, Object?>{};
          for (final field in entry.entries) {
            final value = field.value;
            if (value == null || value is int || value is double) {
              row[field.key] = value;
            } else if (value is String) {
              row[field.key] = _blobs[table] == field.key
                  ? base64Decode(value)
                  : value;
            } else {
              throw const FormatException('普通备份字段格式无效。');
            }
          }
          if (_isPortable(table, row)) {
            if (table == 'study_audio') {
              final item = row['item'];
              if (row['wav'] is! Uint8List || item is! int) {
                throw const FormatException('备份中的听力音频无效。');
              }
              audioQuestions.add(item);
            }
            await tx.insert(table, _sanitize(table, row));
          }
        }
      }
      for (final item in audioQuestions) {
        await StudyStore.checkListeningQuestion(tx, item);
        await StudyStore.readListeningAudio(tx, item);
      }
      await tx.execute('INSERT OR IGNORE INTO rp_settings(id) VALUES(1)');
    });
  }

  Future<void> _requireFresh(Transaction tx) async {
    const seeds = {
      'v4_chat_threads':
          "id NOT IN (1,2) OR summary!='' OR "
          "(id=1 AND title!='任务与提醒') OR (id=2 AND title!='我的对话')",
      'task_template': "id NOT IN ('words','grammar','walk') OR enabled!=1",
      'task_day': 'rest!=0',
      'rp_settings':
          "enabled!=0 OR mode!='daily' OR style!='' OR barred!='' OR skill!=''",
      'local_task':
          "template IS NULL OR state!='pending' OR points!=0 OR "
          "images!=0 OR minutes!=0 OR difficulty!='normal' OR description!='' "
          "OR finished IS NOT NULL OR pool IS NOT NULL OR tomorrow!=0 OR NOT EXISTS(SELECT 1 FROM task_template t "
          "WHERE t.id=local_task.template AND t.title=local_task.title "
          "AND t.criteria=local_task.criteria AND t.minutes=local_task.estimated "
          "AND t.category=local_task.category)",
      'usage_settings':
          'enabled!=0 OR reset_minute!=0 OR cursor!=0 OR '
          'reward_cap!=60 OR deduct_cap!=20 OR exempt!=0',
    };
    for (final table in tables) {
      if ((await tx.query(table, where: seeds[table], limit: 1)).isNotEmpty) {
        throw StateError('请在没有个人记录的新工作区恢复。现有数据已保留。');
      }
    }
  }
}
