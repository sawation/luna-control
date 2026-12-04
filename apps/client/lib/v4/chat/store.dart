import 'dart:convert';
import 'dart:typed_data';

import 'package:sqflite_common/sqlite_api.dart';

typedef ChatRow = Map<String, Object?>;

const personaFields = <String, String>{
  'name': 'AI 名称',
  'description': '人格描述',
  'system': '系统提示词',
  'world': '世界观',
  'style': '说话风格',
  'strictness': '严格程度',
  'warmth': '温柔程度',
  'energy': '活泼程度',
  'care': '主动关怀程度',
  'learning': '学习评价标准',
  'reward': '奖励判断标准',
  'time': '娱乐时间审批标准',
  'examples': '示例对话',
};
const artFields = <String, String>{
  'avatar': '头像',
  'portrait': '立绘',
  'background': '聊天背景',
};
const memoryCategories = <String>[
  '用户偏好',
  '学习目标',
  '日语学习进度',
  '错题及薄弱知识点',
  '运动进度',
  '用户习惯',
  '重要历史事件',
  '人格设定',
  '任务完成情况',
  '奖励历史',
  '娱乐时间申请历史',
  '对话摘要',
];
const defaultReminders = {
  '08:00': '早上好，看看今天的学习计划。',
  '12:00': '午安，回顾一下上午的学习。',
  '16:00': '今天的运动安排需要调整吗？',
  '20:00': '晚上好，记录今天的进展吧。',
};
const eventThread = 1;
const _schema = [
  'CREATE TABLE IF NOT EXISTS v4_chat_settings (key TEXT PRIMARY KEY,value TEXT NOT NULL)',
  'CREATE TABLE IF NOT EXISTS v4_chat_personas (id INTEGER PRIMARY KEY,profile TEXT NOT NULL)',
  '''CREATE TABLE IF NOT EXISTS v4_chat_art (persona INTEGER NOT NULL,kind TEXT NOT NULL,
    image BLOB NOT NULL,PRIMARY KEY(persona,kind))''',
  'CREATE TABLE IF NOT EXISTS v4_chat_threads (id INTEGER PRIMARY KEY,title TEXT NOT NULL,summary TEXT NOT NULL DEFAULT \'\')',
  '''CREATE TABLE IF NOT EXISTS v4_chat_messages (
    id INTEGER PRIMARY KEY,thread INTEGER NOT NULL,role TEXT NOT NULL,kind TEXT NOT NULL,
    body TEXT NOT NULL,state TEXT NOT NULL,created INTEGER NOT NULL,unread INTEGER NOT NULL DEFAULT 0,
    provider TEXT,event_key TEXT UNIQUE,reference TEXT,reply_to INTEGER,error TEXT)''',
  'CREATE INDEX IF NOT EXISTS v4_chat_order ON v4_chat_messages(thread,id)',
  'CREATE TABLE IF NOT EXISTS v4_chat_images (message INTEGER PRIMARY KEY,image BLOB NOT NULL)',
  '''CREATE TABLE IF NOT EXISTS v4_chat_memories (
    id INTEGER PRIMARY KEY,category TEXT NOT NULL,body TEXT NOT NULL,tags TEXT NOT NULL)''',
  '''CREATE TABLE IF NOT EXISTS v4_chat_reminder_runs (
    day TEXT NOT NULL, slot TEXT NOT NULL, PRIMARY KEY(day,slot))''',
];
String _limited(Object? value, int limit, {bool required = false}) {
  if (value is! String ||
      value.length > limit ||
      (required && value.trim().isEmpty)) {
    throw const FormatException('文本为空、过长或格式无效。');
  }
  return value.trim();
}

