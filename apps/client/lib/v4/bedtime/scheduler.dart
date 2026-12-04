import 'package:sqflite_common/sqlite_api.dart';

enum CoolingAnchor { request, start }

typedef BedtimeRule = ({int startMinute, int endMinute});
typedef BedtimeWindow = ({String key, DateTime starts, DateTime ends});
typedef BedtimeStatus = ({
  BedtimeWindow? window,
  bool released,
  DateTime? confirmAt,
});
typedef BedtimeConfig = ({
  bool enabled,
  int remindMinutes,
  int coolingMinutes,
  CoolingAnchor anchor,
  Map<int, BedtimeRule> rules,
  bool includeInRecap,
});

class BedtimeScheduler {
  const BedtimeScheduler(this.db);
  final Database db;
  static const example = (startMinute: 23 * 60 + 30, endMinute: 7 * 60 + 30);

  Future<void> initialize() => db.transaction((tx) async {
    await tx.execute('''CREATE TABLE IF NOT EXISTS bedtime_settings (
      id INTEGER PRIMARY KEY CHECK(id=1), enabled INTEGER NOT NULL DEFAULT 0,
      lead INTEGER NOT NULL DEFAULT 15, cooling INTEGER NOT NULL DEFAULT 10,
      anchor TEXT NOT NULL DEFAULT 'request')''');
    await tx.execute('INSERT OR IGNORE INTO bedtime_settings(id) VALUES(1)');
    await tx.execute('''CREATE TABLE IF NOT EXISTS bedtime_rule (
      weekday INTEGER PRIMARY KEY, start_minute INTEGER NOT NULL,
      end_minute INTEGER NOT NULL)''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS bedtime_rest (
      date TEXT PRIMARY KEY)''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS bedtime_target (
      app TEXT PRIMARY KEY, exempt INTEGER NOT NULL DEFAULT 0)''');
    await tx.execute(
      '''CREATE TABLE IF NOT EXISTS bedtime_pending (
      session TEXT PRIMARY KEY, asked INTEGER NOT NULL, ready INTEGER NOT NULL)''',
    );
    await tx.execute('''CREATE TABLE IF NOT EXISTS bedtime_release (
      session TEXT PRIMARY KEY, mode TEXT NOT NULL)''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS bedtime_audit (
      id INTEGER PRIMARY KEY, session TEXT NOT NULL, action TEXT NOT NULL,
      recorded INTEGER NOT NULL, reason TEXT)''');
    await tx.execute('''CREATE TABLE IF NOT EXISTS bedtime_note (
      session TEXT PRIMARY KEY, body TEXT NOT NULL)''');
    await tx.execute(
      '''CREATE TABLE IF NOT EXISTS bedtime_recap_option (
      id INTEGER PRIMARY KEY CHECK(id=1), enabled INTEGER NOT NULL DEFAULT 0)''',
    );
    await tx.execute(
      'INSERT OR IGNORE INTO bedtime_recap_option(id) VALUES(1)',
    );
  });

  Future<void> includeInRecap(bool enabled) => db.update(
    'bedtime_recap_option',
    {'enabled': enabled ? 1 : 0},
    where: 'id=1',
  );

  static Future<({int requests, int releases})?> recap(
    DatabaseExecutor db,
    DateTime from,
    DateTime until,
  ) async {
    if ((await db.query('bedtime_recap_option')).single['enabled'] != 1) {
      return null;
    }
    final row = (await db.rawQuery(
      '''
      SELECT COUNT(CASE WHEN action='request' THEN 1 END) AS requests,
        COUNT(CASE WHEN action IN ('confirm','safety_exit') THEN 1 END) AS releases
      FROM bedtime_audit WHERE recorded>=? AND recorded<?
    ''',
      [from.millisecondsSinceEpoch, until.millisecondsSinceEpoch],
    )).single;
    final requests = row['requests'] as int;
    final releases = row['releases'] as int;
    return requests == 0 && releases == 0
        ? null
        : (requests: requests, releases: releases);
  }

