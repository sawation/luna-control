import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:sqflite_common/sqlite_api.dart';

import '../chat/store.dart';
import '../usage/rewards.dart' show grantTaskTime;
import '../usage/store.dart';
import '../vault/vault_store.dart';
import 'listening_clip.dart';
import 'schema.dart';

typedef LocalRow = Map<String, Object?>;

const categories = {'study': '日语学习', 'fitness': '运动', 'custom': '自定义'};
const taskStates = {
  'pending': '待完成',
  'active': '进行中',
  'review': '待审核',
  'done': '已完成',
  'revision': '需要重新提交',
  'cancelled': '已取消',
  'expired': '已过期',
};
const studyKinds = {
  'vocabulary': '单词',
  'grammar': '语法',
  'ordering': '语法排序',
  'reading': '阅读',
  'listening': '听力',
  'mock': '模拟题',
};

int bounded(Object? value, int min, int max, String label) {
  if (value is! int || value < min || value > max) {
    throw FormatException('$label 应在 $min 到 $max 之间');
  }
  return value;
}

String limited(Object? value, int max, String label, {bool required = true}) {
  if (value is! String ||
      (required && value.trim().isEmpty) ||
      value.length > max) {
    throw FormatException('$label 无效（最多 $max 字）');
  }
  return value.trim();
}

String dayKey(DateTime time) =>
    time.toLocal().toIso8601String().split('T').first;

class TaskInput {
  final String title, description, criteria, category, difficulty;
  final int estimated, points, images, minutes;
  final String? pool;
  final bool tomorrow;
  final DateTime due;

  TaskInput({
    required this.title,
    required this.category,
    required this.due,
    this.description = '',
    this.criteria = '',
    this.difficulty = 'normal',
    this.estimated = 0,
    this.points = 0,
    this.images = 0,
    this.minutes = 0,
    this.pool,
    this.tomorrow = false,
  });

  LocalRow fields() {
    if (!categories.containsKey(category) ||
        !{'easy', 'normal', 'hard'}.contains(difficulty)) {
      throw const FormatException('任务分类或难度无效');
    }
    if (minutes > 0 && (pool == null || pool!.isEmpty)) {
      throw const FormatException('请先选择娱乐时间池');
    }
    return {
      'title': limited(title, 200, '名称'),
      'description': limited(description, 8000, '说明', required: false),
      'criteria': limited(criteria, 4000, '完成标准', required: false),
      'category': category,
      'difficulty': difficulty,
      'due': due.millisecondsSinceEpoch,
      'day': dayKey(due),
      'estimated': bounded(estimated, 0, 1440, '预计分钟'),
      'points': bounded(points, 0, 1000, '积分'),
      'images': bounded(images, 0, 100, '图片'),
      'minutes': bounded(minutes, 0, 1440, '娱乐分钟'),
      'pool': pool,
      'tomorrow': tomorrow ? 1 : 0,
    };
  }
}

class TaskStore {
  final Database db;
  final DateTime Function() clock;
  TaskStore(this.db, {DateTime Function()? clock})
    : clock = clock ?? DateTime.now;

