import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'listening_clip.dart';

class ListeningPlayer {
  web.HTMLAudioElement? _audio;
  String? _source;

  Future<void> play(ListeningClip clip) {
    _clear();
    final blob = web.Blob(
      [clip.bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'audio/wav'),
    );
    final source = web.URL.createObjectURL(blob);
    final audio = web.document.createElement('audio') as web.HTMLAudioElement;
    _source = source;
    _audio = audio;
    audio.preload = 'none';
    audio.src = source;
    return audio.play().toDart.then<void>((_) {});
  }

  Future<void> stop() async => _clear();

  void _clear() {
    _audio?.pause();
    _audio?.removeAttribute('src');
    _audio?.load();
    final source = _source;
    if (source != null) web.URL.revokeObjectURL(source);
    _audio = null;
    _source = null;
  }
}
