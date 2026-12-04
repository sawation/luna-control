import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';
import 'package:url_launcher/url_launcher.dart';

import '../providers.dart';
import '../rp/engine.dart';
import '../rp/settings_page.dart';
import '../subscription.dart';
import 'shared.dart';
import 'store.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.db});
  final Database db;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  late final store = ChatStore(widget.db);
  late final roleplay = RoleplayStore(widget.db);
  final draft = TextEditingController();
  final search = TextEditingController();
  late final ready = initialize();
  late final builtinSkill = rootBundle.loadString('assets/rp/SKILL.md');
  int thread = 2;
  int limit = 80;
  bool busy = false;
  String partial = '';
  String? error;

  Future<void> initialize() async {
    await store.initialize();
    await roleplay.initialize();
  }

  @override
  void dispose() {
    draft.dispose();
    search.dispose();
    super.dispose();
  }

  Future<void> perform(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (failure) {
      if (mounted) {
        setState(
          () => error = switch (failure) {
            ProviderError() => failure.message,
            FormatException() => failure.message,
            _ => '无法完成对话操作，请重试。',
          },
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          partial = '';
        });
      }
    }
  }

  Future<AIRequest> request(int message, String body, {AIProvider? provider}) async {
    final persona = await store.activePersonaId();
    final profile = await store.profile(persona);
    final preferences = await roleplay.preferences();
    final messages = await store.history(thread, message, limit: preferences.enabled ? 6 : 40);
    final memories = await store.relevantMemories(body);
    final model = preferences.enabled && provider is ChatGPTSubscriptionProvider
        ? (await subscription.selection()).$1
        : null;
    final style = preferences.enabled
        ? const RoleplayEngine().compose(
            preferences: preferences,
            builtinSkill: await builtinSkill,
            profile: profile,
            memories: memories,
            examples: await roleplay.relevant(persona, preferences.mode, body),
            modelStyle: model == null ? '' : await roleplay.modelStyle(provider!.id, model),
          )
        : const <String, Object?>{};
    return AIRequest(
      message: body,
      roleplay: style,
      persona: preferences.enabled ? '' : [
        for (final field in profile.entries)
          if (field.value.isNotEmpty)
            '${personaFields[field.key]}：${field.value}',
      ].join('\n'),
      memories: preferences.enabled ? const [] : memories,
      history: [
        for (final item in messages)
          AIMessage(
            fromUser: item['role'] == 'user',
            text: preferences.enabled
                ? String.fromCharCodes((item['body'] as String).runes.take(320))
                : item['body'] as String,
          ),
      ],
    );
  }

  Future<void> sendText() => perform(() async {
    final text = draft.text.trim();
    if (text.isEmpty) return;
    final id = await store.saveMessage(
      thread,
      text,
      role: 'user',
      state: 'saved',
    );
    if (!mounted) return;
    draft.clear();
    await respond(id, text);
  });

  Future<void> respond(int id, String text) async {
    final provider = aiProvider(await store.setting('provider', 'manual'));
    if (provider is ManualProvider) return;
    var input = await request(id, text, provider: provider);
    if (provider is ChatGPTSubscriptionProvider) {
      if (!mounted ||
          !await confirmChatAction(
            context,
            '确认发送给 ChatGPT',
            ManualProvider.exportRequest(input),
            action: '发送文本',
          )) {
        return;
      }
      input = input.approvedForTransfer();
    }
    try {
      final buffer = StringBuffer();
      await for (final fragment in provider.streamReply(input)) {
        if (buffer.length + fragment.length > 32000) {
          throw const FormatException('回复超过本地消息长度上限。');
        }
        buffer.write(fragment);
        if (mounted) setState(() => partial = buffer.toString());
      }
      await store.finishReply(thread, id, buffer.toString(), provider.id);
      await store.markRead(thread);
    } catch (failure) {
      await store.setMessageState(id, 'failed');
      rethrow;
    }
  }

  Future<void> openImage(int id) async {
    final image = await store.attachment(id);
    if (!mounted || image == null) return;
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: InteractiveViewer(
          child: Image.memory(image, fit: BoxFit.contain),
        ),
      ),
    );
  }

  Future<void> action(String name, ChatRow row) async {
    final id = row['id'] as int;
    final body = row['body'] as String;
    await perform(() async {
      switch (name) {
        case 'retry':
          await respond(id, body);
        case 'regenerate':
          final requestId = row['reply_to'];
          final prior = await widget.db.query(
            'v4_chat_messages', columns: ['body'],
            where: 'id=? AND thread=? AND role=?', whereArgs: [requestId, thread, 'user'],
          );
          if (requestId is! int || prior.isEmpty) {
            throw const FormatException('原消息已不存在。');
          }
          await respond(requestId, prior.single['body'] as String);
        case 'like':
          await roleplay.rate(id, true);
        case 'dislike':
          await roleplay.rate(id, false);
        case 'learn':
          if (!await confirmChatAction(
            context, '加入本地风格库', '保存当前回复和对应提问的节选。之后可从相同场景检索。',
            action: '认可并保存',
          )) {
            return;
          }
          final current = await roleplay.preferences();
          await roleplay.approveExample(id, await store.activePersonaId(), current.mode);
        case 'copy':
          final input = await request(id, body);
          if (!mounted) return;
          final export = ManualProvider.exportRequest(input);
          if (await confirmChatAction(
            context,
            '预览发送内容',
            export,
            action: '复制',
          )) {
            await Clipboard.setData(ClipboardData(text: export));
          }
        case 'openChatGPT':
          await launchUrl(
            Uri.parse('https://chatgpt.com/'),
            mode: LaunchMode.externalApplication,
          );
        case 'openGrok':
          await launchUrl(
            Uri.parse('https://grok.com/'),
            mode: LaunchMode.externalApplication,
          );
        case 'import':
          if (!mounted) return;
          final text = await askText(context, '粘贴人工转交的回复', lines: 12);
          if (text == null || text.isEmpty) return;
          await store.finishReply(
            thread,
            id,
            ManualProvider.importReply(text),
            'manual',
          );
          await store.markRead(thread);
        case 'edit':
          if (!mounted) return;
          final text = await askText(context, '编辑消息', value: body, lines: 6);
          if (text != null && text.isNotEmpty) await store.edit(id, text);
        case 'delete':
          if (!mounted) return;
          if (await confirmChatAction(
            context,
            '删除消息',
            '此操作会删除本机消息和附件。',
            action: '删除',
          )) {
            await store.remove(id);
          }
      }
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: ready,
    builder: (context, initialized) {
      if (initialized.hasError) return const Center(child: Text('对话数据库无法打开。'));
      if (initialized.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: FutureBuilder(
                    future: store.threads(),
                    builder: (context, state) => DropdownButton<int>(
                      isExpanded: true,
                      value: state.hasData ? thread : null,
                      items: [
                        for (final item in state.data ?? <ChatRow>[])
                          DropdownMenuItem(
                            value: item['id'] as int,
                            child: Text(
                              '${item['title']}${item['unread'] == 0 ? '' : ' · ${item['unread']}'}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: busy
                          ? null
                          : (next) async {
                              if (next == null) return;
                              await store.markRead(next);
                              if (mounted) {
                                setState(() {
                                  thread = next;
                                  limit = 80;
                                });
                              }
                            },
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.tune),
                  tooltip: '角色对话设置',
                  onPressed: busy ? null : () => Navigator.push<void>(
                    context, MaterialPageRoute(builder: (_) => RoleplaySettingsPage(db: widget.db)),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add_comment_outlined),
                  tooltip: '新建会话',
                  onPressed: busy
                      ? null
                      : () async {
                          final name = await askText(
                            context,
                            '会话名称',
                            limit: 120,
                          );
                          if (name == null || name.isEmpty || !mounted) return;
                          await perform(() async {
                            final id = await store.newThread(name);
                            if (mounted) setState(() => thread = id);
                          });
                        },
                ),
              ],
            ),
            TextField(
              controller: search,
              onChanged: (_) => setState(() => limit = 80),
              decoration: const InputDecoration(labelText: '搜索消息'),
            ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Expanded(
              child: FutureBuilder(
                future: store.messages(
                  thread,
                  search: search.text,
                  limit: limit,
                ),
                builder: (context, state) {
                  if (state.hasError) {
                    return const Center(child: Text('无法读取消息。'));
                  }
                  final messages = state.data;
                  if (messages == null) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return ListView(
                    reverse: true,
                    children: [
                      if (partial.isNotEmpty)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: LocalMarkdown(partial),
                          ),
                        ),
                      for (final row in messages.reversed) messageCard(row),
                      if (messages.length == limit)
                        TextButton(
                          onPressed: () => setState(() => limit += 80),
                          child: const Text('载入更早的消息'),
                        ),
                    ],
                  );
                },
              ),
            ),
            if (thread != eventThread)
              Row(
                children: [
                  IconButton(
                    onPressed: busy
                        ? null
                        : () => perform(() async {
                            final image = await chooseChatImage();
                            if (image != null) {
                              await store.saveMessage(
                                thread,
                                '',
                                role: 'user',
                                state: 'saved',
                                image: image,
                              );
                            }
                          }),
                    tooltip: '保存本地图片消息',
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                  ),
                  Expanded(
                    child: TextField(
                      controller: draft,
                      enabled: !busy,
                      maxLength: 32000,
                      maxLines: 5,
                      minLines: 1,
                      decoration: const InputDecoration(
                        labelText: '消息',
                        counterText: '',
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: busy ? null : sendText,
                    tooltip: '发送消息',
                    icon: const Icon(Icons.send_outlined),
                  ),
                ],
              ),
          ],
        ),
      );
    },
  );

  Widget messageCard(ChatRow row) {
    final user = row['role'] == 'user';
    final image = row['kind'] == 'image';
    final system = row['role'] == 'system';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    user
                        ? '我'
                        : system
                        ? '任务与提醒'
                        : row['provider'] == 'mock'
                        ? '本地模拟'
                        : '回复',
                  ),
                ),
                if (row['state'] == 'failed') const Text('发送失败'),
                if (!system)
                  PopupMenuButton<String>(
                    enabled: !busy,
                    onSelected: (value) => action(value, row),
                    itemBuilder: (_) => [
                      if (user && !image) ...const [
                        PopupMenuItem(value: 'copy', child: Text('预览并复制请求')),
                        PopupMenuItem(
                          value: 'openChatGPT',
                          child: Text('打开 ChatGPT'),
                        ),
                        PopupMenuItem(
                          value: 'openGrok',
                          child: Text('打开 Grok'),
                        ),
                        PopupMenuItem(value: 'import', child: Text('导入回复')),
                        PopupMenuItem(value: 'retry', child: Text('重试或重新生成')),
                      ],
                      if (!image)
                        const PopupMenuItem(value: 'edit', child: Text('编辑')),
                      if (!user && !image) ...[
                        const PopupMenuItem(value: 'like', child: Text('点赞')),
                        const PopupMenuItem(value: 'dislike', child: Text('点踩')),
                        const PopupMenuItem(value: 'learn', child: Text('认可并加入风格库')),
                        if (row['reply_to'] != null)
                          const PopupMenuItem(value: 'regenerate', child: Text('重新生成回复')),
                      ],
                      const PopupMenuItem(value: 'delete', child: Text('删除')),
                    ],
                  ),
              ],
            ),
            if (image)
              OutlinedButton(
                onPressed: () => openImage(row['id'] as int),
                child: const Text('预览本地图片'),
              )
            else
              LocalMarkdown(row['body'] as String),
          ],
        ),
      ),
    );
  }
}
