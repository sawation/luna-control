import 'dart:convert';
import 'dart:typed_data';

import 'package:sqflite_common/sqlite_api.dart';

import 'chat/store.dart';
import 'tasks/schema.dart';
import 'tasks/store.dart' show StudyStore;
import 'vault/vault_crypto.dart';

typedef ExchangeResult = ({
  int memories,
  int questions,
  int duplicates,
  int conflicts,
});

/// An owner-carried file for adding text records across independent workspaces.
class LocalExchange {
  const LocalExchange(this.db);
  final Database db;

  static const _header = 'LUNA-EXCHANGE-1\n';
  static const limit = 4 * 1024 * 1024;

  Future<void> _prepare() async {
    await ChatStore(db).initialize();
    await db.transaction((tx) async {
      for (final sql in taskSchema) {
        await tx.execute(sql);
      }
    });
  }

  Future<Uint8List> export(String password) async {
    await _prepare();
    final data = await db.transaction((tx) async {
      final estimatedLength =
          (await tx.rawQuery('''
        SELECT
          (SELECT COALESCE(SUM(length(CAST(category || body || tags AS BLOB))),0) FROM v4_chat_memories) +
          (SELECT COALESCE(SUM(length(CAST(kind || prompt || answer || note AS BLOB))),0) FROM study_item)
          AS bytes
      ''')).single['bytes']
              as int;
      if (estimatedLength > limit - 64) {
        throw const FormatException('学习交换包超过 4 MiB。');
      }
      final content = {
        'version': 1,
        'memories': await tx.query(
          'v4_chat_memories',
          columns: ['category', 'body', 'tags'],
          orderBy: 'id',
        ),
        'questions': await tx.query(
          'study_item',
          columns: ['kind', 'prompt', 'answer', 'note'],
          orderBy: 'id',
        ),
      };
      return utf8.encode(jsonEncode(content));
    });
    if (data.length > limit - 64) {
      throw const FormatException('学习交换包超过 4 MiB。');
    }
    return sealBackup(data, password, header: _header);
  }

  Future<ExchangeResult> merge(Uint8List bytes, String password) async {
    if (bytes.length > limit) throw const FormatException('学习交换包超过 4 MiB。');
    final content = jsonDecode(
      utf8.decode(await openBackup(bytes, password, header: _header)),
    );
    if (content is! Map<String, dynamic> ||
        content.length != 3 ||
        content['version'] != 1 ||
        content['memories'] is! List ||
        content['questions'] is! List) {
      throw const FormatException('学习交换包格式无效。');
    }
    final memories = [
      for (final row in content['memories'] as List) _memory(row),
    ];
    final questions = [
      for (final row in content['questions'] as List)
        StudyStore.definition(row),
    ];

    await _prepare();
    return db.transaction((tx) async {
      var memoryCount = 0;
      var questionCount = 0;
      var duplicates = 0;
      var conflicts = 0;
      final knownMemories = {
        for (final row in await tx.query('v4_chat_memories')) _memoryKey(row),
      };
      for (final row in memories) {
        if (knownMemories.add(_memoryKey(row))) {
          await tx.insert('v4_chat_memories', row);
          memoryCount++;
        } else {
          duplicates++;
        }
      }
      for (final row in questions) {
        final existing = (await tx.query(
          'study_item',
          columns: ['answer', 'note'],
          where: 'kind=? AND prompt=?',
          whereArgs: [row['kind'], row['prompt']],
          limit: 1,
        )).firstOrNull;
        if (existing == null) {
          await tx.insert('study_item', {...row, 'next_ms': 0});
          questionCount++;
        } else if (existing['answer'] == row['answer'] &&
            existing['note'] == row['note']) {
          duplicates++;
        } else {
          conflicts++;
        }
      }
      return (
        memories: memoryCount,
        questions: questionCount,
        duplicates: duplicates,
        conflicts: conflicts,
      );
    });
  }

  static Map<String, String> _memory(Object? row) {
    if (row is! Map ||
        row.length != 3 ||
        row['category'] is! String ||
        row['body'] is! String ||
        row['tags'] is! String) {
      throw const FormatException('学习交换包的记忆记录无效。');
    }
    return ChatStore.memoryFields(
      row['category'] as String,
      row['body'] as String,
      row['tags'] as String,
    );
  }

  static (Object?, Object?, Object?) _memoryKey(Map<String, Object?> row) =>
      (row['category'], row['body'], row['tags']);
}