  Future<void> initialize() async {
    await db.transaction((tx) async {
      for (final sql in taskSchema) {
        await tx.execute(sql);
      }
      for (final t in [
        ['words', 'study', 'N1 每日单词', '学习或复习 120 个单词，记录易错词。', 0],
        ['grammar', 'study', 'N1 语法练习', '练习 30 分钟，订正错题。', 30],
        ['walk', 'fitness', '晨间快走', '按身体状态安排，可调整或休息。', 40],
      ]) {
        await tx.insert('task_template', {
          'id': t[0],
          'category': t[1],
          'title': t[2],
          'criteria': t[3],
          'minutes': t[4],
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
    await refreshDay();
  }

  Future<void> refreshDay() async {
    final now = clock().toLocal();
    final day = dayKey(now);
    final end =
        DateTime(now.year, now.month, now.day + 1).millisecondsSinceEpoch - 1;
    await db.transaction((tx) async {
      await tx.insert('task_day', {
        'day': day,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      final rest =
          (await tx.query(
            'task_day',
            where: 'day=?',
            whereArgs: [day],
          )).single['rest'] ==
          1;
      for (final t in await tx.query('task_template', where: 'enabled=1')) {
        if (rest && t['category'] == 'fitness') continue;
        await tx.insert('local_task', {
          'category': t['category'],
          'title': t['title'],
          'criteria': t['criteria'],
          'description': '',
          'difficulty': 'normal',
          'estimated': t['minutes'],
          'points': 0,
          'images': 0,
          'minutes': 0,
          'state': 'pending',
          'created': now.millisecondsSinceEpoch,
          'due': end,
          'template': t['id'],
          'day': day,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await tx.rawUpdate(
        "UPDATE local_task SET state='expired' WHERE due < ? AND state IN ('pending','active','revision')",
        [now.millisecondsSinceEpoch],
      );
    });
  }

  Future<void> restToday() => db.transaction((tx) async {
    final day = dayKey(clock());
    await tx.update('task_day', {'rest': 1}, where: 'day=?', whereArgs: [day]);
    await tx.rawUpdate(
      "UPDATE local_task SET state='cancelled' WHERE category='fitness' AND day=? AND state IN ('pending','active','revision')",
      [day],
    );
  });

  Future<List<LocalRow>> templates() =>
      db.query('task_template', orderBy: 'rowid');
  Future<void> saveTemplate(
    String id,
    String title,
    String criteria,
    int minutes,
    bool enabled,
  ) async {
    await db.update(
      'task_template',
      {
        'title': limited(title, 200, '标题'),
        'criteria': limited(criteria, 4000, '标准', required: false),
        'minutes': bounded(minutes, 0, 1440, '分钟'),
        'enabled': enabled ? 1 : 0,
      },
      where: 'id=?',
      whereArgs: [id],
    );
  }

  Future<List<LocalRow>> tasks() =>
      db.query('local_task', orderBy: 'day DESC,id DESC');
  Future<int> create(TaskInput input) async {
    final fields = input.fields();
    final now = clock();
    if (!input.due.isAfter(now)) throw const FormatException('截止时间须在将来');
    await ChatStore(db).initialize();
    return db.transaction((tx) async {
      final id = await tx.insert('local_task', {
        ...fields,
        'created': now.millisecondsSinceEpoch,
        'state': 'pending',
      });
      await ChatStore.addCard(
        tx,
        key: 'task:$id',
        kind: 'task',
        body: input.title,
        reference: '$id',
      );
      return id;
    });
  }

  Future<void> edit(int id, TaskInput input) async {
    if (!input.due.isAfter(clock())) throw const FormatException('截止时间须在将来');
    final n = await db.update(
      'local_task',
      input.fields(),
      where: "id=? AND state IN ('pending','active','revision')",
      whereArgs: [id],
    );
    if (n != 1) throw StateError('任务状态已变化');
  }

  Future<void> changeState(int id, String state) async {
    const transitions = {
      'active': "('pending','revision')",
      'pending': "('active')",
      'cancelled': "('pending','active','revision','review')",
    };
    final allowed = transitions[state];
    if (allowed == null) throw const FormatException('未知操作');
    await refreshDay();
    final n = await db.update(
      'local_task',
      {'state': state},
      where: 'id=? AND state IN $allowed',
      whereArgs: [id],
    );
    if (n != 1) throw StateError('任务状态已变化');
  }

  Future<int> submit(
    int id,
    String note,
    int minutes, [
    Uint8List? photo,
  ]) async {
    final text = limited(note, 8000, '完成说明', required: photo == null);
    bounded(minutes, 0, 1440, '实际时长');
    if (photo != null &&
        (photo.length > 8 * 1024 * 1024 || !_imageSignature(photo))) {
      throw const FormatException('请选择 8 MB 以内的 PNG、JPEG 或 WebP');
    }
    return db.transaction((tx) async {
      final now = clock().millisecondsSinceEpoch;
      final n = await tx.update(
        'local_task',
        {'state': 'review'},
        where: "id=? AND due>=? AND state IN ('active','pending','revision')",
        whereArgs: [id, now],
      );
      if (n != 1) throw StateError('任务已截止或状态已变化');
      return tx.insert('task_proof', {
        'task': id,
        'note': text,
        'photo': photo,
        'actual_minutes': minutes,
        'created': now,
      });
    });
  }

  bool _imageSignature(Uint8List bytes) {
    bool at(int index, List<int> prefix) {
      if (bytes.length < index + prefix.length) return false;
      for (int i = 0; i < prefix.length; i++) {
        if (bytes[index + i] != prefix[i]) return false;
      }
      return true;
    }

    return at(0, [137, 80, 78, 71, 13, 10, 26, 10]) ||
        at(0, [255, 216, 255]) ||
        (at(0, [82, 73, 70, 70]) && at(8, [87, 69, 66, 80]));
  }

  Future<List<LocalRow>> proofs(int id) => db.rawQuery(
    'SELECT id,note,actual_minutes,created,decision,reviewer,comment,photo IS NOT NULL AS has_photo FROM task_proof WHERE task=? ORDER BY id DESC',
    [id],
  );
  Future<Uint8List?> proofImage(int proof) async =>
      (await db.query(
            'task_proof',
            columns: ['photo'],
            where: 'id=?',
            whereArgs: [proof],
          )).single['photo']
          as Uint8List?;

  Future<List<LocalRow>> rewardHistory() => db.rawQuery(
    'SELECT r.*,t.title FROM task_reward r JOIN local_task t ON t.id=r.task ORDER BY r.id DESC',
  );
  Future<List<LocalRow>> legacyReviews() => db.query(
    'legacy_task_review',
    orderBy: 'created DESC,id DESC',
    limit: 20,
  );
  Future<List<LocalRow>> legacyPoints() => db.query(
    'legacy_point_entry',
    orderBy: 'created DESC,id DESC',
    limit: 20,
  );
  Future<List<LocalRow>> badges() =>
      db.query('task_badge', orderBy: 'earned DESC');
  Future<LocalRow> metrics() async {
    await refreshDay();
    final today = await db.query(
      'local_task',
      where: 'day=?',
      whereArgs: [dayKey(clock())],
      orderBy: 'due,id',
    );
    int count(String kind, {bool done = false}) => today
        .where(
          (t) =>
              t['category'] == kind &&
              t['state'] != 'cancelled' &&
              (!done || t['state'] == 'done'),
        )
        .length;
    final points = (await db.rawQuery(
      'SELECT (SELECT COALESCE(SUM(points),0) FROM task_reward) + '
      '(SELECT COALESCE(SUM(delta),0) FROM legacy_point_entry) AS total',
    )).single['total'];
    final plan = await db.query(
      'task_plan',
      where: "state IN ('running','paused')",
      limit: 1,
    );
    final reward = await db.query(
      'task_reward',
      columns: ['reason'],
      orderBy: 'id DESC',
      limit: 1,
    );
    return {
      'studyDone': count('study', done: true),
      'studyTotal': count('study'),
      'fitnessDone': count('fitness', done: true),
      'fitnessTotal': count('fitness'),
      'points': points,
      'tasks': today
          .where((t) => t['state'] != 'cancelled')
          .map((t) => t['title'])
          .toList(),
      'plan': plan.isEmpty ? null : plan.first['name'],
      'lastReward': reward.isEmpty ? null : reward.first['reason'],
    };
  }

  Future<List<LocalRow>> summaries(int days) async {
    final now = clock().toLocal();
    final since = dayKey(
      DateTime(
        now.year,
        now.month,
        now.day - bounded(days, 1, 365, '统计天数') + 1,
      ),
    );
    return db.rawQuery(
      """SELECT t.day,t.category,COUNT(*) AS total,
      SUM(CASE WHEN t.state='done' THEN 1 ELSE 0 END) AS done,
      SUM(COALESCE(p.actual_minutes,0)) AS duration
      FROM local_task t LEFT JOIN task_proof p ON p.task=t.id AND p.decision='approve'
      WHERE t.day BETWEEN ? AND ? AND t.state!='cancelled'
      GROUP BY t.day,t.category ORDER BY t.day DESC,t.category""",
      [since, dayKey(now)],
    );
  }
}

class RewardEngine {
  final TaskStore store;
  RewardEngine(this.store);

  /// Called only from the local review confirmation. PRNG, limits and the
  /// cross-feature writes share the transaction that consumes this proof.
  Future<void> review(LocalRow command, {required bool imported}) async {
    const keys = {
      'action',
      'task_id',
      'proof_id',
      'decision',
      'reason',
      'points',
      'images',
      'minutes',
    };
    if (command.keys.toSet().difference(keys).isNotEmpty ||
        command.length != keys.length ||
        command['action'] != 'review_task' ||
        !{'approve', 'revise'}.contains(command['decision'])) {
      throw const FormatException('审核指令字段无效');
    }
    final taskId = bounded(command['task_id'], 1, 9007199254740991, '任务编号');
    final proofId = bounded(command['proof_id'], 1, 9007199254740991, '证明编号');
    final reason = limited(command['reason'], 4000, '审核意见');
    final approved = command['decision'] == 'approve';
    final db = store.db;
    await ChatStore(db).initialize();
    if (command['images'] is int && (command['images'] as int) > 0) {
      await VaultStore.ensureSchema(db);
    }
    if (command['minutes'] is int && (command['minutes'] as int) > 0) {
      await UsageStore(db).initialize();
    }
    await db.transaction((tx) async {
      final rows = await tx.query(
        'local_task',
        where: 'id=?',
        whereArgs: [taskId],
      );
      if (rows.isEmpty || rows.first['state'] != 'review') {
        throw StateError('任务未等待审核，或奖励已处理');
      }
      final task = rows.single;
      final points = bounded(
        command['points'],
        0,
        approved ? task['points'] as int : 0,
        '积分',
      );
      final images = bounded(
        command['images'],
        0,
        approved ? task['images'] as int : 0,
        '图片',
      );
      final minutes = bounded(
        command['minutes'],
        0,
        approved ? task['minutes'] as int : 0,
        '娱乐分钟',
      );
      final proofs = await tx.query(
        'task_proof',
        columns: ['id', 'decision'],
        where: 'task=?',
        whereArgs: [taskId],
        orderBy: 'id DESC',
        limit: 1,
      );
      if (proofs.isEmpty ||
          proofs.single['id'] != proofId ||
          proofs.single['decision'] != null) {
        throw StateError('提交版本已改变');
      }
      final now = store.clock();
      final source = 'task:$taskId:proof:$proofId';
      await tx.update(
        'task_proof',
        {
          'decision': command['decision'],
          'comment': reason,
          'reviewer': imported ? 'imported' : 'owner',
        },
        where: 'id=?',
        whereArgs: [proofId],
      );
      await tx.update(
        'local_task',
        {
          'state': approved ? 'done' : 'revision',
          'finished': approved ? now.millisecondsSinceEpoch : null,
        },
        where: 'id=?',
        whereArgs: [taskId],
      );
      if (approved) {
        if (images > 0) {
          await VaultStore.grant(
            tx,
            requestId: source,
            count: images,
            reason: reason,
          );
          await ChatStore.addCard(
            tx,
            key: 'reward:$source',
            kind: 'image_reward',
            body: '$images 张图片 · $reason',
            reference: source,
          );
        }
        if (minutes > 0) {
          await grantTaskTime(
            tx,
            source: source,
            target: task['pool'] as String,
            minutes: minutes,
            tomorrow: task['tomorrow'] == 1,
            now: now,
          );
        }
        await tx.insert('task_reward', {
          'task': taskId,
          'proof': proofId,
          'points': points,
          'images': images,
          'minutes': minutes,
          'pool': task['pool'],
          'tomorrow': task['tomorrow'],
          'reason': reason,
          'created': now.millisecondsSinceEpoch,
        });
        final done =
            (await tx.rawQuery('SELECT COUNT(*) AS n FROM task_reward'))
                    .single['n']
                as int;
        for (final milestone in [1, 10, 50, 100]) {
          if (done >= milestone) {
            await tx.insert('task_badge', {
              'id': 'tasks-$milestone',
              'title': '累计完成 $milestone 项任务',
              'earned': now.millisecondsSinceEpoch,
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        }
      }
      await ChatStore.addCard(
        tx,
        key: 'review:$source',
        kind: 'review',
        body: "${task['title']} · ${approved ? '已完成' : '需要重新提交'}\n$reason",
        reference: '$taskId',
      );
    });
  }
}

class PlanStore {
  final TaskStore owner;
  PlanStore(this.owner);
  Database get db => owner.db;
  int get now => owner.clock().millisecondsSinceEpoch;
  Future<List<LocalRow>> list() => db.query('task_plan', orderBy: 'id DESC');
  int elapsed(LocalRow p, int at) {
    final base = p['accrued_ms'] as int;
    final resumed = p['resumed'] as int?;
    return base + (resumed == null || at < resumed ? 0 : at - resumed);
  }

  Future<void> start(String name, int minutes) async {
    final stamp = now;
    await db.transaction((tx) async {
      if ((await tx.query(
        'task_plan',
        where: "state IN ('running','paused')",
        limit: 1,
      )).isNotEmpty) {
        throw StateError('请先结束当前计划');
      }
      await tx.insert('task_plan', {
        'name': limited(name, 200, '名称'),
        'started': stamp,
        'target_ms': bounded(minutes, 1, 10080, '时长') * 60000,
        'resumed': stamp,
        'state': 'running',
      });
    });
  }

  Future<void> change(int id, String action) => db.transaction((tx) async {
    final row = (await tx.query(
      'task_plan',
      where: 'id=?',
      whereArgs: [id],
    )).single;
    final stamp = now;
    final state = row['state'];
    final String next;
    if (action == 'pause' && state == 'running') {
      next = 'paused';
    } else if (action == 'resume' && state == 'paused') {
      next = 'running';
    } else if (action == 'end' && (state == 'running' || state == 'paused')) {
      next = 'ended';
    } else {
      throw StateError('计划状态已变化');
    }
    await tx.update(
      'task_plan',
      {
        'state': next,
        'resumed': next == 'running' ? stamp : null,
        'accrued_ms': elapsed(row, stamp),
        'ended': next == 'ended' ? stamp : null,
      },
      where: 'id=?',
      whereArgs: [id],
    );
  });
  Future<void> suggest(int id, int minutes, String reason) =>
      db.transaction((tx) async {
        if ((await tx.query(
          'task_plan',
          where: "id=? AND state!='ended'",
          whereArgs: [id],
        )).isEmpty) {
          throw StateError('计划已结束');
        }
        await tx.insert('task_plan_suggestion', {
          'plan': id,
          'minutes': bounded(minutes, 1, 10080, '建议时长'),
          'reason': limited(reason, 4000, '理由'),
          'state': 'pending',
        });
      });
  Future<void> decide(int id, bool accept) => db.transaction((tx) async {
    final suggestions = await tx.query(
      'task_plan_suggestion',
      where: "id=? AND state='pending'",
      whereArgs: [id],
    );
    if (suggestions.isEmpty) throw StateError('建议已经处理');
    final s = suggestions.single;
    if (accept) {
      final updated = await tx.update(
        'task_plan',
        {'target_ms': (s['minutes'] as int) * 60000},
        where: "id=? AND state!='ended'",
        whereArgs: [s['plan']],
      );
      if (updated != 1) throw StateError('计划已结束');
    }
    await tx.update(
      'task_plan_suggestion',
      {'state': accept ? 'accepted' : 'rejected'},
      where: 'id=?',
      whereArgs: [id],
    );
  });
}

typedef StudyResponse = ({int id, String text});
typedef StudyCorrection = ({String prompt, String answer, String note});
typedef FormalExamScore = ({
  int correct,
  int total,
  List<StudyCorrection> corrections,
});

class FormalExamOverview {
  const FormalExamOverview({
    this.active,
    this.finished,
    this.missing = const [],
  });

  final FormalExamProgress? active;
  final FormalExamProgress? finished;
  final List<String> missing;
}

class FormalExamProgress {
  const FormalExamProgress({
    required this.id,
    required this.total,
    this.answered = 0,
    this.correct,
  });

  final int id;
  final int total;
  final int answered;
  final int? correct;
}

class FormalExamPaper {
  const FormalExamPaper({
    required this.id,
    required this.state,
    required this.questions,
    this.correct,
    this.total,
  });

  final int id;
  final String state;
  final int? correct;
  final int? total;
  final List<FormalExamQuestion> questions;

  bool get finished => state == 'finished';

  int get resumeIndex {
    final unanswered = questions.indexWhere(
      (question) => question.response.isEmpty,
    );
    return unanswered < 0 ? questions.length - 1 : unanswered;
  }
}

class FormalExamQuestion {
  const FormalExamQuestion({
    required this.position,
    required this.section,
    required this.kind,
    required this.itemId,
    required this.prompt,
    required this.response,
    this.answer,
    this.note,
  });

  final int position;
  final String section;
  final String kind;
  final int itemId;
  final String prompt;
  final String response;
  final String? answer;
  final String? note;

  bool get listening => kind == 'listening';

  bool get showsCorrection =>
      answer != null && !StudyStore.sameAnswer(response, answer!);

  FormalExamQuestion copyWith({String? response}) => FormalExamQuestion(
    position: position,
    section: section,
    kind: kind,
    itemId: itemId,
    prompt: prompt,
    response: response ?? this.response,
    answer: answer,
    note: note,
  );
}

class StudyStore {
  final TaskStore owner;
  StudyStore(this.owner);
  static const mockLength = 20;

  // Fixed local N1 paper: language knowledge, then reading, then listening.
  static const formalSectionTitles = {
    'language': '语言知识',
    'reading': '阅读',
    'listening': '听力',
  };
  static const formalSectionOrder = ['language', 'reading', 'listening'];
  static const formalExamSlots = <({String section, String kind, int count})>[
    (section: 'language', kind: 'vocabulary', count: 4),
    (section: 'language', kind: 'grammar', count: 3),
    (section: 'language', kind: 'ordering', count: 2),
    (section: 'reading', kind: 'reading', count: 3),
    (section: 'listening', kind: 'listening', count: 3),
  ];
  static int get formalExamLength =>
      formalExamSlots.fold<int>(0, (total, slot) => total + slot.count);

  static bool sameAnswer(String response, String answer) =>
      response.trim() == answer.trim();
  // Small rows keep large WAV files within Android's CursorWindow row limit.
  static const _audioChunkSize = 64 * 1024;
  static Map<String, String> definition(Object? item) {
    if (item is! Map ||
        !studyKinds.containsKey(item['kind']) ||
        item.keys.any(
          (k) => !{'kind', 'prompt', 'answer', 'note'}.contains(k),
        )) {
      throw const FormatException('学习资料格式无效');
    }
    return {
      'kind': item['kind'] as String,
      'prompt': limited(item['prompt'], 8000, '题干'),
      'answer': limited(item['answer'], 4000, '参考答案'),
      'note': limited(item['note'] ?? '', 8000, '解析', required: false),
    };
  }

  Future<int> importJson(String source) async {
    if (source.length > 2 * 1024 * 1024) {
      throw const FormatException('资料文件超过 2 MB');
    }
    final items = jsonDecode(source);
    if (items is! List || items.isEmpty || items.length > 2000) {
      throw const FormatException('每次可导入 1 到 2000 道题');
    }
    return owner.db.transaction((tx) async {
      var count = 0;
      for (final item in items) {
        final row = {...definition(item), 'next_ms': 0};
        await tx.rawInsert(
          'INSERT OR IGNORE INTO study_item(kind,prompt,answer,note,next_ms) VALUES (?,?,?,?,?)',
          row.values.toList(),
        );
        count +=
            (await tx.rawQuery('SELECT changes() AS n')).single['n'] as int;
      }
      return count;
    });
  }

  Future<List<LocalRow>> queue({bool mistakes = false}) => owner.db.query(
    'study_item',
    where: mistakes ? 'errors>0' : 'next_ms<=?',
    whereArgs: mistakes ? null : [owner.clock().millisecondsSinceEpoch],
    orderBy: 'next_ms,id',
    limit: 100,
  );

  Future<LocalRow?> nextListening() async => (await owner.db.query(
    'study_item',
    where: "kind='listening'",
    orderBy: 'next_ms,id',
    limit: 1,
  )).firstOrNull;

  Future<ListeningClip?> listeningAudio(int question) =>
      readListeningAudio(owner.db, question);

  static Future<ListeningClip?> readListeningAudio(
    DatabaseExecutor db,
    int question,
  ) async {
    final rows = await db.query(
      'study_audio',
      columns: ['part', 'wav'],
      where: 'item=?',
      whereArgs: [question],
      orderBy: 'part',
    );
    if (rows.isEmpty) return null;
    final bytes = BytesBuilder(copy: false);
    for (final (index, row) in rows.indexed) {
      final chunk = row['wav'];
      if (row['part'] != index ||
          chunk is! Uint8List ||
          (index != rows.length - 1 && chunk.length != _audioChunkSize)) {
        throw const FormatException('本地听力音频损坏，请重新导入。');
      }
      bytes.add(chunk);
    }
    return ListeningClip.read(bytes.takeBytes());
  }

  Future<ListeningClip> attachListeningAudio(
    int question,
    Uint8List bytes,
  ) async {
    final clip = ListeningClip.read(bytes);
    await owner.db.transaction((tx) async {
      await checkListeningQuestion(tx, question);
      await tx.delete('study_audio', where: 'item=?', whereArgs: [question]);
      final batch = tx.batch();
      for (var start = 0; start < bytes.length; start += _audioChunkSize) {
        batch.insert('study_audio', {
          'item': question,
          'part': start ~/ _audioChunkSize,
          'wav': Uint8List.sublistView(
            bytes,
            start,
            min(start + _audioChunkSize, bytes.length),
          ),
        });
      }
      await batch.commit(noResult: true);
    });
    return clip;
  }

  static Future<void> checkListeningQuestion(
    DatabaseExecutor db,
    int id,
  ) async {
    if ((await db.query(
      'study_item',
      columns: ['id'],
      where: "id=? AND kind='listening'",
      whereArgs: [id],
      limit: 1,
    )).isEmpty) {
      throw const FormatException('听力题已不存在或题型不符。');
    }
  }

  Future<bool> answer(int id, String input) => owner.db.transaction((tx) async {
    final q = (await tx.query(
      'study_item',
      where: 'id=?',
      whereArgs: [id],
    )).single;
    final response = limited(input, 4000, '答案');
    return _recordAnswer(tx, q, response, owner.clock());
  });

  Future<List<LocalRow>> mockQuestions() => owner.db.query(
    'study_item',
    columns: ['id', 'prompt'],
    where: "kind='mock'",
    orderBy: 'next_ms,id',
    limit: mockLength,
  );

  Future<List<StudyCorrection>> gradeMock(List<StudyResponse> responses) async {
    final ids = responses.map((item) => item.id).toSet();
    if (ids.isEmpty ||
        ids.length != responses.length ||
        ids.length > mockLength) {
      throw const FormatException('模拟测试题目无效。');
    }
    return owner.db.transaction((tx) async {
      final placeholders = List.filled(ids.length, '?').join(',');
      final questions = await tx.query(
        'study_item',
        where: "kind='mock' AND id IN ($placeholders)",
        whereArgs: ids.toList(),
      );
      if (questions.length != ids.length) {
        throw const FormatException('题库已变化，请重新开始模拟测试。');
      }
      final byId = {for (final item in questions) item['id']: item};
      final corrections = <StudyCorrection>[];
      final now = owner.clock();
      for (final response in responses) {
        final text = limited(response.text, 4000, '答案', required: false);
        final question = byId[response.id]!;
        if (!await _recordAnswer(tx, question, text, now)) {
          corrections.add((
            prompt: question['prompt'] as String,
            answer: question['answer'] as String,
            note: question['note'] as String,
          ));
        }
      }
      return corrections;
    });
  }

  Future<List<String>> _formalGaps(DatabaseExecutor db) async {
    final missing = <String>[];
    for (final slot in formalExamSlots) {
      final count =
          (await db.rawQuery(
                'SELECT COUNT(*) AS n FROM study_item WHERE kind=?',
                [slot.kind],
              )).single['n']
              as int;
      if (count < slot.count) {
        missing.add('${studyKinds[slot.kind]} ${slot.count - count} 题');
      }
    }
    return missing;
  }

  Future<FormalExamOverview> formalExamOverview() async {
    final missing = await _formalGaps(owner.db);
    final active = (await owner.db.query(
      'study_exam',
      where: "state='active'",
      limit: 1,
    )).firstOrNull;
    final finished = (await owner.db.query(
      'study_exam',
      where: "state='finished'",
      orderBy: 'finished DESC, id DESC',
      limit: 1,
    )).firstOrNull;
    return FormalExamOverview(
      active: await _formalProgress(active),
      finished: await _formalProgress(finished),
      missing: missing,
    );
  }

  Future<FormalExamProgress?> _formalProgress(LocalRow? exam) async {
    if (exam == null) return null;
    final id = exam['id'] as int;
    final storedTotal = exam['total'] as int?;
    final total =
        storedTotal ??
        (await owner.db.rawQuery(
              'SELECT COUNT(*) AS n FROM study_exam_item WHERE exam=?',
              [id],
            )).single['n']
            as int;
    final answered =
        (await owner.db.rawQuery(
              "SELECT COUNT(*) AS n FROM study_exam_item WHERE exam=? AND response<>''",
              [id],
            )).single['n']
            as int;
    return FormalExamProgress(
      id: id,
      total: total,
      answered: answered,
      correct: exam['correct'] as int?,
    );
  }

  Future<int> startFormalExam() => owner.db.transaction((tx) async {
    final active = await tx.query(
      'study_exam',
      columns: ['id'],
      where: "state='active'",
      limit: 1,
    );
    if (active.isNotEmpty) return active.single['id'] as int;
    final missing = await _formalGaps(tx);
    if (missing.isNotEmpty) {
      throw FormatException('正式模拟尚未开始。还需要${missing.join('、')}。');
    }
    final chosen = <({String section, int item})>[];
    for (final slot in formalExamSlots) {
      final rows = await tx.query(
        'study_item',
        columns: ['id'],
        where: 'kind=?',
        whereArgs: [slot.kind],
        orderBy: 'id',
        limit: slot.count,
      );
      for (final row in rows) {
        chosen.add((section: slot.section, item: row['id'] as int));
      }
    }
    if (chosen.length != formalExamLength) {
      throw const FormatException('正式模拟题目不完整。');
    }
    final id = await tx.insert('study_exam', {
      'started': owner.clock().millisecondsSinceEpoch,
      'state': 'active',
    });
    for (final (index, row) in chosen.indexed) {
      await tx.insert('study_exam_item', {
        'exam': id,
        'position': index,
        'section': row.section,
        'item': row.item,
        'response': '',
      });
    }
    return id;
  });

  Future<FormalExamPaper> formalExamPaper(int id) async {
    final exams = await owner.db.query(
      'study_exam',
      where: 'id=?',
      whereArgs: [id],
      limit: 1,
    );
    if (exams.isEmpty) throw const FormatException('正式模拟不存在。');
    return _formalPaper(owner.db, exams.single);
  }

  Future<FormalExamPaper> _formalPaper(
    DatabaseExecutor db,
    LocalRow exam,
  ) async {
    final id = exam['id'] as int;
    final rows = await db.rawQuery(
      '''
      SELECT e.position AS position, e.section AS section, e.response AS response,
             q.id AS item_id, q.kind AS kind, q.prompt AS prompt,
             q.answer AS answer, q.note AS note
      FROM study_exam_item e
      JOIN study_item q ON q.id=e.item
      WHERE e.exam=?
      ORDER BY e.position
      ''',
      [id],
    );
    if (rows.length != formalExamLength) {
      throw const FormatException('正式模拟题目不完整。');
    }
    final finished = exam['state'] == 'finished';
    return FormalExamPaper(
      id: id,
      state: exam['state'] as String,
      correct: exam['correct'] as int?,
      total: exam['total'] as int?,
      questions: [
        for (final row in rows)
          FormalExamQuestion(
            position: row['position'] as int,
            section: row['section'] as String,
            kind: row['kind'] as String,
            itemId: row['item_id'] as int,
            prompt: row['prompt'] as String,
            response: row['response'] as String,
            answer: finished ? row['answer'] as String : null,
            note: finished ? row['note'] as String : null,
          ),
      ],
    );
  }

  Future<void> saveFormalResponse(int examId, int position, String text) async {
    final response = limited(text, 4000, '答案', required: false);
    final updated = await owner.db.rawUpdate(
      '''
      UPDATE study_exam_item SET response=?
      WHERE exam=? AND position=? AND EXISTS (
        SELECT 1 FROM study_exam WHERE id=? AND state='active'
      )
      ''',
      [response, examId, position, examId],
    );
    if (updated == 1) return;
    final rows = await owner.db.query(
      'study_exam',
      columns: ['state'],
      where: 'id=?',
      whereArgs: [examId],
      limit: 1,
    );
    if (rows.isEmpty) throw const FormatException('正式模拟不存在。');
    if (rows.single['state'] == 'finished') return;
    throw const FormatException('无法保存正式模拟答案。');
  }

  Future<FormalExamScore> finishFormalExam(int id) =>
      owner.db.transaction((tx) async {
        final exams = await tx.query(
          'study_exam',
          where: 'id=?',
          whereArgs: [id],
          limit: 1,
        );
        if (exams.isEmpty) throw const FormatException('正式模拟不存在。');
        final exam = exams.single;
        if (exam['state'] == 'finished') {
          final corrections = await _scoreFormalExam(tx, id, record: false);
          return (
            correct: exam['correct'] as int,
            total: exam['total'] as int,
            corrections: corrections,
          );
        }
        if (exam['state'] != 'active') {
          throw const FormatException('正式模拟状态无效。');
        }
        final corrections = await _scoreFormalExam(tx, id, record: true);
        final total = formalExamLength;
        final correct = total - corrections.length;
        final updated = await tx.update(
          'study_exam',
          {
            'state': 'finished',
            'finished': owner.clock().millisecondsSinceEpoch,
            'correct': correct,
            'total': total,
          },
          where: "id=? AND state='active'",
          whereArgs: [id],
        );
        if (updated != 1) throw StateError('正式模拟已结束。');
        return (correct: correct, total: total, corrections: corrections);
      });

  Future<List<StudyCorrection>> _scoreFormalExam(
    Transaction tx,
    int id, {
    required bool record,
  }) async {
    final rows = await tx.rawQuery(
      '''
      SELECT q.id AS id, q.prompt AS prompt, q.answer AS answer, q.note AS note,
             q.streak AS streak, q.errors AS errors, e.response AS response
      FROM study_exam_item e
      JOIN study_item q ON q.id=e.item
      WHERE e.exam=?
      ORDER BY e.position
      ''',
      [id],
    );
    if (rows.length != formalExamLength) {
      throw const FormatException('正式模拟题目不完整。');
    }
    final corrections = <StudyCorrection>[];
    final now = owner.clock();
    for (final row in rows) {
      final response = limited(row['response'], 4000, '答案', required: false);
      final accepted = record
          ? await _recordAnswer(tx, row, response, now)
          : sameAnswer(response, row['answer'] as String);
      if (!accepted) {
        corrections.add((
          prompt: row['prompt'] as String,
          answer: row['answer'] as String,
          note: row['note'] as String,
        ));
      }
    }
    return corrections;
  }

  Future<List<LocalRow>> summary() {
    final now = owner.clock().toLocal();
    final today = DateTime(now.year, now.month, now.day);
    final since = DateTime(now.year, now.month, now.day - 6);
    return owner.db.rawQuery(
      '''
      SELECT q.kind, COUNT(*) AS total, SUM(a.correct) AS correct,
        SUM(CASE WHEN a.created >= ? THEN 1 ELSE 0 END) AS today_total,
        SUM(CASE WHEN a.created >= ? THEN a.correct ELSE 0 END) AS today_correct
      FROM study_attempt a JOIN study_item q ON q.id=a.item
      WHERE a.created BETWEEN ? AND ? GROUP BY q.kind ORDER BY q.kind
    ''',
      [
        today.millisecondsSinceEpoch,
        today.millisecondsSinceEpoch,
        since.millisecondsSinceEpoch,
        now.millisecondsSinceEpoch,
      ],
    );
  }

  Future<bool> _recordAnswer(
    Transaction tx,
    LocalRow q,
    String response,
    DateTime now,
  ) async {
    final correct = sameAnswer(response, q['answer'] as String);
    final streak = correct ? (q['streak'] as int) + 1 : 0;
    const intervals = [1, 3, 7, 14, 30];
    final due = now.add(
      correct
          ? Duration(days: intervals[(streak - 1).clamp(0, 4)])
          : const Duration(minutes: 10),
    );
    await tx.insert('study_attempt', {
      'item': q['id'],
      'correct': correct ? 1 : 0,
      'created': now.millisecondsSinceEpoch,
      'response': response,
    });
    await tx.update(
      'study_item',
      {
        'streak': streak,
        'errors': correct ? 0 : (q['errors'] as int) + 1,
        'next_ms': due.millisecondsSinceEpoch,
      },
      where: 'id=?',
      whereArgs: [q['id']],
    );
    return correct;
  }
}
