import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'luna_icons.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:sqflite_common/sqlite_api.dart';

import 'ble/controller.dart';
import 'ble/history.dart';
import 'ui.dart';

class LocalDevicePage extends StatefulWidget {
  const LocalDevicePage({super.key, required this.db});
  final Database db;

  @override
  State<LocalDevicePage> createState() => _LocalDevicePageState();
}

class _LocalDevicePageState extends State<LocalDevicePage> {
  late final controller = DeviceController(DeviceHistoryStore(widget.db));

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DevicePage(controller: controller);
}

class DevicePage extends StatefulWidget {
  final DeviceController controller;

  const DevicePage({super.key, required this.controller});

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {
  final knownAddress = TextEditingController(
    text: const String.fromEnvironment('LUNA_LOCK_ADDRESS'),
  );
  String preferred = '';
  bool scanned = false;

  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.reload());
    unawaited(
      SharedPreferences.getInstance().then((prefs) {
        if (mounted) {
          setState(() {
            knownAddress.text =
                prefs.getString('luna.known_lock') ?? knownAddress.text;
            preferred = normalize(knownAddress.text);
          });
        }
      }),
    );
  }

  String normalize(String text) =>
      text.trim().toLowerCase().replaceAll(RegExp('[^0-9a-f]'), '');

  @override
  void dispose() {
    knownAddress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final active = controller.active;
      final nearby = controller.nearby.toList();
      final entries = rows(controller.history['items']);
      final events = rows(controller.history['logs']);
      bool known(String id) =>
          preferred.length == 12 && normalize(id).endsWith(preferred);
      nearby.sort(
        (a, b) => (known(b.id) ? 1 : 0).compareTo(known(a.id) ? 1 : 0),
      );
      return PageBody(
        children: [
          const Heading('设备', caption: '实体取物请使用设备自身的手动开锁方式，无需打开 Luna Control。'),
          Panel(
            accent: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(LunaIcons.bluetooth, color: high, size: 32),
                const SizedBox(height: 12),
                section(context, active?.name ?? '蓝牙锁盒'),
                Text(
                  active == null
                      ? '当前未连接'
                      : controller.simulated
                      ? '模拟设备已连接'
                      : '蓝牙已连接',
                ),
                if (active != null)
                  Text(
                    controller.battery == null
                        ? '标准电量不可用'
                        : '电量 ${controller.battery}%',
                  ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: controller.busy
                          ? null
                          : () {
                              setState(() => scanned = true);
                              unawaited(controller.discover(simulate: false));
                            },
                      child: Text(kIsWeb ? '选择蓝牙设备' : '扫描附近设备'),
                    ),
                    OutlinedButton(
                      onPressed: controller.busy
                          ? null
                          : () {
                              setState(() => scanned = true);
                              unawaited(controller.discover(simulate: true));
                            },
                      child: const Text('模拟设备'),
                    ),
                    if (active != null) ...[
                      OutlinedButton(
                        onPressed: controller.busy
                            ? null
                            : controller.readBattery,
                        child: const Text('读取电量'),
                      ),
                      OutlinedButton(
                        onPressed: controller.busy
                            ? null
                            : controller.disconnect,
                        child: const Text('断开连接'),
                      ),
                    ],
                  ],
                ),
                SwitchListTile(
                  title: const Text('意外断开后重连'),
                  subtitle: const Text('本页最多重试三次，仅连接刚才选定的设备。'),
                  value: controller.autoReconnect,
                  onChanged: controller.setAutoReconnect,
                ),
                if (controller.busy)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: LinearProgressIndicator(),
                  ),
                if (controller.error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      controller.error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (!kIsWeb) ...[
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  section(context, '识别旧锁盒'),
                  field(knownAddress, '蓝牙 MAC 地址（可选）'),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: () async {
                      final prefs = await SharedPreferences.getInstance();
                      await prefs.setString(
                        'luna.known_lock',
                        knownAddress.text.trim(),
                      );
                      if (mounted) {
                        setState(
                          () => preferred = normalize(knownAddress.text),
                        );
                      }
                    },
                    child: const Text('保存设备地址'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section(context, '可连接设备'),
                if (nearby.isEmpty)
                  Text(
                    controller.busy
                        ? '正在查找设备…'
                        : scanned
                        ? '未发现可连接设备。'
                        : '选择扫描或使用模拟设备。',
                    style: const TextStyle(color: muted),
                  ),
                for (final device in nearby)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      known(device.id) ? '已知锁盒 · ${device.name}' : device.name,
                    ),
                    subtitle: Text(
                      '${device.id}${device.rssi == null ? '' : ' · ${device.rssi} dBm'}',
                    ),
                    trailing: OutlinedButton(
                      onPressed: controller.busy || device.id == active?.id
                          ? null
                          : () => controller.connect(device),
                      child: Text(device.id == active?.id ? '已连接' : '连接'),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section(context, '设备记录'),
                if (entries.isEmpty)
                  const Text('还没有设备记录。', style: TextStyle(color: muted)),
                for (final device in entries)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${device['name']}${device['mode'] == 'simulated' ? ' · 模拟' : ''}',
                    ),
                    subtitle: Text(
                      '最近连接 ${stamp(device['last_connected_at'])}',
                    ),
                    trailing: Text(
                      device['battery'] == null ? '—' : "${device['battery']}%",
                    ),
                  ),
                for (final entry in events.take(12))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(
                      "${entry['action'] == 'connection_lost' ? '连接中断' : definitions[entry['action']] ?? entry['action']} · ${entry['detail']}",
                    ),
                    trailing: Text(stamp(entry['created_at'])),
                  ),
              ],
            ),
          ),
        ],
      );
    },
  );
}
