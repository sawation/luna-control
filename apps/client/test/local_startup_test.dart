import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/main.dart';
import 'package:luna_control/v4/local_database.dart';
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
}
