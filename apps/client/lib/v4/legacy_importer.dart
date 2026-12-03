import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'chat/store.dart';
import 'local_database.dart';
import 'tasks/schema.dart';

typedef MigrationCount = ({int messages, int tasks, int personas});

/// Copies selected V1 records into the active workspace, keeping the archive
/// and preceding V4 records intact. Original identifiers deduplicate exports
/// that overlap. Old approvals and point balances remain in the archive.
class LegacyImporter {
  const LegacyImporter(this.db);
  final Database db;

  static Future<void> prepare(DatabaseExecutor db) => db.execute('''
    CREATE TABLE IF NOT EXISTS legacy_migrations (
      kind TEXT NOT NULL,
      original_id TEXT NOT NULL,
      PRIMARY KEY(kind, original_id)
    )
  ''');

  Future<MigrationCount> import(String archiveId) async {
    final raw = await LegacyArchive(db).read(archiveId);
    final data = jsonDecode(raw) as Map<String, dynamic>;
    await ChatStore(db).initialize();
    return db.transaction((tx) async {
      await prepare(tx);
      for (final statement in taskSchema) {
        await tx.execute(statement);
      }
      int? thread;
      var messages = 0;
      var tasks = 0;
      var personas = 0;

      for (final entry in _rows(data, 'messages')) {
        if (entry['retracted'] == true) continue;
        final body = _text(entry['body'], 32000);
        if (body.isEmpty || !await _claim(tx, 'message', entry)) continue;
        thread ??= await tx.insert('v4_chat_threads', {'title': '第一阶段对话'});
        await tx.insert('v4_chat_messages', {
          'thread': thread,
          'role': switch (entry['sender']) {
            'user' => 'user',
            'operator' || 'assistant' => 'assistant',
            _ => 'system',
          },
          'kind': 'text',
          'body': body,
          'state': 'saved',
          'provider': 'manual',
          'created': _date(entry['created_at']).millisecondsSinceEpoch,
          'unread': 0,
        });
        messages++;
      }

      for (final entry in _rows(data, 'tasks')) {
        final title = _text(entry['title'], 200);
        if (title.isEmpty || !await _claim(tx, 'task', entry)) continue;
        final created = _date(entry['created_at']);
        final deadline =
            _maybeDate(entry['deadline']) ??
            DateTime(created.year, created.month, created.day, 23, 59, 59);
        final due = deadline.toLocal();
        await tx.insert('local_task', {
          'title': title,
          'description': _text(entry['description'], 8000),
          'criteria': _text(entry['criteria'], 4000),
          'category': switch (entry['category']) {
            'study' || 'japanese' || 'learning' => 'study',
            'sport' || 'fitness' || 'exercise' => 'fitness',
            _ => 'custom',
          },
          'difficulty': switch (entry['difficulty']) {
            'easy' => 'easy',
            'hard' => 'hard',
            _ => 'normal',
          },
          'created': created.millisecondsSinceEpoch,
          'due': due.millisecondsSinceEpoch,
          'day': due.toIso8601String().split('T').first,
          'estimated': 0,
          'points': 0,
          'images': 0,
          'minutes': 0,
          'state': switch (entry['status']) {
            'completed' => 'done',
            'cancelled' => 'cancelled',
            'revision' || 'reviewing' => 'revision',
            _ => due.isBefore(DateTime.now()) ? 'expired' : 'pending',
          },
        });
        tasks++;
      }

      for (final entry in _rows(data, 'ai_personas')) {
        final profile = entry['data'];
        if (profile is! Map) continue;
        final name = _text(profile['name'], 100);
        if (name.isEmpty || !await _claim(tx, 'persona', entry)) continue;
        await tx.insert('v4_chat_personas', {
          'profile': jsonEncode({
            'name': name,
            'description': _text(profile['description'], 4000),
            'system': _text(profile['prompt'], 4000),
            'style': _text(profile['tone'], 4000),
            'learning': _text(profile['review_standard'], 4000),
            if (profile['strictness'] is num)
              'strictness': profile['strictness'].toString(),
            if (profile['gentleness'] is num)
              'warmth': profile['gentleness'].toString(),
            if (profile['initiative'] is num)
              'care': profile['initiative'].toString(),
          }),
        });
        final summary = _text(profile['memory'], 4000);
        if (summary.isNotEmpty) {
          await tx.insert('v4_chat_memories', {
            'category': '对话摘要',
            'body': summary,
            'tags': '第一阶段',
          });
        }
        personas++;
      }
      return (messages: messages, tasks: tasks, personas: personas);
    });
  }

  List<Map<String, dynamic>> _rows(Map<String, dynamic> input, String key) =>
      (input[key] as List? ?? []).cast<Map<String, dynamic>>();

  DateTime? _maybeDate(Object? value) =>
      value is String ? DateTime.tryParse(value) : null;

  DateTime _date(Object? value) =>
      _maybeDate(value) ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  String _text(Object? value, int max) {
    if (value is! String) return '';
    final clean = value.trim();
    if (clean.length <= max) return clean;
    return String.fromCharCodes(clean.runes.take(max));
  }

  Future<bool> _claim(
    Transaction tx,
    String kind,
    Map<String, dynamic> entry,
  ) async {
    final key = _text(entry['id'], 160);
    final id = key.isNotEmpty
        ? key
        : sha256.convert(utf8.encode(jsonEncode(entry))).toString();
    final prior = await tx.query(
      'legacy_migrations',
      where: 'kind=? AND original_id=?',
      whereArgs: [kind, id],
    );
    if (prior.isNotEmpty) return false;
    await tx.insert('legacy_migrations', {'kind': kind, 'original_id': id});
    return true;
  }
}
