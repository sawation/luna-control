import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/local_database.dart';
import 'package:luna_control/v4/tasks/listening_clip.dart';
import 'package:luna_control/v4/tasks/pages.dart';
import 'package:luna_control/v4/tasks/store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'listening_fixture.dart';

void main() {
  sqfliteFfiInit();

  test('WAV validation rejects malformed, unsupported and oversized clips', () {
    final valid = listeningWav();
    expect(ListeningClip.read(valid).duration, const Duration(seconds: 1));
    final compressed = listeningWav()..[20] = 3;
    final damaged = listeningWav()..[40] = 1;
    for (final invalid in [
      Uint8List.sublistView(valid, 0, valid.length - 1),
      listeningWav(frames: 0),
      compressed,
      damaged,
      Uint8List(ListeningClip.maxBytes + 1),
    ]) {
      expect(() => ListeningClip.read(invalid), throwsFormatException);
    }
  });

  testWidgets('N1 listening begins on tap, stops on exit and grades locally', (
    tester,
  ) async {
    final db = await tester.runAsync(
      () => openLocalDatabase(
        factory: databaseFactoryFfiNoIsolate,
        path: inMemoryDatabasePath,
      ),
    );
    addTearDown(db!.close);
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('luna/listening_audio');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final study = StudyStore(TaskStore(db));
    await tester.runAsync(() async {
      await study.owner.initialize();
      await study.importJson('''
        [{"kind":"listening","prompt":"何時ですか。","answer":"一時"},
         {"kind":"grammar","prompt":"文法","answer":"答え"}]
      ''');
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TasksPage(db: db)),
      ),
    );
    Future<void> until(Finder finder) async {
      for (var attempt = 0; attempt < 100; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        if (finder.evaluate().isNotEmpty) {
          await tester.pump(const Duration(milliseconds: 300));
          return;
        }
      }
      expect(finder, findsOneWidget);
    }

    final entry = find.text('听力练习');
    Future<void> openListening() async {
      final enabled = find.byWidgetPredicate(
        (widget) =>
            widget is OutlinedButton &&
            widget.onPressed != null &&
            widget.child is Text &&
            (widget.child as Text).data == '听力练习',
      );
      await until(enabled);
      await tester.ensureVisible(entry);
      await tester.tap(entry);
    }

    await openListening();
    await until(find.textContaining('尚未添加本地音频'));
    expect(calls, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(milliseconds: 350));
    final audio = listeningWav(frames: 48000);
    await tester.runAsync(() async {
      final question = (await study.nextListening())!['id'] as int;
      final grammar = (await study.queue()).last['id'] as int;
      await study.attachListeningAudio(question, audio);
      await expectLater(
        study.attachListeningAudio(grammar, audio),
        throwsFormatException,
      );
      await expectLater(
        study.attachListeningAudio(question, Uint8List(44)),
        throwsFormatException,
      );
      expect((await study.listeningAudio(question))!.bytes, audio);
    });
    await openListening();
    await until(find.text('本地音频已就绪。'));
    expect(calls, isEmpty);
    await tester.tap(find.text('播放'));
    await tester.pump();
    expect(calls.single.method, 'play');
    expect(calls.single.arguments, audio);
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(calls.map((call) => call.method), ['play', 'stop']);
    await openListening();
    await until(find.text('本地音频已就绪。'));
    await tester.tap(find.text('播放'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '一時');
    await tester.pump();
    await tester.tap(find.text('提交答案'));
    await until(find.text('答对了。'));
    expect(calls.map((call) => call.method), ['play', 'stop', 'play', 'stop']);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
