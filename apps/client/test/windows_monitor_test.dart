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
      final events = <MethodCall>[];
      messenger.setMockMethodCallHandler(native, (_) async => foreground);
      messenger.setMockMethodCallHandler(notifications, (call) async {
        events.add(call);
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

      await store.overrideToday('focus', clock);
      expect(await store.exhaustedPool('test-app', clock), isNull);
      clock = clock.add(const Duration(days: 1));
      await monitor.sample();
      expect(events, hasLength(2));
    },
  );
}
