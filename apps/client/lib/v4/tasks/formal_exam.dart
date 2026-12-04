import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../chat/shared.dart';
import 'listening_exercise.dart';
import 'store.dart';

String formalExamStatus(FormalExamOverview overview) {
  final lines = <String>[];
  final active = overview.active;
  if (active != null) {
    lines.add('正式模拟进行中，已作答 ${active.answered} / ${active.total}。答案保存在本机。');
  } else if (overview.missing.isNotEmpty) {
    lines.add('正式模拟尚未开始。还需要${overview.missing.join('、')}。');
  } else if (overview.finished == null) {
    lines.add('正式模拟尚未开始。');
  }
  final finished = overview.finished;
  if (finished != null) {
    lines.add(
      '上次正式模拟已完成，答对 ${finished.correct} / ${finished.total}。再次打开不会重复计分。',
    );
  }
  return lines.join('\n');
}

class FormalExamPage extends StatefulWidget {
  const FormalExamPage({super.key, required this.study, required this.examId});

  final StudyStore study;
  final int examId;

  @override
  State<FormalExamPage> createState() => _FormalExamPageState();
}

class _FormalExamPageState extends State<FormalExamPage> {
  final _answer = TextEditingController();
  FormalExamPaper? _paper;
  String? _message;
  String _draft = '';
  int _index = 0;
  int _epoch = 0;
  bool _busy = false;
  bool _scoring = false;
  bool _leaving = false;
  bool _loading = true;
  Future<void> _pendingWrites = Future<void>.value();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_persist());
    _answer.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final paper = await widget.study.formalExamPaper(widget.examId);
      if (!mounted) return;
      final index = paper.resumeIndex;
      _apply(paper, index);
      setState(() => _loading = false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = '无法读取正式模拟。';
      });
    }
  }

  void _apply(FormalExamPaper paper, int index) {
    final response = paper.questions[index].response;
    _paper = paper;
    _index = index;
    _draft = response;
    _answer.value = TextEditingValue(
      text: response,
      selection: TextSelection.collapsed(offset: response.length),
    );
  }

  Future<void> _persist() {
    final paper = _paper;
    if (paper == null || paper.finished) return Future<void>.value();
    final position = _index;
    final text = _draft;
    final examId = paper.id;
    final write = _pendingWrites.then<void>((_) {}, onError: (_, _) {}).then((
      _,
    ) async {
      await widget.study.saveFormalResponse(examId, position, text);
      final current = _paper;
      if (current == null || position >= current.questions.length) return;
      final saved = text.trim();
      if (current.questions[position].response == saved) return;
      final questions = [...current.questions];
      questions[position] = questions[position].copyWith(response: saved);
      _paper = FormalExamPaper(
        id: current.id,
        state: current.state,
        correct: current.correct,
        total: current.total,
        questions: questions,
      );
    });
    _pendingWrites = write.then<void>((_) {}, onError: (_, _) {});
    return write;
  }

  Future<void> _go(int index) async {
    final paper = _paper;
    if (paper == null ||
        _busy ||
        index < 0 ||
        index >= paper.questions.length ||
        index == _index) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _persist();
      if (!mounted || _paper == null) return;
      _apply(_paper!, index);
      setState(() => _busy = false);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = '无法保存答案，请重试。';
      });
    }
  }

  Future<void> _finish() async {
    final paper = _paper;
    if (paper == null || paper.finished || _busy) return;
    final confirmed = await confirmChatAction(
      context,
      '交卷并评分',
      '将按本机题库的参考答案评分，未作答记为错误。评分只记录一次。',
      action: '交卷',
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _scoring = true;
      _message = null;
      _epoch++;
    });
    try {
      await _persist();
      await widget.study.finishFormalExam(widget.examId);
      final scored = await widget.study.formalExamPaper(widget.examId);
      if (!mounted) return;
      _apply(scored, _index);
      setState(() {
        _busy = false;
        _scoring = false;
      });
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _scoring = false;
        _message = error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _scoring = false;
        _message = '无法完成本次评分，请重试。';
      });
    }
  }

  Future<void> _leave() async {
    if (_busy || _leaving) return;
    _leaving = true;
    try {
      await _persist();
      if (mounted) Navigator.of(context).pop();
    } finally {
      _leaving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = _paper;
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _busy) return;
        unawaited(_leave());
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            paper != null && paper.finished ? 'N1 正式模拟成绩' : 'N1 正式模拟',
          ),
          leading: IconButton(
            icon: const BackButtonIcon(),
            tooltip: '返回',
            onPressed: _busy ? null : () => unawaited(_leave()),
          ),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : paper == null
                  ? Center(child: Text(_message ?? '无法读取正式模拟。'))
                  : _body(paper),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(FormalExamPaper paper) {
    final question = paper.questions[_index];
    final sectionTitle = StudyStore.formalSectionTitles[question.section]!;
    final inSection = paper.questions
        .where((item) => item.section == question.section)
        .toList();
    final sectionNumber =
        inSection.indexWhere((item) => item.position == question.position) + 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final section in StudyStore.formalSectionOrder)
                _sectionButton(paper, section),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                '$sectionTitle · 本节第 $sectionNumber / ${inSection.length} 题',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text('第 ${_index + 1} 题，共 ${paper.questions.length} 题'),
              if (paper.finished)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('答对 ${paper.correct} / ${paper.total}'),
                ),
              const SizedBox(height: 12),
              Text(question.prompt),
              if (question.listening) ...[
                const SizedBox(height: 12),
                ListeningControls(
                  key: ValueKey(question.itemId),
                  study: widget.study,
                  questionId: question.itemId,
                  playbackEpoch: _epoch,
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _answer,
                readOnly: paper.finished || _busy,
                decoration: const InputDecoration(labelText: '答案'),
                maxLength: 4000,
                minLines: 1,
                maxLines: 4,
                onChanged: paper.finished
                    ? null
                    : (value) {
                        _draft = value;
                        unawaited(_persist());
                      },
              ),
              if (paper.finished)
                Text(
                  question.showsCorrection
                      ? '参考答案：${question.answer}\n${question.note}'
                      : '回答正确。',
                ),
              if (_message != null) Text(_message!),
              if (_scoring) const Text('正在评分…'),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              if (_index > 0)
                OutlinedButton(
                  onPressed: _busy ? null : () => unawaited(_go(_index - 1)),
                  child: const Text('上一题'),
                ),
              if (_index < paper.questions.length - 1)
                OutlinedButton(
                  onPressed: _busy ? null : () => unawaited(_go(_index + 1)),
                  child: const Text('下一题'),
                ),
              if (!paper.finished)
                FilledButton(
                  onPressed: _busy ? null : () => unawaited(_finish()),
                  child: const Text('交卷并评分'),
                )
              else
                FilledButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: const Text('关闭'),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionButton(FormalExamPaper paper, String section) {
    final selected = paper.questions[_index].section == section;
    final label = StudyStore.formalSectionTitles[section]!;
    final action = _busy
        ? null
        : () => unawaited(
            _go(
              paper.questions.indexWhere(
                (question) => question.section == section,
              ),
            ),
          );
    final child = Text(label);
    return selected
        ? FilledButton(onPressed: action, child: child)
        : OutlinedButton(onPressed: action, child: child);
  }
}
