import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'cache.dart';
import 'ui.dart';

Future<void> saveJson(String name, Object? value) async {
  final formatted = const JsonEncoder.withIndent('  ').convert(value);
  await FilePicker.saveFile(
    fileName: name,
    bytes: Uint8List.fromList(utf8.encode(formatted)),
  );
}

class PersonaPage extends StatefulWidget {
  final LunaApi api;

  const PersonaPage({super.key, required this.api});

  @override
  State<PersonaPage> createState() => _PersonaPageState();
}

class _PersonaPageState extends State<PersonaPage> {
  static const inputs = {
    'name': 'AI 名称',
    'description': '人格描述',
    'prompt': '系统提示词',
    'tone': '说话风格',
    'voice': '固定音色 ID',
    'review_standard': '任务评价标准',
    'memory': '长期记忆摘要',
  };
  static const sliderLabels = {
    'strictness': '严格程度',
    'gentleness': '温柔程度',
    'initiative': '主动提醒程度',
  };
  final form = {for (final key in inputs.keys) key: TextEditingController()};
  final levels = {for (final key in sliderLabels.keys) key: 50.0};
  Json data = {};
  bool loading = true;
  bool busy = false;
  String? feedback;

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    try {
      final profile = await widget.api.request('/persona') as Json;
      if (mounted) apply(profile);
    } catch (failure) {
      if (mounted) {
        setState(() {
          feedback = errorText(failure);
          loading = false;
        });
      }
    }
  }

  void apply(Json profile) {
    setState(() {
      data = profile;
      for (final pair in form.entries) {
        pair.value.text = profile[pair.key] as String? ?? '';
      }
      for (final key in levels.keys.toList()) {
        levels[key] = (profile[key] as num?)?.toDouble().clamp(0, 100) ?? 50;
      }
      loading = false;
    });
  }

  Json values() => {
    for (final entry in form.entries) entry.key: entry.value.text,
    for (final entry in levels.entries) entry.key: entry.value.round(),
    'avatar_id': data['avatar_id'],
    'background_id': data['background_id'],
  };

  Future<void> perform(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      feedback = null;
    });
    try {
      await operation();
    } catch (failure) {
      if (mounted) setState(() => feedback = errorText(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> image(String kind) => perform(() async {
    final file = await pickImage();
    if (file == null) return;
    final id = await uploadImage(widget.api, file);
    if (mounted) {
      setState(() {
        data['${kind}_id'] = id;
        data.remove('${kind}_url');
        feedback = '图片待保存';
      });
    }
  });

  Future<void> save() => perform(() async {
    if (form['name']!.text.trim().isEmpty) {
      throw const ApiException('请输入 AI 名称');
    }
    final updated = await widget.api.request(
      '/persona',
      method: 'PUT',
      data: values(),
    ) as Json;
    if (mounted) {
      apply(updated);
      setState(() => feedback = '人格设置已保存');
    }
  });

  Future<void> importFile() => perform(() async {
    final result = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (result == null) return;
    final parsed = jsonDecode(utf8.decode(await result.readAsBytes()));
    if (parsed is! Json) throw const ApiException('请选择一份人格配置 JSON');
    if (mounted) {
      apply({
        for (final key in [...inputs.keys, ...sliderLabels.keys])
          if (parsed.containsKey(key)) key: parsed[key],
      });
    }
  });

  @override
  void dispose() {
    for (final controller in form.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageBody(
    children: [
      const Heading('AI 人格', caption: '设定名称、外观和交流风格。'),
      if (loading) const LinearProgressIndicator(),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in inputs.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: field(
                  form[entry.key]!,
                  entry.value,
                  lines: (entry.key == 'name' || entry.key == 'voice') ? 1 : 3,
                ),
              ),
            for (final entry in sliderLabels.entries) ...[
              Text('${entry.value}  ${levels[entry.key]!.round()}'),
              Slider(
                value: levels[entry.key]!,
                max: 100,
                divisions: 20,
                onChanged: (number) =>
                    setState(() => levels[entry.key] = number),
              ),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy || loading ? null : () => image('avatar'),
                  child: const Text('上传头像'),
                ),
                OutlinedButton(
                  onPressed: busy || loading ? null : () => image('background'),
                  child: const Text('上传背景'),
                ),
                OutlinedButton(
                  onPressed: busy || loading ? null : importFile,
                  child: const Text('导入配置'),
                ),
                OutlinedButton(
                  onPressed: busy || loading
                      ? null
                      : () => perform(() {
                          final profile = values()
                            ..remove('avatar_id')
                            ..remove('background_id');
                          return saveJson('luna-persona.json', profile);
                        }),
                  child: const Text('导出配置'),
                ),
                FilledButton(
                  onPressed: busy || loading ? null : save,
                  child: const Text('保存人格'),
                ),
              ],
            ),
            if (feedback != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(feedback!),
              ),
          ],
        ),
      ),
    ],
  );
}

