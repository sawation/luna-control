import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../ui.dart' show pickImage;
import 'store.dart';

Future<Uint8List?> chooseChatImage() async {
  final f = await pickImage();
  if (f == null) return null;
  final length = await f.length();
  if (length != null && length > 8 * 1024 * 1024) {
    throw const FormatException('图片超过 8 MB');
  }
  final bytes = await f.readAsBytes();
  validateChatImage(bytes);
  return bytes;
}

Future<void> saveChatFile(String name, String text) => FilePicker.saveFile(
  fileName: name,
  bytes: Uint8List.fromList(utf8.encode(text)),
).then((_) {});

Future<String?> askText(
  BuildContext context,
  String title, {
  String value = '',
  int lines = 3,
  int limit = 32000,
  bool obscured = false,
}) => showDialog<String>(
  context: context,
  builder: (_) => _TextInput(title, value, lines, limit, obscured),
);

class _TextInput extends StatefulWidget {
  final String title, initial;
  final int lines, limit;
  final bool obscured;
  const _TextInput(
    this.title,
    this.initial,
    this.lines,
    this.limit,
    this.obscured,
  );
  @override
  State<_TextInput> createState() => _TextInputState();
}

class _TextInputState extends State<_TextInput> {
  late final text = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: text,
      autofocus: true,
      minLines: 1,
      maxLines: widget.obscured ? 1 : widget.lines,
      obscureText: widget.obscured,
      maxLength: widget.limit,
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(
          context,
          widget.obscured ? text.text : text.text.trim(),
        ),
        child: const Text('确定'),
      ),
    ],
  );
}

Future<bool> confirmChatAction(
  BuildContext context,
  String title,
  String detail, {
  String action = '确定',
}) async =>
    (await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: SelectableText(detail)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    )) ==
    true;

/// Common Markdown forms rendered locally. Network URLs, embedded HTML and
/// Markdown image URLs are always inert, including in imported responses.
class LocalMarkdown extends StatelessWidget {
  final String body;
  const LocalMarkdown(this.body, {super.key});
  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[];
    var code = false;
    final lines = body.split('\n');
    final inline = RegExp(
      r'(\*\*[^*\n]+\*\*|~~[^~\n]+~~|`[^`\n]+`|\*[^*\n]+\*)',
    );
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i];
      if (line.startsWith('```')) {
        code = !code;
        continue;
      }
      final header = RegExp(r'^(#{1,6})\s+').firstMatch(line);
      if (code) {
        spans.add(
          TextSpan(
            text: line,
            style: const TextStyle(fontFamily: 'monospace'),
          ),
        );
      } else if (header != null) {
        spans.add(
          TextSpan(
            text: line.substring(header.end),
            style: TextStyle(
              fontSize: 24 - header.group(1)!.length.toDouble(),
              fontWeight: FontWeight.bold,
            ),
          ),
        );
      } else {
        line = line.replaceFirst(RegExp(r'^[-*]\s+'), '• ');
        var at = 0;
        for (final m in inline.allMatches(line)) {
          if (m.start > at) {
            spans.add(TextSpan(text: line.substring(at, m.start)));
          }
          final token = m.group(0)!;
          final n = token.startsWith('**') || token.startsWith('~~') ? 2 : 1;
          final style = token.startsWith('**')
              ? const TextStyle(fontWeight: FontWeight.bold)
              : token.startsWith('~~')
              ? const TextStyle(decoration: TextDecoration.lineThrough)
              : token.startsWith('`')
              ? const TextStyle(fontFamily: 'monospace')
              : const TextStyle(fontStyle: FontStyle.italic);
          spans.add(
            TextSpan(text: token.substring(n, token.length - n), style: style),
          );
          at = m.end;
        }
        if (at < line.length) spans.add(TextSpan(text: line.substring(at)));
      }
      if (i + 1 < lines.length) spans.add(const TextSpan(text: '\n'));
    }
    return SelectableText.rich(TextSpan(children: spans));
  }
}
