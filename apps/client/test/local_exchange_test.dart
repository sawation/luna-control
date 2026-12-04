import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/chat/store.dart';
import 'package:luna_control/v4/local_database.dart';
import 'package:luna_control/v4/local_exchange.dart';
import 'package:luna_control/v4/tasks/store.dart';
import 'package:luna_control/v4/vault/vault_crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'listening_fixture.dart';

void main() {
  sqfliteFfiInit();
  const password = 'learning exchange test password';

  test('encrypted exchange is additive and preserves conflicting local study progress', () async {
    final directory = await Directory.systemTemp.createTemp(
      'luna-exchange-test',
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
    final sourceChat = ChatStore(source);
    final targetChat = ChatStore(target);
    await sourceChat.initialize();
    await targetChat.initialize();
    await sourceChat.saveMemory('学习目标', 'N1 同义词', '日语');
    await targetChat.saveMemory('学习目标', '继续造句', '日语');
    await sourceChat.setSetting('provider', 'chatgpt');

    final sourceTasks = TaskStore(source);
    await sourceTasks.initialize();
    final sourceStudy = StudyStore(sourceTasks);
    await sourceStudy.importJson('''
      [{"kind":"vocabulary","prompt":"待つ","answer":"source"},
       {"kind":"vocabulary","prompt":"見る","answer":"to see"},
       {"kind":"listening","prompt":"何時ですか。","answer":"一時"}]
    ''');
    await sourceStudy.attachListeningAudio(
      (await sourceStudy.nextListening())!['id'] as int,
      listeningWav(),
    );
    final targetTasks = TaskStore(target);
    await targetTasks.initialize();
    final study = StudyStore(targetTasks);
    await study.importJson('''
      [{"kind":"vocabulary","prompt":"待つ","answer":"to wait"}]
    ''');
    await study.answer((await study.queue()).single['id'] as int, 'to wait');

    final bytes = await LocalExchange(source).export(password);
    final document = jsonDecode(
      utf8.decode(
        await openBackup(bytes, password, header: 'LUNA-EXCHANGE-1\n'),
      ),
    ) as Map<String, dynamic>;
    expect(
      document.keys,
      unorderedEquals(['version', 'memories', 'questions']),
    );
    expect(
      document['questions'].last.keys,
      unorderedEquals(['kind', 'prompt', 'answer', 'note']),
    );

    final exchange = LocalExchange(target);
    final first = await exchange.merge(bytes, password);
    expect(first, (memories: 1, questions: 2, duplicates: 0, conflicts: 1));
    final replay = await exchange.merge(bytes, password);
    expect(replay, (memories: 0, questions: 0, duplicates: 3, conflicts: 1));
    expect(await targetChat.memories(), hasLength(2));
    expect(await targetChat.setting('provider', 'mock'), 'mock');
    final oldQuestion = (await target.query(
      'study_item',
      where: 'prompt=?',
      whereArgs: ['待つ'],
    )).single;
    expect(oldQuestion['answer'], 'to wait');
    expect(oldQuestion['streak'], 1);
    expect((await target.query('study_attempt')), hasLength(1));
    expect((await study.queue()).map((row) => row['prompt']), ['見る', '何時ですか。']);
    expect(
      await study.listeningAudio((await study.nextListening())!['id'] as int),
      isNull,
    );
  });
}
