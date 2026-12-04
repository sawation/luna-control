import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/chat/store.dart';
import 'package:luna_control/v4/legacy_importer.dart';
import 'package:luna_control/v4/local_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'only owner-selected visible legacy images migrate once into local chat',
    () async {
      final db = await openLocalDatabase(
        factory: databaseFactoryFfiNoIsolate,
        path: inMemoryDatabasePath,
      );
      addTearDown(db.close);
      final archive = LegacyArchive(db);
      await archive.importJson('''
      {"ai_personas":[],"tasks":[],"messages":[
        {"id":"live","sender":"operator","kind":"image","body":"学习照片","created_at":"2026-12-03T10:00:00Z"},
        {"id":"hidden","sender":"user","kind":"image","retracted":true}
      ],"images":[
        {"id":"live-photo","message_id":"live","url":"https://example.invalid/private"},
        {"id":"hidden-photo","message_id":"hidden"},
        {"id":"loose-photo","message_id":null}
      ]}
    ''');
      final archiveId = (await archive.list()).single['digest'] as String;
      expect(await archive.read(archiveId), isNot(contains('example.invalid')));
      final importer = LegacyImporter(db);
      expect((await importer.chatImages(archiveId)).map((photo) => photo.id), [
        'live-photo',
      ]);
      await expectLater(
        importer.importChatImage(archiveId, 'live-photo', Uint8List(0)),
        throwsFormatException,
      );

      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder)
          .drawPaint(ui.Paint()..color = const ui.Color(0xffa855f7));
      final picture = recorder.endRecording();
      final image = await picture.toImage(4, 4);
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      image.dispose();
      picture.dispose();
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      await expectLater(
        importer.importChatImage(archiveId, 'hidden-photo', bytes),
        throwsFormatException,
      );
      final id = await importer.importChatImage(archiveId, 'live-photo', bytes);
      final chat = ChatStore(db);
      final thread = (await chat.threads()).singleWhere(
        (row) => row['title'] == '第一阶段图片',
      );
      final message = (await chat.messages(thread['id'] as int)).single;
      expect(
        message['created'],
        DateTime.utc(2026, 12, 3, 10).millisecondsSinceEpoch,
      );
      expect(message['role'], 'assistant');
      expect(message['body'], '学习照片');
      expect(await chat.attachment(id), bytes);
      expect(await importer.chatImages(archiveId), isEmpty);
      await chat.remove(id);
      await expectLater(
        importer.importChatImage(archiveId, 'live-photo', bytes),
        throwsFormatException,
      );
    },
  );
}
