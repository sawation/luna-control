import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cryptography/cryptography.dart';

const maxImageBytes = 12 * 1024 * 1024;
const maxBackupBytes = 64 * 1024 * 1024;
const _backupHeader = 'LUNA-VAULT-1\n';
final _cipher = AesGcm.with256bits();
final _rng = Random.secure();

Uint8List randomBytes(int count) =>
    Uint8List.fromList(List.generate(count, (_) => _rng.nextInt(256)));

Future<Uint8List> seal(List<int> bytes, SecretKey key, String purpose) async {
  final box = await _cipher.encrypt(
    bytes,
    secretKey: key,
    aad: utf8.encode(purpose),
  );
  return box.concatenation();
}

Future<Uint8List> unseal(List<int> bytes, SecretKey key, String purpose) async {
  if (bytes.length < 28) throw const FormatException('密文不完整');
  final box = SecretBox.fromConcatenation(
    bytes,
    nonceLength: 12,
    macLength: 16,
  );
  return Uint8List.fromList(
    await _cipher.decrypt(box, secretKey: key, aad: utf8.encode(purpose)),
  );
}

Future<String> digestOf(List<int> bytes) async {
  final digest = await Sha256().hash(bytes);
  return digest.bytes.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
}

Future<String> privateDigest(String digest, SecretKey key) async =>
    base64Encode(
      (await Hmac.sha256().calculateMac(
        utf8.encode('duplicate/$digest'),
        secretKey: key,
      )).bytes,
    );

Future<SecretKey> _recoveryKey(String password, List<int> salt) => Pbkdf2(
  macAlgorithm: Hmac.sha256(),
  iterations: 600000,
  bits: 256,
).deriveKeyFromPassword(password: password, nonce: salt);

Future<Uint8List> sealBackup(
  List<int> data,
  String password, {
  String header = _backupHeader,
}) async {
  if (password.runes.length < 12) throw const FormatException('备份口令至少 12 个字符');
  final salt = randomBytes(16);
  final key = await _recoveryKey(password, salt);
  final sealed = await seal(data, key, header);
  return Uint8List.fromList([...ascii.encode(header), ...salt, ...sealed]);
}

Future<Uint8List> openBackup(
  Uint8List bytes,
  String password, {
  String header = _backupHeader,
}) async {
  final start = header.length;
  if (bytes.length < start + 44 ||
      bytes.length > maxBackupBytes ||
      !bytes
          .take(start)
          .toList()
          .asMap()
          .entries
          .every((e) => e.value == header.codeUnitAt(e.key))) {
    throw const FormatException('备份类型或版本无效');
  }
  final key = await _recoveryKey(password, bytes.sublist(start, start + 16));
  try {
    return await unseal(Uint8List.sublistView(bytes, start + 16), key, header);
  } on SecretBoxAuthenticationError {
    throw const FormatException('备份口令错误或文件内容已损坏。');
  }
}

String imageFormat(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > maxImageBytes) {
    throw const FormatException('每张图片上限 12 MiB');
  }
  bool starts(List<int> sig, [int offset = 0]) =>
      bytes.length >= offset + sig.length &&
      sig.asMap().entries.every((e) => bytes[offset + e.key] == e.value);
  if (starts([0xff, 0xd8, 0xff])) return 'jpg';
  if (starts([137, 80, 78, 71, 13, 10, 26, 10])) return 'png';
  if (starts(ascii.encode('RIFF')) && starts(ascii.encode('WEBP'), 8)) {
    return 'webp';
  }
  throw const FormatException('请选择 PNG、JPEG 或 WebP 图片');
}

/// Store only nine RGB samples. No original-sized preview or metadata enters the gallery.
Future<Uint8List> thumbnail(Uint8List bytes) async {
  imageFormat(bytes);
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width * descriptor.height > 24 * 1000 * 1000) {
        throw const FormatException('图片超过 2400 万像素');
      }
      final codec = await descriptor.instantiateCodec(
        targetWidth: 3,
        targetHeight: 3,
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final data = await frame.image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          if (data == null) throw const FormatException('图片无法解码');
          return Uint8List.fromList(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          );
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
