import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../chat/store.dart';
import 'rewards.dart';

typedef UsageRow = Map<String, Object?>;

class UsageStore {
  final Database db;
  UsageStore(this.db);

  Future<void> initialize() => db.transaction((tx) async {
    for (final sql in _schema) {
      await tx.execute(sql);
    }
  });

  static const _schema = [
    '''CREATE TABLE IF NOT EXISTS usage_settings(
      id INTEGER PRIMARY KEY CHECK(id=1), enabled INTEGER NOT NULL DEFAULT 0,
      reset_minute INTEGER NOT NULL DEFAULT 0, cursor INTEGER NOT NULL DEFAULT 0,
      reward_cap INTEGER NOT NULL DEFAULT 60, deduct_cap INTEGER NOT NULL DEFAULT 20,
      exempt INTEGER NOT NULL DEFAULT 0)''',
    'INSERT OR IGNORE INTO usage_settings(id) VALUES(1)',
    'CREATE TABLE IF NOT EXISTS usage_limit_settings('
        'id INTEGER PRIMARY KEY CHECK(id=1), enabled INTEGER NOT NULL DEFAULT 0)',
    'INSERT OR IGNORE INTO usage_limit_settings(id) VALUES(1)',
    '''CREATE TABLE IF NOT EXISTS usage_pool(
      id TEXT PRIMARY KEY, name TEXT NOT NULL, base INTEGER NOT NULL,
      floor INTEGER NOT NULL, active INTEGER NOT NULL DEFAULT 1)''',
    '''CREATE TABLE IF NOT EXISTS usage_app(
      id TEXT PRIMARY KEY, name TEXT NOT NULL, pool TEXT NOT NULL,
      since INTEGER NOT NULL)''',
    '''CREATE TABLE IF NOT EXISTS usage_daily(
      day TEXT NOT NULL, pool TEXT NOT NULL, app TEXT NOT NULL, used_ms INTEGER NOT NULL,
      last_seen INTEGER NOT NULL, PRIMARY KEY(day,pool,app))''',
    '''CREATE TABLE IF NOT EXISTS usage_adjustment(
      source TEXT PRIMARY KEY, day TEXT NOT NULL, pool TEXT NOT NULL,
      minutes INTEGER NOT NULL, reason TEXT NOT NULL, created INTEGER NOT NULL)''',
    '''CREATE TABLE IF NOT EXISTS usage_override(
      day TEXT NOT NULL, pool TEXT NOT NULL, PRIMARY KEY(day,pool))''',
    '''CREATE TABLE IF NOT EXISTS usage_request(
      id TEXT PRIMARY KEY, day TEXT NOT NULL, pool TEXT NOT NULL, minutes INTEGER NOT NULL,
      reason TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'pending',
      approved INTEGER, response TEXT, suggestion TEXT)''',
  ];

  Future<bool> limitEnabled() async =>
      (await db.query('usage_limit_settings')).single['enabled'] == 1;

  Future<void> setLimitEnabled(bool enabled) async {
    await db.update('usage_limit_settings', {
      'enabled': enabled ? 1 : 0,
    }, where: 'id=1');
  }

  Future<UsageRow?> exhaustedPool(String app, DateTime now) async {
    final selected = await db.query(
      'usage_app',
      columns: ['pool'],
      where: 'id=?',
      whereArgs: [app],
      limit: 1,
    );
    if (selected.isEmpty) return null;
    final pools = await balances(now);
    final pool = pools
        .where((row) => row['id'] == selected.single['pool'])
        .firstOrNull;
    if (pool == null || pool['released'] == 1 || left(pool) > 0) return null;
    return pool;
  }

  Future<UsageRow> settings() async =>
      (await db.query('usage_settings')).single;
  Future<void> configure({
    required int reset,
    required int rewardCap,
    required int deductCap,
    required bool exempt,
  }) async {
    if (reset < 0 ||
        reset >= 1440 ||
        rewardCap < 0 ||
        rewardCap > 1440 ||
        deductCap < 0 ||
        deductCap > 1440) {
      throw const FormatException('设置超出范围');
    }
    await db.update('usage_settings', {
      'reset_minute': reset,
      'reward_cap': rewardCap,
      'deduct_cap': deductCap,
      'exempt': exempt ? 1 : 0,
    }, where: 'id=1');
  }

  Future<void> setEnabled(bool enabled, DateTime now) async {
    await db.update('usage_settings', {
      'enabled': enabled ? 1 : 0,
      'cursor': now.millisecondsSinceEpoch,
    }, where: 'id=1');
  }

