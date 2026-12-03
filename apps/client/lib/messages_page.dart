import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'luna_icons.dart';

import 'api.dart';
import 'ui.dart';

class MessagesPage extends StatefulWidget {
  final LunaApi api;

  const MessagesPage({super.key, required this.api});

  @override
  State<MessagesPage> createState() => _MessagesPageState();
}

class _MessagesPageState extends State<MessagesPage> {
  final composer = TextEditingController();
  StreamSubscription<void>? live;
  List<Json> messages = [];
  String? next;
  PlatformFile? attachment;
  String? uploaded;
  String? requestKey;
  String? status;
  bool busy = false;
  bool loading = false;
  bool priorPages = false;
  bool refreshAgain = false;

  @override
  void initState() {
    super.initState();
    live = widget.api.changes.listen((_) => unawaited(load()));
    unawaited(load());
  }

  Future<void> load({bool older = false}) async {
    if (loading) {
      if (!older) refreshAgain = true;
      return;
    }
    setState(() => loading = true);
    try {
      final cursor = older ? '?before=${Uri.encodeQueryComponent(next!)}' : '';
      final result = await widget.api.request('/messages$cursor') as Json;
      if (!mounted) return;
      final fetched = rows(result['items']);
      final existing = {
        for (final item in messages) item['id']! as String: item,
      };
      setState(() {
        if (older) {
          priorPages = true;
          next = result['next'] as String?;
          messages = [
            ...messages,
            ...fetched.where((item) => !existing.containsKey(item['id'])),
          ];
        } else {
          final fresh = {for (final item in fetched) item['id']};
          messages = [
            ...fetched,
            if (priorPages)
              ...messages.where((item) => !fresh.contains(item['id'])),
          ];
          if (!priorPages) next = result['next'] as String?;
        }
      });
      if (!older && fetched.any((item) => item['sender'] != 'user')) {
        await widget.api.request('/messages/read', method: 'POST');
      }
    } catch (failure) {
      if (mounted) setState(() => status = errorText(failure));
    } finally {
      if (mounted) {
        setState(() => loading = false);
        if (refreshAgain) {
          refreshAgain = false;
          unawaited(load());
        }
      }
    }
  }

  Future<void> pick() async {
    try {
      final file = await pickImage();
      if (mounted && file != null) {
        setState(() {
          attachment = file;
          requestKey = uploaded = null;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => status = errorText(failure));
    }
  }

  Future<void> send() async {
    final body = composer.text.trim();
    if (busy || (body.isEmpty && attachment == null)) return;
    setState(() {
      busy = true;
      status = '正在发送…';
    });
    try {
      if (attachment != null) {
        uploaded ??= await uploadImage(widget.api, attachment!);
      }
      requestKey ??= widget.api.newKey();
      await widget.api.request(
        '/messages',
        method: 'POST',
        data: {
          'body': body,
          'attachment_id': uploaded,
          'request_key': requestKey,
        },
      );
      if (!mounted) return;
      composer.clear();
      setState(() {
        attachment = null;
        requestKey = uploaded = null;
        status = '已发送';
      });
      await load();
    } catch (failure) {
      if (mounted) setState(() => status = errorText(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> retract(Json item) async {
    try {
      await widget.api.request(
        "/messages/${item['id']}/retract",
        method: 'POST',
      );
      await load();
    } catch (failure) {
      if (mounted) inform(context, errorText(failure));
    }
  }

  @override
  void dispose() {
    composer.dispose();
    unawaited(live?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageBody(
    children: [
      const Heading('留言', caption: '发送文字、学习记录或运动照片。'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (next != null)
              TextButton(
                onPressed: loading ? null : () => load(older: true),
                child: const Text('加载更早的消息'),
              ),
            if (loading && messages.isEmpty) const LinearProgressIndicator(),
            if (messages.isEmpty && !loading)
              const Text('还没有留言，发一条开始。', style: TextStyle(color: muted)),
            for (final item in messages.reversed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: message(item),
              ),
            const SizedBox(height: 16),
            TextField(
              controller: composer,
              enabled: !busy,
              minLines: 1,
              maxLines: 4,
              maxLength: 8000,
              onChanged: (_) => requestKey = null,
              decoration: const InputDecoration(
                labelText: '留言内容',
                counterText: '',
              ),
            ),
            if (attachment != null)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      attachment!.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            attachment = null;
                            requestKey = uploaded = null;
                          }),
                    child: const Text('移除图片'),
                  ),
                ],
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: busy ? null : pick,
                  icon: const Icon(LunaIcons.image),
                  label: const Text('选择图片'),
                ),
                FilledButton.icon(
                  onPressed: busy ? null : send,
                  icon: const Icon(LunaIcons.paperPlaneTilt),
                  label: const Text('发送'),
                ),
                if (status != null)
                  Text(status!, style: const TextStyle(color: muted)),
              ],
            ),
          ],
        ),
      ),
    ],
  );

  Widget message(Json item) {
    final mine = item['sender'] == 'user';
    final retracted = item['retracted'] == true;
    final label = switch (item['kind']) {
      'task' => '任务卡',
      'task_review' => '审核结果',
      'reward' => '奖励',
      _ =>
        mine
            ? '我'
            : item['sender'] == 'mock'
            ? 'Mock 模拟回复'
            : '人工回复',
    };
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: mine ? const Color(0xff482755) : surface,
          border: Border.all(color: line),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$label · ${stamp(item['created_at'])}',
              style: const TextStyle(color: muted, fontSize: 12),
            ),
            const SizedBox(height: 4),
            Text(
              retracted
                  ? '消息已撤回'
                  : (item['body'] as String).isEmpty
                  ? '图片消息'
                  : item['body'] as String,
            ),
            if (item['image_url'] is String)
              messageImage(context, widget.api, item['image_url'] as String),
            if (mine && !retracted)
              TextButton(
                onPressed: () => retract(item),
                child: const Text('撤回'),
              ),
          ],
        ),
      ),
    );
  }
}
