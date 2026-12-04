import 'dart:convert';
import 'dart:typed_data';

/// Bounded text interoperability for Character Card V2 and V3. Extensions,
/// system prompts and remote assets are not interpreted as application actions.
class CharacterCard {
  const CharacterCard(this.profile);
  final Map<String, String> profile;
  static const jsonLimit = 64 * 1024;
  static const pngLimit = 8 * 1024 * 1024;
  static const _signature = [137, 80, 78, 71, 13, 10, 26, 10];
  static const _fields = {
    'name': 'name',
    'description': 'description',
    'personality': 'style',
    'scenario': 'world',
    'mes_example': 'examples',
  };

  static CharacterCard read(Uint8List bytes) {
    if (!_png(bytes)) return _readJson(bytes);
    Uint8List? v2;
    Uint8List? v3;
    for (final chunk in _chunks(bytes)) {
      if (chunk.type != 'tEXt' && chunk.type != 'iTXt') continue;
      if (chunk.data.length > (jsonLimit * 4 ~/ 3) + 128) continue;
      final separator = chunk.data.indexOf(0);
      if (separator < 1 || separator > 79) continue;
      final name = ascii.decode(
        chunk.data.sublist(0, separator),
        allowInvalid: true,
      );
      if (name != 'chara' && name != 'ccv3') continue;
      if (_crc(chunk.type, chunk.data) != chunk.crc) {
        throw const FormatException('角色卡 PNG 数据校验失败。');
      }
      var start = separator + 1;
      if (chunk.type == 'iTXt') {
        if (start + 4 > chunk.data.length ||
            chunk.data[start] != 0 ||
            chunk.data[start + 1] != 0) {
          throw const FormatException('请选择未压缩角色元数据或 JSON。');
        }
        final languageEnd = chunk.data.indexOf(0, start + 2);
        final translatedEnd = languageEnd < 0
            ? -1
            : chunk.data.indexOf(0, languageEnd + 1);
        if (translatedEnd < 0) throw const FormatException('PNG 文本元数据无效。');
        start = translatedEnd + 1;
      }
      final decoded = base64Decode(
        ascii.decode(Uint8List.sublistView(chunk.data, start)),
      );
      if (name == 'ccv3') {
        if (v3 != null) throw const FormatException('PNG 含有重复的 V3 角色卡。');
        v3 = decoded;
      } else {
        if (v2 != null) throw const FormatException('PNG 含有重复的 V2 角色卡。');
        v2 = decoded;
      }
    }
    final data = v3 ?? v2;
    if (data == null) throw const FormatException('这张 PNG 没有可读取的角色卡。');
    return _readJson(data);
  }