class SettingsPage extends StatefulWidget {
  final LunaApi api;
  final LocalCache cache;
  final ValueChanged<int> navigate;
  final ValueChanged<bool> themeChanged;

  const SettingsPage({
    super.key,
    required this.api,
    required this.cache,
    required this.navigate,
    required this.themeChanged,
  });

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Json? data;
  String? notice;
  bool busy = false;
  bool developer = false;
  final displayName = TextEditingController();
  final limit = TextEditingController();
  final merge = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    try {
      final settings = await widget.api.request('/settings') as Json;
      if (mounted) {
        setState(() {
          data = settings;
          displayName.text = settings['display_name'] as String;
          limit.text = '${settings['daily_event_limit']}';
          merge.text = '${settings['merge_seconds']}';
        });
      }
    } catch (failure) {
      if (mounted) setState(() => notice = errorText(failure));
    }
  }

  Future<void> action(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await operation();
    } catch (failure) {
      if (mounted) setState(() => notice = errorText(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() => action(() async {
    final limitValue = int.tryParse(limit.text);
    final window = int.tryParse(merge.text);
    if (limitValue == null ||
        limitValue < 1 ||
        limitValue > 1000 ||
        window == null ||
        window < 0 ||
        window > 60 ||
        displayName.text.trim().isEmpty) {
      throw const ApiException('请填写名称、每日额度 1 到 1000 和合并窗口 0 到 60 秒');
    }
    await widget.api.request(
      '/settings',
      method: 'PUT',
      data: {
        ...data!,
        'display_name': displayName.text.trim(),
        'daily_event_limit': limitValue,
        'merge_seconds': window,
      },
    );
    if (mounted) {
      widget.themeChanged(data!['theme'] == 'dim');
      setState(() => notice = '设置已保存');
    }
  });

  Future<void> confirm(String title, Future<void> Function() operation) async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: const Text('此操作将永久移除对应的数据。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (answer == true && mounted) await action(operation);
  }

  Future<void> deleteAccount() async {
    final password = await showDialog<String>(
      context: context,
      builder: (_) => const PasswordDialog(),
    );
    if (!mounted || password == null) return;
    await action(() async {
      final owner = widget.api.userId!;
      await widget.api.request(
        '/account',
        method: 'DELETE',
        data: {'password': password},
      );
      try {
        await widget.cache.clear(owner);
      } finally {
        await widget.api.clearSession();
      }
    });
  }

  Widget toggle(String key, String label) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    value: data![key] as bool,
    title: Text(label),
    onChanged: busy ? null : (value) => setState(() => data![key] = value),
  );

  @override
  void dispose() {
    displayName.dispose();
    limit.dispose();
    merge.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageBody(
    children: [
      const Heading('设置'),
      if (notice != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(notice!),
        ),
      if (data == null && notice == null) const LinearProgressIndicator(),
      if (data != null)
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              section(context, '账号与界面'),
              Text(data!['email'] as String),
              const SizedBox(height: 12),
              field(displayName, '应用显示名称'),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: data!['theme'] as String,
                decoration: const InputDecoration(labelText: '主题'),
                items: const [
                  DropdownMenuItem(value: 'dark', child: Text('深紫')),
                  DropdownMenuItem(value: 'dim', child: Text('柔和紫')),
                ],
                onChanged: busy ? null : (value) => data!['theme'] = value,
              ),
              toggle('notifications_enabled', '显示未读提醒'),
              toggle('mock_enabled', '允许管理台生成 Mock 回复'),
              toggle('events_paused', '暂停事件派发'),
              const SizedBox(height: 8),
              field(limit, '每日事件额度', keyboard: TextInputType.number),
              const SizedBox(height: 8),
              field(merge, '消息合并窗口（秒）', keyboard: TextInputType.number),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(
                  onPressed: busy ? null : save,
                  child: const Text('保存设置'),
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
            section(context, '服务器与数据'),
            Text(
              widget.api.root.toString(),
              style: const TextStyle(color: muted),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: () => widget.navigate(5),
                  child: const Text('AI 人格'),
                ),
                OutlinedButton(
                  onPressed: () => widget.navigate(6),
                  child: const Text('历史记录'),
                ),
                OutlinedButton(
                  onPressed: () async {
                    if (!await launchUrl(
                          widget.api.resolve('/admin/'),
                          mode: LaunchMode.externalApplication,
                        ) &&
                        context.mounted) {
                      inform(context, '无法打开管理台');
                    }
                  },
                  child: const Text('打开管理台'),
                ),
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => action(() async {
                          await saveJson(
                            'luna-export.json',
                            await widget.api.request('/account/export'),
                          );
                        }),
                  child: const Text('导出数据'),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => confirm('清除全部留言？', () async {
                          await widget.api.request(
                            '/account/chat',
                            method: 'DELETE',
                          );
                          if (mounted) setState(() => notice = '留言已清除');
                        }),
                  child: const Text('清除留言'),
                ),
                TextButton(
                  onPressed: busy ? null : deleteAccount,
                  child: const Text('删除账号'),
                ),
                TextButton(
                  onPressed: busy ? null : () => action(widget.api.signOut),
                  child: const Text('退出登录'),
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('开发者调试'),
              value: developer,
              onChanged: (value) => setState(() => developer = value),
            ),
            if (developer)
              OutlinedButton(
                onPressed: () => action(() async {
                  final event = await widget.api.request(
                    '/admin/events',
                    method: 'POST',
                    data: {
                      'event_type': 'daily_summary.requested',
                      'request_key': widget.api.newKey(),
                    },
                  ) as Json;
                  if (mounted) {
                    setState(() => notice = "测试事件 ${event['id']} 已入队");
                  }
                }),
                child: const Text('创建测试事件'),
              ),
          ],
        ),
      ),
    ],
  );
}

