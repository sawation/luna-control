import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../../ui.dart';
import '../chat/shared.dart';
import '../chat/store.dart';
import '../providers.dart';
import '../tasks/store.dart' show TaskStore;
import 'goodnight.dart';
import 'scheduler.dart';

class BedtimePage extends StatefulWidget {
  const BedtimePage({
    super.key,
    required this.db,
    required this.serviceAvailable,
  });
  final Database db;
  final bool serviceAvailable;

  @override
  State<BedtimePage> createState() => _BedtimePageState();
}

class _BedtimePageState extends State<BedtimePage> {
  late final scheduler = BedtimeScheduler(widget.db);
  late final ready = scheduler.initialize();
  late Future<BedtimeStatus> current = status();
  late Future<BedtimeConfig> settings = config();
  late Future<List<Map<String, Object?>>> apps = selectedApps();
  late final artwork = loadArtwork();
  late final daily = todayCounts();
  late Future<bool> service = readService();
  Timer? tick;
  bool busy = false;
  bool safetyExiting = false;
  static const _usage = MethodChannel('luna/usage');
  bool get android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<bool> readService() async {
    if (!android) return widget.serviceAvailable;
    try {
      return await _usage.invokeMethod<bool>('granted') == true &&
          await _usage.invokeMethod<bool>('limitRunning') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<BedtimeStatus> status() async {
    await ready;
    return scheduler.status(DateTime.now());
  }

  Future<BedtimeConfig> config() async {
    await ready;
    return scheduler.config();
  }

  Future<({Uint8List? avatar, Uint8List? portrait, Uint8List? background})>
  loadArtwork() async {
    final chat = ChatStore(widget.db);
    await chat.initialize();
    final persona = await chat.activePersonaId();
    return (
      avatar: await chat.art(persona, 'avatar'),
      portrait: await chat.art(persona, 'portrait'),
      background: await chat.art(persona, 'background'),
    );
  }

  Future<Map<String, Object?>> todayCounts() async {
    final tasks = TaskStore(widget.db);
    await tasks.initialize();
    return tasks.metrics();
  }

  Future<void> prepareGoodnight({required bool useAi}) async {
    final now = DateTime.now();
    final window =
        (await scheduler.status(now)).window ?? await scheduler.next(now);
    if (window == null) throw const FormatException('请先设置作息时段。');
    if (!mounted) return;
    if (!useAi) {
      final initial = await scheduler.goodnight(window);
      if (!mounted) return;
      final text = await askText(
        context,
        '本地晚安话',
        value: initial,
        limit: 500,
        lines: 4,
      );
      if (text != null) await scheduler.saveGoodnight(window, text);
      return;
    }
    final chat = ChatStore(widget.db);
    final provider = aiProvider(await chat.setting('provider', 'manual'));
    if (provider is ManualProvider ||
        provider is MockProvider ||
        provider is GrokSubscriptionProvider) {
      throw const FormatException('当前使用本地晚安话。连接可用的生成服务后可按次确认生成。');
    }
    if (!mounted) return;
    final sources = await chooseGoodnightSources();
    if (sources == null) return;
    final input = await prepareGoodnightRequest(widget.db, now, sources);
    if (!mounted ||
        !await confirmChatAction(
          context,
          '确认发送晚安话资料给 ${provider.name}',
          ManualProvider.exportRequest(input),
          action: '发送并缓存本次晚安话',
        )) {
      return;
    }
    if (!await cacheGoodnight(
      scheduler,
      window,
      provider,
      input.approvedForTransfer(),
    )) {
      throw const FormatException('生成暂未完成，继续使用本地晚安话。');
    }
  }

  Future<Set<GoodnightSource>?> chooseGoodnightSources() {
    final selected = <GoodnightSource>{};
    return showDialog<Set<GoodnightSource>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('选择本次晚安话资料'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final source in GoodnightSource.values)
                  CheckboxListTile(
                    title: Text(source.label),
                    value: selected.contains(source),
                    onChanged: (checked) => update(() {
                      if (checked == true) {
                        selected.add(source);
                      } else {
                        selected.remove(source);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, selected),
              child: const Text('预览资料'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> exitNow() async {
    setState(() => safetyExiting = true);
    try {
      await scheduler.safetyExit(DateTime.now());
    } on DatabaseException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂时无法写入解除记录。可在系统设置关闭应用限制权限。')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          safetyExiting = false;
          current = status();
        });
      }
    }
  }

  Future<List<Map<String, Object?>>> selectedApps() async {
    await ready;
    final rows = await widget.db.rawQuery('''
      SELECT a.id,a.name,t.exempt FROM usage_app a LEFT JOIN bedtime_target t ON t.app=a.id ORDER BY a.name
    ''');
    if (!android || rows.isEmpty) return rows;
    Set<String> eligible = {};
    try {
      final ids = await _usage.invokeListMethod<String>(
        'bedtimeApps',
        rows.map((row) => row['id']).toList(),
      );
      eligible = ids?.toSet() ?? {};
    } on PlatformException {
      // Unknown applications remain available to whitelist only.
    } on MissingPluginException {
      // An older runner cannot verify native bedtime eligibility.
    }
    return [
      for (final row in rows)
        {...row, 'eligible': eligible.contains(row['id'])},
    ];
  }

  @override
  void initState() {
    super.initState();
    tick = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!busy && mounted) {
        setState(() {
          current = status();
          service = readService();
        });
      }
    });
  }

