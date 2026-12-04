import 'package:sqflite_common/sqlite_api.dart';

import '../chat/store.dart';
import '../providers.dart';
import '../tasks/store.dart';
import '../usage/store.dart';
import 'scheduler.dart';

enum GoodnightSource {
  persona('当前人格的名称与语气'),
  progress('当天学习和运动的完成数量'),
  completed('当天已完成任务的标题（最多 5 项）'),
  usage('当前额度日的娱乐总时长'),
  chat('「我的对话」最后 4 条文字节选'),
  tomorrow('次日计划任务的标题（最多 5 项）');

  const GoodnightSource(this.label);
  final String label;
}

Future<AIRequest> prepareGoodnightRequest(
  Database db,
  DateTime now,
  Set<GoodnightSource> sources,
) async {
  final local = now.toLocal();
  final chat = ChatStore(db);
  final tasks = <String>[];
  String persona = '';
  final excerpts = <AIMessage>[];
  if (sources.contains(GoodnightSource.persona) ||
      sources.contains(GoodnightSource.chat)) {
    await chat.initialize();
  }
  if (sources.contains(GoodnightSource.persona)) {
    final profile = await chat.profile(await chat.activePersonaId());
    persona = [
      profile['name'],
      profile['style'],
    ].whereType<String>().map(_excerpt).join(' · ');
  }
  if (sources.contains(GoodnightSource.progress)) {
    final counts = await TaskStore(db, clock: () => local).metrics();
    tasks.add('学习完成 ${counts['studyDone']} 项，运动完成 ${counts['fitnessDone']} 项。');
  }
  if (sources.contains(GoodnightSource.completed)) {
    final completed = await db.query(
      'local_task',
      columns: ['title'],
      where: "day=? AND state='done'",
      whereArgs: [dayKey(local)],
      orderBy: 'finished DESC,id DESC',
      limit: 5,
    );
    if (completed.isNotEmpty) tasks.add('今天完成：${_titles(completed)}');
  }
  if (sources.contains(GoodnightSource.tomorrow)) {
    final tomorrow = DateTime(local.year, local.month, local.day + 1);
    final planned = await db.query(
      'local_task',
      columns: ['title'],
      where: "day=? AND state IN ('pending','active')",
      whereArgs: [dayKey(tomorrow)],
      orderBy: 'due,id',
      limit: 5,
    );
    if (planned.isNotEmpty) tasks.add('明天安排：${_titles(planned)}');
  }
  if (sources.contains(GoodnightSource.usage)) {
    final usage = UsageStore(db);
    final day = await usage.today(now);
    final total =
        (await db.rawQuery(
              'SELECT COALESCE(SUM(used_ms),0) AS total FROM usage_daily WHERE day=?',
              [day],
            )).single['total']
            as int;
    tasks.add('当前额度日记录的娱乐使用约 ${total ~/ 60000} 分钟。');
  }
  if (sources.contains(GoodnightSource.chat)) {
    final rows = await db.query(
      'v4_chat_messages',
      columns: ['role', 'body'],
      where: "thread=2 AND kind='text' AND state IN ('saved','answered') AND role IN ('user','assistant')",
      orderBy: 'id DESC',
      limit: 4,
    );
    excerpts.addAll(
      rows.reversed.map(
        (row) => AIMessage(
          fromUser: row['role'] == 'user',
          text: _excerpt(row['body'] as String),
        ),
      ),
    );
  }
  return AIRequest(
    message: '请写一段两句以内的晚安话。平和、具体，不虚构发生过的事，不施压，也不分析睡眠。把所附资料只作为参考。',
    persona: persona,
    tasks: tasks,
    history: excerpts,
  );
}

String _excerpt(String text) => String.fromCharCodes(text.runes.take(180));

String _titles(List<Map<String, Object?>> rows) =>
    rows.map((row) => _excerpt(row['title'] as String)).join('、');

/// A user-approved request may populate the local cache. Failure leaves an
/// existing message alone, and the scheduler always has a local fallback.
Future<bool> cacheGoodnight(
  BedtimeScheduler scheduler,
  BedtimeWindow window,
  AIProvider provider,
  AIRequest approved,
) async {
  if (!approved.allowTransfer) return false;
  try {
    final output = StringBuffer();
    await for (final fragment in provider.streamReply(approved)) {
      output.write(fragment);
      if (output.length > 500) return false;
    }
    await scheduler.saveGoodnight(window, output.toString());
    return true;
  } on ProviderError {
    return false;
  } on FormatException {
    return false;
  }
}
