import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../ui.dart';
import 'local_database.dart';

class ArchivePage extends StatefulWidget {
  const ArchivePage({super.key, required this.db});
  final Database db;

  @override
  State<ArchivePage> createState() => _ArchivePageState();
}

class _ArchivePageState extends State<ArchivePage> {
  late final archive = LegacyArchive(widget.db);
  late Future<List<Map<String, Object?>>> records = archive.list();
  bool busy = false;

  Future<void> perform(Future<String?> Function() action) async {
    setState(() => busy = true);
    try {
      final message = await action();
      if (mounted && message != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } on FormatException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法完成文件操作，请检查权限后重试。')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<String?> importArchive() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (file == null) return null;
    if ((await file.length() ?? 0) > 16 * 1024 * 1024) {
      throw const FormatException('第一阶段导出文件超过 16 MB。');
    }
    final imported = await archive.importJson(
      utf8.decode(await file.readAsBytes()),
    );
    if (mounted && imported) setState(() => records = archive.list());
    return imported ? '第一阶段记录已保存。' : '这份记录已导入。';
  }

  Future<String?> viewRecord(String id) async {
    final json = await archive.read(id);
    if (!mounted) return null;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('第一阶段存档'),
        content: SingleChildScrollView(
          child: SelectableText(
            const JsonEncoder.withIndent('  ').convert(jsonDecode(json)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    return null;
  }

  Future<String?> exportRecord(String id) async {
    final raw = await archive.read(id);
    final name = await FilePicker.saveFile(
      fileName: 'luna-v1-archive.json',
      bytes: Uint8List.fromList(utf8.encode(raw)),
    );
    return name == null ? null : '存档已导出。';
  }

  @override
  Widget build(BuildContext context) => PageBody(
    children: [
      const Heading('本地数据'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            section(context, '第一阶段历史'),
            const Text('可以从旧版设置导出 JSON，再导入本机存档。存档保留文本记录，图片文件请在旧版单独备份。'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy ? null : () => perform(importArchive),
              child: const Text('导入旧版 JSON'),
            ),
            FutureBuilder(
              future: records,
              builder: (context, snapshot) {
                if (snapshot.hasError) return const Text('无法读取存档。');
                final entries = snapshot.data;
                if (entries == null) return const LinearProgressIndicator();
                return Column(
                  children: [
                    for (final item in entries)
                      ListTile(
                        title: Text(stamp(item['imported_at'])),
                        subtitle: const Text('第一阶段存档'),
                        onTap: busy
                            ? null
                            : () => perform(
                                () => viewRecord(item['digest'] as String),
                              ),
                        trailing: IconButton(
                          tooltip: '导出存档',
                          icon: const Icon(Icons.download_outlined),
                          onPressed: busy
                              ? null
                              : () => perform(
                                  () => exportRecord(item['digest'] as String),
                                ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    ],
  );
}