  Future<void> savePool(String id, String name, int base, int floor) async {
    if (name.trim().isEmpty ||
        base < 0 ||
        base > 1440 ||
        floor < 0 ||
        floor > base) {
      throw const FormatException('每日额度与最低额度无效');
    }
    await db.rawInsert(
      '''INSERT INTO usage_pool(id,name,base,floor) VALUES(?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET name=excluded.name,base=excluded.base,
        floor=excluded.floor,active=1''',
      [id, name.trim(), base, floor],
    );
  }

  Future<void> manage(String id, String name, String pool, DateTime now) async {
    if (id.isEmpty || name.isEmpty) throw const FormatException('请选择应用');
    await db.transaction((tx) async {
      if ((await tx.query(
        'usage_pool',
        where: 'id=? AND active=1',
        whereArgs: [pool],
      )).isEmpty) {
        throw const FormatException('时间池不可用');
      }
      await tx.insert('usage_app', {
        'id': id,
        'name': name,
        'pool': pool,
        'since': now.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<void> release(String id) async {
    await db.delete('usage_app', where: 'id=?', whereArgs: [id]);
  }

  /// Only accepts non-overlapping native intervals for one observation window.
  /// The cursor and daily aggregate advance together. Concurrent/retried windows
  /// consume only the suffix which was not already committed.
  Future<void> ingest(int from, int to, List<UsageRow> intervals) async {
    if (to <= from) return;
    await db.transaction((tx) async {
      final prefs = (await tx.query('usage_settings')).single;
      final cursor = max(from, prefs['cursor'] as int);
      if (prefs['enabled'] != 1 || cursor >= to) return;
      final managed = {
        for (final row in await tx.query('usage_app')) row['id']: row,
      };
      final ordered = intervals.toList()
        ..sort((a, b) => (a['start'] as int).compareTo(b['start'] as int));
      var last = cursor;
      for (final row in ordered) {
        final app = managed[row['id']];
        final start = max(last, row['start'] as int);
        final end = min(to, row['end'] as int);
        if (end <= start) continue;
        last = end;
        if (app == null) continue;
        var time = max(start, app['since'] as int);
        while (time < end) {
          final day = quotaDay(
            DateTime.fromMillisecondsSinceEpoch(time),
            prefs['reset_minute'] as int,
          );
          final next = DateTime(
            day.year,
            day.month,
            day.day + 1,
            (prefs['reset_minute'] as int) ~/ 60,
            (prefs['reset_minute'] as int) % 60,
          );
          final stop = min(end, next.millisecondsSinceEpoch);
          if (stop <= time) throw StateError('无效的结算日边界');
          await tx.rawInsert(
            '''INSERT INTO usage_daily(day,pool,app,used_ms,last_seen) VALUES(?,?,?,?,?)
              ON CONFLICT(day,pool,app) DO UPDATE SET used_ms=used_ms+excluded.used_ms,
              last_seen=max(last_seen,excluded.last_seen)''',
            [dayKey(day), app['pool'], app['id'], stop - time, stop],
          );
          time = stop;
        }
      }
      await tx.update('usage_settings', {'cursor': to}, where: 'id=1');
    });
  }

  Future<String> today(DateTime now) async =>
      dayKey(quotaDay(now, (await settings())['reset_minute'] as int));

  Future<List<UsageRow>> balances(DateTime now) async {
    final day = await today(now);
    return db.rawQuery(
      '''SELECT p.*,
      coalesce((SELECT sum(d.used_ms) FROM usage_daily d WHERE d.pool=p.id AND day=?),0) used,
      coalesce((SELECT sum(a.minutes) FROM usage_adjustment a WHERE a.pool=p.id AND day=? AND a.minutes>0),0) bonus,
      coalesce((SELECT sum(a.minutes) FROM usage_adjustment a WHERE a.pool=p.id AND day=? AND a.minutes<0),0) deduction,
      EXISTS(SELECT 1 FROM usage_override o WHERE o.pool=p.id AND o.day=?) released
      FROM usage_pool p WHERE active=1 ORDER BY name''',
      [day, day, day, day],
    );
  }

  Future<List<UsageRow>> recentDays(DateTime now) async {
    final reset = (await settings())['reset_minute'] as int;
    final today = quotaDay(now, reset);
    final days = [
      for (var offset = 6; offset >= 0; offset--)
        dayKey(DateTime(today.year, today.month, today.day - offset)),
    ];
    final recorded = await db.rawQuery(
      '''
      SELECT day, SUM(used_ms) AS used FROM usage_daily
      WHERE day BETWEEN ? AND ? GROUP BY day
    ''',
      [days.first, days.last],
    );
    final totals = {for (final row in recorded) row['day']: row['used']};
    return [
      for (final day in days) {'day': day, 'used': totals[day] ?? 0},
    ];
  }

  static int left(UsageRow pool) => max(
    0,
    max(
              pool['floor'] as int,
              (pool['base'] as int) +
                  (pool['bonus'] as int) +
                  (pool['deduction'] as int),
            ) *
            60000 -
        (pool['used'] as int),
  );
  Future<bool> overrideToday(
    String pool,
    DateTime now, {
    String? expectedDay,
    String? expectedApp,
  }) => db.transaction((tx) async {
    final settings = (await tx.query('usage_settings')).single;
    final day = dayKey(quotaDay(now, settings['reset_minute'] as int));
    if (expectedDay != null && expectedDay != day) return false;
    if (expectedApp != null) {
      final match = await tx.rawQuery(
        '''
            SELECT 1 FROM usage_app a JOIN usage_pool p ON p.id=a.pool
            WHERE a.id=? AND p.id=? AND p.active=1
          ''',
        [expectedApp, pool],
      );
      final limits = (await tx.query('usage_limit_settings')).single;
      if (match.isEmpty || settings['enabled'] != 1 || limits['enabled'] != 1) {
        return false;
      }
    }
    await tx.insert('usage_override', {
      'pool': pool,
      'day': day,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    return true;
  });

  Future<String> request(
    String pool,
    int minutes,
    String reason,
    DateTime now,
  ) async {
    if (minutes < 1 ||
        minutes > 1440 ||
        reason.trim().isEmpty ||
        reason.length > 2000) {
      throw const FormatException('请填写有效的时长和理由');
    }
    final day = await today(now);
    final id =
        '${now.microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';
    await db.transaction((tx) async {
      final p = (await tx.query(
        'usage_pool',
        where: 'id=? AND active=1',
        whereArgs: [pool],
      )).single;
      await tx.insert('usage_request', {
        'id': id,
        'day': day,
        'pool': pool,
        'minutes': minutes,
        'reason': reason.trim(),
      });
      await ChatStore.addCard(
        tx,
        key: 'usage-request:$id',
        kind: 'time_request',
        body: '申请 ${p['name']} $minutes 分钟 · ${reason.trim()}',
        reference: id,
      );
    });
    return id;
  }

  static void validateReview(Map<String, dynamic> command) {
    const allowed = {
      'action',
      'request_id',
      'decision',
      'approved_minutes',
      'reason',
      'suggestion',
    };
    if (command.keys.any((k) => !allowed.contains(k)) ||
        command['action'] != 'review_app_time_request' ||
        command['request_id'] is! String ||
        !const {
          'approve',
          'partial_approve',
          'deny',
        }.contains(command['decision']) ||
        command['approved_minutes'] is! int ||
        command['reason'] is! String ||
        (command['reason'] as String).trim().isEmpty ||
        (command['reason'] as String).length > 2000 ||
        (command.containsKey('suggestion') &&
            (command['suggestion'] is! String ||
                (command['suggestion'] as String).length > 2000))) {
      throw const FormatException('审核指令格式错误');
    }
  }

  Future<void> review(Map<String, dynamic> command, DateTime now) async {
    validateReview(command);
    final day = await today(now);
    await db.transaction((tx) async {
      final rows = await tx.query(
        'usage_request',
        where: 'id=? AND day=? AND state=?',
        whereArgs: [command['request_id'], day, 'pending'],
      );
      if (rows.isEmpty) throw const FormatException('申请不存在、过期或已处理');
      final r = rows.single;
      final approved = command['approved_minutes'] as int;
      final asked = r['minutes'] as int;
      final valid = switch (command['decision']) {
        'approve' => approved == asked,
        'partial_approve' => approved > 0 && approved < asked,
        'deny' => approved == 0,
        _ => false,
      };
      if (!valid) throw const FormatException('审批结果与时长不一致');
      if (approved > 0) {
        await applyAdjustment(
          tx,
          source: 'request:${r['id']}',
          target: r['pool'] as String,
          minutes: approved,
          tomorrow: false,
          now: now,
          reason: command['reason'] as String,
        );
      }
      await tx.update(
        'usage_request',
        {
          'state': command['decision'],
          'approved': approved,
          'response': command['reason'],
          'suggestion': command['suggestion'],
        },
        where: 'id=?',
        whereArgs: [r['id']],
      );
      await ChatStore.addCard(
        tx,
        key: "usage-review:${r['id']}",
        kind: 'review',
        body: "娱乐时间审核 · $approved 分钟 · ${command['reason']}",
        reference: r['id'] as String,
      );
    });
  }
}
