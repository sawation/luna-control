import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../../ui.dart';
import '../bedtime/page.dart';
import '../chat/shared.dart';
import '../chat/store.dart';
import '../providers.dart';
import 'rewards.dart';
import 'store.dart';
import 'time_review.dart';
import 'windows_monitor.dart';

class UsagePage extends StatefulWidget {
  const UsagePage({super.key, required this.db, this.windowsMonitor});
  final WindowsUsageMonitor? windowsMonitor;
  final Database db;

  @override
  State<UsagePage> createState() => _UsagePageState();
}

class _UsagePageState extends State<UsagePage> with WidgetsBindingObserver {
  late final store = UsageStore(widget.db);
  static const channel = MethodChannel('luna/usage');
  late Future<_UsageView> data = load();
  String? status;
  bool busy = false;
  bool sampling = false;
  bool get android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool get native => android || widget.windowsMonitor != null;

  Future<_UsageView> load() async {
    await store.initialize();
    final viewedAt = DateTime.now();
    final settings = await store.settings();
    var platformLimitAvailable = widget.windowsMonitor != null;
    var platformLimitRunning = platformLimitAvailable;
    if (android) {
      try {
        platformLimitAvailable =
            await channel.invokeMethod<bool>('limitAvailable') == true;
        platformLimitRunning =
            await channel.invokeMethod<bool>('limitRunning') == true;
      } on PlatformException {
        platformLimitAvailable = false;
      } on MissingPluginException {
        platformLimitAvailable = false;
      }
    }
    var permission = false;
    var current = false;
    if (native) {
      try {
        permission = await channel.invokeMethod<bool>('granted') ?? false;
        if (android && permission && settings['enabled'] == 1 && !sampling) {
          sampling = true;
          try {
            final now = DateTime.now().millisecondsSinceEpoch;
            final cursor = settings['cursor'] as int;
            final from = max(
              cursor,
              now - const Duration(days: 2).inMilliseconds,
            );
            if (from < now) {
              final slices = await channel.invokeListMethod<Object?>('slices', {
                'from': from,
                'to': now,
              });
              final rows = [
                for (final row in slices ?? <Object?>[])
                  Map<String, Object?>.from(row as Map),
              ];
              await store.ingest(from, now, rows);
            }
            current = true;
          } finally {
            sampling = false;
          }
        }
      } on PlatformException {
        current = false;
      } on MissingPluginException {
        current = false;
      }
    }
    final lastSample = widget.windowsMonitor?.lastSample;
    if (lastSample != null) {
      current = DateTime.now().millisecondsSinceEpoch - lastSample < 5000;
    }
    return (
      settings: settings,
      limitEnabled: await store.limitEnabled(),
      limitAvailable: platformLimitAvailable,
      limitRunning: platformLimitRunning,
      permission: permission,
      sampled: current,
      pools: await store.balances(viewedAt),
      week: await store.recentDays(viewedAt),
      apps: await widget.db.query('usage_app', orderBy: 'name'),
      requests: await widget.db.query(
        'usage_request',
        orderBy: 'id DESC',
        limit: 100,
      ),
      history: await widget.db.rawQuery(
        'SELECT day, pool, sum(used_ms) AS used FROM usage_daily GROUP BY day,pool ORDER BY day DESC LIMIT 35',
      ),
    );
  }

