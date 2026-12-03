import 'package:sqflite/sqflite.dart';

DateTime quotaDay(DateTime instant, int resetMinute) {
  final local = instant.toLocal();
  final start = DateTime(
    local.year,
    local.month,
    local.day,
    resetMinute ~/ 60,
    resetMinute % 60,
  );
  if (!local.isBefore(start)) return start;
  return DateTime(
    local.year,
    local.month,
    local.day - 1,
    resetMinute ~/ 60,
    resetMinute % 60,
  );
}

String dayKey(DateTime local) =>
    '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';

Future<void> grantTaskTime(
  DatabaseExecutor tx, {
  required String source,
  required String target,
  required int minutes,
  required bool tomorrow,
  required DateTime now,
}) async {
  await applyAdjustment(
    tx,
    source: 'task:$source',
    target: target,
    minutes: minutes,
    tomorrow: tomorrow,
    now: now,
    reason: '任务奖励',
  );
}

Future<void> applyAdjustment(
  DatabaseExecutor tx, {
  required String source,
  required String target,
  required int minutes,
  required bool tomorrow,
  required DateTime now,
  required String reason,
}) async {
  if (source.isEmpty ||
      minutes == 0 ||
      minutes.abs() > 1440 ||
      reason.trim().isEmpty) {
    throw const FormatException('调整指令无效');
  }
  final pool = (await tx.query(
    'usage_pool',
    where: 'id=? AND active=1',
    whereArgs: [target],
  )).single;
  final settings = (await tx.query('usage_settings')).single;
  final today = quotaDay(now, settings['reset_minute'] as int);
  final date = dayKey(
    tomorrow ? DateTime(today.year, today.month, today.day + 1) : today,
  );
  final total = (await tx.rawQuery(
    '''SELECT coalesce(sum(CASE WHEN minutes>0 THEN minutes ELSE 0 END),0) earned,
                coalesce(sum(CASE WHEN minutes<0 THEN -minutes ELSE 0 END),0) deducted
           FROM usage_adjustment WHERE day=? AND pool=?''',
    [date, target],
  )).single;
  final dailyEarned = Sqflite.firstIntValue(
    await tx.rawQuery(
      'SELECT coalesce(sum(minutes),0) FROM usage_adjustment WHERE day=? AND minutes>0',
      [date],
    ),
  )!;
  final dailyDeducted = Sqflite.firstIntValue(
    await tx.rawQuery(
      'SELECT coalesce(sum(-minutes),0) FROM usage_adjustment WHERE day=? AND minutes<0',
      [date],
    ),
  )!;
  if (minutes > 0 && dailyEarned + minutes > (settings['reward_cap'] as int)) {
    throw const FormatException('超出每日奖励上限');
  }
  if (minutes < 0) {
    final deducted = total['deducted'] as int;
    if (!tomorrow ||
        settings['exempt'] == 1 ||
        dailyDeducted - minutes > (settings['deduct_cap'] as int) ||
        (pool['base'] as int) - deducted + minutes < (pool['floor'] as int)) {
      throw const FormatException('扣减违反豁免、最低额度或每日上限');
    }
  }
  // A UNIQUE source is the last line of defense across transactions.
  await tx.insert('usage_adjustment', {
    'source': source,
    'day': date,
    'pool': target,
    'minutes': minutes,
    'reason': reason.trim(),
    'created': now.millisecondsSinceEpoch,
  });
}
