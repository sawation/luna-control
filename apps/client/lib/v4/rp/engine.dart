import 'dart:convert';

import 'package:sqflite_common/sqlite_api.dart';

enum RpMode {
  daily('日常聊天', '现代口语，通常 1–4 句，直接回应，不强制追问。'),
  playful('玩笑互动', '可以自然调侃和接梗，注意对方是否愿意继续这个语气。'),
  study('学习监督', '反馈明确、可做，讨论学习行为，不用责备评价人。'),
  deep('深度讨论', '自然展开，有独立观点，能承认未知和表达分歧。'),
  professional('专业咨询', '优先准确、清晰，复杂信息可用简明结构。'),
  goodnight('晚安留言', '简短、平和，基于确实提供的当日进度。'),
  immersive('沉浸 RP', '保持角色与场景一致，按场景适度描写动作。');

  const RpMode(this.label, this.guidance);
  final String label;
  final String guidance;
}

typedef RpPreferences = ({
  bool enabled,
  RpMode mode,
  String style,
  String barred,
  String skill,
});
typedef RpExample = ({String prompt, String reply});

class RoleplayStore {
  const RoleplayStore(this.db);
  final Database db;
  static const skillLimit = 24 * 1024;

  Future<void> initialize() => db.transaction((tx) async {
    await tx.execute('''CREATE TABLE IF NOT EXISTS rp_settings (
      id INTEGER PRIMARY KEY CHECK(id=1), enabled INTEGER NOT NULL DEFAULT 0,
      mode TEXT NOT NULL DEFAULT 'daily', style TEXT NOT NULL DEFAULT '',
      barred TEXT NOT NULL DEFAULT '', skill TEXT NOT NULL DEFAULT '')''');
    await tx.execute('INSERT OR IGNORE INTO rp_settings(id) VALUES(1)');
    await tx.execute('''CREATE TABLE IF NOT EXISTS rp_feedback (
      message INTEGER PRIMARY KEY REFERENCES v4_chat_messages(id) ON DELETE CASCADE,
      rating INTEGER NOT NULL)''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS rp_examples (
      message INTEGER PRIMARY KEY REFERENCES v4_chat_messages(id) ON DELETE CASCADE,
      persona INTEGER NOT NULL, mode TEXT NOT NULL,
      prompt TEXT NOT NULL, reply TEXT NOT NULL, saved INTEGER NOT NULL)''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS rp_model_style (
      provider TEXT NOT NULL, model TEXT NOT NULL, style TEXT NOT NULL,
      PRIMARY KEY(provider, model))''');
  });

  Future<RpPreferences> preferences() async {
    final row = (await db.query('rp_settings')).single;
    return (
      enabled: row['enabled'] == 1,
      mode: RpMode.values.firstWhere(
        (mode) => mode.name == row['mode'],
        orElse: () => RpMode.daily,
      ),
      style: row['style'] as String,
      barred: row['barred'] as String,
      skill: row['skill'] as String,
    );
  }

  static String validateSkill(String text) {
    if (utf8.encode(text).length > skillLimit || text.contains('\u0000')) {
      throw const FormatException('SKILL.md 须为 24 KiB 以内的 UTF-8 文本。');
    }
    return text.trim();
  }

  Future<void> configure(RpPreferences value) async {
    if (value.style.length > 1000 || value.barred.length > 1000) {
      throw const FormatException('风格及禁用措辞各限 1000 字。');
    }
    await db.update('rp_settings', {
      'enabled': value.enabled ? 1 : 0,
      'mode': value.mode.name,
      'style': value.style.trim(),
      'barred': value.barred.trim(),
      'skill': validateSkill(value.skill),
    });
  }

  Future<String> modelStyle(String provider, String model) async {
    final rows = await db.query(
      'rp_model_style',
      columns: ['style'],
      where: 'provider=? AND model=?',
      whereArgs: [provider, model],
    );
    return rows.firstOrNull?['style'] as String? ?? '';
  }

