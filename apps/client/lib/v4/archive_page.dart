import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../ui.dart';
import 'chat/shared.dart';
import 'legacy_importer.dart';
import 'local_backup.dart';
import 'local_database.dart';
import 'local_exchange.dart';

class ArchivePage extends StatefulWidget {
  const ArchivePage({super.key, required this.db});
  final Database db;

  @override
  State<ArchivePage> createState() => _ArchivePageState();
}

class _ArchivePageState extends State<ArchivePage> {
  late final archive = LegacyArchive(widget.db);
  late final backup = LocalBackup(widget.db);
  late final exchange = LocalExchange(widget.db);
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
    } on StateError catch (error) {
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

  Future<String?> migrateRecord(String id) async {
    if (!await confirmChatAction(
      context,
      '将旧版资料复制到当前工作区',
      '复制对话文字、任务、人格、审核和积分流水。旧版媒体需单独备份。',
      action: '复制记录',
    )) {
      return null;
    }
    final migrated = await LegacyImporter(widget.db).import(id);
    return '新增 ${migrated.messages} 条消息、${migrated.tasks} 项任务、'
        '${migrated.personas} 个人格、${migrated.reviews} 条审核和'
        '${migrated.pointEntries} 条积分流水。';
  }

  Future<String?> exportRecord(String id) async {
    final raw = await archive.read(id);
    final name = await FilePicker.saveFile(
      fileName: 'luna-v1-archive.json',
      bytes: Uint8List.fromList(utf8.encode(raw)),
    );
    return name == null ? null : '存档已导出。';
  }

  Future<String?> importLegacyPhoto(String archiveId) async {
    final importer = LegacyImporter(widget.db);
    final photos = await importer.chatImages(archiveId);
    if (photos.isEmpty) return '存档中没有待导入的聊天图片。';
    if (!mounted) return null;
    final imageId = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择旧版聊天图片'),
        content: SizedBox(
          width: 480,
          height: 320,
          child: ListView.builder(
            itemCount: photos.length,
            itemBuilder: (context, index) {
              final photo = photos[index];
              return ListTile(
                title: Text(photo.caption.isEmpty ? '图片消息' : photo.caption, maxLines: 2),
                subtitle: Text('${stamp(photo.date.toIso8601String())}\n${photo.id}'),
                onTap: () => Navigator.pop(context, photo.id),
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        ],
      ),
    );
    if (imageId == null || !mounted) return null;
    final file = await FilePicker.pickFile(type: FileType.image);
    if (file == null) return null;
    final length = await file.length();
    if (length == null || length > 8 * 1024 * 1024) {
      throw const FormatException('请选择 8 MiB 以内的原图。');
    }
    await importer.importChatImage(archiveId, imageId, await file.readAsBytes());
    return '图片已保存到「第一阶段图片」对话。';
  }

  Future<String?> exportBackup() async {
    final password = await askText(
      context,
      '备份口令（至少 12 个字符）',
      limit: 256,
      obscured: true,
    );
    if (password == null) return null;
    final path = await FilePicker.saveFile(
      fileName: 'luna-v4.lunadata',
      bytes: await backup.export(password),
    );
    return path == null ? null : '普通数据的加密备份已保存。';
  }

  Future<String?> restoreBackup() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['lunadata'],
    );
    if (file == null || !mounted) return null;
    final size = await file.length();
    if (size == null || size > LocalBackup.limit) {
      throw const FormatException('普通备份超过 16 MiB 或无法读取。');
    }
    if (!mounted) return null;
    final password = await askText(
      context,
      '恢复所需的备份口令',
      limit: 256,
      obscured: true,
    );
    if (password == null) return null;
    await backup.restore(await file.readAsBytes(), password);
    if (mounted) setState(() => records = archive.list());
    return '普通数据已恢复。';
  }

  Future<String?> exportExchange() async {
    final password = await askText(
      context, '交换包口令（至少 12 个字符）', limit: 256, obscured: true,
    );
    if (password == null) return null;
    final path = await FilePicker.saveFile(
      fileName: 'luna-learning.lunasync',
      bytes: await exchange.export(password),
    );
    return path == null ? null : '学习交换包已保存。';
  }

  Future<String?> mergeExchange() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom, allowedExtensions: ['lunasync'],
    );
    if (file == null || !mounted) return null;
    final size = await file.length();
    if (size == null || size > LocalExchange.limit) {
      throw const FormatException('学习交换包超过 4 MiB 或无法读取。');
    }
    if (!mounted) return null;
    final password = await askText(
      context, '交换包口令', limit: 256, obscured: true,
    );
    if (password == null) return null;
    final result = await exchange.merge(await file.readAsBytes(), password);
    return '新增记忆 ${result.memories} 条、题目 ${result.questions} 道，'
        '跳过重复 ${result.duplicates} 项，保留本机冲突题目 ${result.conflicts} 道。';
  }

  @override
  Widget build(BuildContext context) => PageBody(
    children: [
      const Heading('本地数据'),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            section(context, '加密备份'),
            const Text('包含聊天、任务、额度和设备记录。私人图库在收藏页单独备份。请在空白工作区恢复。'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy ? null : () => perform(exportBackup),
                  child: const Text('保存加密备份'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : () => perform(restoreBackup),
                  child: const Text('恢复普通数据'),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            section(context, '学习资料交换'),
            const Text('将加密的文字记忆和题目复制到另一台设备。合并时保留本机题目和复习进度。'),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: busy ? null : () => perform(exportExchange),
                  child: const Text('导出学习交换包'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : () => perform(mergeExchange),
                  child: const Text('合并学习交换包'),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            section(context, '第一阶段历史'),
            const Text('导入旧版 JSON 后可复制文本记录。聊天图片可在存档菜单手动关联单独备份的原图。'),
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
                        trailing: PopupMenuButton<String>(
                          tooltip: '存档操作',
                          enabled: !busy,
                          onSelected: (action) => perform(() {
                            final id = item['digest'] as String;
                            return switch (action) {
                              'migrate' => migrateRecord(id),
                              'photo' => importLegacyPhoto(id),
                              _ => exportRecord(id),
                            };
                          }),
                          itemBuilder: (context) => const [
                            PopupMenuItem(
                              value: 'migrate',
                              child: Text('复制到当前工作区'),
                            ),
                            PopupMenuItem(value: 'photo', child: Text('关联旧版聊天图片')),
                            PopupMenuItem(value: 'export', child: Text('导出存档')),
                          ],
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
