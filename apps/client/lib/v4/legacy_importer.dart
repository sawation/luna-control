import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'chat/store.dart';
import 'local_database.dart';
import 'tasks/schema.dart';
import 'vault/vault_crypto.dart' show thumbnail;

typedef LegacyChatImage = ({
  String id,
  String caption,
  String role,
  DateTime date,
});

typedef MigrationCount = ({
  int messages,
  int tasks,
  int personas,
  int reviews,
  int pointEntries,
});

/// Copies selected V1 records into the active workspace, keeping the archive
/// and preceding V4 records intact. Original identifiers deduplicate exports
/// that overlap. Historical approvals and points never run the reward engine.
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

  Future<List<LegacyChatImage>> chatImages(String archiveId) async {
    final raw = await LegacyArchive(db).read(archiveId);
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final visible = {
      for (final entry in _rows(data, 'messages'))
        if (entry['id'] is String && entry['retracted'] != true)
          entry['id']: entry,
    };
    final photos = <String, LegacyChatImage>{};
    for (final entry in _rows(data, 'images')) {
      final id = entry['id'];
      final message = visible[entry['message_id']];
      if (id is! String ||
          id.isEmpty ||
          id.length > 160 ||
          id != id.trim() ||
          message == null) {
        continue;
      }
      photos[id] = (
        id: id,
        caption: _text(message['body'], 32000),
        role: _role(message['sender']),
        date: _date(message['created_at']),
      );
    }
    await prepare(db);
    final imported = await db.query(
      'legacy_migrations',
      columns: ['original_id'],
      where: 'kind=?',
      whereArgs: ['chat-image'],
    );
    for (final entry in imported) {
      photos.remove(entry['original_id']);
    }
    return photos.values.toList()..sort((a, b) => b.date.compareTo(a.date));
  }

  /// An owner matches a locally selected original to archived metadata.
  /// The archive carries no media URL or original image digest.
  Future<int> importChatImage(
    String archiveId,
    String imageId,
    Uint8List bytes,
  ) async {
    final photo = (await chatImages(archiveId))
        .where((row) => row.id == imageId)
        .firstOrNull;
    if (photo == null) throw const FormatException('该旧版聊天图片不可导入或已经导入。');
    validateChatImage(bytes);
    // Decode a small preview to reject truncated data and oversized dimensions.
    await thumbnail(bytes);
    final chat = ChatStore(db);
    await chat.initialize();
    return db.transaction((tx) async {
      if (!await _claim(tx, 'chat-image', {'id': imageId})) {
        throw const FormatException('该旧版聊天图片已经导入。');
      }
      final reference = 'legacy-media:$archiveId';
      final prior = await tx.query(
        'v4_chat_messages',
        columns: ['thread'],
        where: 'reference=? AND kind=?',
        whereArgs: [reference, 'image'],
        limit: 1,
      );
      final thread =
          prior.firstOrNull?['thread'] as int? ??
          await tx.insert('v4_chat_threads', {'title': '第一阶段图片'});
      final message = await tx.insert('v4_chat_messages', {
        'thread': thread,
        'role': photo.role,
        'kind': 'image',
        'body': photo.caption,
        'state': 'saved',
        'created': photo.date.millisecondsSinceEpoch,
        'provider': 'manual',
        'reference': reference,
      });
      await tx.insert('v4_chat_images', {'message': message, 'image': bytes});
      return message;
    });
  }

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
      var reviews = 0;
      var pointEntries = 0;

      for (final entry in _rows(data, 'messages')) {
        if (entry['retracted'] == true) continue;
        final body = _text(entry['body'], 32000);
        if (body.isEmpty || !await _claim(tx, 'message', entry)) continue;
        thread ??= await tx.insert('v4_chat_threads', {'title': '第一阶段对话'});
        await tx.insert('v4_chat_messages', {
          'thread': thread,
          'role': _role(entry['sender']),
          'kind': 'text',
          'body': body,
          'state': 'saved',
          'provider': 'manual',
          'created': _date(entry['created_at']).millisecondsSinceEpoch,
          'unread': 0,
        });
        messages++;
      }

      final legacyTasks = _rows(data, 'tasks');
      for (final entry in legacyTasks) {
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

      final taskTitles = {
        for (final task in legacyTasks)
          if (task['id'] is String) task['id']: _text(task['title'], 200),
      };
      final submissionTasks = {
        for (final proof in _rows(data, 'task_submissions'))
          if (proof['id'] is String) proof['id']: proof['task_id'],
      };
      for (final entry in _rows(data, 'task_reviews')) {
        final approved = entry['approved'];
        if (approved is! bool || !await _claim(tx, 'review', entry)) continue;
        final title = taskTitles[submissionTasks[entry['submission_id']]];
        await tx.insert('legacy_task_review', {
          'title': title ?? '',
          'approved': approved ? 1 : 0,
          'note': _text(entry['note'], 4000),
          'created': _date(entry['created_at']).millisecondsSinceEpoch,
        });
        reviews++;
      }

      for (final entry in _rows(data, 'points_ledger')) {
        final delta = entry['delta'];
        if (delta is! int ||
            delta < -2147483648 ||
            delta > 2147483647 ||
            !await _claim(tx, 'point', entry)) {
          continue;
        }
        await tx.insert('legacy_point_entry', {
          'delta': delta,
          'reason': _text(entry['reason'], 4000),
          'created': _date(entry['created_at']).millisecondsSinceEpoch,
        });
        pointEntries++;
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
      return (
        messages: messages,
        tasks: tasks,
        personas: personas,
        reviews: reviews,
        pointEntries: pointEntries,
      );
    });
  }

  String _role(Object? sender) => switch (sender) {
    'user' => 'user',
    'operator' || 'assistant' => 'assistant',
    _ => 'system',
  };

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