  static CharacterCard _readJson(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > jsonLimit) {
      throw const FormatException('角色卡 JSON 上限为 64 KiB。');
    }
    var depth = 0;
    var quoted = false;
    var escaped = false;
    for (final code in bytes) {
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (code == 92) {
          escaped = true;
        } else if (code == 34) {
          quoted = false;
        }
      } else if (code == 34) {
        quoted = true;
      } else if (code == 123 || code == 91) {
        if (++depth > 24) throw const FormatException('角色卡 JSON 嵌套过深。');
      } else if (code == 125 || code == 93) {
        if (--depth < 0) throw const FormatException('角色卡 JSON 结构无效。');
      }
    }
    final object = jsonDecode(utf8.decode(bytes));
    if (object is! Map<String, dynamic> ||
        !{'chara_card_v2', 'chara_card_v3'}.contains(object['spec']) ||
        object['data'] is! Map<String, dynamic>) {
      throw const FormatException('请选择 Character Card V2 或 V3。');
    }
    final data = object['data'] as Map<String, dynamic>;
    final result = <String, String>{};
    for (final field in _fields.entries) {
      final value = data[field.key];
      if (value == null) continue;
      if (value is! String) throw const FormatException('角色卡文本字段无效。');
      result[field.value] = _text(value, field.value == 'name' ? 100 : 4000);
    }
    if ((result['name'] ?? '').isEmpty) {
      throw const FormatException('角色卡缺少人物名称。');
    }
    return CharacterCard(Map.unmodifiable(result));
  }

  Uint8List json({required bool v3}) => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'spec': v3 ? 'chara_card_v3' : 'chara_card_v2',
        'spec_version': v3 ? '3.0' : '2.0',
        'data': {
          for (final field in _fields.entries)
            field.key: _text(
              profile[field.value] ?? '',
              field.value == 'name' ? 100 : 4000,
            ),
          'first_mes': '',
          'creator_notes': '',
          'system_prompt': '',
          'post_history_instructions': '',
          'alternate_greetings': <String>[],
          'tags': <String>[],
          'creator': '',
          'character_version': '',
          'extensions': <String, Object?>{},
          if (v3) ...{'nickname': '', 'group_only_greetings': <String>[]},
        },
      }),
    ),
  );

  Uint8List png(Uint8List cover, {required bool v3}) {
    final output = BytesBuilder(copy: false)..add(_signature);
    final keyword = v3 ? 'ccv3' : 'chara';
    final text = ascii.encode('$keyword\u0000${base64Encode(json(v3: v3))}');
    for (final chunk in _chunks(cover)) {
      if (chunk.type == 'IEND') output.add(_chunk('tEXt', text));
      // Retain image-rendering chunks only. Existing card and ancillary text
      // metadata must not be exported along with the user's chosen cover.
      if ({'IHDR', 'PLTE', 'tRNS', 'IDAT', 'IEND'}.contains(chunk.type)) {
        output.add(_chunk(chunk.type, chunk.data));
      }
    }
    if (output.length > pngLimit) {
      throw const FormatException('PNG 角色卡上限为 8 MiB。');
    }
    return output.takeBytes();
  }

  static bool _png(Uint8List bytes) =>
      bytes.length >= _signature.length &&
      _signature.indexed.every((pair) => bytes[pair.$1] == pair.$2);

  static Iterable<({String type, Uint8List data, int crc})> _chunks(
    Uint8List bytes,
  ) sync* {
    if (bytes.length > pngLimit || !_png(bytes)) {
      throw const FormatException('请选择 8 MiB 以内的 PNG。');
    }
    final view = ByteData.sublistView(bytes);
    var offset = 8;
    var count = 0;
    var hasData = false;
    while (offset + 12 <= bytes.length && ++count <= 4096) {
      final size = view.getUint32(offset);
      if (size > bytes.length - offset - 12) {
        throw const FormatException('PNG 区块不完整。');
      }
      final type = ascii.decode(
        Uint8List.sublistView(bytes, offset + 4, offset + 8),
      );
      final data = Uint8List.sublistView(bytes, offset + 8, offset + 8 + size);
      if (count == 1) {
        if (type != 'IHDR' || size != 13) {
          throw const FormatException('PNG 图像头部无效。');
        }
        final header = ByteData.sublistView(data);
        final width = header.getUint32(0);
        final height = header.getUint32(4);
        if (width < 1 || height < 1 || width > 24000000 ~/ height) {
          throw const FormatException('PNG 超过 2400 万像素。');
        }
      }
      final crc = view.getUint32(offset + 8 + size);
      offset += 12 + size;
      if (type == 'IDAT') hasData = true;
      if (type == 'IEND' && (size != 0 || !hasData || offset != bytes.length)) {
        throw const FormatException('PNG 图像不完整。');
      }
      yield (type: type, data: data, crc: crc);
      if (type == 'IEND') return;
    }
    throw const FormatException('PNG 图像不完整或区块过多。');
  }

  static String _text(String value, int max) =>
      String.fromCharCodes(value.trim().runes.take(max));

  static final _crcTable = List.generate(256, (value) {
    var crc = value;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >>> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0);
    }
    return crc;
  });

  static int _crc(String type, List<int> bytes) {
    var crc = 0xffffffff;
    for (final part in [type.codeUnits, bytes]) {
      for (final byte in part) {
        crc = _crcTable[(crc ^ byte) & 0xff] ^ (crc >>> 8);
      }
    }
    return (crc ^ 0xffffffff).toUnsigned(32);
  }

  static Uint8List _chunk(String type, List<int> bytes) {
    final chunk = Uint8List(bytes.length + 12);
    final view = ByteData.sublistView(chunk);
    view.setUint32(0, bytes.length);
    chunk.setRange(4, 8, type.codeUnits);
    chunk.setRange(8, 8 + bytes.length, bytes);
    view.setUint32(8 + bytes.length, _crc(type, bytes));
    return chunk;
  }
}