  Future<void> configure({
    required bool enabled,
    required Map<int, BedtimeRule> rules,
    int remindMinutes = 15,
    int coolingMinutes = 10,
    CoolingAnchor anchor = CoolingAnchor.request,
  }) async {
    if ((enabled && rules.isEmpty) ||
        remindMinutes < 0 ||
        remindMinutes > 1440 ||
        coolingMinutes < 0 ||
        coolingMinutes > 1440 ||
        rules.entries.any(
          (row) =>
              row.key < 1 ||
              row.key > 7 ||
              row.value.startMinute < 0 ||
              row.value.startMinute > 1439 ||
              row.value.endMinute < 0 ||
              row.value.endMinute > 1439 ||
              row.value.startMinute == row.value.endMinute,
        )) {
      throw const FormatException('作息时段或提醒、冷静期时长无效。');
    }
    await db.transaction((tx) async {
      final previous = (await tx.query('bedtime_settings')).single;
      if (!enabled ||
          previous['cooling'] != coolingMinutes ||
          previous['anchor'] != anchor.name) {
        await tx.delete('bedtime_pending');
      }
      await tx.update('bedtime_settings', {
        'enabled': enabled ? 1 : 0,
        'lead': remindMinutes,
        'cooling': coolingMinutes,
        'anchor': anchor.name,
      }, where: 'id=1');
      await tx.delete('bedtime_rule');
      for (final rule in rules.entries) {
        await tx.insert('bedtime_rule', {
          'weekday': rule.key,
          'start_minute': rule.value.startMinute,
          'end_minute': rule.value.endMinute,
        });
      }
    });
  }

  Future<BedtimeConfig> config() => db.transaction((tx) async {
    final settings = (await tx.query('bedtime_settings')).single;
    return (
      enabled: settings['enabled'] == 1,
      remindMinutes: settings['lead'] as int,
      coolingMinutes: settings['cooling'] as int,
      anchor: settings['anchor'] == 'start'
          ? CoolingAnchor.start
          : CoolingAnchor.request,
      rules: await _rules(tx),
      includeInRecap:
          (await tx.query('bedtime_recap_option')).single['enabled'] == 1,
    );
  });

  Future<Map<int, BedtimeRule>> _rules(DatabaseExecutor tx) async => {
    for (final row in await tx.query('bedtime_rule'))
      row['weekday'] as int: (
        startMinute: row['start_minute'] as int,
        endMinute: row['end_minute'] as int,
      ),
  };

  Future<BedtimeWindow?> next(DateTime now) =>
      db.transaction((tx) => _next(tx, now.toLocal()));

  Future<BedtimeWindow?> _next(DatabaseExecutor tx, DateTime local) async {
    final rules = await _rules(tx);
    for (var offset = 0; offset <= 7; offset++) {
      final day = DateTime(local.year, local.month, local.day + offset);
      final rule = rules[day.weekday];
      if (rule == null) continue;
      final period = windowFor(day, rule);
      if (!period.starts.isAfter(local)) continue;
      final rests = await tx.query(
        'bedtime_rest',
        where: 'date=?',
        whereArgs: [dayKey(day)],
        limit: 1,
      );
      if (rests.isEmpty) return period;
    }
    return null;
  }

  Future<BedtimeWindow?> takeWarning(DateTime now) =>
      db.transaction((tx) async {
        if ((await tx.query(
          'bedtime_pending',
          columns: ['session'],
          limit: 1,
        )).isNotEmpty) {
          await _status(tx, (await _active(tx, now.toLocal())).window);
        }
        final settings = (await tx.query('bedtime_settings')).single;
        final lead = settings['lead'] as int;
        if (settings['enabled'] != 1 || lead == 0) return null;
        final upcoming = await _next(tx, now.toLocal());
        if (upcoming == null ||
            upcoming.starts.difference(now) > Duration(minutes: lead)) {
          return null;
        }
        final sent = await tx.query(
          'bedtime_audit',
          where: 'session=? AND action=?',
          whereArgs: [upcoming.key, 'warning'],
          limit: 1,
        );
        if (sent.isNotEmpty) return null;
        await _audit(tx, upcoming.key, 'warning', now);
        return upcoming;
      });

