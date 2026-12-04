import 'dart:typed_data';

/// Supported across the built-in Android, Windows and browser audio players.
class ListeningClip {
  const ListeningClip._(this.bytes, this.duration);

  static const maxBytes = 8 * 1024 * 1024;
  final Uint8List bytes;
  final Duration duration;

  static ListeningClip read(Uint8List bytes) {
    const invalid = FormatException('请选择完整的 16 位 PCM WAV 音频。');
    if (bytes.length > maxBytes) {
      throw const FormatException('单个听力音频不能超过 8 MiB。');
    }
    if (bytes.length < 44) throw invalid;
    final data = ByteData.sublistView(bytes);
    int word(int offset) => data.getUint16(offset, Endian.little);
    int integer(int offset) => data.getUint32(offset, Endian.little);
    bool tag(int offset, String value) => value.codeUnits.indexed.every(
      (pair) => bytes[offset + pair.$1] == pair.$2,
    );
    if (!tag(0, 'RIFF') || !tag(8, 'WAVE') || integer(4) + 8 != bytes.length) {
      throw invalid;
    }

    int? bytesPerSecond;
    int? block;
    int? samples;
    var offset = 12;
    var chunks = 0;
    while (offset < bytes.length) {
      if (bytes.length - offset < 8 || ++chunks > 256) throw invalid;
      final length = integer(offset + 4);
      final start = offset + 8;
      final next = start + length + (length.isOdd ? 1 : 0);
      if (next > bytes.length) throw invalid;
      if (tag(offset, 'fmt ')) {
        if (block != null ||
            length < 16 ||
            word(start) != 1 ||
            word(start + 14) != 16) {
          throw invalid;
        }
        final channels = word(start + 2);
        final sampleRate = integer(start + 4);
        block = word(start + 12);
        bytesPerSecond = integer(start + 8);
        if (channels < 1 ||
            channels > 2 ||
            sampleRate < 8000 ||
            sampleRate > 48000 ||
            block != channels * 2 ||
            bytesPerSecond != sampleRate * block) {
          throw invalid;
        }
      } else if (tag(offset, 'data')) {
        if (block == null ||
            samples != null ||
            length == 0 ||
            length % block != 0) {
          throw invalid;
        }
        samples = length;
      }
      offset = next;
    }
    if (bytesPerSecond == null || samples == null) throw invalid;
    return ListeningClip._(
      bytes,
      Duration(
        milliseconds: (samples * 1000 + bytesPerSecond - 1) ~/ bytesPerSecond,
      ),
    );
  }
}
