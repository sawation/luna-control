import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../../ui.dart';
import '../providers.dart';
import '../siwc/settings_panel.dart';
import 'shared.dart';
import 'platform_reminders.dart';
import 'store.dart';

class PersonaMemoryPage extends StatefulWidget {
  const PersonaMemoryPage({super.key, required this.db});
  final Database db;

  @override
  State<PersonaMemoryPage> createState() => _PersonaMemoryPageState();
}

class _PersonaMemoryPageState extends State<PersonaMemoryPage> {
  late final store = ChatStore(widget.db);
  late Future<_PersonalData> data = load();
  bool busy = false;
  String? error;

  Future<_PersonalData> load() async {
    await store.initialize();
    return (
      provider: await store.setting('provider', 'manual'),
      persona: await store.activePersonaId(),
      personas: await store.personas(),
      memories: await store.memories(),
      reminders: await store.reminders(),
    );
  }

  Future<void> perform(Future<void> Function() run) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await run();
    } on FormatException catch (failure) {
      if (mounted) setState(() => error = failure.message);
    } catch (_) {
      if (mounted) setState(() => error = '无法完成本地设置操作。');
    } finally {
      if (mounted) {
        setState(() {
          data = load();
          busy = false;
        });
      }
    }
  }

  Future<void> editPersona([int? id]) async {
    final persona = id == null ? <String, String>{} : await store.profile(id);
    if (!mounted) return;
    final result = await showDialog<_PersonaEdit>(
      context: context,
      builder: (context) => _EditPersona(persona),
    );
    if (result == null) return;
    final saved = await store.savePersona(
      result.profile,
      id: id,
      art: result.art,
    );
    await store.selectPersona(saved);
  }

  Future<void> editMemory([ChatRow? memory]) async {
    final current = await askText(
      context,
      '记忆内容',
      value: memory?['body'] as String? ?? '',
      limit: 4000,
      lines: 7,
    );
    if (current == null || current.isEmpty || !mounted) return;
    final tags = await askText(
      context,
      '标签（以逗号分隔）',
      value: memory?['tags'] as String? ?? '',
      limit: 300,
    );
    if (tags == null || !mounted) return;
    final category = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('记忆类别'),
        children: [
          for (final item in memoryCategories)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, item),
              child: Text(item),
            ),
        ],
      ),
    );
    if (category != null) {
      await store.saveMemory(
        category,
        current,
        tags,
        id: memory?['id'] as int?,
      );
    }
  }

  Future<void> importPersona() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (file == null) return;
    if ((await file.length() ?? 0) > 34 * 1024 * 1024) {
      throw const FormatException('人格文件过大。');
    }
    final id = await store.importPersona(utf8.decode(await file.readAsBytes()));
    await store.selectPersona(id);
  }

  Future<void> editReminders(Map<String, String> slots) async {
    final content = await askText(
      context,
      '每行一个提醒，例如 08:00 早上好',
      value: slots.entries
          .map((entry) => '${entry.key} ${entry.value}')
          .join('\n'),
      limit: 7500,
      lines: 10,
    );
    if (content == null) return;
    final next = <String, String>{};
    for (final line
        in content
            .split('\n')
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)) {
      final value = RegExp(r'^(\d\d:\d\d)\s+(.+)$').firstMatch(line);
      if (value == null || next.containsKey(value[1])) {
        throw const FormatException('请填写时间及内容，每个时间仅能出现一次。');
      }
      next[value[1]!] = value[2]!;
    }
    await store.saveReminders(next);
    await PlatformReminders(store).updateSlots();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: data,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Center(child: Text('无法读取本地设置。'));
      final state = snapshot.data;
      if (state == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return PageBody(
        children: [
          const Heading('AI 与人格'),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section(context, 'AI 提供方'),
                for (final provider in providerChoices)
                  ListTile(
                    enabled: !busy,
                    selected: state.provider == provider.id,
                    onTap: busy
                        ? null
                        : () => perform(
                            () => store.setSetting('provider', provider.id),
                          ),
                    title: Text(provider.name),
                    subtitle: Text(provider.status),
                    trailing: state.provider == provider.id
                        ? const Icon(Icons.check)
                        : null,
                  ),
                if (state.provider == 'chatgpt') const SubscriptionPanel(),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section(context, '自定义人格'),
                for (final row in state.personas)
                  ListTile(
                    title: Text(
                      (jsonDecode(row['profile'] as String) as Map)['name']
                          as String,
                    ),
                    selected: row['id'] == state.persona,
                    onTap: busy
                        ? null
                        : () => perform(
                            () => store.selectPersona(row['id'] as int),
                          ),
                    trailing: IconButton(
                      tooltip: '编辑人格',
                      onPressed: busy
                          ? null
                          : () => perform(() => editPersona(row['id'] as int)),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: busy ? null : () => perform(editPersona),
                      child: const Text('添加人格'),
                    ),
                    OutlinedButton(
                      onPressed: busy ? null : () => perform(importPersona),
                      child: const Text('导入'),
                    ),
                    if (state.persona != 0)
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => perform(() async {
                                await saveChatFile(
                                  'luna-persona.json',
                                  await store.exportPersona(state.persona),
                                );
                              }),
                        child: const Text('导出当前人格'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section(context, '本地长期记忆'),
                for (final memory in state.memories)
                  ListTile(
                    title: Text(memory['body'] as String),
                    subtitle: Text('${memory['category']} · ${memory['tags']}'),
                    onTap: busy
                        ? null
                        : () => perform(() => editMemory(memory)),
                    trailing: IconButton(
                      tooltip: '删除记忆',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: busy
                          ? null
                          : () => perform(() async {
                              if (await confirmChatAction(
                                context,
                                '删除记忆',
                                memory['body'] as String,
                                action: '删除',
                              )) {
                                await store.removeMemory(memory['id'] as int);
                              }
                            }),
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: busy ? null : () => perform(editMemory),
                      child: const Text('添加记忆'),
                    ),
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => perform(
                              () => saveChatFile(
                                'luna-memories.json',
                                jsonEncode(state.memories),
                              ),
                            ),
                      child: const Text('导出记忆'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section(context, '本地提醒'),
                const Text('应用运行时，提醒会出现在「任务与提醒」会话。'),
                if (PlatformReminders.android || PlatformReminders.windows)
                  FutureBuilder(
                    future: PlatformReminders(store).enabled(),
                    builder: (context, snapshot) => SwitchListTile(
                      title: const Text('系统通知'),
                      subtitle: Text(
                        PlatformReminders.android
                            ? '允许安卓在应用关闭时发送本地提醒。'
                            : 'Luna Control 运行或最小化时，在 Windows 通知区域提醒。',
                      ),
                      value: snapshot.data ?? false,
                      onChanged: busy || !snapshot.hasData
                          ? null
                          : (value) => perform(() async {
                              if (!await PlatformReminders(store)
                                  .setEnabled(value)) {
                                throw const FormatException(
                                  '请在系统设置中允许 Luna Control 通知。',
                                );
                              }
                            }),
                    ),
                  ),
                for (final slot in state.reminders.entries)
                  ListTile(title: Text(slot.key), subtitle: Text(slot.value)),
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => perform(() => editReminders(state.reminders)),
                  child: const Text('编辑提醒'),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

typedef _PersonalData = ({
  String provider,
  int persona,
  List<ChatRow> personas,
  List<ChatRow> memories,
  Map<String, String> reminders,
});
typedef _PersonaEdit = ({
  Map<String, String> profile,
  Map<String, Uint8List?> art,
});

class _EditPersona extends StatefulWidget {
  const _EditPersona(this.profile);
  final Map<String, String> profile;

  @override
  State<_EditPersona> createState() => _EditPersonaState();
}

class _EditPersonaState extends State<_EditPersona> {
  late final inputs = {
    for (final name in personaFields.keys)
      name: TextEditingController(text: widget.profile[name]),
  };
  final art = <String, Uint8List?>{};
  String? error;

  @override
  void dispose() {
    for (final input in inputs.values) {
      input.dispose();
    }
    super.dispose();
  }

  Future<void> chooseArt(String kind) async {
    try {
      final image = await chooseChatImage();
      if (mounted && image != null) setState(() => art[kind] = image);
    } catch (_) {
      if (mounted) setState(() => error = '无法读取这张图片。');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('编辑人格'),
    content: SizedBox(
      width: 520,
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final field in personaFields.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextField(
                controller: inputs[field.key],
                maxLength: field.key == 'name' ? 100 : 4000,
                maxLines: field.key == 'name' ? 1 : 3,
                minLines: 1,
                decoration: InputDecoration(
                  labelText: field.value,
                  counterText: '',
                ),
              ),
            ),
          for (final field in artFields.entries)
            ListTile(
              title: Text(field.value),
              subtitle: art[field.key] != null ? const Text('已选取') : null,
              onTap: () => chooseArt(field.key),
              trailing: IconButton(
                tooltip: '清除${field.value}',
                icon: const Icon(Icons.clear),
                onPressed: () => setState(() => art[field.key] = null),
              ),
            ),
          if (error != null) Text(error!),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, (
          profile: inputs.map((key, input) => MapEntry(key, input.text)),
          art: art,
        )),
        child: const Text('保存'),
      ),
    ],
  );
}
