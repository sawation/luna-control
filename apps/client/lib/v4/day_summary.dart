import 'package:sqflite_common/sqlite_api.dart';

import 'bedtime/scheduler.dart';
import 'chat/store.dart';
import 'tasks/store.dart' show TaskStore, categories;
import 'usage/rewards.dart' show dayKey, quotaDay;
import 'usage/store.dart';

/// Records a local recap on the next run after a day ends.
class DaySummary {
  DaySummary(this.db);
  final Database db;
  String? _checked;
  bool _initialized = false;
  bool _busy = false;

  Future<void> deliver(DateTime now) async {
    final local = now.toLocal();
    if (_busy) return;
    _busy = true;
    try {
      final usage = UsageStore(db);
      if (!_initialized) {
        await ChatStore(db).initialize();
        await TaskStore(db, clock: () => local).initialize();
        await usage.initialize();
        await BedtimeScheduler(db).initialize();
        _initialized = true;
      }
      final reset = (await usage.settings())['reset_minute'] as int;
      final quota = quotaDay(local, reset);
      final start = DateTime(quota.year, quota.month, quota.day - 1);
      final end = DateTime(quota.year, quota.month, quota.day);
      final date = dayKey(start);
      if (date == _checked) return;

      await db.transaction((tx) async {
        const slot = 'daily-summary';
        final prior = await tx.query(
          'v4_chat_reminder_runs',
          where: 'day=? AND slot=?',
          whereArgs: [date, slot],
          limit: 1,
        );
        if (prior.isNotEmpty) return;
        final tasks = await tx.rawQuery(
          '''
          SELECT category, COUNT(*) AS total,
            SUM(CASE WHEN state='done' THEN 1 ELSE 0 END) AS done
          FROM local_task WHERE day=? AND state!='cancelled'
          GROUP BY category ORDER BY category
        ''',
          [date],
        );
        final usageLog =
            (await tx.rawQuery(
                  '''
          SELECT COALESCE(SUM(used_ms),0) AS used FROM usage_daily WHERE day=?
        ''',
                  [date],
                )).single['used']
                as int;
        final earned =
            (await tx.rawQuery(
                  '''
          SELECT COALESCE(SUM(points),0) AS points FROM task_reward
          WHERE created>=? AND created<?
        ''',
                  [start.millisecondsSinceEpoch, end.millisecondsSinceEpoch],
                )).single['points']
                as int;
        final bedtime = await BedtimeScheduler.recap(
          tx,
          DateTime(start.year, start.month, start.day, reset ~/ 60, reset % 60),
          quota,
        );
        if (tasks.isEmpty && usageLog == 0 && earned == 0 && bedtime == null) {
          return;
        }
        final lines = [
          '$date 每日总结',
          for (final task in tasks)
            '${categories[task['category']]} · 完成 ${task['done']} / ${task['total']} 项',
          if (earned != 0) '任务积分 · $earned',
          if (usageLog != 0) '已记录的娱乐使用 · ${usageLog ~/ 60000} 分钟',
          if (bedtime != null)
            '作息 · ${bedtime.requests} 次普通解除申请，${bedtime.releases} 次解除',
        ];
        await tx.insert('v4_chat_reminder_runs', {'day': date, 'slot': slot});
        await ChatStore.addCard(
          tx,
          key: '$slot:$date',
          kind: 'reminder',
          body: lines.join('\n'),
        );
      });
      _checked = date;
    } finally {
      _busy = false;
    }
  }
}