  static const localGoodnight = '今天的事可以到这里。先休息，明天再接着来。';

  Future<String> goodnight(BedtimeWindow window) async {
    final rows = await db.query(
      'bedtime_note',
      where: 'session=?',
      whereArgs: [window.key],
    );
    return rows.firstOrNull?['body'] as String? ?? localGoodnight;
  }

  Future<void> saveGoodnight(BedtimeWindow window, String body) async {
    final text = body.trim();
    if (text.isEmpty || text.length > 500) {
      throw const FormatException('晚安话须为 1 至 500 字。');
    }
    await db.insert('bedtime_note', {
      'session': window.key,
      'body': text,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static String dayKey(DateTime date) =>
      date.toIso8601String().split('T').first;

  Future<void> setRestDay(DateTime date, bool rest) async {
    final key = dayKey(date.toLocal());
    if (rest) {
      await db.insert('bedtime_rest', {
        'date': key,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    } else {
      await db.delete('bedtime_rest', where: 'date=?', whereArgs: [key]);
    }
  }

  Future<void> setTarget(
    String app, {
    required bool managed,
    bool exempt = false,
  }) async {
    if (app.trim().isEmpty) throw const FormatException('请选择有效的娱乐应用。');
    if (managed || exempt) {
      await db.insert('bedtime_target', {
        'app': app,
        'exempt': exempt ? 1 : 0,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } else {
      await db.delete('bedtime_target', where: 'app=?', whereArgs: [app]);
    }
  }

  static BedtimeWindow windowFor(DateTime day, BedtimeRule rule) {
    final starts = DateTime(
      day.year,
      day.month,
      day.day,
      rule.startMinute ~/ 60,
      rule.startMinute % 60,
    );
    final overnight = rule.endMinute < rule.startMinute;
    final ends = DateTime(
      day.year,
      day.month,
      day.day + (overnight ? 1 : 0),
      rule.endMinute ~/ 60,
      rule.endMinute % 60,
    );
    return (
      key: '${dayKey(day)}:${rule.startMinute}:${rule.endMinute}',
      starts: starts,
      ends: ends,
    );
  }

  Future<({BedtimeWindow? window, Map<String, Object?> settings})> _active(
    DatabaseExecutor tx,
    DateTime local,
  ) async {
    final settings = (await tx.query('bedtime_settings')).single;
    if (settings['enabled'] == 1) {
      final rules = await _rules(tx);
      final dates = [
        for (final offset in [0, -1])
          DateTime(local.year, local.month, local.day + offset),
      ];
      final rests = (await tx.query(
        'bedtime_rest',
        where: 'date IN (?,?)',
        whereArgs: dates.map(dayKey).toList(),
      )).map((row) => row['date']).toSet();
      for (final day in dates) {
        final rule = rules[day.weekday];
        if (rule == null || rests.contains(dayKey(day))) continue;
        final period = windowFor(day, rule);
        if (!local.isBefore(period.starts) && local.isBefore(period.ends)) {
          return (window: period, settings: settings);
        }
      }
    }
    return (window: null, settings: settings);
  }

  Future<BedtimeStatus> _status(Transaction tx, BedtimeWindow? period) async {
    if (period == null) {
      await tx.delete('bedtime_pending');
      return (window: null, released: false, confirmAt: null);
    }
    await tx.delete(
      'bedtime_pending',
      where: 'session<>?',
      whereArgs: [period.key],
    );
    final released = await tx.query(
      'bedtime_release',
      where: 'session=?',
      whereArgs: [period.key],
    );
    final pending = await tx.query(
      'bedtime_pending',
      where: 'session=?',
      whereArgs: [period.key],
    );
    final ready = pending.firstOrNull?['ready'] as int?;
    return (
      window: period,
      released: released.isNotEmpty,
      confirmAt: ready == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(ready),
    );
  }

  Future<BedtimeStatus> status(DateTime now) => db.transaction((tx) async {
    final active = await _active(tx, now.toLocal());
    return _status(tx, active.window);
  });

  Future<bool> restricts(
    String app,
    DateTime now, {
    required bool eligible,
  }) async => await restrictsWindow(app, now, eligible: eligible) != null;

  Future<BedtimeWindow?> restrictsWindow(
    String app,
    DateTime now, {
    required bool eligible,
    bool requireManaged = false,
  }) async {
    if (!eligible) return null;
    return db.transaction((tx) async {
      final active = await _active(tx, now.toLocal());
      final state = await _status(tx, active.window);
      if (state.window == null || state.released) return null;
      return await _selectedTarget(tx, app, requireManaged: requireManaged)
          ? state.window
          : null;
    });
  }

  Future<bool> _selectedTarget(
    Transaction tx,
    String app, {
    required bool requireManaged,
  }) async => (await tx.rawQuery(
    '''
      SELECT 1 FROM bedtime_target t
      ${requireManaged ? 'JOIN usage_app a ON a.id=t.app' : ''}
      WHERE t.app=? AND t.exempt=0
    ''',
    [app],
  )).isNotEmpty;

  Future<DateTime?> request(DateTime now, {String? reason}) =>
      db.transaction((tx) async {
        if (reason != null && reason.length > 1000) {
          throw const FormatException('原因最多 1000 字。');
        }
        final active = await _active(tx, now.toLocal());
        final state = await _status(tx, active.window);
        final period = state.window;
        if (period == null || state.released) return null;
        if (state.confirmAt != null) return state.confirmAt;
        final anchor = active.settings['anchor'] == CoolingAnchor.start.name
            ? period.starts
            : now;
        final ready = anchor.add(
          Duration(minutes: active.settings['cooling'] as int),
        );
        await tx.insert('bedtime_pending', {
          'session': period.key,
          'asked': now.millisecondsSinceEpoch,
          'ready': ready.millisecondsSinceEpoch,
        });
        await _audit(tx, period.key, 'request', now, reason: reason?.trim());
        return ready;
      });

  Future<bool> cancel(DateTime now) => db.transaction((tx) async {
    final active = await _active(tx, now.toLocal());
    final state = await _status(tx, active.window);
    if (state.window == null || state.confirmAt == null) return false;
    await tx.delete(
      'bedtime_pending',
      where: 'session=?',
      whereArgs: [state.window!.key],
    );
    await _audit(tx, state.window!.key, 'cancel', now);
    return true;
  });

  Future<bool> confirm(DateTime now) => _release(now, emergency: false);
  Future<bool> safetyExit(
    DateTime now, {
    BedtimeWindow? expected,
    String? managedApp,
  }) => _release(
    now,
    emergency: true,
    expected: expected,
    managedApp: managedApp,
  );

  Future<bool> _release(
    DateTime now, {
    required bool emergency,
    BedtimeWindow? expected,
    String? managedApp,
  }) => db.transaction((tx) async {
    final active = await _active(tx, now.toLocal());
    final state = await _status(tx, active.window);
    final window = state.window;
    if (window == null || state.released) return false;
    if (expected != null && window != expected) return false;
    if (managedApp != null &&
        !await _selectedTarget(tx, managedApp, requireManaged: true)) {
      return false;
    }
    if (!emergency) {
      final ready = state.confirmAt;
      if (ready == null || now.isBefore(ready)) return false;
      final pending = (await tx.query(
        'bedtime_pending',
        where: 'session=?',
        whereArgs: [window.key],
      )).single;
      if (now.millisecondsSinceEpoch < (pending['asked'] as int)) return false;
    }
    final mode = emergency ? 'safety_exit' : 'confirm';
    await tx.insert('bedtime_release', {'session': window.key, 'mode': mode});
    await tx.delete(
      'bedtime_pending',
      where: 'session=?',
      whereArgs: [window.key],
    );
    await _audit(tx, window.key, mode, now);
    return true;
  });

  Future<void> _audit(
    DatabaseExecutor tx,
    String session,
    String action,
    DateTime date, {
    String? reason,
  }) async {
    await tx.insert('bedtime_audit', {
      'session': session,
      'action': action,
      'recorded': date.millisecondsSinceEpoch,
      'reason': reason,
    });
  }
}
