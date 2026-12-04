import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/usage/windows_monitor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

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
