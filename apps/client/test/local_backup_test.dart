import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/chat/platform_reminders.dart';
import 'package:luna_control/v4/chat/store.dart';
import 'package:luna_control/v4/legacy_importer.dart';
import 'package:luna_control/v4/local_backup.dart';
import 'package:luna_control/v4/local_database.dart';
import 'package:luna_control/v4/rp/engine.dart';
import 'package:luna_control/v4/tasks/store.dart';
import 'package:luna_control/v4/usage/store.dart';
import 'package:luna_control/v4/vault/vault_crypto.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'listening_fixture.dart';

void main() {
  sqfliteFfiInit();

  test('encrypted restore transfers ordinary records and preserves user data and permissions', () async {
    final directory = await Directory.systemTemp.createTemp('luna-backup-test');
    addTearDown(() => directory.delete(recursive: true));
    Future<Database> open(String name) => openLocalDatabase(
      factory: databaseFactoryFfiNoIsolate,
      path: '${directory.path}/$name.sqlite',
    );
    final source = await open('source');
    final target = await open('target');
    final olderTarget = await open('older-target');
    addTearDown(source.close);
    addTearDown(target.close);
    addTearDown(olderTarget.close);
    final chats = ChatStore(source);
    await chats.initialize();
    await chats.saveMemory('学习目标', '通过日语 N1', '日语');
    await chats.setSetting(PlatformReminders.optInSetting, 'on');
    await chats.setSetting('future_device_setting', 'never portable');
    final roleplay = RoleplayStore(source);
    await roleplay.initialize();
    await roleplay.configure((
      enabled: true,
      mode: RpMode.study,
      style: '自然口语',
      barred: '',
      skill: '学习监督',
    ));
    await roleplay.setModelStyle('chatgpt', 'chosen-model', '直接说明要点');
    final request = await chats.saveMessage(
      2,
      '帮我复习敬语',
      role: 'user',
      state: 'saved',
    );
    await chats.finishReply(2, request, '用一句话练习。', 'manual');
    final reply = (await chats.messages(2)).last['id'] as int;
    await roleplay.approveExample(reply, 1, RpMode.study);
    final usage = UsageStore(source);
    await usage.initialize();
    await usage.setEnabled(true, DateTime.now());
    final tasks = TaskStore(source);
    await tasks.initialize();
    final study = StudyStore(tasks);
    await study.importJson(
      '[{"kind":"listening","prompt":"何時ですか。","answer":"一時"}]',
    );
    final question = (await study.nextListening())!['id'] as int;
    final wav = listeningWav(frames: 1100000);
    await study.attachListeningAudio(question, wav);
    final archive = LegacyArchive(source);
    await archive.importJson('''
      {"tasks":[],"messages":[],"ai_personas":[],
       "points_ledger":[{"id":"entry","delta":17}]}
    ''');
    final legacyId = (await archive.list()).single['digest'] as String;
    await LegacyImporter(source).import(legacyId);
    await source.execute('CREATE TABLE vault_private (data TEXT)');
    await source.insert('vault_private', {'data': 'gallery content'});
    const password = 'stage-six backup test password';
    final encrypted = await LocalBackup(source).export(password);
    final targetBackup = LocalBackup(target);
    await TaskStore(target).initialize();
    final seeds = await target.query('local_task', orderBy: 'id');
    const header = 'LUNA-DATA-1\n';
    final document = jsonDecode(
      utf8.decode(await openBackup(encrypted, password, header: header)),
    ) as Map<String, dynamic>;
    final olderTables = Map<String, dynamic>.from(document['tables'] as Map)
      ..removeWhere(
        (name, _) => name.startsWith('rp_') || name == 'study_audio',
      );
    final olderBackup = await sealBackup(
      utf8.encode(jsonEncode({...document, 'tables': olderTables})),
      password,
      header: header,
    );
    await LocalBackup(olderTarget).restore(olderBackup, password);
    expect((await RoleplayStore(olderTarget).preferences()).enabled, isFalse);
    expect(
      await StudyStore(TaskStore(olderTarget)).listeningAudio(question),
      isNull,
    );
    document['tables']['study_attempt'] = [
      {'id': 1, 'unsupported_column': 'reject and roll back'},
    ];
    final invalid = await sealBackup(
      utf8.encode(jsonEncode(document)),
      password,
      header: header,
    );
    await expectLater(
      targetBackup.restore(invalid, password),
      throwsFormatException,
    );
    expect(await target.query('local_task', orderBy: 'id'), seeds);
    expect(await ChatStore(target).memories(), isEmpty);
    await targetBackup.restore(encrypted, password);
    final memories = await ChatStore(target).memories();
    expect(memories.single['body'], '通过日语 N1');
    expect((await UsageStore(target).settings())['enabled'], 0);
    expect((await TaskStore(target).metrics())['points'], 17);
    expect(
      (await StudyStore(TaskStore(target)).listeningAudio(question))!.bytes,
      wav,
    );
    expect((await LegacyImporter(target).import(legacyId)).pointEntries, 0);
    expect(
      await ChatStore(target).setting(PlatformReminders.optInSetting, 'off'),
      'off',
    );
    expect(await ChatStore(target).setting('future_device_setting', ''), '');
    final restoredRoleplay = RoleplayStore(target);
    expect(await restoredRoleplay.preferences(), await roleplay.preferences());
    expect(await restoredRoleplay.feedback(reply), 1);
    expect(
      await restoredRoleplay.relevant(1, RpMode.study, '敬语'),
      hasLength(1),
    );
    expect(
      await restoredRoleplay.modelStyle('chatgpt', 'chosen-model'),
      '直接说明要点',
    );
    expect(
      await target.rawQuery(
        "SELECT name FROM sqlite_master WHERE name='vault_private'",
      ),
      isEmpty,
    );
    await expectLater(
      targetBackup.restore(encrypted, password),
      throwsStateError,
    );
    expect(await ChatStore(target).memories(), hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
