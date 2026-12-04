import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'store.dart';

class PlatformReminders {
  const PlatformReminders(this.store);
  final ChatStore store;
  static const optInSetting = 'os_reminders';
  static const _channel = MethodChannel('luna/reminders');

  static bool get android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get windows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  Future<bool> enabled() async {
    if (android) {
      final info =
          await _channel.invokeMapMethod<String, bool>('capability') ?? {};
      return info['enabled'] == true && info['allowed'] == true;
    }
    if (windows) return await store.setting(optInSetting, 'off') == 'on';
    return false;
  }

  Future<bool> setEnabled(bool value) async {
    if (android) {
      if (value && await _channel.invokeMethod<bool>('permission') != true) {
        return false;
      }
      await _channel.invokeMethod<void>('configure', {
        'enabled': value,
        'slots': await store.reminders(),
      });
    } else if (windows) {
      await store.setSetting(optInSetting, value ? 'on' : 'off');
      if (!value) await _channel.invokeMethod<void>('clear');
    }
    return true;
  }

  Future<void> updateSlots() async {
    if (android && await enabled()) {
      await _channel.invokeMethod<void>('configure', {
        'enabled': true,
        'slots': await store.reminders(),
      });
    }
  }

  Future<void> deliverInApp(DateTime now) async {
    final notice = await store.deliverDue(now);
    if (notice != null && windows && await enabled()) {
      await _channel.invokeMethod<void>('show', {
        'title': 'Luna Control',
        'body': notice,
      });
    }
  }

  Future<void> showBedtime(String body) async {
    if (!await enabled()) return;
    await _channel.invokeMethod<void>(android ? 'showBedtime' : 'show', {
      'title': 'Luna Control', 'body': body, 'kind': 'bedtime',
    });
  }
}
