import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/main.dart';
import 'package:luna_control/v4/chat/store.dart';
import 'package:luna_control/v4/legacy_importer.dart';
import 'package:luna_control/v4/local_database.dart';
import 'package:luna_control/v4/tasks/store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;

  setUp(() async {
    db = await openLocalDatabase(
      factory: databaseFactoryFfiNoIsolate,
      path: inMemoryDatabasePath,
    );
  });
  tearDown(() => db.close());

  testWidgets('default entry opens home with only a local database', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(LunaApp(openDatabase: () async => db));
    await tester.pumpAndSettle();

    expect(find.text('本地数据库已就绪。'), findsOneWidget);
    expect(find.text('登录'), findsNothing);
    expect(find.text('服务器地址'), findsNothing);

    await tester.tap(find.text('管理本地数据'));
    await tester.pumpAndSettle();
    expect(find.text('导入旧版 JSON'), findsOneWidget);
  });

  test('legacy import preserves text, ignores external references, and is idempotent', () async {
    const source = '''
      {"ai_personas": [{"data": {"name":"Luna","refresh_token":"secret"}}],
       "tasks": [{"id":"1","title":"学日语"}],
       "messages": [{"sender":"user","body":"历史消息"}],
       "images": [{"id":"img1","url":"https://invalid.example/private"}],
       "auth_sessions": [{"token":"secret"}]}
    ''';
    final archive = LegacyArchive(db);
    expect(await archive.importJson(source), isTrue);
    expect(await archive.importJson(source), isFalse);
    final record = (await archive.list()).single;
    final body = await archive.read(record['digest'] as String);
    final data = jsonDecode(body) as Map<String, dynamic>;
    expect(data['tasks'][0]['title'], '学日语');
    expect(data['messages'][0]['body'], '历史消息');
    expect(data['images'], [
      {'id': 'img1'},
    ]);
    expect(body, isNot(contains('https://')));
    expect(body, isNot(contains('secret')));
    await expectLater(
      archive.importJson('{"messages": []}'),
      throwsFormatException,
    );
    expect(await archive.list(), hasLength(1));
  });

  test(
    'legacy migration copies active records once and retains history',
    () async {
      final archive = LegacyArchive(db);
      await archive.importJson("""
      {"ai_personas":[{"id":"p1","data":{"name":"Luna","prompt":"尊重用户"}}],
       "tasks":[{"id":"t1","title":"学日语","status":"completed","points":12}],
       "task_submissions":[{"id":"s1","task_id":"t1"}],
       "task_reviews":[{"id":"r1","submission_id":"s1","approved":true,"note":"已通过"}],
       "points_ledger":[{"id":"e1","delta":12,"reason":"日语学习"},
         {"id":"e2","delta":-2,"reason":"手动调整"},
         {"id":"bad","delta":"12"}],
       "messages":[{"id":"m1","sender":"user","body":"历史消息"},
         {"id":"deleted","sender":"user","body":"deleted","retracted":true}]}
    """);
      final id = (await archive.list()).single['digest'] as String;
      final visitor = LegacyImporter(db);
      const empty = (
        messages: 0,
        tasks: 0,
        personas: 0,
        reviews: 0,
        pointEntries: 0,
      );
      expect(await visitor.import(id), (
        messages: 1,
        tasks: 1,
        personas: 1,
        reviews: 1,
        pointEntries: 2,
      ));
      expect(await visitor.import(id), empty);
      await archive.importJson('''
        {"ai_personas":[],"tasks":[],"messages":[],
         "points_ledger":[{"id":"e1","delta":12,"reason":"日语学习"}]}
      ''');
      final overlapping = (await archive.list()).firstWhere(
        (record) => record['digest'] != id,
      );
      expect(await visitor.import(overlapping['digest'] as String), empty);
      final chats = ChatStore(db);
      final imported = (await chats.threads()).singleWhere(
        (thread) => thread['title'] == '第一阶段对话',
      );
      expect(
        (await chats.messages(imported['id'] as int)).single['body'],
        '历史消息',
      );
      final task = (await db.query('local_task')).single;
      expect(task['state'], 'done');
      expect(task['points'], 0);
      expect((await chats.personas()).single['profile'], contains('尊重用户'));
      final tasks = TaskStore(db);
      await tasks.initialize();
      final review = (await tasks.legacyReviews()).single;
      expect(review['title'], '学日语');
      expect(review['note'], '已通过');
      expect(review['approved'], 1);
      expect((await tasks.metrics())['points'], 10);
      expect(await tasks.rewardHistory(), isEmpty);
      expect(await tasks.badges(), isEmpty);
      expect(await archive.list(), hasLength(2));
    },
  );
}
