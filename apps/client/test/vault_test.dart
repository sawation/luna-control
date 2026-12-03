import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/vault/source_import.dart';
import 'package:luna_control/v4/vault/vault_crypto.dart';
import 'package:luna_control/v4/vault/vault_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Keys implements VaultKeys {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String input) async => value = input;
}

Future<Uint8List> png(int rgb) async {
  final recording = ui.PictureRecorder();
  ui.Canvas(recording).drawPaint(ui.Paint()..color = ui.Color(rgb));
  final picture = recording.endRecording();
  final image = await picture.toImage(24, 24);
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Database db;
  late VaultStore vault;

  setUp(() async {
    db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    await VaultStore.ensureSchema(db);
    vault = VaultStore(db, keys: _Keys());
  });
  tearDown(() => db.close());

  test(
    'only new verified imports can reach source deletion confirmation',
    () async {
      final valid = await png(0xffda72d9);
      final batch = VaultImportBatch();
      await batch.add((
        handle: 'selected-original',
        read: () async => valid,
      ), vault);
      await batch.add((handle: 'duplicate', read: () async => valid), vault);
      await batch.add((
        handle: 'invalid',
        read: () async => Uint8List(0),
      ), vault);
      expect(batch.verified, {'selected-original': await digestOf(valid)});
      expect(batch.imported, 1);
      expect(batch.duplicates, 1);
      expect(batch.failed, 1);
    },
  );

  test(
    'authenticates ciphertext and collapses duplicate image imports',
    () async {
      final source = await png(0xffff5180);
      await expectLater(vault.importImage(Uint8List(8)), throwsFormatException);
      final first = await vault.importImage(source);
      final duplicate = await vault.importImage(source);
      expect(duplicate.duplicate, isTrue);
      expect(duplicate.id, first.id);
      expect(await vault.ownerExport(first.id), source);
      expect(await vault.preview(first.id), hasLength(36));
      final chunk =
          (await db.query('vault_chunk')).single['cipher'] as Uint8List;
      expect(chunk, isNot(source));
      final changed = Uint8List.fromList(chunk)..[chunk.length - 1] ^= 1;
      await db.update('vault_chunk', {'cipher': changed});
      await expectLater(vault.ownerExport(first.id), throwsA(isA<Exception>()));
    },
  );

  test(
    'draws only available items and applies the single-view policy',
    () async {
      final first = await vault.importImage(await png(0xffeb4590));
      await vault.setRules(
        maxCount: 1,
        allowRepeat: false,
        repeatView: false,
        hours: 1,
      );
      Future<List<int>> grant(String key) => db.transaction(
        (tx) => VaultStore.grant(tx, requestId: key, count: 1, reason: '学习完成'),
      );
      expect(await grant('turn-1'), [first.id]);
      expect(await grant('turn-1'), [first.id]);
      await expectLater(grant('turn-2'), throwsStateError);
      expect(await vault.openReward('turn-1', first.id), isNotEmpty);
      await expectLater(vault.openReward('turn-1', first.id), throwsStateError);
      expect(await vault.history(), hasLength(1));
    },
  );

  test(
    'portable backup restores on a new key and refuses a wrong passphrase',
    () async {
      final source = await png(0xff9333ea);
      final item = await vault.importImage(source);
      final backup = await vault.backup('recovery passphrase for tests');
      final restoredDb = await databaseFactoryFfiNoIsolate.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      addTearDown(restoredDb.close);
      await VaultStore.ensureSchema(restoredDb);
      final restored = VaultStore(restoredDb, keys: _Keys());
      await expectLater(
        restored.restore(backup, 'wrong backup passphrase'),
        throwsA(isA<Exception>()),
      );
      expect(await restored.gallery(), isEmpty);
      await restored.restore(backup, 'recovery passphrase for tests');
      expect(await restored.ownerExport(item.id), source);
    },
  );
}