  Widget usageChart(String title, List<UsageRow> rows, String label) {
    final longest = rows.fold(1, (high, row) => max(high, row['used'] as int));
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          section(context, title),
          for (final row in rows) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 4),
              child: Text('${row[label]} · ${(row['used'] as int) ~/ 60000} 分钟'),
            ),
            LinearProgressIndicator(value: (row['used'] as int) / longest),
          ],
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !busy) {
      setState(() => data = load());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> perform(Future<void> Function() action) async {
    setState(() {
      busy = true;
      status = null;
    });
    try {
      await action();
    } on FormatException catch (error) {
      if (mounted) setState(() => status = error.message);
    } on ProviderError catch (error) {
      if (mounted) setState(() => status = error.message);
    } catch (_) {
      if (mounted) setState(() => status = '无法完成额度操作，请检查规则或系统权限。');
    } finally {
      if (mounted) {
        setState(() {
          data = load();
          busy = false;
        });
      }
    }
  }

  Future<int?> number(String title, [String value = '']) async {
    final text = await askText(context, title, value: value, limit: 4);
    if (text == null) return null;
    final parsed = int.tryParse(text);
    if (parsed == null) throw const FormatException('请填写整数分钟。');
    return parsed;
  }

  Future<void> pool([UsageRow? existing]) async {
    final title = await askText(
      context,
      '时间池名称',
      value: existing?['name'] as String? ?? '',
      limit: 100,
    );
    if (title == null || !mounted) return;
    final base = await number('每日基础额度（分钟）', '${existing?['base'] ?? 60}');
    if (base == null || !mounted) return;
    final floor = await number('最低额度（分钟）', '${existing?['floor'] ?? 0}');
    if (floor == null) return;
    await store.savePool(
      existing?['id'] as String? ??
          'pool-${DateTime.now().microsecondsSinceEpoch}',
      title,
      base,
      floor,
    );
  }

  Future<void> request(UsageRow row) async {
    final value = await number('申请增加的分钟');
    if (value == null || !mounted) return;
    final reason = await askText(context, '理由', limit: 2000);
    if (reason == null) return;
    await store.request(row['id'] as String, value, reason, DateTime.now());
  }

  Future<void> importReview() async {
    final text = await askText(context, '粘贴额外时间审批 JSON', lines: 8, limit: 5000);
    if (text == null) return;
    final parsed = jsonDecode(text);
    if (parsed is! Map<String, dynamic>) {
      throw const FormatException('请选择审批 JSON 对象。');
    }
    UsageStore.validateReview(parsed);
    if (!mounted ||
        !await confirmChatAction(context, '应用时间审批', text, action: '确认审批')) {
      return;
    }
    await store.review(parsed, DateTime.now());
  }

  Future<void> askAI(UsageRow row) async {
    final id = row['id'] as String;
    final input = await makeTimeReviewRequest(store, id, DateTime.now());
    final chat = ChatStore(widget.db);
    final provider = aiProvider(await chat.setting('provider', 'manual'));
    if (!mounted) return;
    final preview = ManualProvider.exportRequest(input);
    if (provider is ManualProvider || provider is MockProvider) {
      if (await confirmChatAction(context, '预览审批资料', preview, action: '复制')) {
        await Clipboard.setData(ClipboardData(text: preview));
        if (mounted) setState(() => status = '已复制审批资料，可粘贴回复 JSON。');
      }
      return;
    }
    if (provider is GrokSubscriptionProvider) {
      throw ProviderError(provider.status);
    }
    if (!await confirmChatAction(
      context,
      '确认发送给 ${provider.name}',
      preview,
      action: '发送审批申请',
    )) {
      return;
    }
    final proposal = await readTimeReview(
      provider.streamReply(input.approvedForTransfer()),
      id,
    );
    if (!mounted ||
        !await confirmChatAction(
          context,
          '应用时间审批',
          const JsonEncoder.withIndent('  ').convert(proposal),
          action: '确认审批',
        )) {
      return;
    }
    await store.review(proposal, DateTime.now());
  }

  Future<void> settings(UsageRow row) async {
    final fields = const JsonEncoder.withIndent('  ').convert({
      'reset_minute': row['reset_minute'],
      'reward_cap': row['reward_cap'],
      'deduct_cap': row['deduct_cap'],
      'exempt': row['exempt'] == 1,
    });
    final text = await askText(
      context,
      '规则。重置时间是从 00:00 开始的分钟数',
      value: fields,
      lines: 7,
      limit: 500,
    );
    if (text == null) return;
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic> ||
        value['reset_minute'] is! int ||
        value['reward_cap'] is! int ||
        value['deduct_cap'] is! int ||
        value['exempt'] is! bool) {
      throw const FormatException('请核对规则数据类型。');
    }
    await store.configure(
      reset: value['reset_minute'],
      rewardCap: value['reward_cap'],
      deductCap: value['deduct_cap'],
      exempt: value['exempt'],
    );
  }

  Future<void> adjustment(UsageRow row) async {
    final minutes = await number('次日调整分钟，扣减请填负数');
    if (minutes == null || !mounted) return;
    final reason = await askText(context, '次日调整理由', limit: 2000);
    if (reason == null) return;
    final now = DateTime.now();
    await widget.db.transaction(
      (tx) => applyAdjustment(
        tx,
        source: 'owner:${now.microsecondsSinceEpoch}',
        target: row['id'] as String,
        minutes: minutes,
        tomorrow: true,
        now: now,
        reason: reason,
      ),
    );
  }

  Future<void> manage(UsageRow pool) async {
    final result = await channel.invokeListMethod<Object?>('apps');
    if (!mounted) return;
    final apps = [
      for (final row in result ?? <Object?>[])
        Map<String, String>.from(row as Map),
    ];
    final selected = await showDialog<Map<String, String>>(
      context: context,
      builder: (context) => _SelectApp(apps),
    );
    if (selected == null) return;
    await store.manage(
      selected['id']!,
      selected['name']!,
      pool['id'] as String,
      DateTime.now(),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: data,
    builder: (context, state) {
      if (state.hasError) return const Center(child: Text('无法读取时间管理数据库。'));
      final value = state.data;
      if (value == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return PageBody(
        children: [
          const Heading('应用时间'),
          if (status != null) Text(status!),
          if (busy) const LinearProgressIndicator(),
          if (native)
            SwitchListTile(
              title: const Text('统计已选应用的前台使用时间'),
              subtitle: Text(
                !value.permission
                    ? android
                          ? '系统使用情况访问权限关闭'
                          : 'Windows 采集通道不可用'
                    : value.sampled
                    ? '已读取系统用量。本页打开或回到应用时更新。'
                    : '当前未更新系统用量',
              ),
              value: value.settings['enabled'] == 1 && value.permission,
              onChanged: busy
                  ? null
                  : (enabled) => perform(() async {
                      if (enabled && !value.permission && android) {
                        await channel.invokeMethod<void>('settings');
                      } else {
                        await store.setEnabled(enabled, DateTime.now());
                      }
                    }),
            )
          else
            const Text('当前平台可编辑额度与审批记录。系统前台统计尚未接入。'),
          if (value.limitAvailable)
            SwitchListTile(
              title: Text(android ? '为已选游戏显示额度限制' : 'Windows 额度提醒'),
              subtitle: Text(
                android
                    ? value.limitRunning
                          ? '只覆盖系统识别的第三方游戏，可随时手动解除。'
                          : '需要启用系统无障碍服务。服务只看应用包名。'
                    : '在系统通知区域和 Luna 显示提醒，可在 Luna 手动解除。',
              ),
              value: value.limitEnabled && value.limitRunning,
              onChanged: busy
                  ? null
                  : (enabled) => perform(() async {
                      if (android && enabled && !value.limitRunning) {
                        await channel.invokeMethod<void>('limitPermission');
                        return;
                      }
                      await store.setLimitEnabled(enabled);
                    }),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: busy ? null : () => perform(pool),
                child: const Text('建立时间池'),
              ),
              OutlinedButton(
                onPressed: busy ? null : () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(builder: (_) => BedtimePage(
                    db: widget.db, serviceAvailable: native && value.limitRunning && value.permission,
                  )),
                ),
                child: const Text('作息限制'),
              ),
              OutlinedButton(
                onPressed: busy ? null : () => perform(importReview),
                child: const Text('导入审批'),
              ),
              OutlinedButton(
                onPressed: busy
                    ? null
                    : () => perform(() => settings(value.settings)),
                child: const Text('额度规则'),
              ),
              if (native)
                OutlinedButton(
                  onPressed: busy ? null : () => perform(() async {}),
                  child: const Text('刷新用量'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          for (final row in value.pools)
            Card(
              child: ListTile(
                title: Text(row['name'] as String),
                subtitle: Text(
                  '已用 ${(row['used'] as int) ~/ 60000} 分钟 · 剩余 ${UsageStore.left(row) ~/ 60000} 分钟\n'
                  '基础 ${row['base']} · 奖励 ${row['bonus']} · 扣减 ${row['deduction']}'
                  '${row['released'] == 1
                      ? ' · 今日已手动解除'
                      : UsageStore.left(row) == 0
                      ? ' · 已达今日额度'
                      : ''}',
                ),
                trailing: PopupMenuButton<String>(
                  tooltip: '时间池操作',
                  enabled: !busy,
                  onSelected: (action) => perform(() async {
                    switch (action) {
                      case 'manage':
                        await manage(row);
                      case 'request':
                        await request(row);
                      case 'adjust':
                        await adjustment(row);
                      case 'release':
                        await store.overrideToday(
                          row['id'] as String,
                          DateTime.now(),
                        );
                      case 'edit':
                        await pool(row);
                    }
                  }),
                  itemBuilder: (context) => [
                    if (native && value.permission)
                      const PopupMenuItem(value: 'manage', child: Text('添加应用')),
                    const PopupMenuItem(
                      value: 'request',
                      child: Text('申请额外时间'),
                    ),
                    const PopupMenuItem(value: 'adjust', child: Text('次日调整')),
                    const PopupMenuItem(
                      value: 'release',
                      child: Text('手动解除今日限额'),
                    ),
                    const PopupMenuItem(value: 'edit', child: Text('编辑额度')),
                  ],
                ),
              ),
            ),
          if (value.apps.isNotEmpty) section(context, '已选应用'),
          for (final app in value.apps)
            ListTile(
              title: Text(app['name'] as String),
              trailing: IconButton(
                tooltip: '移除应用',
                onPressed: busy
                    ? null
                    : () => perform(() => store.release(app['id'] as String)),
                icon: const Icon(Icons.remove_circle_outline),
              ),
            ),
          if (value.requests.isNotEmpty) section(context, '额外时间申请'),
          for (final entry in value.requests)
            ListTile(
              title: Text('${entry['minutes']} 分钟 · ${entry['reason']}'),
              subtitle: SelectableText(
                '编号 ${entry['id']}\n${const {'pending': '待处理', 'approve': '批准', 'partial_approve': '部分批准', 'deny': '拒绝'}[entry['state']]} ${entry['response'] ?? ''}'
                '${entry['suggestion'] == null ? '' : "\n${entry['suggestion']}"}',
              ),
              trailing: entry['state'] == 'pending'
                  ? TextButton(
                      onPressed: busy ? null : () => perform(() => askAI(entry)),
                      child: const Text('AI 审批'),
                    )
                  : null,
            ),
          if (value.pools.isNotEmpty) ...[
            const SizedBox(height: 12),
            usageChart('今日各时间池用量', value.pools, 'name'),
            const SizedBox(height: 12),
            usageChart('近七日用量', value.week, 'day'),
          ],
          if (value.history.isNotEmpty) section(context, '使用历史'),
          for (final day in value.history)
            ListTile(
              title: Text(day['day'] as String),
              subtitle: Text(
                '${value.pools.where((row) => row['id'] == day['pool']).firstOrNull?['name'] ?? day['pool']} · ${(day['used'] as int) ~/ 60000} 分钟',
              ),
            ),
        ],
      );
    },
  );
}

typedef _UsageView = ({
  UsageRow settings,
  bool limitEnabled,
  bool limitAvailable,
  bool limitRunning,
  bool permission,
  bool sampled,
  List<UsageRow> pools,
  List<UsageRow> week,
  List<UsageRow> apps,
  List<UsageRow> requests,
  List<UsageRow> history,
});

class _SelectApp extends StatefulWidget {
  const _SelectApp(this.apps);
  final List<Map<String, String>> apps;

  @override
  State<_SelectApp> createState() => _SelectAppState();
}

class _SelectAppState extends State<_SelectApp> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final matches = widget.apps
        .where((app) => app['name']!.toLowerCase().contains(query))
        .toList();
    return AlertDialog(
      title: const Text('选择应用'),
      content: SizedBox(
        width: 420,
        height: 360,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(labelText: '搜索应用'),
              onChanged: (text) =>
                  setState(() => query = text.trim().toLowerCase()),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: matches.length,
                itemBuilder: (context, index) => ListTile(
                  title: Text(matches[index]['name']!),
                  onTap: () => Navigator.pop(context, matches[index]),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
