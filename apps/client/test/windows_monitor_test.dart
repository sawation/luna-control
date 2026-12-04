import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/bedtime/scheduler.dart';
import 'package:luna_control/v4/usage/windows_bedtime_banner.dart';
import 'package:luna_control/v4/usage/windows_monitor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  test(
    'Windows bedtime samples while daily quota tracking is disabled',
    () async {
      final db = await databaseFactoryFfiNoIsolate.openDatabase(
        inMemoryDatabasePath,
      );
      final now = DateTime(2026, 12, 4, 23, 45);
      final monitor = WindowsUsageMonitor(db, clock: () => now);
      addTearDown(db.close);
      addTearDown(monitor.dispose);
      await monitor.initialize();
      await monitor.store.savePool('entertainment', 'Entertainment', 60, 0);
      await monitor.store.manage('game', 'Game', 'entertainment', now);
      await monitor.bedtime.configure(
        enabled: true,
        rules: {DateTime.friday: BedtimeScheduler.example},
      );
      await monitor.bedtime.setTarget('game', managed: true);
      const samples = MethodChannel('luna/usage');
      const tray = MethodChannel('luna/reminders');
      final channel =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? foreground;
      final notices = <MethodCall>[];
      channel.setMockMethodCallHandler(samples, (_) async => foreground);
      channel.setMockMethodCallHandler(tray, (call) async {
        notices.add(call);
        return null;
      });
      addTearDown(() {
        channel.setMockMethodCallHandler(samples, null);
        channel.setMockMethodCallHandler(tray, null);
      });
      await monitor.sample();
      expect(notices, isEmpty);
      foreground = 'game';
      await monitor.sample();
      expect((notices.single.arguments as Map)['kind'], 'bedtime');
      expect(monitor.lastSample, isNull);
      expect(monitor.notice.value, isNull);
      expect(monitor.bedtimeNotice.value?.ends, DateTime(2026, 12, 5, 7, 30));
      foreground = null;
      await monitor.sample();
      expect(monitor.bedtimeNotice.value, isNotNull);
      expect(await monitor.bedtime.safetyExit(now), isTrue);
      await monitor.sample();
      expect(monitor.bedtimeNotice.value, isNull);
      expect(await db.query('usage_daily'), isEmpty);
      expect(await db.query('usage_override'), isEmpty);
    },
  );

  test('Windows prompt is renewed only for the selected foreground app and rejects stale exits', () async {
    final db = await databaseFactoryFfiNoIsolate.openDatabase(
      inMemoryDatabasePath,
    );
    var now = DateTime(2026, 12, 4, 23, 45);
    final monitor = WindowsUsageMonitor(db, clock: () => now);
    addTearDown(db.close);
    addTearDown(monitor.dispose);
    await monitor.initialize();
    await monitor.store.savePool('play', 'Play', 0, 0);
    await monitor.store.manage('game', 'Game', 'play', now);
    await monitor.store.manage('essential', 'Essential', 'play', now);
    await monitor.store.setEnabled(true, now);
    await monitor.store.setLimitEnabled(true);
    await monitor.bedtime.configure(
      enabled: true,
      rules: {DateTime.friday: BedtimeScheduler.example},
    );
    await monitor.bedtime.setTarget('game', managed: true);
    await monitor.bedtime.setTarget('essential', managed: true, exempt: true);

    const usage = MethodChannel('luna/usage');
    const tray = MethodChannel('luna/reminders');
    const prompt = MethodChannel('luna/windows_bedtime');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? foreground = 'game';
    var unavailable = false;
    final requests = <MethodCall>[];
    messenger.setMockMethodCallHandler(usage, (_) async {
      if (unavailable) throw PlatformException(code: 'unavailable');
      return foreground;
    });
    messenger.setMockMethodCallHandler(tray, (_) async => null);
    messenger.setMockMethodCallHandler(
      prompt,
      (call) async => requests.add(call),
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(usage, null);
      messenger.setMockMethodCallHandler(tray, null);
      messenger.setMockMethodCallHandler(prompt, null);
    });
    monitor.start();

    Future<bool> safetyExit(Map<Object?, Object?> message) async {
      const codec = StandardMethodCodec();
      final reply = await messenger.handlePlatformMessage(
        prompt.name,
        codec.encodeMethodCall(MethodCall('safetyExit', message)),
        null,
      );
      return codec.decodeEnvelope(reply!) as bool;
    }

    await monitor.sample();
    final first = requests.single.arguments as Map<Object?, Object?>;
    expect(first['app'], 'game');
    expect(first['ends'], DateTime(2026, 12, 5, 7, 30).millisecondsSinceEpoch);
    expect(await safetyExit({...first, 'session': 'stale'}), isFalse);

    foreground = 'essential';
    await monitor.sample();
    expect(requests.last.method, 'hide');
    expect(await safetyExit(first), isFalse);
    expect(monitor.bedtimeNotice.value, isNull);
    foreground = 'game';
    await monitor.sample();
    unavailable = true;
    await monitor.sample();
    expect(requests.last.method, 'hide');
    expect(monitor.bedtimeNotice.value, isNull);
    unavailable = false;
    await monitor.sample();
    await monitor.store.release('game');
    expect(await safetyExit(first), isFalse);
    await monitor.sample();
    expect(requests.last.method, 'hide');
    await monitor.store.manage('game', 'Game', 'play', now);
    await monitor.sample();
    expect(await safetyExit(first), isTrue);
    expect((await monitor.bedtime.status(now)).released, isTrue);
    expect(await monitor.store.exhaustedPool('game', now), isNotNull);
    expect(await db.query('usage_override'), isEmpty);

    now = DateTime(2026, 12, 11, 23, 45);
    await monitor.sample();
    final second = requests.last.arguments as Map<Object?, Object?>;
    expect(second['session'], isNot(first['session']));
    now = DateTime(2026, 12, 12, 7, 30);
    await monitor.sample();
    expect(requests.last.method, 'hide');
    expect(monitor.bedtimeNotice.value, isNull);
    expect(await safetyExit(second), isFalse);
  });

  testWidgets(
    'safe exit from the real Luna Windows banner needs no cooling period',
    (tester) async {
      final now = DateTime(2026, 12, 4, 23, 45);
      const usage = MethodChannel('luna/usage');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(usage, (_) async => 'game');
      addTearDown(() => messenger.setMockMethodCallHandler(usage, null));
      late Database db;
      late WindowsUsageMonitor monitor;
      await tester.runAsync(() async {
        db = await databaseFactoryFfiNoIsolate.openDatabase(
          inMemoryDatabasePath,
        );
        monitor = WindowsUsageMonitor(db, clock: () => now);
        addTearDown(db.close);
        addTearDown(monitor.dispose);
        await monitor.initialize();
        await monitor.store.savePool('play', 'Play', 0, 0);
        await monitor.store.manage('game', 'Game', 'play', now);
        await monitor.bedtime.configure(
          enabled: true,
          rules: {DateTime.friday: BedtimeScheduler.example},
        );
        await monitor.bedtime.setTarget('game', managed: true);
        await monitor.sample();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WindowsBedtimeBanner(monitor: monitor, openDetails: () {}),
          ),
        ),
      );
      final exit = find.text('立即安全退出作息');
      expect(exit, findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(exit);
        expect((await monitor.bedtime.status(now)).released, isTrue);
        expect(await db.query('usage_override'), isEmpty);
      });
      await tester.pumpAndSettle();
      expect(exit, findsNothing);
    },
  );

  test(
    'Windows samples ignore gaps and alert once until manual release',
    () async {
      final db = await databaseFactoryFfiNoIsolate.openDatabase(
        inMemoryDatabasePath,
      );
      var clock = DateTime(2026, 12, 3, 12);
      final monitor = WindowsUsageMonitor(db, clock: () => clock);
      addTearDown(db.close);
      addTearDown(monitor.dispose);

      const native = MethodChannel('luna/usage');
      const notifications = MethodChannel('luna/reminders');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? foreground = 'test-app';
      var trayUnavailable = false;
      final events = <MethodCall>[];
      messenger.setMockMethodCallHandler(native, (_) async => foreground);
      messenger.setMockMethodCallHandler(notifications, (call) async {
        events.add(call);
        if (trayUnavailable) throw PlatformException(code: 'notification');
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(native, null);
        messenger.setMockMethodCallHandler(notifications, null);
      });

      final store = monitor.store;
      await store.initialize();
      await store.setEnabled(true, clock);
      await store.setLimitEnabled(true);
      await store.savePool('focus', 'Applied quota', 1, 0);
      await store.manage('test-app', 'Test App', 'focus', clock);
      await monitor.sample();
      clock = clock.add(const Duration(seconds: 2));
      await monitor.sample();
      foreground = null;
      clock = clock.add(const Duration(seconds: 20));
      await monitor.sample();
      foreground = 'test-app';
      clock = clock.add(const Duration(seconds: 2));
      await monitor.sample();
      expect((await store.balances(clock)).single['used'], 2000);
      expect(events, isEmpty);

      await store.savePool('focus', 'Applied quota', 0, 0);
      clock = clock.add(const Duration(seconds: 2));
      await monitor.sample();
      clock = clock.add(const Duration(seconds: 2));
      await monitor.sample();
      expect(events.single.method, 'show');
      expect((events.single.arguments as Map)['kind'], 'quota');

      final first = monitor.notice.value!;
      expect(first.pool, 'focus');
      foreground = null;
      await monitor.sample();
      expect(monitor.notice.value, first);
      expect(await monitor.release(first), isTrue);
      expect(monitor.notice.value, isNull);
      expect(await store.exhaustedPool('test-app', clock), isNull);

      foreground = 'test-app';
      clock = clock.add(const Duration(days: 1));
      await monitor.sample();
      expect(events, hasLength(2));
      final stale = monitor.notice.value!;
      clock = clock.add(const Duration(days: 1));
      expect(await monitor.release(stale), isFalse);
      expect(await store.exhaustedPool('test-app', clock), isNotNull);
      await monitor.sample();
      final moved = monitor.notice.value!;
      await store.savePool('other', 'Other quota', 0, 0);
      await store.manage('test-app', 'Test App', 'other', clock);
      expect(await monitor.release(moved), isFalse);
      expect(await store.exhaustedPool('test-app', clock), isNotNull);
      trayUnavailable = true;
      await monitor.sample();
      expect(monitor.notice.value?.pool, 'other');
      monitor.dismiss(monitor.notice.value!);
      await monitor.sample();
      expect(monitor.notice.value, isNull);
      expect(await store.exhaustedPool('test-app', clock), isNotNull);
      await store.setLimitEnabled(false);
      await monitor.sample();
      expect(monitor.notice.value, isNull);
    },
  );
}
