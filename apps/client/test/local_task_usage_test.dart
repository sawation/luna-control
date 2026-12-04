import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/bedtime/scheduler.dart';
import 'package:luna_control/v4/chat/store.dart';
import 'package:luna_control/v4/day_summary.dart';
import 'package:luna_control/v4/tasks/store.dart';
import 'package:luna_control/v4/usage/rewards.dart' show applyAdjustment;
import 'package:luna_control/v4/usage/store.dart';
import 'package:luna_control/v4/usage/time_review.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;
  late DateTime now;
  late TaskStore tasks;
  late UsageStore usage;

  setUp(() async {
    db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    now = DateTime(2026, 12, 3, 23, 58);
    tasks = TaskStore(db, clock: () => now);
    usage = UsageStore(db);
    await tasks.initialize();
    await usage.initialize();
  });

  tearDown(() => db.close());

  test('local recap waits for the configured day boundary and survives restart once', () async {
    await usage.configure(
      reset: 240,
      rewardCap: 60,
      deductCap: 20,
      exempt: false,
    );
    await usage.savePool('fun', '影音', 60, 0);
    await usage.setEnabled(true, now);
    await usage.manage('player', '播放器', 'fun', now);
    final from = now.millisecondsSinceEpoch;
    now = now.add(const Duration(minutes: 5));
    final to = now.millisecondsSinceEpoch;
    await usage.ingest(from, to, [
      {'id': 'player', 'start': from, 'end': to},
    ]);
    final summary = DaySummary(db);
    await summary.deliver(now);
    final chat = ChatStore(db);
    expect(await chat.messages(eventThread), isEmpty);
    now = DateTime(2026, 12, 4, 4);
    await summary.deliver(now);
    await DaySummary(db).deliver(now);
    final message = (await chat.messages(eventThread)).single;
    expect(message['body'], contains('2026-12-03 每日总结'));
    expect(message['body'], contains('已记录的娱乐使用 · 5 分钟'));
  });

  test(
    'bedtime recap is opt-in, follows the quota boundary and excludes reasons',
    () async {
      await usage.configure(
        reset: 240,
        rewardCap: 60,
        deductCap: 20,
        exempt: false,
      );
      final bedtime = BedtimeScheduler(db);
      await bedtime.initialize();
      await bedtime.configure(
        enabled: true,
        rules: {DateTime.thursday: BedtimeScheduler.example},
      );
      await bedtime.request(now, reason: '自愿填写的私人原因');
      await bedtime.safetyExit(DateTime(2026, 12, 4, 0, 5));
      final beforeReset = DateTime(2026, 12, 3, 4);
      final afterReset = DateTime(2026, 12, 4, 4);
      expect(await BedtimeScheduler.recap(db, beforeReset, afterReset), isNull);
      await bedtime.includeInRecap(true);
      await db.insert('bedtime_audit', {
        'session': 'next-day',
        'action': 'request',
        'recorded': afterReset.millisecondsSinceEpoch,
      });
      await DaySummary(db).deliver(afterReset);
      final summary = (await ChatStore(db).messages(eventThread))
          .single['body'];
      expect(summary, contains('1 次普通解除申请，1 次解除'));
      expect(summary, isNot(contains('自愿填写的私人原因')));
    },
  );

  test(
    'AI time-review preview is bounded to one request and reply applies once',
    () async {
      await usage.configure(
        reset: 0,
        rewardCap: 15,
        deductCap: 5,
        exempt: false,
      );
      await usage.savePool('fun', '影音', 30, 0);
      await usage.request('fun', 5, '另一个申请的内容', now);
      final id = await usage.request('fun', 20, '完成练习', now);
      final chat = ChatStore(db);
      await chat.initialize();
      final persona = await chat.savePersona({
        'name': 'Luna',
        'time': '根据正确率审批',
      });
      await chat.selectPersona(persona);
      await chat.saveMemory('用户偏好', '保留在本地的记忆', '私用');

      final input = await makeTimeReviewRequest(usage, id, now);
      expect(input.allowTransfer, isFalse);
      expect(input.persona, '根据正确率审批');
      expect(input.message, contains('"maximum_approvable_minutes": 15'));
      expect(input.message, contains('完成练习'));
      expect(input.message, isNot(contains('另一个申请的内容')));
      expect(input.message, isNot(contains('保留在本地的记忆')));

      await expectLater(
        readTimeReview(Stream.value('{"request_id":"elsewhere"}'), id),
        throwsFormatException,
      );
      final reply = Stream.fromIterable([
        '{"action":"review_app_time_request","request_id":"$id",',
        '"decision":"partial_approve","approved_minutes":10,"reason":"允许十分钟"}',
      ]);
      final proposal = await readTimeReview(reply, id);
      expect((await usage.balances(now)).single['bonus'], 0);
      await usage.review(proposal, now);
      expect((await usage.balances(now)).single['bonus'], 10);
      await expectLater(usage.review(proposal, now), throwsFormatException);
      await expectLater(
        makeTimeReviewRequest(usage, id, now),
        throwsFormatException,
      );
    },
  );

  test(
    'N1 mock grades a complete submission locally and rolls back bad input',
    () async {
      final study = StudyStore(tasks);
      await study.importJson('''
      [{"kind":"mock","prompt":"試験一","answer":"一"},
       {"kind":"mock","prompt":"試験二","answer":"二","note":"第二問"},
       {"kind":"vocabulary","prompt":"独学","answer":"どくがく"}]
    ''');
      final questions = await study.mockQuestions();
      expect(questions.map((question) => question['prompt']), ['試験一', '試験二']);
      expect(
        questions.every((question) => !question.containsKey('answer')),
        isTrue,
      );
      final first = questions.first['id'] as int;
      final second = questions.last['id'] as int;
      await expectLater(
        study.gradeMock([
          (id: first, text: '一'),
          (id: second, text: 'x' * 4001),
        ]),
        throwsFormatException,
      );
      expect(await study.summary(), isEmpty);
      expect(
        await study.gradeMock([(id: first, text: '一'), (id: second, text: '')]),
        [(prompt: '試験二', answer: '二', note: '第二問')],
      );
      final result = (await study.summary()).single;
      expect(result['today_correct'], 1);
      expect(result['today_total'], 2);
      expect((await study.queue(mistakes: true)).single['id'], second);
      now = now.add(const Duration(minutes: 5));
      final daily = (await study.summary()).single;
      expect(daily['today_total'], 0);
      expect(daily['total'], 2);
    },
  );

  test(
    'task proof is consumed once and grants points and minutes transactionally',
    () async {
      await usage.savePool('fun', '娱乐', 40, 5);
      final id = await tasks.create(
        TaskInput(
          title: 'N1 模拟题',
          category: 'study',
          due: now.add(const Duration(hours: 1)),
          points: 5,
          minutes: 10,
          pool: 'fun',
        ),
      );
      final proof = await tasks.submit(id, '今天完成模拟练习', 35);
      final command = <String, Object?>{
        'action': 'review_task',
        'task_id': id,
        'proof_id': proof,
        'decision': 'approve',
        'reason': '已看过记录',
        'points': 5,
        'images': 0,
        'minutes': 10,
      };
      final engine = RewardEngine(tasks);
      await engine.review(command, imported: true);
      await expectLater(
        engine.review(command, imported: true),
        throwsStateError,
      );
      expect((await tasks.metrics())['points'], 5);
      expect((await usage.balances(now)).single['bonus'], 10);
      expect(await ChatStore(db).messages(eventThread), hasLength(2));
    },
  );

  test('virtual timer survives a new store and excludes paused time', () async {
    final plan = PlanStore(tasks);
    await plan.start('语法', 30);
    final id = (await plan.list()).single['id'] as int;
    now = now.add(const Duration(minutes: 5));
    await plan.change(id, 'pause');
    now = now.add(const Duration(minutes: 20));
    final reopened = PlanStore(TaskStore(db, clock: () => now));
    expect(
      reopened.elapsed((await reopened.list()).single, reopened.now),
      300000,
    );
    await reopened.change(id, 'resume');
    now = now.add(const Duration(minutes: 10));
    expect(
      reopened.elapsed((await reopened.list()).single, reopened.now),
      900000,
    );
  });

  test(
    'usage intervals split across midnight, and replay applies once',
    () async {
      await usage.savePool('fun', '娱乐', 60, 5);
      await usage.setEnabled(true, now);
      await usage.manage('player', 'Player', 'fun', now);
      final from = now.millisecondsSinceEpoch;
      final to = now.add(const Duration(minutes: 5)).millisecondsSinceEpoch;
      final samples = [
        {'id': 'player', 'start': from, 'end': to},
      ];
      await usage.ingest(from, to, samples);
      await usage.ingest(from, to, samples);
      final rows = await db.query('usage_daily', orderBy: 'day');
      expect(rows.map((r) => r['used_ms']), [120000, 180000]);
      final graph = await usage.recentDays(
        DateTime.fromMillisecondsSinceEpoch(to),
      );
      expect(graph.map((day) => day['used']), [0, 0, 0, 0, 0, 120000, 180000]);
      expect(graph.last['day'], '2026-12-04');
    },
  );

  test('time review supports partial approval and rejects duplicate or excessive grants', () async {
    await usage.savePool('fun', '娱乐', 20, 15);
    final id = await usage.request('fun', 25, '复习完毕', now);
    final proposal = <String, Object?>{
      'action': 'review_app_time_request',
      'request_id': id,
      'decision': 'partial_approve',
      'approved_minutes': 12,
      'reason': '完成部分训练',
    };
    await usage.review(proposal, now);
    await expectLater(usage.review(proposal, now), throwsFormatException);
    expect((await usage.balances(now)).single['bonus'], 12);
    await expectLater(
      db.transaction(
        (tx) => applyAdjustment(
          tx,
          source: 'daily',
          target: 'fun',
          minutes: -6,
          tomorrow: true,
          now: now,
          reason: '超出最低额度',
        ),
      ),
      throwsFormatException,
    );
    expect(await db.query('usage_adjustment'), hasLength(1));
  });
}
