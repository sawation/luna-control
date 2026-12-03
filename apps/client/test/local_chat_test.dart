import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/chat/store.dart';
import 'package:luna_control/v4/providers.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;
  late ChatStore store;

  setUp(() async {
    db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    store = ChatStore(db);
    await store.initialize();
  });

  tearDown(() => db.close());

  test(
    'persona, tagged memory and manual replies stay in local SQLite',
    () async {
      final profile = await store.savePersona({'name': '自定义 Luna'});
      await store.selectPersona(profile);
      final restored = await store.importPersona(
        await store.exportPersona(profile),
      );
      expect(await store.activePersonaId(), profile);
      expect((await store.profile(restored))['name'], '自定义 Luna');

      await store.saveMemory('日语学习进度', '正在复习敬语。', '敬语,N1');
      expect(
        await store.relevantMemories('请帮我复习敬语'),
        contains('[日语学习进度] 正在复习敬语。'),
      );
      final thread = await store.newThread('复习');
      final question = await store.saveMessage(
        thread,
        '敬语解释',
        role: 'user',
        state: 'saved',
      );
      await store.finishReply(
        thread,
        question,
        ManualProvider.importReply('测试回复'),
        'manual',
      );
      expect((await store.messages(thread)).map((item) => item['body']), [
        '敬语解释',
        '测试回复',
      ]);
      expect(
        (await store.messages(thread, search: '测试')).single['provider'],
        'manual',
      );
    },
  );

  test('a reminder runs once per local day and slot', () async {
    final time = DateTime(2026, 12, 3, 8);
    expect(await store.deliverDue(time), defaultReminders['08:00']);
    expect(await store.deliverDue(time), isNull);
    expect(await store.messages(eventThread), hasLength(1));
    await store.deliverDue(DateTime(2026, 12, 4, 8));
    expect(await store.messages(eventThread), hasLength(2));
  });

  test('mock reply streams, blocked subscription never transmits', () async {
    final request = AIRequest(message: '测试', memories: ['记忆']);
    expect(
      await const MockProvider().streamReply(request).toList(),
      hasLength(2),
    );
    expect(ManualProvider.exportRequest(request), contains('记忆'));
    await expectLater(
      const ChatGPTSubscriptionProvider().streamReply(request),
      emitsError(isA<ProviderError>()),
    );
    await expectLater(
      const GrokSubscriptionProvider().streamReply(request),
      emitsError(isA<ProviderError>()),
    );
  });
}
