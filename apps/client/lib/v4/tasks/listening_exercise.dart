import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'listening_clip.dart';
import 'listening_player.dart';
import 'store.dart';

class ListeningExercise extends StatefulWidget {
  const ListeningExercise({
    super.key,
    required this.study,
    required this.question,
  });

  final StudyStore study;
  final LocalRow question;

  @override
  State<ListeningExercise> createState() => _ListeningExerciseState();
}

class _ListeningExerciseState extends State<ListeningExercise>
    with WidgetsBindingObserver {
  final _player = ListeningPlayer();
  ListeningClip? _clip;
  Timer? _end;
  String? _message;
  String _answer = '';
  bool _reading = true;
  bool _playing = false;
  int _playRequest = 0;

  int get _id => widget.question['id'] as int;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadAudio());
  }

  Future<void> _loadAudio() async {
    try {
      final clip = await widget.study.listeningAudio(_id);
      if (mounted) setState(() => _clip = clip);
    } catch (_) {
      if (mounted) setState(() => _message = '本地听力音频无法读取，请重新导入。');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _importAudio() async {
    _stop();
    setState(() {
      _reading = true;
      _message = null;
    });
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['wav'],
      );
      if (file == null || !mounted) return;
      final size = await file.length();
      if (size == null) throw const FormatException('无法读取所选音频。');
      if (size > ListeningClip.maxBytes) {
        throw const FormatException('单个听力音频不能超过 8 MiB。');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (!mounted) return;
        if (bytes.length + chunk.length > ListeningClip.maxBytes) {
          throw const FormatException('单个听力音频不能超过 8 MiB。');
        }
        bytes.add(chunk);
      }
      if (!mounted) return;
      final clip = await widget.study.attachListeningAudio(
        _id,
        bytes.takeBytes(),
      );
      if (mounted) setState(() => _clip = clip);
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) setState(() => _message = '无法导入所选音频，请重试。');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _play() async {
    final clip = _clip;
    if (clip == null || _reading || _playing) return;
    final request = ++_playRequest;
    setState(() {
      _playing = true;
      _message = null;
    });
    try {
      await _player.play(clip);
      if (!mounted || request != _playRequest) return;
      _end = Timer(clip.duration, _stop);
    } catch (_) {
      if (!mounted || request != _playRequest) return;
      _stop();
      setState(() => _message = '无法播放本地音频，请检查设备或重新导入。');
    }
  }

  void _stop({bool refresh = true}) {
    _playRequest++;
    _end?.cancel();
    if (!_playing) return;
    unawaited(_player.stop().catchError((Object _) {}));
    if (mounted && refresh) {
      setState(() => _playing = false);
    } else {
      _playing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop(refresh: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<String>(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) _stop(refresh: false);
    },
    child: AlertDialog(
      scrollable: true,
      title: const Text('N1 听力练习'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.question['prompt'] as String),
          const SizedBox(height: 12),
          Text(
            _reading
                ? '正在读取本地音频…'
                : _clip == null
                ? '尚未添加本地音频。可导入 8 MiB 以内的 16 位 PCM WAV。'
                : '本地音频已就绪。',
          ),
          if (_message != null) Text(_message!),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: _reading ? null : _importAudio,
                child: const Text('导入 WAV'),
              ),
              OutlinedButton(
                onPressed: _reading || _clip == null
                    ? null
                    : _playing
                    ? () => _stop()
                    : _play,
                child: Text(_playing ? '停止' : '播放'),
              ),
            ],
          ),
          TextField(
            decoration: const InputDecoration(labelText: '答案'),
            maxLength: 4000,
            maxLines: 3,
            onChanged: (value) => setState(() => _answer = value.trim()),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _answer.isEmpty || _reading
              ? null
              : () => Navigator.pop(context, _answer),
          child: const Text('提交答案'),
        ),
      ],
    ),
  );
}
