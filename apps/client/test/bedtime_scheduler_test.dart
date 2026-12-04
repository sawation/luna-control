import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/bedtime/goodnight.dart';
import 'package:luna_control/v4/bedtime/scheduler.dart';
import 'package:luna_control/v4/chat/store.dart';
import 'package:luna_control/v4/providers.dart';
import 'package:luna_control/v4/tasks/store.dart';
import 'package:luna_control/v4/usage/store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _LocalGoodnightFixture extends AIProvider {
  int calls = 0;
  bool fails = false;
  @override
  String get id => 'fixture';
  @override
  String get name => '本地测试';
  @override
  String get status => 'offline';
  @override
  Stream<String> streamReply(AIRequest request) async* {
    calls++;
    if (fails) throw const ProviderError('暂时无额度');
    yield '好了，今天先休息。';
  }
}

void main() {
  sqfliteFfiInit();
  late Directory directory;
  late Database db;
  late BedtimeScheduler scheduler;

  Future<void> open() async {
    db = await databaseFactoryFfiNoIsolate.openDatabase(
      '${directory.path}/bedtime.sqlite',
    );
    scheduler = BedtimeScheduler(db);
    await scheduler.initialize();
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('luna-bedtime-test');
    await open();
  });
  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  test(
    'goodnight preview only contains selected bounded local fields',
    () async {
      final now = DateTime(2026, 12, 4, 22);
      final chat = ChatStore(db);
      await chat.initialize();
      final persona = await chat.savePersona({'name': '晚安测试', 'style': '平和自然'});
      await chat.selectPersona(persona);
      await chat.saveMemory('用户偏好', '授权之外的记忆', '隐私');
      final message = await chat.saveMessage(
        2,
        List.filled(200, '甲').join(),
        role: 'user',
        state: 'saved',
      );
      await chat.finishReply(2, message, '只收录授权文字', 'manual');
      final hiddenThread = await chat.newThread('另一会话');
      await chat.saveMessage(
        hiddenThread,
        '授权之外的会话',
        role: 'user',
        state: 'saved',
      );
      final tasks = TaskStore(db, clock: () => now);
      await tasks.initialize();
      final done = await tasks.create(
        TaskInput(
          title: '今日完成项目',
          category: 'study',
          due: now.add(const Duration(hours: 1)),
        ),
      );
      await db.update(
        'local_task',
        {'state': 'done'},
        where: 'id=?',
        whereArgs: [done],
      );
      await tasks.create(
        TaskInput(
          title: '次日练习项目',
          category: 'study',
          due: now.add(const Duration(days: 1)),
        ),
      );
      final usage = UsageStore(db);
      await usage.initialize();
      await db.insert('usage_daily', {
        'day': await usage.today(now),
        'pool': 'pool',
        'app': 'private.id',
        'used_ms': 720000,
        'last_seen': 0,
      });

      final blank = await prepareGoodnightRequest(db, now, {});
      expect(blank.context, isEmpty);
      expect(blank.history, isEmpty);
      final selective = await prepareGoodnightRequest(db, now, {
        GoodnightSource.tomorrow,
      });
      expect(selective.tasks.single, contains('次日练习项目'));
      expect(selective.persona, isEmpty);
      expect(selective.history, isEmpty);
      final input = await prepareGoodnightRequest(
        db,
        now,
        GoodnightSource.values.toSet(),
      );
      expect(input.persona, contains('平和自然'));
      expect(
        input.tasks,
        containsAll([
          contains('学习完成 1 项'),
          contains('今日完成项目'),
          contains('12 分钟'),
        ]),
      );
      expect(input.history, hasLength(2));
      expect(input.history.first.text, hasLength(180));
      final preview = ManualProvider.exportRequest(input);
      expect(preview, isNot(contains('授权之外')));
      expect(preview, isNot(contains('private.id')));
      expect(input.allowTransfer, isFalse);
    },
  );

  test('anticipation is deduplicated and goodnight fallback never invokes without consent', () async {
    final friday = DateTime(2026, 12, 4, 23, 15);
    await scheduler.configure(
      enabled: true,
      remindMinutes: 15,
      rules: {DateTime.friday: BedtimeScheduler.example},
    );
    expect(
      await scheduler.takeWarning(friday.subtract(const Duration(seconds: 1))),
      isNull,
    );
    final window = (await scheduler.takeWarning(friday))!;
    expect(
      await scheduler.takeWarning(friday.add(const Duration(minutes: 1))),
      isNull,
    );
    final fixture = _LocalGoodnightFixture();
    final request = AIRequest(message: '合成的晚安资料');
    expect(await cacheGoodnight(scheduler, window, fixture, request), isFalse);
    expect(fixture.calls, 0);
    expect(await scheduler.goodnight(window), BedtimeScheduler.localGoodnight);
    fixture.fails = true;
    expect(
      await cacheGoodnight(
        scheduler,
        window,
        fixture,
        request.approvedForTransfer(),
      ),
      isFalse,
    );
    expect(await scheduler.goodnight(window), BedtimeScheduler.localGoodnight);
    fixture.fails = false;
    expect(
      await cacheGoodnight(
        scheduler,
        window,
        fixture,
        request.approvedForTransfer(),
      ),
      isTrue,
    );
    fixture.fails = true;
    expect(
      await cacheGoodnight(
        scheduler,
        window,
        fixture,
        request.approvedForTransfer(),
      ),
      isFalse,
    );
    expect(await scheduler.goodnight(window), '好了，今天先休息。');
  });

  test(
    'weekday anchoring, midnight, weekend, rest, whitelist and protection',
    () async {
      final friday = DateTime(2026, 12, 4);
      await scheduler.setTarget('game', managed: true);
      await scheduler.setTarget('alarm', managed: true);
      expect(
        await scheduler.restricts(
          'game',
          DateTime(2026, 12, 4, 23, 45),
          eligible: true,
        ),
        isFalse,
      );
      await scheduler.configure(
        enabled: true,
        rules: {
          DateTime.friday: BedtimeScheduler.example,
          DateTime.saturday: (startMinute: 22 * 60, endMinute: 8 * 60),
        },
      );
      final start = DateTime(2026, 12, 4, 23, 30);
      expect(
        (await scheduler.status(start.subtract(const Duration(seconds: 1))))
            .window,
        isNull,
      );
      final morning = DateTime(2026, 12, 5, 1);
      final window = (await scheduler.status(morning)).window!;
      expect(window.starts, start);
      expect(window.ends, DateTime(2026, 12, 5, 7, 30));
      expect(
        await scheduler.restricts('game', morning, eligible: true),
        isTrue,
      );
      expect(
        await scheduler.restricts('alarm', morning, eligible: false),
        isFalse,
      );
      expect(
        await scheduler.restricts('other', morning, eligible: true),
        isFalse,
      );
      await scheduler.setTarget('game', managed: true, exempt: true);
      expect(
        await scheduler.restricts('game', morning, eligible: true),
        isFalse,
      );
      await scheduler.setRestDay(friday, true);
      expect((await scheduler.status(morning)).window, isNull);
      await scheduler.setRestDay(friday, false);
      expect((await scheduler.status(window.ends)).window, isNull);
      final weekend = (await scheduler.status(DateTime(2026, 12, 5, 22)))
          .window!;
      expect(weekend.ends, DateTime(2026, 12, 6, 8));
      expect(
        (await scheduler.status(DateTime(2026, 12, 6, 22))).window,
        isNull,
      );
    },
  );

  test('request cooldown survives reopen and needs explicit confirmation; cancel and expiry clear', () async {
    await scheduler.configure(
      enabled: true,
      rules: {DateTime.friday: BedtimeScheduler.example},
    );
    final now = DateTime(2026, 12, 4, 23, 57);
    final end = DateTime(2026, 12, 5, 7, 30);
    final ready = now.add(const Duration(minutes: 10));
    expect(await scheduler.request(now, reason: 'optional'), ready);
    await db.close();
    await open();
    expect((await scheduler.status(now)).confirmAt, ready);
    expect(await scheduler.confirm(now), isFalse);
    expect(
      await scheduler.confirm(now.subtract(const Duration(minutes: 2))),
      isFalse,
    );
    expect((await scheduler.status(ready)).released, isFalse);
    expect(await scheduler.cancel(now), isTrue);
    expect(await scheduler.confirm(ready), isFalse);
    expect(await scheduler.request(now), ready);
    expect(await scheduler.confirm(ready), isTrue);
    expect(await scheduler.confirm(ready), isFalse);
    expect((await scheduler.status(end)).window, isNull);
    final actions = await db.query('bedtime_audit', orderBy: 'id');
    expect(actions.map((row) => row['action']), [
      'request',
      'cancel',
      'request',
      'confirm',
    ]);
    expect(actions.first['reason'], 'optional');
    final nextWeek = now.add(const Duration(days: 7));
    await scheduler.request(nextWeek);
    await scheduler.takeWarning(end.add(const Duration(days: 7)));
    expect(await db.query('bedtime_pending'), isEmpty);
    expect(
      (await scheduler.status(end.add(const Duration(days: 7)))).confirmAt,
      isNull,
    );
  });

  test(
    'start anchor and safety exit never release the daily app quota',
    () async {
      final now = DateTime(2026, 12, 4, 23, 45);
      await scheduler.configure(
        enabled: true,
        rules: {DateTime.friday: BedtimeScheduler.example},
        anchor: CoolingAnchor.start,
      );
      await scheduler.setTarget('game', managed: true);
      final usage = UsageStore(db);
      await usage.initialize();
      await usage.savePool('daily', '游戏', 0, 0);
      await usage.manage('game', '游戏', 'daily', now);
      expect(await scheduler.request(now), DateTime(2026, 12, 4, 23, 40));
      expect((await scheduler.status(now)).released, isFalse);
      expect(await scheduler.confirm(now), isTrue);
      expect(await usage.exhaustedPool('game', now), isNotNull);
      final next = now.add(const Duration(days: 7));
      await usage.overrideToday('daily', next);
      expect(await scheduler.restricts('game', next, eligible: true), isTrue);
      expect(await scheduler.safetyExit(next), isTrue);
      expect(await scheduler.restricts('game', next, eligible: true), isFalse);
      expect(
        (await db.query(
          'bedtime_release',
          where: 'mode=?',
          whereArgs: ['safety_exit'],
        )),
        hasLength(1),
      );
    },
  );
}
