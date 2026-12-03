import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'ui.dart';

const examples = [
  ('JLPT N1 单词学习', '日语学习', '完成一组单词并记录易错词。'),
  ('日语语法专项练习', '日语学习', '完成一套语法练习并整理错题。'),
  ('晨间快走 40 分钟', '体育锻炼', '提交时长与运动记录。'),
  ('力量训练', '体育锻炼', '记录动作、组数与训练感受。'),
  ('每日学习总结', '自律习惯', '写下今天的进展和明天的计划。'),
];

class TasksPage extends StatefulWidget {
  final LunaApi api;

  const TasksPage({super.key, required this.api});

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  List<Json> tasks = [];
  String filter = 'active';
  String? error;
  StreamSubscription<void>? watcher;
  bool loading = false;

  @override
  void initState() {
    super.initState();
    watcher = widget.api.changes.listen((_) => unawaited(load()));
    unawaited(load());
  }

  Future<void> load() async {
    if (!mounted) return;
    setState(() => loading = true);
    try {
      final result = rows(await widget.api.request('/tasks'));
      if (mounted) {
        setState(() {
          tasks = result;
          error = null;
        });
      }
    } catch (failure) {
      if (mounted) setState(() => error = errorText(failure));
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> action(Future<void> Function() call) async {
    try {
      await call();
      await load();
    } catch (failure) {
      if (mounted) inform(context, errorText(failure));
    }
  }

  Future<void> update(Json task, String status) => action(() async {
    await widget.api.request(
      "/tasks/${task['id']}/status",
      method: 'PATCH',
      data: {'status': status},
    );
  });

  Future<void> edit([Json? task, (String, String, String)? template]) async {
    final input = await showDialog<Json>(
      context: context,
      builder: (_) => TaskEditor(task: task, template: template),
    );
    if (!mounted || input == null) return;
    await action(() async {
      await widget.api.request(
        task == null ? '/tasks' : "/tasks/${task['id']}",
        method: task == null ? 'POST' : 'PUT',
        data: input,
      );
    });
  }

  Future<void> submit(Json task) async {
    final proof = await showDialog<({String body, PlatformFile? file})>(
      context: context,
      builder: (_) => const ProofForm(),
    );
    if (!mounted || proof == null) return;
    await action(() async {
      final attachment = proof.file == null
          ? null
          : await uploadImage(widget.api, proof.file!);
      await widget.api.request(
        "/tasks/${task['id']}/submissions",
        method: 'POST',
        data: {'body': proof.body, 'attachment_id': attachment},
      );
    });
  }

  @override
  void dispose() {
    unawaited(watcher?.cancel());
    super.dispose();
  }

  bool visible(Json item) {
    final status = item['status'];
    if (filter == 'history') {
      return status == 'completed' || status == 'cancelled';
    }
    if (filter == 'review') return status == 'reviewing';
    if (filter == 'all') return true;
    if (filter == 'today') {
      final value = DateTime.tryParse(item['deadline'] as String? ?? '')
          ?.toLocal();
      final now = DateTime.now();
      return value != null &&
          value.year == now.year &&
          value.month == now.month &&
          value.day == now.day;
    }
    return ['pending', 'revision', 'paused'].contains(status);
  }

  @override
  Widget build(BuildContext context) {
    final entries = tasks.where(visible).toList();
    return PageBody(
      children: [
        Heading(
          '任务',
          caption: '管理计划、提交证明、查看审核结果。',
          action: FilledButton(
            onPressed: () => edit(),
            child: const Text('新建任务'),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in [
              ('active', '待完成'),
              ('today', '今日'),
              ('review', '待审核'),
              ('history', '历史'),
              ('all', '全部'),
            ])
              ChoiceChip(
                label: Text(option.$2),
                selected: filter == option.$1,
                onSelected: (_) => setState(() => filter = option.$1),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (loading)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: LinearProgressIndicator(),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(error!),
          ),
        if (entries.isEmpty && !loading)
          const Panel(
            child: Text('此视图暂无任务。', style: TextStyle(color: muted)),
          ),
        for (final item in entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: taskCard(item),
          ),
        const SizedBox(height: 16),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              section(context, '预置任务'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final sample in examples)
                    OutlinedButton(
                      onPressed: () => edit(null, sample),
                      child: Text(sample.$1),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget taskCard(Json task) {
    final status = task['status'];
    final modifiable = ['pending', 'revision', 'paused'].contains(status);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          section(context, task['title'] as String),
          Text(
            "${definitions[status] ?? status} · ${task['category']} · ${definitions[task['difficulty']]} · ${task['points']} 积分",
            style: const TextStyle(color: muted),
          ),
          if (task['deadline'] != null)
            Text(
              "截止 ${stamp(task['deadline'])}",
              style: const TextStyle(color: muted),
            ),
          if ((task['description'] as String).isNotEmpty)
            Text(task['description'] as String),
          if ((task['criteria'] as String).isNotEmpty)
            Text("完成标准  ${task['criteria']}"),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (status == 'pending' || status == 'revision')
                FilledButton(
                  onPressed: () => submit(task),
                  child: const Text('提交证明'),
                ),
              if (modifiable)
                OutlinedButton(
                  onPressed: () => edit(task),
                  child: const Text('编辑'),
                ),
              if (status == 'paused')
                TextButton(
                  onPressed: () => update(task, 'pending'),
                  child: const Text('恢复'),
                ),
              if (modifiable && status != 'paused')
                TextButton(
                  onPressed: () => update(task, 'paused'),
                  child: const Text('暂停'),
                ),
              if (modifiable || status == 'reviewing')
                TextButton(
                  onPressed: () => update(task, 'cancelled'),
                  child: const Text('取消任务'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class TaskEditor extends StatefulWidget {
  final Json? task;
  final (String, String, String)? template;

  const TaskEditor({super.key, this.task, this.template});

  @override
  State<TaskEditor> createState() => _TaskEditorState();
}

class _TaskEditorState extends State<TaskEditor> {
  late final title = TextEditingController(
    text: widget.task?['title'] as String? ?? widget.template?.$1,
  );
  late final description = TextEditingController(
    text: widget.task?['description'] as String? ?? widget.template?.$3,
  );
  late final criteria = TextEditingController(
    text: widget.task?['criteria'] as String?,
  );
  late final category = TextEditingController(
    text: widget.task?['category'] as String? ?? widget.template?.$2 ?? '自定义任务',
  );
  late final points = TextEditingController(
    text: "${widget.task?['points'] ?? 10}",
  );
  late String difficulty = widget.task?['difficulty'] as String? ?? 'normal';
  late DateTime? deadline = DateTime.tryParse(
    widget.task?['deadline'] as String? ?? '',
  )?.toLocal();
  String? error;

  @override
  void dispose() {
    for (final field in [title, description, criteria, category, points]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> chooseDate() async {
    final today = DateTime.now();
    final start = DateTime(2020);
    final end = DateTime(2100);
    final selected = await showDatePicker(
      context: context,
      firstDate: start,
      lastDate: end,
      initialDate: deadline ?? today,
    );
    if (!mounted || selected == null) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(
        deadline ?? DateTime(selected.year, selected.month, selected.day, 21),
      ),
    );
    if (mounted && time != null) {
      setState(
        () => deadline = DateTime(
          selected.year,
          selected.month,
          selected.day,
          time.hour,
          time.minute,
        ),
      );
    }
  }

  void save() {
    final score = int.tryParse(points.text);
    if (title.text.trim().isEmpty ||
        score == null ||
        score < 0 ||
        score > 1000) {
      setState(() => error = '请输入标题和 0 到 1000 的积分');
      return;
    }
    Navigator.pop(context, {
      'title': title.text,
      'description': description.text,
      'criteria': criteria.text,
      'category': category.text,
      'difficulty': difficulty,
      'points': score,
      'deadline': deadline?.toUtc().toIso8601String(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.task == null ? '新建任务' : '编辑任务'),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final input in [
              (title, '标题'),
              (description, '任务说明'),
              (criteria, '完成标准'),
              (category, '分类'),
              (points, '积分'),
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: field(
                  input.$1,
                  input.$2,
                  keyboard: input.$1 == points ? TextInputType.number : null,
                ),
              ),
            DropdownButtonFormField<String>(
              initialValue: difficulty,
              decoration: const InputDecoration(labelText: '难度'),
              items: [
                for (final value in ['easy', 'normal', 'hard'])
                  DropdownMenuItem(
                    value: value,
                    child: Text(definitions[value]!),
                  ),
              ],
              onChanged: (value) => setState(() => difficulty = value!),
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: chooseDate,
                  child: Text(
                    deadline == null
                        ? '选择截止时间'
                        : stamp(deadline!.toIso8601String()),
                  ),
                ),
                if (deadline != null)
                  TextButton(
                    onPressed: () => setState(() => deadline = null),
                    child: const Text('清除截止时间'),
                  ),
              ],
            ),
            if (error != null) Text(error!),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('返回'),
      ),
      FilledButton(onPressed: save, child: const Text('保存')),
    ],
  );
}

class ProofForm extends StatefulWidget {
  const ProofForm({super.key});

  @override
  State<ProofForm> createState() => _ProofFormState();
}

class _ProofFormState extends State<ProofForm> {
  final text = TextEditingController();
  PlatformFile? file;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('提交任务证明'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        field(text, '完成情况', lines: 3),
        TextButton(
          onPressed: () async {
            final image = await pickImage();
            if (mounted && image != null) setState(() => file = image);
          },
          child: Text(file?.name ?? '选择图片'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('返回'),
      ),
      FilledButton(
        onPressed: () {
          if (text.text.trim().isNotEmpty || file != null) {
            Navigator.pop(context, (body: text.text, file: file));
          } else {
            inform(context, '请填写完成情况或选择图片');
          }
        },
        child: const Text('提交审核'),
      ),
    ],
  );
}
