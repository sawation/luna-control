import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/bedtime/page.dart';
import 'package:luna_control/v4/bedtime/scheduler.dart';
import 'package:luna_control/v4/usage/store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  testWidgets(
    'Android bedtime page selects verified media and exits independently of daily quota',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const usage = MethodChannel('luna/usage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        usage,
        (call) async => switch (call.method) {
          'granted' || 'limitRunning' => true,
          'bedtimeApps' => ['example.video'],
          _ => null,
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(usage, null));

      final now = DateTime.now();
      final start = now.subtract(const Duration(minutes: 2));
      final end = now.add(const Duration(hours: 1));
      int minute(DateTime date) => date.hour * 60 + date.minute;
      late Database db;
      late BedtimeScheduler scheduler;
      late UsageStore store;
      await tester.runAsync(() async {
        db = await databaseFactoryFfiNoIsolate.openDatabase(
          inMemoryDatabasePath,
        );
        addTearDown(db.close);
        store = UsageStore(db);
        await store.initialize();
        await store.setEnabled(true, now);
        await store.setLimitEnabled(true);
        await store.savePool('media', 'Media', 0, 0);
        await store.manage('example.video', 'Local Video', 'media', now);
        await store.manage('example.call', 'Necessary Calls', 'media', now);
        scheduler = BedtimeScheduler(db);
        await scheduler.initialize();
        await scheduler.configure(
          enabled: true,
          rules: {
            start.weekday: (startMinute: minute(start), endMinute: minute(end)),
          },
        );
        await scheduler.setTarget('example.call', managed: false, exempt: true);
      });

      Future<void> loadUntil(Finder finder) async {
        for (var pass = 0; pass < 100 && finder.evaluate().isEmpty; pass++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(finder, findsOneWidget);
      }

      await tester.pumpWidget(
        MaterialApp(home: BedtimePage(db: db, serviceAvailable: true)),
      );
      final video = find.widgetWithText(ListTile, 'Local Video');
      await loadUntil(video);
      Finder dropdown(String title) => find.descendant(
        of: find.widgetWithText(ListTile, title),
        matching: find.byType(DropdownButton<String>),
      );
      final protected = tester.widget<DropdownButton<String>>(
        dropdown('Necessary Calls'),
      );
      expect(protected.value, 'exempt');
      expect(
        protected.items!.singleWhere((item) => item.value == 'managed').enabled,
        isFalse,
      );
      expect(
        tester
            .widget<DropdownButton<String>>(dropdown('Local Video'))
            .items!
            .singleWhere((item) => item.value == 'managed')
            .enabled,
        isTrue,
      );
      await tester.ensureVisible(video);
      await tester.pumpAndSettle();
      await tester.tap(dropdown('Local Video'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(DropdownMenuItem<String>, '作息限制').last,
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        for (var pass = 0; pass < 100; pass++) {
          if (await scheduler.restricts('example.video', now, eligible: true)) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          await scheduler.restricts('example.video', now, eligible: true),
          isTrue,
        );
        expect(
          await scheduler.restricts('example.call', now, eligible: true),
          isFalse,
        );
      });
      await tester.pumpAndSettle();

      final escape = find.text('立即安全退出作息');
      await loadUntil(escape);
      await tester.ensureVisible(escape);
      await tester.pumpAndSettle();
      await tester.tap(escape);
      await loadUntil(find.text('本次作息已解除'));
      await tester.runAsync(() async {
        expect((await scheduler.status(now)).released, isTrue);
        expect(await store.exhaustedPool('example.video', now), isNotNull);
        expect(await db.query('usage_override'), isEmpty);
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