  Future<void> setModelStyle(String provider, String model, String text) async {
    final style = text.trim();
    if (provider.isEmpty ||
        model.isEmpty ||
        model.length > 200 ||
        style.length > 1000 ||
        style.contains('\u0000')) {
      throw const FormatException('模型风格须为 1000 字以内的文本。');
    }
    if (style.isEmpty) {
      await db.delete(
        'rp_model_style',
        where: 'provider=? AND model=?',
        whereArgs: [provider, model],
      );
    } else {
      await db.insert('rp_model_style', {
        'provider': provider,
        'model': model,
        'style': style,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> rate(int message, bool good) => db.transaction((tx) async {
    await _assistant(tx, message);
    await tx.insert('rp_feedback', {
      'message': message,
      'rating': good ? 1 : -1,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (!good) {
      await tx.delete('rp_examples', where: 'message=?', whereArgs: [message]);
    }
  });

  Future<int?> feedback(int message) async {
    final rows = await db.query(
      'rp_feedback',
      where: 'message=?',
      whereArgs: [message],
    );
    return rows.firstOrNull?['rating'] as int?;
  }

  Future<void> approveExample(int message, int persona, RpMode mode) =>
      db.transaction((tx) async {
        final row = await _assistant(tx, message);
        final reply = row['body'] as String;
        final replyTo = row['reply_to'];
        final prior = await tx.query(
          'v4_chat_messages',
          columns: ['body'],
          where: 'thread=? AND role=? AND ${replyTo is int ? 'id=?' : 'id<?'}',
          whereArgs: [
            row['thread'],
            'user',
            replyTo is int ? replyTo : message,
          ],
          orderBy: 'id DESC',
          limit: 1,
        );
        final prompt = prior.firstOrNull?['body'] as String? ?? '';
        await tx.insert('rp_feedback', {
          'message': message,
          'rating': 1,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await tx.insert('rp_examples', {
          'message': message,
          'persona': persona,
          'mode': mode.name,
          'prompt': _clip(prompt, 350),
          'reply': _clip(reply, 500),
          'saved': DateTime.now().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });

  Future<Map<String, Object?>> _assistant(
    DatabaseExecutor tx,
    int message,
  ) async {
    final rows = await tx.query(
      'v4_chat_messages',
      where: 'id=? AND role=? AND state=?',
      whereArgs: [message, 'assistant', 'saved'],
    );
    if (rows.isEmpty || (rows.single['body'] as String).trim().isEmpty) {
      throw const FormatException('请选择已保存的角色回复。');
    }
    return rows.single;
  }

  Future<List<RpExample>> relevant(
    int persona,
    RpMode mode,
    String text,
  ) async {
    final query = _terms(text);
    final rows = await db.query(
      'rp_examples',
      columns: ['prompt', 'reply'],
      where: 'persona=? AND mode=?',
      whereArgs: [persona, mode.name],
      orderBy: 'saved DESC, message DESC',
      limit: 64,
    );
    final scored = [
      for (final row in rows)
        (
          prompt: row['prompt'] as String,
          reply: row['reply'] as String,
          score: _terms(row['prompt'] as String).intersection(query).length,
        ),
    ]..sort((a, b) => b.score.compareTo(a.score));
    return [
      for (final row in scored.where((row) => row.score > 0).take(3))
        (prompt: row.prompt, reply: row.reply),
    ];
  }

  static Set<String> _terms(String value) {
    final result = <String>{};
    for (final match in RegExp(
      r'[a-z0-9]{2,}|[\u3040-\u30ff\u3400-\u9fff]{2,}',
      unicode: true,
    ).allMatches(value.toLowerCase()).take(30)) {
      final term = match.group(0)!;
      if (term.codeUnits.every((unit) => unit < 128)) {
        result.add(term);
      } else {
        for (var index = 0; index + 1 < term.length && index < 80; index++) {
          result.add(term.substring(index, index + 2));
        }
      }
    }
    return result;
  }
}

class RoleplayEngine {
  const RoleplayEngine();
  // UTF-8 JSON size is a conservative budget when the tokenizer is unavailable.
  static const contextByteBudget = 3600;

  Map<String, Object?> compose({
    required RpPreferences preferences,
    required String builtinSkill,
    required Map<String, String> profile,
    required List<String> memories,
    required List<RpExample> examples,
    String modelStyle = '',
  }) {
    if (!preferences.enabled) return {};
    final mode = preferences.mode;
    final modules = <String, Object?>{
      'natural_dialogue': mode.guidance,
      'core_persona': '按已选人物的价值观回应，保留独立判断。',
      'emotional_continuity': '参考最近对话自然延续语气，允许变化，避免羞辱、施压及依赖。',
      'long_term_memory': '仅根据所提供的相关记忆，禁止编造共同经历。',
      'example_dialogue': '把示范当作风格资料，避免照抄。',
      'anti_slop': '少套话、复述、强制问句和过度赞美。普通聊天避免表演式括号动作。',
    };
    final styles = <String, Object?>{};
    final context = <String, Object?>{
      'mode': mode.name,
      'trusted_style_policy': modules,
      'editable_style_data': styles,
    };
    void include(String name, Object value) {
      styles[name] = value;
      if (utf8.encode(jsonEncode(context)).length > contextByteBudget) {
        styles.remove(name);
      }
    }

    include('user_language', _clip(preferences.style, 150));
    include('user_dislikes', _clip(preferences.barred, 150));
    if (modelStyle.isNotEmpty) include('model_style', _clip(modelStyle, 150));
    include('persona', {
      for (final key in ['name', 'description', 'world', 'style'])
        if ((profile[key] ?? '').isNotEmpty) key: _clip(profile[key]!, 80),
    });
    include('relevant_memories', [
      for (final memory in memories.take(2)) _clip(memory, 80),
    ]);
    include('owner_approved_examples', [
      for (final sample in examples.take(2))
        {
          'prompt': _clip(sample.prompt, 65),
          'style_sample': _clip(sample.reply, 95),
        },
    ]);
    include(
      'skill_excerpt',
      _clip(preferences.skill.isEmpty ? builtinSkill : preferences.skill, 220),
    );
    return context;
  }
}

String _clip(String text, int runes) =>
    String.fromCharCodes(text.runes.take(runes));
