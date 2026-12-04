import 'package:flutter/services.dart';

import 'listening_clip.dart';

class ListeningPlayer {
  static const _channel = MethodChannel('luna/listening_audio');

  Future<void> play(ListeningClip clip) =>
      _channel.invokeMethod<void>('play', clip.bytes);

  Future<void> stop() => _channel.invokeMethod<void>('stop');
}
