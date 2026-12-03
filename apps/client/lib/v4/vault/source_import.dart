import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'vault_crypto.dart';
import 'vault_store.dart';

typedef VaultSource = ({String? handle, Future<Uint8List> Function() read});

class VaultImportBatch {
  int imported = 0;
  int duplicates = 0;
  int failed = 0;
  final _verified = <String, String>{};

  Map<String, String> get verified => Map.unmodifiable(_verified);

  Future<void> add(VaultSource source, VaultStore vault) async {
    try {
      final receipt = await vault.importImage(await source.read());
      if (receipt.duplicate) {
        duplicates++;
      } else {
        imported++;
        final handle = source.handle;
        if (handle != null) _verified[handle] = receipt.digest;
      }
    } catch (_) {
      failed++;
    }
  }
}

class VaultSources {
  static const _channel = MethodChannel('luna/vault_sources');

  final bool androidSystem;
  final bool windowsSystem;

  const VaultSources({
    required this.androidSystem,
    required this.windowsSystem,
  });

  static Future<VaultSources> forPlatform() async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      return VaultSources(
        androidSystem: await _channel.invokeMethod<bool>('available') ?? false,
        windowsSystem: false,
      );
    }
    return VaultSources(
      androidSystem: false,
      windowsSystem: !kIsWeb && defaultTargetPlatform == TargetPlatform.windows,
    );
  }

  Future<List<VaultSource>> pick() async {
    if (androidSystem) {
      final tokens = await _channel.invokeListMethod<String>('pick') ?? [];
      return [
        for (final token in tokens)
          (
            handle: token,
            read: () async {
              final data = await _channel.invokeMethod<Uint8List>(
                'read',
                token,
              );
              if (data == null) throw const FormatException('无法读取图片。');
              return data;
            },
          ),
      ];
    }
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['png', 'jpg', 'jpeg', 'webp'],
    );
    return [
      for (final file in files)
        (
          handle: windowsSystem ? file.path : null,
          read: () async {
            final length = await file.length();
            if (length == null || length > maxImageBytes) {
              throw const FormatException('图片过大或无法读取。');
            }
            return file.readAsBytes();
          },
        ),
    ];
  }

  Future<String> remove(Map<String, String> sources) async {
    if (androidSystem) {
      try {
        final confirmed = await _channel.invokeMethod<bool>('delete', sources);
        return confirmed == true ? '系统已确认移至回收站。' : '已取消移除，原图保留。';
      } on PlatformException catch (error) {
        return error.message ?? '系统未能移除原图，图库中的副本已保留。';
      }
    }
    int removed = 0;
    int failed = 0;
    for (final source in sources.entries) {
      try {
        final result = await _channel.invokeMethod<bool>('deleteOne', {
          'path': source.key,
          'digest': source.value,
        });
        if (result == true) {
          removed++;
        } else {
          break;
        }
      } on PlatformException {
        failed++;
      }
    }
    return '已删除 $removed 张原图。其余 ${sources.length - removed} 张未删除（操作失败 $failed 张）。';
  }

  Future<void> release() async {
    if (androidSystem) await _channel.invokeMethod<void>('clear');
  }
}
