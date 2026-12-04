import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/local_backup.dart';
import 'package:luna_control/v4/local_database.dart';
import 'package:luna_control/v4/local_exchange.dart';
import 'package:luna_control/v4/tasks/formal_exam.dart';
import 'package:luna_control/v4/tasks/pages.dart';
import 'package:luna_control/v4/tasks/store.dart';
import 'package:luna_control/v4/vault/vault_crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'listening_fixture.dart';

void main() {
  sqfliteFfiInit();

  Future<Database> openNamed(String name) async {
    final directory = await Directory.systemTemp.createTemp(
      'luna-formal-$name',
    );
    addTearDown(() => directory.delete(recursive: true));
    final db = await openLocalDatabase(
      factory: databaseFactoryFfiNoIsolate,
      path: '${directory.path}/exam.sqlite',
    );
    addTearDown(db.close);
    return db;
  }

  String bank({int extraVocabulary = 1}) {
    final items = <Map<String, String>>[];
    final slots = [
      for (final slot in StudyStore.formalExamSlots)
        (
          kind: slot.kind,
          count: slot.count + (slot.kind == 'vocabulary' ? extraVocabulary : 0),
        ),
    ];
    for (final slot in slots.reversed) {
      for (var index = 0; index < slot.count; index++) {
        items.add({
          'kind': slot.kind,
          'prompt': '${slot.kind}-$index',
          'answer': '答-${slot.kind}-$index',
          'note': '解析-${slot.kind}-$index',
        });
      }
    }
    return jsonEncode(items);
  }

  test(
    'formal exam keeps section order, resumes, and scores a sitting once',
    () async {
      final db = await openNamed('score');
      var now = DateTime(2026, 12, 4, 15);
      final study = StudyStore(TaskStore(db, clock: () => now));
      await study.owner.initialize();
      await study.importJson(bank());
      expect((await study.formalExamOverview()).missing, isEmpty);

      final first = await study.startFormalExam();
      expect(await study.startFormalExam(), first);
      expect(await db.query('study_exam'), hasLength(1));
      final active = await study.formalExamPaper(first);
      expect(active.questions.map((question) => question.section), [
        for (var index = 0; index < 9; index++) 'language',
        'reading',
        'reading',
        'reading',
        'listening',
        'listening',
        'listening',
      ]);
      expect(active.questions.map((question) => question.kind), [
        'vocabulary',
        'vocabulary',
        'vocabulary',
        'vocabulary',
        'grammar',
        'grammar',
        'grammar',
        'ordering',
        'ordering',
        'reading',
        'reading',
        'reading',
        'listening',
        'listening',
        'listening',
      ]);
      expect(
        active.questions.map((question) => question.prompt),
        isNot(contains('vocabulary-4')),
      );
      expect(
        active.questions.every(
          (question) => question.answer == null && question.note == null,
        ),
        isTrue,
      );
      expect(active.questions.first.prompt, 'vocabulary-0');
      expect(active.questions.last.prompt, 'listening-2');

      await study.saveFormalResponse(first, 0, '答-vocabulary-0');
      final resumed = StudyStore(TaskStore(db, clock: () => now));
      expect(
        (await resumed.formalExamPaper(first)).questions.first.response,
        '答-vocabulary-0',
      );
      await db.update(
        'study_exam_item',
        {'response': 'x' * 4001},
        where: 'exam=? AND position=?',
        whereArgs: [first, 14],
      );
      await expectLater(study.finishFormalExam(first), throwsFormatException);
      expect(await db.query('study_attempt'), isEmpty);
      expect((await db.query('study_exam')).single['state'], 'active');
      await db.update(
        'study_exam_item',
        {'response': ''},
        where: 'exam=? AND position=?',
        whereArgs: [first, 14],
      );

      final score = await study.finishFormalExam(first);
      expect(score.correct, 1);
      expect(score.total, StudyStore.formalExamLength);
      expect(score.corrections, hasLength(14));
      expect(score.corrections.first.prompt, 'vocabulary-1');
      expect(score.corrections.first.answer, '答-vocabulary-1');
      final summary = {
        for (final row in await study.summary()) row['kind']: row,
      };
      expect(summary['vocabulary']!['today_correct'], 1);
      expect(summary['vocabulary']!['today_total'], 4);
      expect(summary['listening']!['today_total'], 3);
      expect(summary['listening']!['today_correct'], 0);
      expect(await db.query('study_attempt'), hasLength(15));

      final again = await resumed.finishFormalExam(first);
      expect(again.correct, 1);
      expect(again.corrections, hasLength(14));
      expect(await db.query('study_attempt'), hasLength(15));
      final review = await resumed.formalExamPaper(first);
      expect(review.finished, isTrue);
      expect(review.correct, 1);
      expect(review.questions.first.answer, '答-vocabulary-0');
      expect(review.questions[1].showsCorrection, isTrue);

      final second = await study.startFormalExam();
      expect(second, isNot(first));
      await study.finishFormalExam(second);
      expect(await db.query('study_attempt'), hasLength(30));
      expect((await study.formalExamPaper(first)).correct, 1);
      expect(await db.query('study_attempt'), hasLength(30));
    },
  );

  test('formal exam stays unstarted until every section is complete', () async {
    final db = await openNamed('empty');
    final study = StudyStore(TaskStore(db));
    await study.owner.initialize();
    await study.importJson(
      '[{"kind":"vocabulary","prompt":"独学","answer":"どくがく"}]',
    );
    final overview = await study.formalExamOverview();
    expect(overview.active, isNull);
    expect(overview.finished, isNull);
    expect(overview.missing.first, '单词 3 题');
    expect(overview.missing, contains('听力 3 题'));
    await expectLater(
      study.startFormalExam(),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('正式模拟尚未开始'),
        ),
      ),
    );
    expect(await db.query('study_exam'), isEmpty);
  });

  testWidgets('formal exam shows the empty bank state on a phone width', (
    tester,
  ) async {
    final db = await openWidget(tester, 'phone-empty');
    final study = StudyStore(TaskStore(db));
    await tester.runAsync(() async {
      await study.owner.initialize();
      await study.importJson(
        '[{"kind":"vocabulary","prompt":"独学","answer":"どくがく"}]',
      );
    });
    await showAt(tester, const Size(390, 844), TasksPage(db: db));
    await until(tester, find.textContaining('正式模拟尚未开始'));
    expect(find.textContaining('听力 3 题'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('N1 正式模拟'));
    await tester.tap(find.text('N1 正式模拟'));
    await tester.pump();
    await until(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is OutlinedButton &&
            widget.onPressed != null &&
            widget.child is Text &&
            (widget.child as Text).data == 'N1 正式模拟',
      ),
    );
    expect(find.byType(FormalExamPage), findsNothing);
    expect(await tester.runAsync(() => db.query('study_exam')), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'formal exam restores answers and clips after reopen and scores once',
    (tester) async {
      final db = await openWidget(tester, 'resume');
      final study = StudyStore(TaskStore(db));
      late int listeningId;
      await tester.runAsync(() async {
        await study.owner.initialize();
        await study.importJson(bank());
        listeningId =
            (await db.query(
                  'study_item',
                  columns: ['id'],
                  where: "kind='listening'",
                  orderBy: 'id',
                  limit: 1,
                )).single['id']
                as int;
        await study.attachListeningAudio(listeningId, listeningWav());
      });
      await showAt(tester, const Size(1280, 800), TasksPage(db: db));
      await openExam(tester, 'N1 正式模拟');
      expect(find.text('vocabulary-0'), findsOneWidget);
      expect(find.textContaining('答-vocabulary'), findsNothing);
      await tester.enterText(find.byType(TextField), '仅界面草稿');
      await tester.pump();
      await tester.runAsync(() async {
        for (var attempt = 0; attempt < 50; attempt++) {
          final saved = await db.query('study_exam_item', where: 'position=0');
          if (saved.single['response'] == '仅界面草稿') return;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        throw StateError('draft was not saved');
      });

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      final reopened = StudyStore(TaskStore(db));
      final paper = await tester.runAsync(() async {
        final id = (await db.query('study_exam')).single['id'] as int;
        return reopened.formalExamPaper(id);
      });
      expect(paper!.questions.first.response, '仅界面草稿');
      expect(
        (await tester.runAsync(() => reopened.listeningAudio(listeningId)))!
            .bytes,
        listeningWav(),
      );

      await showAt(tester, const Size(1280, 800), TasksPage(db: db));
      await until(tester, find.textContaining('已作答 1 / 15'));
      await openExam(tester, '继续 N1 正式模拟');
      expect(find.text('vocabulary-1'), findsOneWidget);
      await tester.ensureVisible(find.text('上一题'));
      await tester.tap(find.text('上一题'));
      await until(tester, find.text('vocabulary-0'));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '仅界面草稿',
      );
      await tester.ensureVisible(find.text('听力'));
      await tester.tap(find.text('听力'));
      await until(tester, find.text('本地音频已就绪。'));
      expect(find.text('listening-0'), findsOneWidget);
      expect(find.textContaining('答-listening'), findsNothing);
      await tester.ensureVisible(find.text('交卷并评分'));
      await tester.tap(find.text('交卷并评分'));
      await until(tester, find.text('交卷'));
      await tester.tap(find.text('交卷'));
      await until(tester, find.text('答对 0 / 15'));
      expect(find.textContaining('参考答案：'), findsOneWidget);
      expect(
        await tester.runAsync(() => db.query('study_attempt')),
        hasLength(15),
      );
      await tester.ensureVisible(find.text('关闭'));
      await tester.tap(find.text('关闭'));
      await until(tester, find.text('查看上次成绩'));
      expect(find.text('交卷并评分'), findsNothing);
      await tester.ensureVisible(find.text('查看上次成绩'));
      await tester.tap(find.text('查看上次成绩'));
      await until(tester, find.text('N1 正式模拟成绩'));
      expect(find.text('答对 0 / 15'), findsWidgets);
      expect(find.text('交卷并评分'), findsNothing);
      expect(
        await tester.runAsync(() => db.query('study_attempt')),
        hasLength(15),
      );
      final examId = await tester.runAsync(() async {
        final rows = await db.query('study_exam', where: "state='finished'");
        return rows.single['id'] as int;
      });
      await tester.runAsync(() => reopened.finishFormalExam(examId!));
      expect(
        await tester.runAsync(() => db.query('study_attempt')),
        hasLength(15),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('listening playback stops when leaving the item or the exam', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    const channel = MethodChannel('luna/listening_audio');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final db = await openWidget(tester, 'listen');
    final study = StudyStore(TaskStore(db));
    final audio = listeningWav();
    await tester.runAsync(() async {
      await study.owner.initialize();
      await study.importJson(bank(extraVocabulary: 0));
      final listeningId =
          (await db.query(
                'study_item',
                columns: ['id'],
                where: "kind='listening'",
                orderBy: 'id',
                limit: 1,
              )).single['id']
              as int;
      await study.attachListeningAudio(listeningId, audio);
    });
    await showAt(tester, const Size(390, 844), TasksPage(db: db));
    await openExam(tester, 'N1 正式模拟');
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('听力'));
    await tester.tap(find.text('听力'));
    await until(tester, find.text('本地音频已就绪。'));
    expect(calls, isEmpty);
    await tester.tap(find.text('播放'));
    await tester.pump();
    expect(calls.single.method, 'play');
    expect(calls.single.arguments, audio);
    await tester.ensureVisible(find.text('阅读'));
    await tester.tap(find.text('阅读'));
    await until(tester, find.text('reading-0'));
    expect(calls.map((call) => call.method), ['play', 'stop']);

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('听力'));
    await tester.tap(find.text('听力'));
    await until(tester, find.text('本地音频已就绪。'));
    await tester.tap(find.text('播放'));
    await tester.pump();
    await tester.tap(find.byTooltip('返回'));
    await until(tester, find.text('继续 N1 正式模拟'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(FormalExamPage), findsNothing);
    expect(calls.map((call) => call.method), ['play', 'stop', 'play', 'stop']);
    expect(tester.takeException(), isNull);
  });

  test('ordinary backups keep an exam attempt and old backups without exam tables restore', () async {
    final directory = await Directory.systemTemp.createTemp(
      'luna-formal-backup',
    );
    addTearDown(() => directory.delete(recursive: true));
    Future<Database> open(String name) async {
      final db = await openLocalDatabase(
        factory: databaseFactoryFfiNoIsolate,
        path: '${directory.path}/$name.sqlite',
      );
      addTearDown(db.close);
      return db;
    }

    final source = await open('source');
    final target = await open('target');
    final olderTarget = await open('older');
    final study = StudyStore(TaskStore(source));
    await study.owner.initialize();
    await study.importJson(bank(extraVocabulary: 0));
    final examId = await study.startFormalExam();
    await study.saveFormalResponse(examId, 0, '答-vocabulary-0');
    final listeningId = (await study.formalExamPaper(examId))
        .questions
        .last
        .itemId;
    final wav = listeningWav(frames: 16000);
    await study.attachListeningAudio(listeningId, wav);
    const password = 'formal exam backup password';
    const header = 'LUNA-DATA-1\n';
    final encrypted = await LocalBackup(source).export(password);
    final document = jsonDecode(
      utf8.decode(await openBackup(encrypted, password, header: header)),
    ) as Map<String, dynamic>;
    final olderTables = Map<String, dynamic>.from(document['tables'] as Map)
      ..remove('study_exam')
      ..remove('study_exam_item');
    final olderBackup = await sealBackup(
      utf8.encode(jsonEncode({...document, 'tables': olderTables})),
      password,
      header: header,
    );

    await TaskStore(target).initialize();
    await LocalBackup(target).restore(encrypted, password);
    final restored = StudyStore(TaskStore(target));
    final paper = await restored.formalExamPaper(examId);
    expect(paper.state, 'active');
    expect(paper.questions.first.response, '答-vocabulary-0');
    expect((await restored.listeningAudio(listeningId))!.bytes, wav);
    final score = await restored.finishFormalExam(examId);
    expect(score.correct, 1);
    expect(await target.query('study_attempt'), hasLength(15));
    await restored.finishFormalExam(examId);
    expect(await target.query('study_attempt'), hasLength(15));

    await TaskStore(olderTarget).initialize();
    await LocalBackup(olderTarget).restore(olderBackup, password);
    expect(await olderTarget.query('study_exam'), isEmpty);
    expect(await olderTarget.query('study_exam_item'), isEmpty);
    expect(await olderTarget.query('study_item'), isNotEmpty);
    expect(
      (await StudyStore(TaskStore(olderTarget)).listeningAudio(listeningId))!
          .bytes,
      wav,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
    'text learning exchange contains no exam audio or draft answers',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'luna-formal-exchange',
      );
      addTearDown(() => directory.delete(recursive: true));
      Future<Database> open(String name) async {
        final db = await openLocalDatabase(
          factory: databaseFactoryFfiNoIsolate,
          path: '${directory.path}/$name.sqlite',
        );
        addTearDown(db.close);
        return db;
      }

      final source = await open('source');
      final target = await open('target');
      final study = StudyStore(TaskStore(source));
      await study.owner.initialize();
      await study.importJson(bank(extraVocabulary: 0));
      final examId = await study.startFormalExam();
      await study.saveFormalResponse(examId, 0, '仅本机草稿');
      final listeningId = (await study.formalExamPaper(examId))
          .questions
          .last
          .itemId;
      await study.attachListeningAudio(listeningId, listeningWav());
      const password = 'formal exam exchange password';
      final bytes = await LocalExchange(source).export(password);
      final plain = utf8.decode(
        await openBackup(bytes, password, header: 'LUNA-EXCHANGE-1\n'),
      );
      expect(plain.contains('仅本机草稿'), isFalse);
      expect(plain.contains('RIFF'), isFalse);
      expect(plain.contains('UklG'), isFalse);
      expect(plain.contains('study_exam'), isFalse);
      expect(plain.contains('study_audio'), isFalse);
      final document = jsonDecode(plain) as Map<String, dynamic>;
      expect(
        document.keys,
        unorderedEquals(['version', 'memories', 'questions']),
      );
      for (final question in document['questions'] as List) {
        expect(
          (question as Map).keys,
          unorderedEquals(['kind', 'prompt', 'answer', 'note']),
        );
      }

      final merged = await LocalExchange(target).merge(bytes, password);
      expect(
        merged.questions,
        StudyStore.formalExamSlots.fold<int>(
          0,
          (total, slot) => total + slot.count,
        ),
      );
      expect(await target.query('study_audio'), isEmpty);
      expect(await target.query('study_exam'), isEmpty);
      expect(await target.query('study_exam_item'), isEmpty);
      expect(
        await StudyStore(TaskStore(target)).listeningAudio(listeningId),
        isNull,
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

Future<Database> openWidget(WidgetTester tester, String name) async {
  final directory = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('luna-formal-$name'),
  ))!;
  addTearDown(() => directory.delete(recursive: true));
  final db = (await tester.runAsync(
    () => openLocalDatabase(
      factory: databaseFactoryFfiNoIsolate,
      path: '${directory.path}/exam.sqlite',
    ),
  ))!;
  addTearDown(db.close);
  return db;
}

Future<void> showAt(WidgetTester tester, Size size, Widget page) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: page)));
}

Future<void> until(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)))
        .timeout(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 16));
    if (finder.evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 300));
      return;
    }
  }
  expect(finder, findsWidgets);
}

Future<void> openExam(WidgetTester tester, String label) async {
  final button = find.text(label);
  await until(tester, button);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await until(tester, find.byType(FormalExamPage));
  await until(tester, find.text('交卷并评分'));
}