class PasswordDialog extends StatefulWidget {
  const PasswordDialog({super.key});

  @override
  State<PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<PasswordDialog> {
  final password = TextEditingController();

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('永久删除账号'),
    content: field(password, '输入密码确认', obscure: true),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, password.text),
        child: const Text('删除账号'),
      ),
    ],
  );
}

class HistoryPage extends StatefulWidget {
  final LunaApi api;

  const HistoryPage({super.key, required this.api});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  String period = 'week';
  Json? data;
  String? error;
  int generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    final requestId = ++generation;
    final now = DateTime.now();
    final offset = period == 'week' ? now.weekday - 1 : 0;
    final start = period == 'month'
        ? DateTime(now.year, now.month)
        : DateTime(now.year, now.month, now.day - offset);
    try {
      final result = await widget.api.request(
        '/history?period=$period&since=${Uri.encodeQueryComponent(start.toUtc().toIso8601String())}',
      ) as Json;
      if (mounted && requestId == generation) {
        setState(() {
          data = result;
          error = null;
        });
      }
    } catch (failure) {
      if (mounted && requestId == generation) {
        setState(() => error = errorText(failure));
      }
    }
  }

  @override
  Widget build(BuildContext context) => PageBody(
    children: [
      const Heading('历史记录'),
      Wrap(
        spacing: 8,
        children: [
          for (final entry in [('day', '今日'), ('week', '本周'), ('month', '本月')])
            ChoiceChip(
              label: Text(entry.$2),
              selected: period == entry.$1,
              onSelected: (_) {
                setState(() {
                  period = entry.$1;
                  data = null;
                });
                unawaited(load());
              },
            ),
        ],
      ),
      const SizedBox(height: 16),
      if (error != null) Text(error!),
      if (data == null && error == null) const LinearProgressIndicator(),
      if (data != null) ...[
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              section(context, '完成情况'),
              Text(completionRate()),
              Text(
                "积分变化 ${rows(data!['points']).fold<int>(0, (sum, row) => sum + (row['delta'] as int))}",
              ),
              Text(
                "专注 ${rows(data!['timers']).fold<int>(0, (sum, row) => sum + (row['elapsed_seconds'] as int)) ~/ 60} 分钟",
              ),
              Text(
                "审核通过 ${rows(data!['reviews']).where((row) => row['approved'] == true).length} 次",
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        group(
          '学习、运动与其他任务',
          'tasks',
          (row) => (
            row['title'] as String,
            "${row['category']} · ${definitions[row['status']]} · ${stamp(row['created_at'])}",
          ),
        ),
        group(
          '积分流水',
          'points',
          (row) =>
              ("${row['delta']} · ${row['reason']}", stamp(row['created_at'])),
        ),
        group(
          '专注记录',
          'timers',
          (row) => (
            "${(row['elapsed_seconds'] as int) ~/ 60} / ${row['minutes']} 分钟",
            stamp(row['started_at']),
          ),
        ),
        group(
          '设备操作',
          'device_logs',
          (row) => (
            "${definitions[row['action']]} · ${row['detail']}",
            stamp(row['created_at']),
          ),
        ),
      ],
    ],
  );

  String completionRate() {
    final tasks = rows(data?['tasks'])
        .where((task) => task['status'] != 'cancelled');
    final total = tasks.length;
    if (total == 0) return '任务完成率 —';
    final completed = tasks
        .where((task) => task['status'] == 'completed')
        .length;
    return '任务完成率 ${(completed * 100 / total).round()}%（$completed / $total）';
  }

  Widget group(
    String title,
    String key,
    (String, String) Function(Json) display,
  ) {
    final items = rows(data?[key]);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            section(context, title),
            if (items.isEmpty)
              const Text('此时段暂无记录。', style: TextStyle(color: muted)),
            for (final row in items.take(40))
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(display(row).$1),
                subtitle: Text(display(row).$2),
              ),
          ],
        ),
      ),
    );
  }
}
