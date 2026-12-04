import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'vault_crypto.dart';

typedef VaultRow = Map<String, Object?>;

class VaultImport {
  const VaultImport(this.id, this.digest, this.duplicate);
  final int id;
  final String digest;
  final bool duplicate;
}

abstract interface class VaultKeys {
  Future<String?> read();
  Future<void> write(String value);
}

class PlatformVaultKeys implements VaultKeys {
  static const _storage = FlutterSecureStorage();
  static const _name = 'luna.v4.private-vault.key';
  @override
  Future<String?> read() => _storage.read(key: _name);
  @override
  Future<void> write(String value) => _storage.write(key: _name, value: value);
}

class VaultStore {
  VaultStore(this.db, {VaultKeys? keys}) : keys = keys ?? PlatformVaultKeys();
  final Database db;
  final VaultKeys keys;
  static const _chunkSize = 256 * 1024;
  static const _hardGrantLimit = 50;

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    for (final statement in _ddl) {
      await db.execute(statement);
    }
  }

  static const _ddl = [
    '''CREATE TABLE IF NOT EXISTS vault_rules (
      id INTEGER PRIMARY KEY CHECK(id=1), max_count INTEGER NOT NULL DEFAULT 1,
      allow_repeat INTEGER NOT NULL DEFAULT 0, repeat_view INTEGER NOT NULL DEFAULT 1,
      view_hours INTEGER NOT NULL DEFAULT 0)''',
    'INSERT OR IGNORE INTO vault_rules(id) VALUES (1)',
    '''CREATE TABLE IF NOT EXISTS vault_item (
      id INTEGER PRIMARY KEY AUTOINCREMENT, fingerprint TEXT NOT NULL UNIQUE,
      ext TEXT NOT NULL, imported INTEGER NOT NULL, tag TEXT NOT NULL DEFAULT '',
      thumbnail BLOB NOT NULL, size INTEGER NOT NULL)''',
    '''CREATE TABLE IF NOT EXISTS vault_chunk (
      item INTEGER NOT NULL, n INTEGER NOT NULL, cipher BLOB NOT NULL,
      PRIMARY KEY(item,n))''',
    '''CREATE TABLE IF NOT EXISTS vault_claim (
      request TEXT PRIMARY KEY, count INTEGER NOT NULL, reason TEXT NOT NULL,
      repeat_requested INTEGER NOT NULL, created INTEGER NOT NULL, expires INTEGER,
      repeat_view INTEGER NOT NULL)''',
    '''CREATE TABLE IF NOT EXISTS vault_draw (
      request TEXT NOT NULL, item INTEGER NOT NULL, viewed INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(request,item))''',
    'CREATE INDEX IF NOT EXISTS vault_draw_item ON vault_draw(item)',
  ];

  Future<SecretKey> _key(DatabaseExecutor txn) async {
    var encoded = await keys.read();
    if (encoded == null) {
      if ((await txn.query(
        'vault_item',
        columns: ['id'],
        limit: 1,
      )).isNotEmpty) {
        throw StateError('设备密钥不可用。请保留原数据，并在空图库恢复加密备份');
      }
      encoded = base64Encode(randomBytes(32));
      await keys.write(encoded);
      if (await keys.read() != encoded) throw StateError('系统安全存储不可用');
    }
    final bytes = base64Decode(encoded);
    if (bytes.length != 32) throw StateError('设备密钥损坏');
    return SecretKey(bytes);
  }

  Future<VaultImport> importImage(Uint8List bytes) async {
    final ext = imageFormat(bytes);
    final tiny = await thumbnail(bytes);
    final digest = await digestOf(bytes);
    return db.transaction((txn) async {
      final key = await _key(txn);
      final fp = await privateDigest(digest, key);
      final existing = await txn.query(
        'vault_item',
        columns: ['id'],
        where: 'fingerprint=?',
        whereArgs: [fp],
      );
      if (existing.isNotEmpty) {
        final id = existing.single['id'] as int;
        await _read(txn, id, key);
        return VaultImport(id, digest, true);
      }
      final id = await _insert(
        txn,
        key,
        bytes,
        tiny,
        ext,
        fp,
        DateTime.now().millisecondsSinceEpoch,
        '',
      );
      await _read(txn, id, key);
      return VaultImport(id, digest, false);
    });
  }

  static Future<int> _insert(
    DatabaseExecutor txn,
    SecretKey key,
    Uint8List bytes,
    Uint8List tiny,
    String ext,
    String fp,
    int imported,
    String tag, {
    int? id,
  }) async {
    final number = await txn.insert('vault_item', {
      'id': ?id,
      'fingerprint': fp,
      'ext': ext,
      'size': bytes.length,
      'imported': imported,
      'tag': tag,
      'thumbnail': await seal(tiny, key, 'thumb/$fp'),
    });
    for (var offset = 0; offset < bytes.length; offset += _chunkSize) {
      final n = offset ~/ _chunkSize;
      final chunk = Uint8List.sublistView(
        bytes,
        offset,
        min(offset + _chunkSize, bytes.length),
      );
      await txn.insert('vault_chunk', {
        'item': number,
        'n': n,
        'cipher': await seal(chunk, key, 'image/$fp/$n'),
      });
    }
    return number;
  }

  static Future<Uint8List> _read(
    DatabaseExecutor txn,
    int id,
    SecretKey key,
  ) async {
    final rows = await txn.query(
      'vault_item',
      columns: ['fingerprint', 'size'],
      where: 'id=?',
      whereArgs: [id],
    );
    if (rows.isEmpty) throw StateError('图片已移除');
    final fp = rows.single['fingerprint'] as String;
    final size = rows.single['size'] as int;
    final out = BytesBuilder(copy: false);
    if (size <= 0 || size > maxImageBytes) {
      throw const FormatException('图库完整性校验失败');
    }
    for (var n = 0; n * _chunkSize < size; n++) {
      final data = await txn.query(
        'vault_chunk',
        columns: ['cipher'],
        where: 'item=? AND n=?',
        whereArgs: [id, n],
      );
      if (data.isEmpty) throw const FormatException('图片数据缺失');
      out.add(
        await unseal(data.single['cipher'] as Uint8List, key, 'image/$fp/$n'),
      );
    }
    final bytes = out.takeBytes();
    if (bytes.length != size ||
        await privateDigest(await digestOf(bytes), key) != fp) {
      throw const FormatException('图库完整性校验失败');
    }
    return bytes;
  }

  Future<List<VaultRow>> gallery() => db.rawQuery('''
    SELECT i.id, i.ext, i.imported, i.tag, EXISTS(SELECT 1 FROM vault_draw d WHERE d.item=i.id) AS awarded
    FROM vault_item i ORDER BY i.id DESC''');

  Future<Uint8List> preview(int id) => db.transaction((txn) async {
    final row = (await txn.query(
      'vault_item',
      columns: ['thumbnail', 'fingerprint'],
      where: 'id=?',
      whereArgs: [id],
    )).single;
    return unseal(
      row['thumbnail'] as Uint8List,
      await _key(txn),
      "thumb/${row['fingerprint']}",
    );
  });

  Future<Uint8List> ownerExport(int id) =>
      db.transaction((txn) async => _read(txn, id, await _key(txn)));

  Future<void> deleteItem(int id) => db.transaction((txn) async {
    await txn.delete('vault_chunk', where: 'item=?', whereArgs: [id]);
    await txn.delete('vault_item', where: 'id=?', whereArgs: [id]);
  });

  Future<void> setTag(int id, String tag) async {
    if (tag.length > 128) throw const FormatException('标签过长');
    await db.update('vault_item', {'tag': tag}, where: 'id=?', whereArgs: [id]);
  }

  Future<VaultRow> rules() async => (await db.query('vault_rules')).single;
  Future<void> setRules({
    required int maxCount,
    required bool allowRepeat,
    required bool repeatView,
    required int hours,
  }) async {
    if (maxCount < 0 ||
        maxCount > _hardGrantLimit ||
        hours < 0 ||
        hours > 8760) {
      throw const FormatException('奖励数量应为 0–50，有效期应为 0–8760 小时');
    }
    await db.update('vault_rules', {
      'max_count': maxCount,
      'allow_repeat': allowRepeat ? 1 : 0,
      'repeat_view': repeatView ? 1 : 0,
      'view_hours': hours,
    }, where: 'id=1');
  }

  /// Caller owns a transaction also containing its task/time ledger and chat card.
  static Future<List<int>> grant(
    DatabaseExecutor txn, {
    required String requestId,
    required int count,
    required String reason,
    bool allowRepeat = false,
  }) async {
    if (requestId.trim().isEmpty ||
        requestId.length > 160 ||
        reason.trim().isEmpty ||
        reason.length > 1000 ||
        count < 1 ||
        count > _hardGrantLimit) {
      throw const FormatException('奖励指令无效');
    }
    final old = await txn.query(
      'vault_claim',
      where: 'request=?',
      whereArgs: [requestId],
    );
    if (old.isNotEmpty) {
      final prior = old.single;
      if (prior['count'] != count ||
          prior['reason'] != reason ||
          prior['repeat_requested'] != (allowRepeat ? 1 : 0)) {
        throw StateError('该发放编号已用于其他指令');
      }
      return (await txn.query(
        'vault_draw',
        columns: ['item'],
        where: 'request=?',
        whereArgs: [requestId],
        orderBy: 'item',
      )).map((r) => r['item'] as int).toList();
    }
    final rules = (await txn.query('vault_rules')).single;
    if (count > (rules['max_count'] as int) ||
        (allowRepeat && rules['allow_repeat'] != 1)) {
      throw StateError('超过用户奖励规则');
    }
    final ids = (await txn.rawQuery(
      'SELECT id FROM vault_item ${allowRepeat ? '' : 'WHERE NOT EXISTS (SELECT 1 FROM vault_draw WHERE item=vault_item.id)'}',
    )).map((r) => r['id'] as int).toList();
    if (ids.length < count) throw StateError('可抽取库存不足');
    ids.shuffle(Random.secure());
    final now = DateTime.now();
    final hours = rules['view_hours'] as int;
    await txn.insert('vault_claim', {
      'request': requestId,
      'count': count,
      'reason': reason,
      'repeat_requested': allowRepeat ? 1 : 0,
      'created': now.millisecondsSinceEpoch,
      'expires': hours == 0
          ? null
          : now.add(Duration(hours: hours)).millisecondsSinceEpoch,
      'repeat_view': rules['repeat_view'],
    });
    final chosen = ids.take(count).toList()..sort();
    for (final id in chosen) {
      await txn.insert('vault_draw', {'request': requestId, 'item': id});
    }
    return chosen;
  }

  Future<List<VaultRow>> history() =>
      db.query('vault_claim', orderBy: 'created DESC,request');
  Future<List<VaultRow>> drawItems(String request) => db.rawQuery(
    '''
    SELECT d.item,d.viewed,c.repeat_view,c.expires,i.id AS present
    FROM vault_draw d JOIN vault_claim c ON c.request=d.request
    LEFT JOIN vault_item i ON i.id=d.item WHERE d.request=? ORDER BY d.item''',
    [request],
  );
  Future<Uint8List> openReward(String request, int id) =>
      db.transaction((txn) async {
        final rows = await txn.rawQuery(
          '''SELECT d.viewed,c.expires,c.repeat_view FROM vault_draw d
      JOIN vault_claim c ON c.request=d.request WHERE d.request=? AND d.item=?''',
          [request, id],
        );
        if (rows.isEmpty) throw StateError('没有该图片的奖励记录');
        final row = rows.single;
        final expiry = row['expires'] as int?;
        if (expiry != null && expiry <= DateTime.now().millisecondsSinceEpoch) {
          throw StateError('奖励已到期');
        }
        if (row['viewed'] == 1 && row['repeat_view'] == 0) {
          throw StateError('单次观看机会已使用');
        }
        final bytes = await _read(txn, id, await _key(txn));
        await txn.update(
          'vault_draw',
          {'viewed': 1},
          where: 'request=? AND item=?',
          whereArgs: [request, id],
        );
        return bytes;
      });

  /// An authenticated portable archive. Ciphertext is recovered on a fresh device
  /// using the passphrase; no platform credentials are included in this format.
  Future<Uint8List> backup(String password) async {
    final data = await db.transaction((txn) async {
      final size =
          (await txn.rawQuery(
                'SELECT COALESCE(SUM(size),0) AS bytes FROM vault_item',
              )).single['bytes']
              as int;
      if (size > 32 * 1024 * 1024) {
        throw StateError('整库备份目前支持 32 MiB 以内；可在数据管理中逐张导出原图');
      }
      final items = <Map<String, Object?>>[];
      final key = await _key(txn);
      for (final row in await txn.query(
        'vault_item',
        columns: ['id', 'imported', 'tag'],
      )) {
        items.add({
          ...row,
          'data': base64Encode(await _read(txn, row['id'] as int, key)),
        });
      }
      final seq = await txn.rawQuery(
        "SELECT seq FROM sqlite_sequence WHERE name='vault_item'",
      );
      return utf8.encode(
        jsonEncode({
          'items': items,
          'rules': (await txn.query('vault_rules')).single,
          'claims': await txn.query('vault_claim'),
          'draws': await txn.query('vault_draw'),
          'sequence': seq.isEmpty ? 0 : seq.single['seq'],
        }),
      );
    });
    if (data.length > maxBackupBytes - 256) throw StateError('备份文件过大');
    return sealBackup(data, password);
  }

  Future<void> restore(Uint8List archive, String password) async {
    final json = jsonDecode(utf8.decode(await openBackup(archive, password)));
    if (json is! Map<String, dynamic> ||
        json['items'] is! List ||
        json['rules'] is! Map<String, dynamic> ||
        json['claims'] is! List ||
        json['draws'] is! List ||
        json['sequence'] is! int ||
        (json['sequence'] as int) < 0) {
      throw const FormatException('图库备份结构无效');
    }
    await db.transaction((txn) async {
      if ((await txn.query(
            'vault_item',
            columns: ['id'],
            limit: 1,
          )).isNotEmpty ||
          (await txn.query(
            'vault_claim',
            columns: ['request'],
            limit: 1,
          )).isNotEmpty) {
        throw StateError('请在空图库恢复，现有图片和奖励记录已保留');
      }
      final key = await _key(txn);
      for (final item in json['items'] as List) {
        if (item is! Map<String, dynamic> ||
            item['id'] is! int ||
            (item['id'] as int) < 1 ||
            item['imported'] is! int ||
            item['tag'] is! String ||
            (item['tag'] as String).length > 128 ||
            item['data'] is! String) {
          throw const FormatException('图库备份的图片记录无效');
        }
        final bytes = base64Decode(item['data'] as String);
        final ext = imageFormat(bytes);
        final tiny = await thumbnail(bytes);
        final fp = await privateDigest(await digestOf(bytes), key);
        final id = item['id'] as int;
        await _insert(
          txn,
          key,
          bytes,
          tiny,
          ext,
          fp,
          item['imported'] as int,
          item['tag'] as String,
          id: id,
        );
        await _read(txn, id, key);
      }
      final rules = json['rules'] as Map<String, dynamic>;
      final maxCount = rules['max_count'];
      final hours = rules['view_hours'];
      const flag = {0, 1};
      if (maxCount is! int ||
          hours is! int ||
          !flag.contains(rules['allow_repeat']) ||
          !flag.contains(rules['repeat_view']) ||
          maxCount < 0 ||
          maxCount > _hardGrantLimit ||
          hours < 0 ||
          hours > 8760) {
        throw const FormatException('规则无效');
      }
      await txn.update('vault_rules', {
        'max_count': maxCount,
        'allow_repeat': rules['allow_repeat'] == 1 ? 1 : 0,
        'repeat_view': rules['repeat_view'] == 1 ? 1 : 0,
        'view_hours': hours,
      }, where: 'id=1');
      final remaining = <String, int>{};
      for (final claim in json['claims'] as List) {
        if (claim is! Map<String, dynamic> ||
            claim['request'] is! String ||
            claim['reason'] is! String ||
            claim['count'] is! int ||
            claim['created'] is! int ||
            !flag.contains(claim['repeat_requested']) ||
            !flag.contains(claim['repeat_view'])) {
          throw const FormatException('图库备份的奖励记录无效');
        }
        final request = claim['request'] as String;
        final reason = claim['reason'] as String;
        final count = claim['count'] as int;
        final expires = claim['expires'];
        if (remaining.containsKey(request) ||
            request.trim().isEmpty ||
            request.length > 160 ||
            reason.trim().isEmpty ||
            reason.length > 1000 ||
            count < 1 ||
            count > _hardGrantLimit ||
            (expires != null &&
                (expires is! int || expires <= (claim['created'] as int)))) {
          throw const FormatException('图库备份的奖励记录无效');
        }
        remaining[request] = count;
        await txn.insert('vault_claim', {
          for (final name in [
            'request',
            'count',
            'reason',
            'repeat_requested',
            'created',
            'expires',
            'repeat_view',
          ])
            name: claim[name],
        });
      }
      var sequence = json['sequence'] as int;
      for (final draw in json['draws'] as List) {
        if (draw is! Map<String, dynamic> ||
            draw['request'] is! String ||
            draw['item'] is! int ||
            (draw['item'] as int) < 1 ||
            !flag.contains(draw['viewed'])) {
          throw const FormatException('图库备份的抽取记录无效');
        }
        final request = draw['request'] as String;
        final count = remaining[request] ?? 0;
        if (count < 1) throw const FormatException('图库备份的奖励引用无效');
        remaining[request] = count - 1;
        final item = draw['item'] as int;
        // Deleted images still reserve their historical reward IDs.
        sequence = max(sequence, item);
        await txn.insert('vault_draw', {
          'request': request,
          'item': item,
          'viewed': draw['viewed'],
        });
      }
      if (remaining.values.any((count) => count != 0)) {
        throw const FormatException('图库备份的奖励记录不完整');
      }
      final current = await txn.rawQuery(
        "SELECT seq FROM sqlite_sequence WHERE name='vault_item'",
      );
      if (current.isEmpty) {
        await txn.insert('sqlite_sequence', {
          'name': 'vault_item',
          'seq': sequence,
        });
      } else if ((current.single['seq'] as int) < sequence) {
        await txn.update(
          'sqlite_sequence',
          {'seq': sequence},
          where: 'name=?',
          whereArgs: ['vault_item'],
        );
      }
    });
  }
}
