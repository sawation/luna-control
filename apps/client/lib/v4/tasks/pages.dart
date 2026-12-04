import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../../ui.dart';
import '../chat/shared.dart';
import '../usage/store.dart';
import 'formal_exam.dart';
import 'listening_exercise.dart';
import 'store.dart';

class TasksPage extends StatefulWidget {
  const TasksPage({super.key, required this.db});
  final Database db;

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  late final tasks = TaskStore(widget.db);
  late final study = StudyStore(tasks);
  late final plan = PlanStore(tasks);
  late Future<void> ready = tasks.initialize();
  String? status;
  bool busy = false;

  Future<({List<List<LocalRow>> rows, FormalExamOverview exam})>
  _board() async {
    final rows = await Future.wait<List<LocalRow>>([
      tasks.tasks(),
      tasks.rewardHistory(),
      plan.list(),
      tasks.summaries(7),
      widget.db.query('task_plan_suggestion', where: "state='pending'"),
      tasks.legacyReviews(),
      tasks.legacyPoints(),
      study.summary(),
    ]);
    return (rows: rows, exam: await study.formalExamOverview());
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
    } on StateError catch (error) {
      if (mounted) setState(() => status = error.message);
    } catch (_) {
      if (mounted) setState(() => status = '无法完成操作，请重试。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> createTask() async {
    final title = await askText(context, '任务名称', limit: 200);
    if (!mounted || title == null || title.isEmpty) return;
    final category = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('任务类别'),
        children: [
          for (final entry in categories.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, entry.key),
              child: Text(entry.value),
            ),
        ],
      ),
    );
    if (!mounted || category == null) return;
    final criteria = await askText(context, '完成标准', limit: 4000);
    if (!mounted || criteria == null) return;
    final today = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: today,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
    );
    if (day == null) return;
    await tasks.create(
      TaskInput(
        title: title,
        category: category,
        criteria: criteria,
        due: DateTime(day.year, day.month, day.day, 23, 59, 59),
      ),
    );
  }

  Future<void> editTask(LocalRow row) async {
    final usage = UsageStore(widget.db);
    await usage.initialize();
    final pools = await usage.balances(DateTime.now());
    if (!mounted) return;
    final updated = await showDialog<TaskInput>(
      context: context,
      builder: (context) => _EditTask(row: row, pools: pools),
    );
    if (updated != null) await tasks.edit(row['id'] as int, updated);
  }

  Future<void> submit(LocalRow row, bool useImage) async {
    final note = await askText(context, '完成证明说明', limit: 8000);
    if (note == null || !mounted) return;
    final duration = await askText(context, '实际用时（分钟）', value: '0', limit: 4);
    if (duration == null) return;
    final minutes = int.tryParse(duration);
    if (minutes == null) throw const FormatException('请输入整数分钟。');
    final image = useImage ? await chooseChatImage() : null;
    if (useImage && image == null) return;
    await tasks.submit(row['id'] as int, note, minutes, image);
  }

  Future<void> review(LocalRow row, String decision) async {
    final id = row['id'] as int;
    final evidence = await tasks.proofs(id);
    if (!mounted || evidence.isEmpty) return;
    final proof = evidence.first;
    final proofId = proof['id'] as int;
    final image = await tasks.proofImage(proofId);
    if (!mounted) return;
    final shown = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(row['title'] as String),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(proof['note'] as String),
              Text('${proof['actual_minutes']} 分钟'),
              if (image != null) Image.memory(image),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('继续审核'),
          ),
        ],
      ),
    );
    if (shown != true || !mounted) return;
    final reason = await askText(context, '审核意见', limit: 4000);
    if (reason == null || reason.isEmpty) return;
    if (decision == 'approve' &&
        ((row['images'] as int) > 0 || (row['minutes'] as int) > 0)) {
      if (!mounted ||
          !await confirmChatAction(
            context,
            '审核通过并发放奖励',
            "${row['points']} 积分 · ${row['images']} 张图片 · ${row['minutes']} 分钟",
            action: '确认发放',
          )) {
        return;
      }
    }
    await RewardEngine(tasks).review({
      'action': 'review_task',
      'task_id': id,
      'proof_id': proofId,
      'decision': decision,
      'reason': reason,
      'points': decision == 'approve' ? row['points'] : 0,
      'images': decision == 'approve' ? row['images'] : 0,
      'minutes': decision == 'approve' ? row['minutes'] : 0,
    }, imported: false);
  }

  Future<void> importReview() async {
    final source = await askText(context, '粘贴结构化审核结果', lines: 10, limit: 8000);
    if (source == null || source.isEmpty) return;
    final value = jsonDecode(source);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('请选择审核 JSON 对象。');
    }
    if (!mounted ||
        !await confirmChatAction(context, '应用审核结果', source, action: '确认审核')) {
      return;
    }
    await RewardEngine(tasks).review(value, imported: true);
  }

  Future<void> importStudy() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (file == null) return;
    final bytes = await file.length();
    if (bytes == null || bytes > 2 * 1024 * 1024) {
      throw const FormatException('资料大于 2 MB 或无法读取。');
    }
    final n = await study.importJson(utf8.decode(await file.readAsBytes()));
    if (mounted) setState(() => status = '新增 $n 道题。');
  }

  Future<void> practice(bool mistakes) async {
    final queue = await study.queue(mistakes: mistakes);
    if (!mounted) return;
    if (queue.isEmpty) {
      setState(() => status = '当前没有待练习题目。');
      return;
    }
    await practiceQuestion(queue.first);
  }

  Future<void> practiceListening() async {
    final item = await study.nextListening();
    if (!mounted) return;
    if (item == null) {
      setState(() => status = '请先导入类别为 listening 的题目。');
      return;
    }
    await practiceQuestion(item);
  }

  Future<void> practiceQuestion(LocalRow item) async {
    final text = item['kind'] == 'listening'
        ? await showDialog<String>(
            context: context,
            builder: (context) =>
                ListeningExercise(study: study, question: item),
          )
        : await askText(
            context,
            '${studyKinds[item['kind']]} · ${item['prompt']}',
            limit: 4000,
          );
    if (text == null) return;
    final correct = await study.answer(item['id'] as int, text);
    if (mounted) {
      setState(
        () =>
            status = correct ? '答对了。' : '订正：${item['answer']} ${item['note']}',
      );
    }
  }

  Future<void> takeMock() async {
    final questions = await study.mockQuestions();
    if (!mounted) return;
    if (questions.isEmpty) {
      setState(() => status = '请先导入类别为 mock 的模拟题。');
      return;
    }
    final responses = List.filled(questions.length, '');
    final submitted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('N1 模拟练习 · ${questions.length} 题'),
        content: SizedBox(
          width: 540,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (index, question) in questions.indexed) ...[
                const SizedBox(height: 12),
                Text('${index + 1}. ${question['prompt']}'),
                TextField(
                  decoration: InputDecoration(labelText: '第 ${index + 1} 题答案'),
                  maxLength: 4000,
                  maxLines: 3,
                  onChanged: (value) => responses[index] = value,
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('提交并评分'),
          ),
        ],
      ),
    );
    if (submitted != true || !mounted) return;
    final corrections = await study.gradeMock([
      for (final (index, question) in questions.indexed)
        (id: question['id'] as int, text: responses[index]),
    ]);
    if (!mounted) return;
    final result =
        '答对 ${questions.length - corrections.length} / ${questions.length} 题';
    setState(() => status = result);
    if (corrections.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(result),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final item in corrections)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  '${item.prompt}\n参考答案：${item.answer}\n${item.note}',
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _openExam(int id) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (context) => FormalExamPage(study: study, examId: id),
    ),
  );

  Future<void> openFormalExam() async {
    final overview = await study.formalExamOverview();
    if (!mounted) return;
    if (overview.active == null && overview.missing.isNotEmpty) {
      setState(() => status = '正式模拟尚未开始。还需要${overview.missing.join('、')}。');
      return;
    }
    final id = overview.active?.id ?? await study.startFormalExam();
    if (!mounted) return;
    await _openExam(id);
  }

  Future<void> startPlan() async {
    final name = await askText(context, '虚拟计划名称', limit: 200);
    if (name == null || !mounted) return;
    final text = await askText(context, '计划用时（分钟）', value: '25', limit: 5);
    if (text != null) await plan.start(name, int.tryParse(text) ?? 0);
  }

  Future<void> suggestPlan(int id) async {
    final source = await askText(
      context,
      '粘贴计划建议 JSON，包含 minutes 和 reason',
      lines: 6,
      limit: 5000,
    );
    if (source == null) return;
    final proposal = jsonDecode(source);
    if (proposal is! Map<String, dynamic> ||
        proposal['minutes'] is! int ||
        proposal['reason'] is! String) {
      throw const FormatException('计划时长和理由格式无效。');
    }
    await plan.suggest(id, proposal['minutes'], proposal['reason']);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: ready,
    builder: (context, snapshot) {
      if (snapshot.hasError) return const Center(child: Text('无法读取本地任务数据库。'));
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      return FutureBuilder(
        future: _board(),
        builder: (context, state) {
          final board = state.data;
          if (state.hasError) return const Center(child: Text('无法读取任务记录。'));
          if (board == null) {
            return const Center(child: CircularProgressIndicator());
          }
          final rows = board.rows;
          final exam = board.exam;
          final current = rows[2]
              .where((row) => row['state'] != 'ended')
              .firstOrNull;
          return PageBody(
            children: [
              const Heading('计划与任务'),
              if (status != null) Text(status!),
              if (busy) const LinearProgressIndicator(),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton(
                    onPressed: busy ? null : () => perform(createTask),
                    child: const Text('新建任务'),
                  ),
                  OutlinedButton(
                    onPressed: busy ? null : () => perform(importReview),
                    child: const Text('导入审核'),
                  ),
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => perform(() async {
                            if (await confirmChatAction(
                              context,
                              '设置今日休息',
                              '暂停生成今日的学习和运动模板任务。',
                            )) {
                              await tasks.restToday();
                            }
                          }),
                    child: const Text('今日休息'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              for (final row in rows[0]) _taskTile(row),
              const SizedBox(height: 16),
              Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    section(context, 'JLPT N1 复习'),
                    Wrap(
                      spacing: 8,
                      children: [
                        OutlinedButton(
                          onPressed: busy ? null : () => perform(importStudy),
                          child: const Text('导入题库 JSON'),
                        ),
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => perform(() => practice(false)),
                          child: const Text('待复习'),
                        ),
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => perform(() => practice(true)),
                          child: const Text('练习错题'),
                        ),
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => perform(practiceListening),
                          child: const Text('听力练习'),
                        ),
                        OutlinedButton(
                          onPressed: busy ? null : () => perform(takeMock),
                          child: const Text('N1 模拟练习'),
                        ),
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => perform(openFormalExam),
                          child: Text(
                            exam.active == null ? 'N1 正式模拟' : '继续 N1 正式模拟',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(formalExamStatus(exam)),
                    if (exam.finished != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: busy
                              ? null
                              : () =>
                                    perform(() => _openExam(exam.finished!.id)),
                          child: const Text('查看上次成绩'),
                        ),
                      ),
                    for (final result in rows[7])
                      ListTile(
                        title: Text(studyKinds[result['kind']] ?? ''),
                        subtitle: Text(
                          '今日答对 ${result['today_correct']} / ${result['today_total']} · '
                          '近七日答对 ${result['correct']} / ${result['total']}',
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    section(context, '虚拟计划'),
                    if (current == null)
                      OutlinedButton(
                        onPressed: busy ? null : () => perform(startPlan),
                        child: const Text('开始计划'),
                      )
                    else ...[
                      _PlanClock(row: current, store: plan),
                      Wrap(
                        spacing: 8,
                        children: [
                          OutlinedButton(
                            onPressed: busy
                                ? null
                                : () => perform(
                                    () => plan.change(
                                      current['id'] as int,
                                      current['state'] == 'running'
                                          ? 'pause'
                                          : 'resume',
                                    ),
                                  ),
                            child: Text(
                              current['state'] == 'running' ? '暂停' : '恢复',
                            ),
                          ),
                          OutlinedButton(
                            onPressed: busy
                                ? null
                                : () => perform(
                                    () => plan.change(
                                      current['id'] as int,
                                      'end',
                                    ),
                                  ),
                            child: const Text('结束'),
                          ),
                          OutlinedButton(
                            onPressed: busy
                                ? null
                                : () => perform(
                                    () => suggestPlan(current['id'] as int),
                                  ),
                            child: const Text('导入建议'),
                          ),
                        ],
                      ),
                      for (final suggestion in rows[4].where(
                        (row) => row['plan'] == current['id'],
                      ))
                        ListTile(
                          title: Text(
                            '${suggestion['minutes']} 分钟 · ${suggestion['reason']}',
                          ),
                          trailing: Wrap(
                            children: [
                              IconButton(
                                tooltip: '采用',
                                icon: const Icon(Icons.check),
                                onPressed: busy
                                    ? null
                                    : () => perform(
                                        () => plan.decide(
                                          suggestion['id'] as int,
                                          true,
                                        ),
                                      ),
                              ),
                              IconButton(
                                tooltip: '拒绝',
                                icon: const Icon(Icons.close),
                                onPressed: busy
                                    ? null
                                    : () => perform(
                                        () => plan.decide(
                                          suggestion['id'] as int,
                                          false,
                                        ),
                                      ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    for (final recent
                        in rows[2]
                            .where((row) => row['state'] == 'ended')
                            .take(8))
                      Text(
                        '${recent['name']} · 已用 ${(recent['accrued_ms'] as int) ~/ 60000} 分钟',
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (rows[3].isNotEmpty) section(context, '近七日记录'),
              for (final day in rows[3])
                ListTile(
                  title: Text('${day['day']} · ${categories[day['category']]}'),
                  subtitle: Text(
                    '完成 ${day['done']} / ${day['total']} · 用时 ${day['duration']} 分钟',
                  ),
                ),
              if (rows[1].isNotEmpty) section(context, '积分与奖励'),
              for (final reward in rows[1].take(20))
                ListTile(
                  title: Text('${reward['title']} · +${reward['points']} 积分'),
                  subtitle: Text(reward['reason'] as String),
                ),
              if (rows[5].isNotEmpty) section(context, '第一阶段审核'),
              for (final review in rows[5])
                ListTile(
                  title: Text(
                    "${review['title'] == '' ? '旧版任务' : review['title']} · "
                    "${review['approved'] == 1 ? '通过' : '需要重新提交'}",
                  ),
                  subtitle: Text(review['note'] as String),
                ),
              if (rows[6].isNotEmpty) section(context, '第一阶段积分流水'),
              for (final entry in rows[6])
                ListTile(
                  title: Text(
                    "${(entry['delta'] as int) > 0 ? '+' : ''}${entry['delta']} 积分",
                  ),
                  subtitle: Text(entry['reason'] as String),
                ),
            ],
          );
        },
      );
    },
  );

  Widget _taskTile(LocalRow row) {
    final state = row['state'] as String;
    final id = row['id'] as int;
    return Card(
      child: ListTile(
        title: Text(row['title'] as String),
        subtitle: Text(
          '${categories[row['category']]} · ${taskStates[state]}\n${row['criteria']}',
        ),
        trailing: PopupMenuButton<String>(
          enabled: !busy,
          onSelected: (action) => perform(() async {
            switch (action) {
              case 'edit':
                await editTask(row);
              case 'proof':
                await submit(row, false);
              case 'photo':
                await submit(row, true);
              case 'approve' || 'revise':
                await review(row, action);
              default:
                await tasks.changeState(id, action);
            }
          }),
          itemBuilder: (_) => [
            if (state == 'pending')
              const PopupMenuItem(value: 'active', child: Text('开始')),
            if (['pending', 'active', 'revision'].contains(state)) ...const [
              PopupMenuItem(value: 'edit', child: Text('编辑任务及奖励')),
              PopupMenuItem(value: 'proof', child: Text('提交文字证明')),
              PopupMenuItem(value: 'photo', child: Text('提交图片证明')),
              PopupMenuItem(value: 'cancelled', child: Text('取消任务')),
            ],
            if (state == 'review') ...const [
              PopupMenuItem(value: 'approve', child: Text('审核通过')),
              PopupMenuItem(value: 'revise', child: Text('要求补充')),
            ],
          ],
        ),
      ),
    );
  }
}

class _PlanClock extends StatefulWidget {
  const _PlanClock({required this.row, required this.store});
  final LocalRow row;
  final PlanStore store;

  @override
  State<_PlanClock> createState() => _PlanClockState();
}

class _PlanClockState extends State<_PlanClock> {
  Timer? refresh;

  @override
  void initState() {
    super.initState();
    refresh = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = widget.store.elapsed(widget.row, widget.store.now);
    final remaining = max(0, (widget.row['target_ms'] as int) - elapsed);
    String display(int ms) => '${ms ~/ 60000} 分 ${ms ~/ 1000 % 60} 秒';
    return ListTile(
      title: Text(widget.row['name'] as String),
      subtitle: Text('已进行 ${display(elapsed)} · 剩余 ${display(remaining)}'),
    );
  }
}

class _EditTask extends StatefulWidget {
  const _EditTask({required this.row, required this.pools});
  final LocalRow row;
  final List<UsageRow> pools;

  @override
  State<_EditTask> createState() => _EditTaskState();
}

class _EditTaskState extends State<_EditTask> {
  static const labels = {
    'title': '任务名称',
    'description': '说明',
    'criteria': '完成标准',
    'estimated': '预计用时（分钟）',
    'points': '积分',
    'images': '图片数量',
    'minutes': '娱乐时间（分钟）',
  };
  late final controls = {
    for (final key in labels.keys)
      key: TextEditingController(text: '${widget.row[key] ?? ''}'),
  };
  late DateTime due = DateTime.fromMillisecondsSinceEpoch(
    widget.row['due'] as int,
  );
  late String category = widget.row['category'] as String;
  late String difficulty = widget.row['difficulty'] as String;
  late String? pool = widget.pools.any((row) => row['id'] == widget.row['pool'])
      ? widget.row['pool'] as String
      : null;
  late bool tomorrow = widget.row['tomorrow'] == 1;
  String? error;

  @override
  void dispose() {
    for (final input in controls.values) {
      input.dispose();
    }
    super.dispose();
  }

  void save() {
    try {
      final value = TaskInput(
        title: controls['title']!.text,
        description: controls['description']!.text,
        criteria: controls['criteria']!.text,
        category: category,
        difficulty: difficulty,
        due: due,
        pool: pool,
        tomorrow: tomorrow,
        estimated: int.tryParse(controls['estimated']!.text) ?? -1,
        points: int.tryParse(controls['points']!.text) ?? -1,
        images: int.tryParse(controls['images']!.text) ?? -1,
        minutes: int.tryParse(controls['minutes']!.text) ?? -1,
      );
      value.fields();
      Navigator.pop(context, value);
    } on FormatException catch (failure) {
      setState(() => error = failure.message);
    }
  }

  Future<void> pickDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final date = await showDatePicker(
      context: context,
      initialDate: due.isBefore(today) ? today : due,
      firstDate: today,
      lastDate: today.add(const Duration(days: 366)),
    );
    if (date != null && mounted) {
      setState(
        () => due = DateTime(date.year, date.month, date.day, 23, 59, 59),
      );
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('编辑任务'),
    content: SizedBox(
      width: 520,
      child: ListView(
        shrinkWrap: true,
        children: [
          for (final entry in labels.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextField(
                controller: controls[entry.key],
                keyboardType:
                    {'title', 'description', 'criteria'}.contains(entry.key)
                    ? TextInputType.text
                    : TextInputType.number,
                decoration: InputDecoration(labelText: entry.value),
              ),
            ),
          DropdownButton<String>(
            value: category,
            items: [
              for (final item in categories.entries)
                DropdownMenuItem(value: item.key, child: Text(item.value)),
            ],
            onChanged: (selected) => setState(() => category = selected!),
          ),
          DropdownButton<String>(
            value: difficulty,
            items: const [
              DropdownMenuItem(value: 'easy', child: Text('简单')),
              DropdownMenuItem(value: 'normal', child: Text('普通')),
              DropdownMenuItem(value: 'hard', child: Text('困难')),
            ],
            onChanged: (selected) => setState(() => difficulty = selected!),
          ),
          TextButton(
            onPressed: pickDate,
            child: Text('截止时间 · ${stamp(due.toIso8601String())}'),
          ),
          if (widget.pools.isNotEmpty)
            DropdownButton<String>(
              value: pool,
              hint: const Text('选择娱乐时间池'),
              items: [
                for (final item in widget.pools)
                  DropdownMenuItem(
                    value: item['id'] as String,
                    child: Text(item['name'] as String),
                  ),
              ],
              onChanged: (selected) => setState(() => pool = selected),
            ),
          SwitchListTile(
            title: const Text('娱乐时间奖励次日生效'),
            value: tomorrow,
            onChanged: (selected) => setState(() => tomorrow = selected),
          ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: save, child: const Text('保存')),
    ],
  );
}