  @override
  void dispose() {
    tick?.cancel();
    super.dispose();
  }

  Future<void> run(Future<void> Function() job) async {
    setState(() => busy = true);
    try {
      await job();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException ? error.message : '作息设置暂时无法更新。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          current = status();
          settings = config();
          apps = selectedApps();
        });
      }
    }
  }

  Future<void> save(
    BedtimeConfig previous, {
    bool? enabled,
    Map<int, BedtimeRule>? rules,
    int? lead,
    int? cooling,
    CoolingAnchor? anchor,
  }) => scheduler.configure(
    enabled: enabled ?? previous.enabled,
    rules: rules ?? previous.rules,
    remindMinutes: lead ?? previous.remindMinutes,
    coolingMinutes: cooling ?? previous.coolingMinutes,
    anchor: anchor ?? previous.anchor,
  );

  String time(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

  Future<void> editDay(BedtimeConfig value, int weekday) async {
    final rule = value.rules[weekday] ?? BedtimeScheduler.example;
    final start = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: rule.startMinute ~/ 60,
        minute: rule.startMinute % 60,
      ),
      helpText: '作息开始',
    );
    if (start == null || !mounted) return;
    final end = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: rule.endMinute ~/ 60,
        minute: rule.endMinute % 60,
      ),
      helpText: '恢复时间',
    );
    if (end != null) {
      await save(
        value,
        rules: {
          ...value.rules,
          weekday: (
            startMinute: start.hour * 60 + start.minute,
            endMinute: end.hour * 60 + end.minute,
          ),
        },
      );
    }
  }

  Future<void> markRest(bool rest) async {
    final today = DateTime.now();
    final date = await showDatePicker(
      context: context,
      firstDate: today.subtract(const Duration(days: 1)),
      lastDate: today.add(const Duration(days: 366)),
      initialDate: today,
      helpText: rest ? '选择临时休息的开始日期' : '选择恢复作息的开始日期',
    );
    if (date != null) await scheduler.setRestDay(date, rest);
  }

  Future<void> chooseMinutes(BedtimeConfig settings, bool cooling) async {
    final text = await askText(
      context,
      cooling ? '普通解除冷静期（分钟）' : '提前提醒分钟',
      value: '${cooling ? settings.coolingMinutes : settings.remindMinutes}',
      limit: 4,
    );
    if (text == null) return;
    final value = int.tryParse(text);
    if (value == null) throw const FormatException('请填写整数分钟。');
    await save(
      settings,
      cooling: cooling ? value : null,
      lead: cooling ? null : value,
    );
  }

  Widget nightStatus() => FutureBuilder(
    future: artwork,
    builder: (context, images) => nightPanel(
      images.data?.avatar,
      images.data?.portrait,
      images.data?.background,
    ),
  );

  Widget nightPanel(
    Uint8List? avatar,
    Uint8List? portrait,
    Uint8List? background,
  ) => FutureBuilder(
    future: current,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Text('无法读取本地作息状态。');
      final state = snapshot.data;
      if (state == null) return const LinearProgressIndicator();
      final window = state.window;
      final now = DateTime.now();
      final readyAt = state.confirmAt;
      final remaining = window?.ends.difference(now).inMinutes.clamp(0, 1440);
      final yes = readyAt != null && !now.isBefore(readyAt);
      return Panel(
        background: background == null
            ? null
            : ResizeImage(MemoryImage(background), width: 1100),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (avatar == null)
              const Icon(Icons.nightlight_round, size: 42)
            else
              CircleAvatar(
                radius: 28,
                backgroundImage: ResizeImage(MemoryImage(avatar), width: 112),
              ),
            section(
              context,
              window == null
                  ? '今日作息'
                  : state.released
                  ? '本次作息已解除'
                  : '今晚休息',
            ),
            if (window != null && !state.released) ...[
              if (portrait != null)
                Image.memory(
                  portrait,
                  height: 120,
                  cacheWidth: 240,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              Text(
                '距离恢复约 $remaining 分钟 · ${stamp(window.ends.toIso8601String())}',
              ),
              FutureBuilder(
                future: scheduler.goodnight(window),
                builder: (_, note) =>
                    Text(note.data ?? BedtimeScheduler.localGoodnight),
              ),
              FutureBuilder(
                future: daily,
                builder: (_, result) {
                  final counts = result.data;
                  if (counts == null) return const SizedBox.shrink();
                  return Text(
                    '学习 ${counts['studyDone']} / ${counts['studyTotal']} · 运动 ${counts['fitnessDone']} / ${counts['fitnessTotal']}',
                  );
                },
              ),
              if (readyAt != null && !yes)
                Text(
                  '冷静期还剩 ${(readyAt.difference(now).inSeconds + 59) ~/ 60} 分钟，预计 ${stamp(readyAt.toIso8601String())} 可再次确认。',
                ),
              Wrap(
                spacing: 8,
                children: [
                  if (readyAt == null)
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              final reason = await askText(
                                context,
                                '解除理由（选填）',
                                limit: 1000,
                              );
                              if (reason != null) {
                                await scheduler.request(
                                  DateTime.now(),
                                  reason: reason,
                                );
                              }
                            }),
                      child: const Text('申请普通解除'),
                    ),
                  if (readyAt != null) ...[
                    OutlinedButton(
                      onPressed: busy || !yes
                          ? null
                          : () => run(() async {
                              await scheduler.confirm(DateTime.now());
                            }),
                      child: const Text('确认普通解除'),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              await scheduler.cancel(DateTime.now());
                            }),
                      child: const Text('取消申请'),
                    ),
                  ],
                  TextButton(
                    onPressed: safetyExiting ? null : exitNow,
                    child: const Text('立即安全退出作息'),
                  ),
                ],
              ),
            ],
          ],
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('作息限制')),
    body: FutureBuilder(
      future: settings,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const Center(child: Text('无法读取作息规则。'));
        final value = snapshot.data;
        if (value == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return PageBody(
          children: [
            nightStatus(),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: busy
                      ? null
                      : () => run(() => prepareGoodnight(useAi: false)),
                  child: const Text('编辑本地晚安话'),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => run(() => prepareGoodnight(useAi: true)),
                  child: const Text('预览并生成晚安话'),
                ),
              ],
            ),
            FutureBuilder(
              future: service,
              builder: (context, health) {
                if (health.data != false) return const SizedBox.shrink();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('系统执行通道当前不可用。本页可编辑本机日程和解除申请。'),
                    if (android)
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: () => run(
                              () => _usage.invokeMethod<void>('settings'),
                            ),
                            child: const Text('使用情况访问'),
                          ),
                          TextButton(
                            onPressed: () => run(
                              () =>
                                  _usage.invokeMethod<void>('limitPermission'),
                            ),
                            child: const Text('无障碍设置'),
                          ),
                        ],
                      ),
                  ],
                );
              },
            ),
            SwitchListTile(
              title: const Text('启用本机作息'),
              value: value.enabled,
              onChanged: busy
                  ? null
                  : (enabled) => run(() => save(value, enabled: enabled)),
            ),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => run(
                          () => save(
                            value,
                            rules: {
                              ...value.rules,
                              for (var day = 1; day <= 5; day++)
                                day: BedtimeScheduler.example,
                            },
                          ),
                        ),
                  child: const Text('填入工作日示例'),
                ),
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => run(
                          () => save(
                            value,
                            rules: {
                              ...value.rules,
                              6: BedtimeScheduler.example,
                              7: BedtimeScheduler.example,
                            },
                          ),
                        ),
                  child: const Text('填入周末示例'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : () => run(() => markRest(true)),
                  child: const Text('临时休息日'),
                ),
                TextButton(
                  onPressed: busy ? null : () => run(() => markRest(false)),
                  child: const Text('恢复该日作息'),
                ),
              ],
            ),
            for (var day = 1; day <= 7; day++)
              ListTile(
                title: Text(
                  '星期${['一', '二', '三', '四', '五', '六', '日'][day - 1]}',
                ),
                subtitle: Text(switch (value.rules[day]) {
                  final rule? =>
                    '${time(rule.startMinute)} – ${time(rule.endMinute)}',
                  null => '未安排',
                }),
                onTap: busy ? null : () => run(() => editDay(value, day)),
                trailing: value.rules.containsKey(day)
                    ? IconButton(
                        tooltip: '移除此日时段',
                        icon: const Icon(Icons.close),
                        onPressed: busy
                            ? null
                            : () => run(() {
                                final updated = {...value.rules}..remove(day);
                                return save(
                                  value,
                                  enabled: updated.isNotEmpty && value.enabled,
                                  rules: updated,
                                );
                              }),
                      )
                    : null,
              ),
            ListTile(
              title: Text('提前提醒 ${value.remindMinutes} 分钟'),
              onTap: busy ? null : () => run(() => chooseMinutes(value, false)),
            ),
            ListTile(
              title: Text('冷静期 ${value.coolingMinutes} 分钟'),
              onTap: busy ? null : () => run(() => chooseMinutes(value, true)),
            ),
            ListTile(
              title: const Text('冷静期起点'),
              trailing: DropdownButton<CoolingAnchor>(
                value: value.anchor,
                items: const [
                  DropdownMenuItem(
                    value: CoolingAnchor.request,
                    child: Text('提交申请'),
                  ),
                  DropdownMenuItem(
                    value: CoolingAnchor.start,
                    child: Text('作息开始'),
                  ),
                ],
                onChanged: busy
                    ? null
                    : (valueAnchor) {
                        if (valueAnchor != null) {
                          run(() => save(value, anchor: valueAnchor));
                        }
                      },
              ),
            ),
            SwitchListTile(
              title: const Text('在每日总结中显示作息次数'),
              subtitle: const Text('仅在本地总结记录普通解除申请和解除的次数'),
              value: value.includeInRecap,
              onChanged: busy
                  ? null
                  : (enabled) => run(() => scheduler.includeInRecap(enabled)),
            ),
            section(context, '作息管理应用'),
            const Text('请选择仅用于娱乐的应用。通信、支付、医疗和安全工具请设为作息白名单。'),
            if (android)
              const Text('Android 可识别的第三方游戏、音频和视频应用可参与作息。音视频使用保留系统操作的顶部提示。'),
            FutureBuilder(
              future: apps,
              builder: (context, results) => Column(
                children: [
                  if (results.data?.isEmpty ?? true)
                    const Text('可从应用时间中已选的娱乐应用设置作息。'),
                  for (final row in results.data ?? <Map<String, Object?>>[])
                    ListTile(
                      title: Text(row['name'] as String),
                      subtitle: row['eligible'] == false
                          ? const Text('系统无法确认可安全覆盖')
                          : null,
                      trailing: DropdownButton<String>(
                        value: row['exempt'] == null
                            ? 'none'
                            : row['exempt'] == 1
                            ? 'exempt'
                            : 'managed',
                        items: [
                          const DropdownMenuItem(
                            value: 'none',
                            child: Text('未管理'),
                          ),
                          DropdownMenuItem(
                            value: 'managed',
                            enabled: row['eligible'] != false,
                            child: const Text('作息限制'),
                          ),
                          const DropdownMenuItem(
                            value: 'exempt',
                            child: Text('作息白名单'),
                          ),
                        ],
                        onChanged: busy
                            ? null
                            : (mode) {
                                if (mode != null) {
                                  run(
                                    () => scheduler.setTarget(
                                      row['id'] as String,
                                      managed: mode == 'managed',
                                      exempt: mode == 'exempt',
                                    ),
                                  );
                                }
                              },
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
}
