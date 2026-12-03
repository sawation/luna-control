import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/ble/device.dart';
import 'package:luna_control/ui.dart';

void main() {
  test('simulated devices keep connection state and report battery', () async {
    final adapter = DemoBluetoothAdapter();
    final device = (await adapter.discover()).single;
    expect(adapter.mode, 'simulated');
    expect(await adapter.readBattery(device.id), isNull);
    await adapter.connect(device.id);
    expect(await adapter.readBattery(device.id), 78);
    await adapter.disconnect(device.id);
    expect(await adapter.readBattery(device.id), isNull);
    await adapter.dispose();
  });

  test('time formatter handles null and invalid dates', () {
    expect(stamp(null), '—');
    expect(stamp('invalid'), '—');
  });
}
