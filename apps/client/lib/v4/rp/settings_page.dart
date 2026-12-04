import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../chat/shared.dart';
import '../chat/store.dart';
import '../subscription.dart';
import 'character_card.dart';
import 'engine.dart';

class RoleplaySettingsPage extends StatefulWidget {
  const RoleplaySettingsPage({super.key, required this.db});
  final Database db;

  @override
  State<RoleplaySettingsPage> createState() => _RoleplaySettingsPageState();
}

class _RoleplaySettingsPageState extends State<RoleplaySettingsPage> {
  late final roleplay = RoleplayStore(widget.db);
  late final chat = ChatStore(widget.db);
  late Future<RpPreferences> values = roleplay.preferences();
  late final model = selectedModel();
  bool busy = false;

  Future<String?> selectedModel() async {
    if (await chat.setting('provider', 'manual') != 'chatgpt') return null;
    return (await subscription.selection()).$1;
  }

  Future<void> run(Future<void> Function() job) async {
    setState(() => busy = true);
    try {
      await job();
    } catch (failure) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              failure is FormatException ? failure.message : '无法完成本地角色配置。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          values = roleplay.preferences();
        });
      }
    }
  }

  Future<void> save(
    RpPreferences old, {
    bool? enabled,
    RpMode? mode,
    String? style,
    String? barred,
    String? skill,
  }) => roleplay.configure((
    enabled: enabled ?? old.enabled,
    mode: mode ?? old.mode,
    style: style ?? old.style,
    barred: barred ?? old.barred,
    skill: skill ?? old.skill,
  ));

  Future<Uint8List?> pick(List<String> extensions, int limit) async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    if (file == null) return null;
    final length = await file.length();
    if (length == null || length > limit) {
      throw const FormatException('文件超过此格式的上限。');
    }
    return file.readAsBytes();
  }

  Future<void> importCard() async {
    final bytes = await pick(['json', 'png'], CharacterCard.pngLimit);
    if (bytes == null) return;
    final card = CharacterCard.read(bytes);
    if (!mounted ||
        !await confirmChatAction(
          context,
          '导入本地人物',
          card.profile['name']!,
          action: '导入并采用',
        )) {
      return;
    }
    final id = await chat.savePersona(card.profile);
    await chat.selectPersona(id);
  }

  Future<void> exportCard({required bool v3, required bool asPng}) async {
    final profile = await chat.profile(await chat.activePersonaId());
    if (profile.isEmpty) throw const FormatException('请先在设置中选择人物。');
    final card = CharacterCard(profile);
    var bytes = card.json(v3: v3);
    if (asPng) {
      final cover = await pick(['png'], CharacterCard.pngLimit);
      if (cover == null) return;
      bytes = card.png(cover, v3: v3);
    }
    await FilePicker.saveFile(
      fileName: 'luna-character-v${v3 ? 3 : 2}.${asPng ? 'png' : 'json'}',
      bytes: bytes,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('角色对话')),
    body: FutureBuilder(
      future: values,
      builder: (context, snapshot) {
        final current = snapshot.data;
        if (snapshot.hasError) return const Center(child: Text('无法读取本地角色配置。'));
        if (current == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            SwitchListTile(
              title: const Text('启用 RP Engine'),
              value: current.enabled,
              onChanged: busy
                  ? null
                  : (value) => run(() => save(current, enabled: value)),
            ),
            ListTile(
              title: const Text('对话场景'),
              trailing: DropdownButton<RpMode>(
                value: current.mode,
                items: [
                  for (final mode in RpMode.values)
                    DropdownMenuItem(value: mode, child: Text(mode.label)),
                ],
                onChanged: busy
                    ? null
                    : (mode) {
                        if (mode != null) run(() => save(current, mode: mode));
                      },
              ),
            ),
            ListTile(
              title: const Text('语言风格'),
              onTap: busy
                  ? null
                  : () => run(() async {
                      final input = await askText(
                        context,
                        '语言风格',
                        value: current.style,
                        limit: 1000,
                      );
                      if (input != null) await save(current, style: input);
                    }),
            ),
            ListTile(
              title: const Text('不喜欢的措辞'),
              onTap: busy
                  ? null
                  : () => run(() async {
                      final input = await askText(
                        context,
                        '不喜欢的措辞',
                        value: current.barred,
                        limit: 1000,
                      );
                      if (input != null) await save(current, barred: input);
                    }),
            ),
            FutureBuilder(
              future: model,
              builder: (context, snapshot) {
                final id = snapshot.data;
                return ListTile(
                  title: const Text('指定模型的语言风格'),
                  subtitle: Text(id ?? '在 ChatGPT 授权设置中选择具体模型后可编辑'),
                  onTap: busy || id == null
                      ? null
                      : () => run(() async {
                          final style = await roleplay.modelStyle(
                            'chatgpt',
                            id,
                          );
                          if (!context.mounted) return;
                          final input = await askText(
                            context,
                            '指定模型的语言风格',
                            value: style,
                            limit: 1000,
                          );
                          if (input != null) {
                            await roleplay.setModelStyle('chatgpt', id, input);
                          }
                        }),
                );
              },
            ),
            ListTile(
              title: const Text('编辑 SKILL.md'),
              onTap: busy
                  ? null
                  : () => run(() async {
                      final text = current.skill.isEmpty
                          ? await rootBundle.loadString('assets/rp/SKILL.md')
                          : current.skill;
                      if (!context.mounted) return;
                      final input = await askText(
                        context,
                        '编辑 SKILL.md',
                        value: text,
                        lines: 12,
                        limit: 8192,
                      );
                      if (input != null) await save(current, skill: input);
                    }),
            ),
            ListTile(
              title: const Text('导入 SKILL.md'),
              onTap: busy
                  ? null
                  : () => run(() async {
                      final bytes = await pick([
                        'md',
                      ], RoleplayStore.skillLimit);
                      if (bytes != null) {
                        await save(current, skill: utf8.decode(bytes));
                      }
                    }),
            ),
            if (current.skill.isNotEmpty)
              ListTile(
                title: const Text('恢复内置 SKILL.md'),
                onTap: busy ? null : () => run(() => save(current, skill: '')),
              ),
            ListTile(
              title: const Text('导入角色卡 JSON / PNG'),
              onTap: busy ? null : () => run(importCard),
            ),
            ListTile(
              title: const Text('导出当前角色卡'),
              trailing: PopupMenuButton<({bool v3, bool png})>(
                enabled: !busy,
                onSelected: (value) =>
                    run(() => exportCard(v3: value.v3, asPng: value.png)),
                itemBuilder: (_) => [
                  for (final v3 in [false, true])
                    for (final png in [false, true])
                      PopupMenuItem(
                        value: (v3: v3, png: png),
                        child: Text('V${v3 ? 3 : 2} ${png ? 'PNG' : 'JSON'}'),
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