void validateChatImage(Uint8List bytes) {
  bool starts(List<int> magic, [int offset = 0]) {
    if (bytes.length < offset + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  if (bytes.length > 8 * 1024 * 1024 ||
      !(starts([137, 80, 78, 71, 13, 10, 26, 10]) ||
          starts([255, 216, 255]) ||
          (starts([82, 73, 70, 70]) && starts([87, 69, 66, 80], 8)))) {
    throw const FormatException('请选择 8 MB 以内的 PNG、JPEG 或 WebP 图片。');
  }
}

class ChatStore {
  final Database db;
  ChatStore(this.db);
  static Future<void> _ensureEvents(DatabaseExecutor tx) async {
    // addCard also works inside another module's transaction on a fresh DB.
    await tx.execute(_schema[3]);
    await tx.execute(_schema[4]);
    await tx.rawInsert(
      "INSERT OR IGNORE INTO v4_chat_threads(id,title) VALUES(1,'任务与提醒')",
    );
  }

  Future<void> initialize() => db.transaction((tx) async {
    for (final sql in _schema) {
      await tx.execute(sql);
    }
    await _ensureEvents(tx);
    await tx.rawInsert(
      "INSERT OR IGNORE INTO v4_chat_threads(id,title) VALUES(2,'我的对话')",
    );
  });

  Future<String> setting(String key, String fallback) async {
    final rows = await db.query(
      'v4_chat_settings',
      where: 'key=?',
      whereArgs: [key],
    );
    return rows.isEmpty ? fallback : rows.first['value'] as String;
  }

  Future<void> setSetting(String key, String value) async {
    await db.insert('v4_chat_settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<void> addCard(
    DatabaseExecutor tx, {
    required String key,
    required String kind,
    required String body,
    String? reference,
  }) async {
    if (!{
      'task',
      'review',
      'image_reward',
      'time_request',
      'reminder',
      'reward',
    }.contains(kind)) {
      throw ArgumentError.value(kind);
    }
    await _ensureEvents(tx);
    await tx.insert('v4_chat_messages', {
      'thread': eventThread,
      'role': 'system',
      'kind': kind,
      'body': _limited(body, 16000, required: true),
      'state': 'saved',
      'created': DateTime.now().millisecondsSinceEpoch,
      'unread': 1,
      'event_key': _limited(key, 512, required: true),
      'reference': reference,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<List<ChatRow>> threads() => db.rawQuery('''
    SELECT t.*,count(CASE WHEN m.unread=1 THEN 1 END) AS unread
    FROM v4_chat_threads t LEFT JOIN v4_chat_messages m ON m.thread=t.id
    GROUP BY t.id ORDER BY t.id=1 DESC,max(m.id) DESC,t.id DESC''');
  Future<int> newThread(String title) => db.insert('v4_chat_threads', {
    'title': _limited(title, 120, required: true),
  });
  Future<List<ChatRow>> messages(
    int thread, {
    String search = '',
    int limit = 80,
  }) => db.rawQuery(
    '''
    SELECT * FROM (SELECT * FROM v4_chat_messages WHERE thread=? AND
      instr(lower(body),lower(?)) > 0 ORDER BY id DESC LIMIT ?) ORDER BY id''',
    [thread, search, limit],
  );
  Future<void> markRead(int thread) async {
    await db.update(
      'v4_chat_messages',
      {'unread': 0},
      where: 'thread=? AND unread=1',
      whereArgs: [thread],
    );
  }

  Future<Uint8List?> attachment(int id) async {
    final rows = await db.query(
      'v4_chat_images',
      where: 'message=?',
      whereArgs: [id],
    );
    return rows.isEmpty ? null : rows.first['image'] as Uint8List;
  }

  Future<int> saveMessage(
    int thread,
    String body, {
    required String role,
    required String state,
    String? provider,
    int? replyTo,
    Uint8List? image,
  }) async {
    final text = _limited(body, 32000, required: image == null);
    if (image != null) validateChatImage(image);
    return db.transaction((tx) async {
      final id = await tx.insert('v4_chat_messages', {
        'thread': thread,
        'role': role,
        'kind': image == null ? 'text' : 'image',
        'body': text,
        'state': state,
        'provider': provider,
        'created': DateTime.now().millisecondsSinceEpoch,
        'reply_to': replyTo,
        'unread': role == 'assistant' ? 1 : 0,
      });
      if (image != null) {
        await tx.insert('v4_chat_images', {'message': id, 'image': image});
      }
      return id;
    });
  }

  Future<void> setMessageState(int id, String state, {String? error}) async {
    await db.update(
      'v4_chat_messages',
      {'state': state, 'error': error},
      where: 'id=?',
      whereArgs: [id],
    );
  }

  Future<void> finishReply(
    int thread,
    int request,
    String reply,
    String provider,
  ) async {
    final text = _limited(reply, 32000, required: true);
    await db.transaction((tx) async {
      final input = await tx.query(
        'v4_chat_messages',
        where: "id=? AND thread=? AND role='user'",
        whereArgs: [request, thread],
      );
      if (input.isEmpty) throw StateError('原消息已删除');
      await tx.insert('v4_chat_messages', {
        'thread': thread,
        'role': 'assistant',
        'kind': 'text',
        'body': text,
        'state': 'saved',
        'provider': provider,
        'reply_to': request,
        'unread': 1,
        'created': DateTime.now().millisecondsSinceEpoch,
      });
      await tx.update(
        'v4_chat_messages',
        {'state': 'answered', 'error': null},
        where: 'id=?',
        whereArgs: [request],
      );
    });
  }

  Future<List<ChatRow>> history(int thread, int before, {int limit = 40}) =>
      db.rawQuery(
        '''SELECT * FROM (SELECT id,role,body FROM v4_chat_messages
        WHERE thread=? AND id<? AND role IN ('user','assistant') AND body!=''
        ORDER BY id DESC LIMIT ?) ORDER BY id''',
        [thread, before, limit],
      );

  Future<List<String>> recentEvents(List<String> kinds) async {
    final placeholders = List.filled(kinds.length, '?').join(',');
    final rows = await db.rawQuery(
      'SELECT body FROM v4_chat_messages WHERE thread=1 AND kind IN ($placeholders) ORDER BY id DESC LIMIT 5',
      kinds,
    );
    return rows
        .map((r) => r['body'] as String)
        .map((s) => s.length > 250 ? s.substring(0, 250) : s)
        .toList();
  }

  Future<void> edit(int id, String text) async {
    await db.update(
      'v4_chat_messages',
      {'body': _limited(text, 32000, required: true)},
      where: "id=? AND role IN ('user','assistant')",
      whereArgs: [id],
    );
  }

  Future<void> remove(int id) => db.transaction((tx) async {
    await tx.delete('v4_chat_images', where: 'message=?', whereArgs: [id]);
    await tx.delete('v4_chat_messages', where: 'id=?', whereArgs: [id]);
  });

  Future<List<ChatRow>> personas() =>
      db.query('v4_chat_personas', orderBy: 'id');
  Future<Map<String, String>> profile(int id) async {
    final rows = await db.query(
      'v4_chat_personas',
      where: 'id=?',
      whereArgs: [id],
    );
    if (rows.isEmpty) return {};
    return Map<String, String>.from(
      jsonDecode(rows.single['profile'] as String) as Map,
    );
  }

  Future<int> activePersonaId() async =>
      int.tryParse(await setting('persona', '0')) ?? 0;
  Future<void> selectPersona(int id) => setSetting('persona', id.toString());
  Future<int> savePersona(
    Map<String, String> profile, {
    int? id,
    Map<String, Uint8List?> art = const {},
  }) async {
    final fields = {
      for (final key in personaFields.keys)
        key: _limited(
          profile[key] ?? '',
          key == 'name' ? 100 : 4000,
          required: key == 'name',
        ),
    };
    for (final entry in art.entries) {
      if (!artFields.containsKey(entry.key)) {
        throw const FormatException('立绘类型无效');
      }
      if (entry.value != null) validateChatImage(entry.value!);
    }
    return db.transaction((tx) async {
      final data = {'profile': jsonEncode(fields)};
      final personaId = id ?? await tx.insert('v4_chat_personas', data);
      if (id != null &&
          await tx.update(
                'v4_chat_personas',
                data,
                where: 'id=?',
                whereArgs: [id],
              ) !=
              1) {
        throw StateError('人格不存在。');
      }
      for (final entry in art.entries) {
        if (entry.value == null) {
          await tx.delete(
            'v4_chat_art',
            where: 'persona=? AND kind=?',
            whereArgs: [personaId, entry.key],
          );
        } else {
          await tx.insert('v4_chat_art', {
            'persona': personaId,
            'kind': entry.key,
            'image': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      return personaId;
    });
  }

  Future<Uint8List?> art(int id, String kind) async {
    final rows = await db.query(
      'v4_chat_art',
      where: 'persona=? AND kind=?',
      whereArgs: [id, kind],
    );
    return rows.isEmpty ? null : rows.single['image'] as Uint8List;
  }

  Future<String> exportPersona(int id) async {
    final profileData = await profile(id);
    if (profileData.isEmpty) throw StateError('请选择人格。');
    final images = await db.query(
      'v4_chat_art',
      where: 'persona=?',
      whereArgs: [id],
    );
    return jsonEncode({
      'format': 'luna-persona',
      'version': 1,
      'profile': profileData,
      'art': {
        for (final row in images)
          row['kind'] as String: base64Encode(row['image'] as Uint8List),
      },
    });
  }

  Future<int> importPersona(String text) async {
    if (text.length > 34 * 1024 * 1024) throw const FormatException('人格文件过大');
    final data = jsonDecode(text);
    if (data is! Map ||
        data['format'] != 'luna-persona' ||
        data['version'] != 1 ||
        data['profile'] is! Map ||
        data['art'] is! Map) {
      throw const FormatException('人格文件格式错误');
    }
    final profile = <String, String>{};
    for (final e in (data['profile'] as Map).entries) {
      if (!personaFields.containsKey(e.key) || e.value is! String) {
        throw const FormatException('人格字段无效');
      }
      profile[e.key as String] = e.value as String;
    }
    final art = <String, Uint8List?>{};
    for (final e in (data['art'] as Map).entries) {
      if (!artFields.containsKey(e.key) || e.value is! String) {
        throw const FormatException('图片字段无效');
      }
      art[e.key as String] = base64Decode(e.value as String);
    }
    return savePersona(profile, art: art);
  }

  Future<List<ChatRow>> memories({String search = ''}) => db.rawQuery(
    '''
    SELECT * FROM v4_chat_memories WHERE instr(lower(body || ' ' || tags || ' ' || category),lower(?))>0
    ORDER BY id DESC''',
    [search],
  );
  Future<void> saveMemory(
    String category,
    String body,
    String tags, {
    int? id,
  }) async {
    final data = memoryFields(category, body, tags);
    if (id == null) {
      await db.insert('v4_chat_memories', data);
    } else {
      await db.update('v4_chat_memories', data, where: 'id=?', whereArgs: [id]);
    }
  }

  static Map<String, String> memoryFields(
    String category,
    String body,
    String tags,
  ) {
    if (!memoryCategories.contains(category)) {
      throw const FormatException('记忆类别无效');
    }
    return {
      'category': category,
      'body': _limited(body, 4000, required: true),
      'tags': _limited(tags, 300),
    };
  }

  Future<void> removeMemory(int id) async {
    await db.delete('v4_chat_memories', where: 'id=?', whereArgs: [id]);
  }

  // Exact tags support Chinese/Japanese without a platform-specific tokenizer.
  Future<List<String>> relevantMemories(String prompt) async {
    final query = prompt.toLowerCase();
    final terms = RegExp(
      r'[a-z0-9]{2,}|[\u3040-\u30ff\u3400-\u9fff]{2,}',
      unicode: true,
    ).allMatches(query).map((m) => m.group(0)!).take(24).toSet();
    final scored = <({int score, int id, String body})>[];
    for (final mem in await memories()) {
      final tags = (mem['tags'] as String)
          .toLowerCase()
          .split(RegExp('[,，、#\\s]+'))
          .where((s) => s.isNotEmpty);
      final body = mem['body'] as String;
      final category = mem['category'] as String;
      final match =
          tags.where(query.contains).length * 4 +
          terms.where(body.toLowerCase().contains).length +
          (query.contains(category) ? 2 : 0);
      if (match > 0 || category == '用户偏好' || category == '学习目标') {
        scored.add((
          score: match,
          id: mem['id'] as int,
          body: '[$category] $body',
        ));
      }
    }
    scored.sort((a, b) {
      final rank = b.score.compareTo(a.score);
      return rank != 0 ? rank : b.id.compareTo(a.id);
    });
    return scored
        .take(6)
        .map((e) => e.body.length > 600 ? e.body.substring(0, 600) : e.body)
        .toList();
  }

  Future<Map<String, String>> reminders() async => Map<String, String>.from(
    jsonDecode(await setting('reminders', jsonEncode(defaultReminders))) as Map,
  );
  Future<void> saveReminders(Map<String, String> slots) async {
    if (slots.length > 24) throw const FormatException('最多设置 24 个提醒');
    for (final e in slots.entries) {
      if (!RegExp(r'^([01][0-9]|2[0-3]):[0-5][0-9]$').hasMatch(e.key)) {
        throw const FormatException('请使用 HH:mm 时间');
      }
      _limited(e.value, 300, required: true);
    }
    await setSetting('reminders', jsonEncode(slots));
  }

  Future<String?> deliverDue(DateTime now) async {
    final local = now.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final slot = '${two(local.hour)}:${two(local.minute)}';
    final day = '${local.year}-${two(local.month)}-${two(local.day)}';
    final text = (await reminders())[slot];
    if (text == null) return null;
    return db.transaction((tx) async {
      final prior = await tx.query(
        'v4_chat_reminder_runs',
        where: 'day=? AND slot=?',
        whereArgs: [day, slot],
      );
      if (prior.isNotEmpty) return null;
      await tx.insert('v4_chat_reminder_runs', {'day': day, 'slot': slot});
      await addCard(
        tx,
        key: 'reminder:$day/$slot',
        kind: 'reminder',
        body: text,
      );
      return text;
    });
  }
}
