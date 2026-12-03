import 'dart:convert';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../../ui.dart';
import '../chat/shared.dart';
import '../chat/store.dart';
import 'vault_crypto.dart';
import 'vault_store.dart';

class VaultPage extends StatefulWidget {
  const VaultPage({super.key, required this.db});
  final Database db;

  @override
  State<VaultPage> createState() => _VaultPageState();
}

class _VaultPageState extends State<VaultPage> {
  late final store = VaultStore(widget.db);
  late var data = load();
  bool busy = false;
  String? status;
  static const _privacy = MethodChannel('luna/privacy');

  Future<(List<VaultRow>, List<VaultRow>)> load() async {
    await VaultStore.ensureSchema(widget.db);
    return (await store.gallery(), await store.history());
  }

  Future<void> perform(Future<String?> Function() work) async {
    setState(() {
      busy = true;
      status = null;
    });
    try {
      final result = await work();
      if (mounted) setState(() => status = result);
    } on FormatException catch (error) {
      if (mounted) setState(() => status = error.message);
    } on StateError catch (error) {
      if (mounted) setState(() => status = error.message);
    } catch (_) {
      if (mounted) setState(() => status = '图库操作失败。请检查文件、备份口令及系统安全存储。');
    } finally {
      if (mounted) {
        setState(() {
          data = load();
          busy = false;
        });
      }
    }
  }

  Future<String?> importFiles() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (files.isEmpty) return null;
    var imported = 0;
    var duplicates = 0;
    var errors = 0;
    for (final (index, file) in files.indexed) {
      if (mounted) {
        setState(() => status = '正在导入 ${index + 1} / ${files.length}');
      }
      try {
        final length = await file.length();
        if (length == null || length > maxImageBytes) {
          throw const FormatException('图片过大或无法读取');
        }
        final item = await store.importImage(await file.readAsBytes());
        if (item.duplicate) {
          duplicates++;
        } else {
          imported++;
        }
      } catch (_) {
        errors++;
      }
    }
    return '已导入 $imported 张，重复 $duplicates 张，失败 $errors 张。失败项目可重新选择。原图仍在原位置。';
  }

  Future<String?> choosePassword() async => showDialog<String>(
    context: context,
    builder: (context) => const _PassphraseDialog(),
  );

  Future<String?> backup() async {
    final password = await choosePassword();
    if (password == null) return null;
    final output = await store.backup(password);
    final path = await FilePicker.saveFile(
      fileName: 'luna-vault.lunavault',
      bytes: output,
    );
    return path == null ? null : '加密备份已保存。';
  }

  Future<String?> restore() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['lunavault'],
    );
    if (file == null || !mounted) return null;
    final length = await file.length();
    if (length == null || length > maxBackupBytes) {
      throw const FormatException('备份过大或无法读取。');
    }
    final password = await choosePassword();
    if (password == null) return null;
    await store.restore(await file.readAsBytes(), password);
    return '图库已恢复。';
  }

  Future<String?> grant() async {
    final source = await askText(context, '粘贴图片奖励 JSON', lines: 8, limit: 4000);
    if (source == null) return null;
    final request = jsonDecode(source);
    const keys = [
      'action',
      'request_id',
      'count',
      'selection',
      'allow_repeat',
      'reason',
    ];
    if (request is! Map<String, dynamic> ||
        request.keys.any((key) => !keys.contains(key)) ||
        request['action'] != 'grant_image_reward' ||
        request['selection'] != 'random' ||
        request['request_id'] is! String ||
        request['count'] is! int ||
        request['allow_repeat'] is! bool ||
        request['reason'] is! String) {
      throw const FormatException(
        '字段无效。需要 action、request_id、count、selection、allow_repeat 和 reason。',
      );
    }
    final id = request['request_id'] as String;
    final count = request['count'] as int;
    final reason = request['reason'] as String;
    if (!mounted) return null;
    final approved = await confirmChatAction(
      context,
      '发放图片奖励',
      '$count 张 · $reason',
      action: '确认发放',
    );
    if (!approved) return null;
    await widget.db.transaction((tx) async {
      await VaultStore.grant(
        tx,
        requestId: id,
        count: count,
        reason: reason,
        allowRepeat: request['allow_repeat'] as bool,
      );
      await ChatStore.addCard(
        tx,
        key: 'vault/award/$id',
        kind: 'image_reward',
        body: '图片奖励 · $count 张\n$reason',
        reference: id,
      );
    });
    return '奖励记录已保存。';
  }

  Future<void> viewReward(String request, int id) async {
    var protected = false;
    try {
      protected =
          await _privacy.invokeMethod<bool>('secureWindow', true) ?? false;
    } on PlatformException {
      protected = false;
    } on MissingPluginException {
      protected = false;
    }
    try {
      final image = await store.openReward(request, id);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => Dialog(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: InteractiveViewer(child: Image.memory(image))),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  protected ? '窗口已请求系统截图保护。外部拍摄仍然可能。' : '窗口截图保护当前不可用。',
                ),
              ),
            ],
          ),
        ),
      );
    } finally {
      if (protected) await _privacy.invokeMethod<bool>('secureWindow', false);
    }
  }

  Future<String?> showRewards(String request) async {
    final draws = await store.drawItems(request);
    if (!mounted) return null;
    final chosen = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('奖励图片'),
        children: [
          for (final row in draws)
            SimpleDialogOption(
              onPressed: row['present'] == null
                  ? null
                  : () => Navigator.pop(context, row['item']),
              child: Text(
                row['present'] == null ? '图片已移除' : '图片 #${row['item']}',
              ),
            ),
        ],
      ),
    );
    if (chosen != null) await viewReward(request, chosen);
    return null;
  }

  Future<String?> manage(VaultRow row) async {
    final id = row['id'] as int;
    final action = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('管理图片 #$id'),
        children: [
          for (final option in const ['编辑标签', '导出原图', '永久删除'])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, option),
              child: Text(option),
            ),
        ],
      ),
    );
    if (!mounted) return null;
    switch (action) {
      case '编辑标签':
        final tag = await askText(
          context,
          '本地标签',
          value: row['tag'] as String,
          limit: 128,
        );
        if (tag != null) await store.setTag(id, tag);
        return null;
      case '导出原图':
        if (!await confirmChatAction(
          context,
          '导出原图',
          '导出的文件保存在你选择的位置，图库加密保护不覆盖该副本。',
          action: '选择位置',
        )) {
          return null;
        }
        final path = await FilePicker.saveFile(
          fileName: 'luna-image-$id.${row['ext']}',
          bytes: await store.ownerExport(id),
        );
        return path == null ? null : '图片已导出。';
      case '永久删除':
        if (await confirmChatAction(
          context,
          '移除图片 #$id',
          '确认永久删除图库中的这张图片？',
          action: '永久删除',
        )) {
          await store.deleteItem(id);
          return '图片已移除。';
        }
    }
    return null;
  }

  Future<String?> editRules() async {
    final rule = await store.rules();
    if (!mounted) return null;
    final text = await askText(
      context,
      '奖励规则 JSON。数量为 0–50，期限为 0–8760 小时',
      value: const JsonEncoder.withIndent('  ').convert({
        'max_count': rule['max_count'],
        'allow_repeat': rule['allow_repeat'] == 1,
        'repeat_view': rule['repeat_view'] == 1,
        'view_hours': rule['view_hours'],
      }),
      lines: 6,
      limit: 500,
    );
    if (text == null) return null;
    final values = jsonDecode(text);
    if (values is! Map<String, dynamic> ||
        values['max_count'] is! int ||
        values['allow_repeat'] is! bool ||
        values['repeat_view'] is! bool ||
        values['view_hours'] is! int) {
      throw const FormatException('奖励规则字段无效。');
    }
    await store.setRules(
      maxCount: values['max_count'],
      allowRepeat: values['allow_repeat'],
      repeatView: values['repeat_view'],
      hours: values['view_hours'],
    );
    return '规则已保存。';
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb ||
        ![
          TargetPlatform.android,
          TargetPlatform.windows,
        ].contains(defaultTargetPlatform)) {
      return const PageBody(
        children: [
          Heading('献礼收藏库', caption: '在 Android 或 Windows 客户端中使用系统安全存储。'),
        ],
      );
    }
    return FutureBuilder(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const Center(child: Text('图库数据库无法打开。'));
        final result = snapshot.data;
        if (result == null) {
          return const Center(child: CircularProgressIndicator());
        }
        final (gallery, claims) = result;
        final awarded = gallery.where((item) => item['awarded'] == 1).length;
        return PageBody(
          children: [
            Heading(
              '献礼收藏库',
              caption:
                  '共 ${gallery.length} 张 · 未奖励 ${gallery.length - awarded} 张 · 已奖励 $awarded 张',
            ),
            if (status != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(status!),
              ),
            if (busy) const LinearProgressIndicator(),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: busy ? null : () => perform(importFiles),
                  child: const Text('选取图片'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : () => perform(grant),
                  child: const Text('审批奖励 JSON'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : () => perform(editRules),
                  child: const Text('奖励规则'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : () => perform(backup),
                  child: const Text('加密备份'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : () => perform(restore),
                  child: const Text('恢复图库'),
                ),
              ],
            ),
            for (final row in gallery)
              ListTile(
                leading: FutureBuilder(
                  future: store.preview(row['id'] as int),
                  builder: (context, item) => item.data == null
                      ? const Icon(Icons.image_outlined)
                      : CustomPaint(
                          size: const Size(40, 40),
                          painter: _BlurPainter(item.data!),
                        ),
                ),
                title: Text('图片 #${row['id']}'),
                subtitle: Text(
                  '${stamp(DateTime.fromMillisecondsSinceEpoch(row['imported'] as int).toIso8601String())} · ${row['tag']}',
                ),
                trailing: IconButton(
                  tooltip: '管理图片',
                  icon: const Icon(Icons.more_vert),
                  onPressed: busy ? null : () => perform(() => manage(row)),
                ),
              ),
            if (claims.isNotEmpty) section(context, '奖励记录'),
            for (final claim in claims)
              ListTile(
                title: Text(claim['reason'] as String),
                subtitle: Text('${claim['count']} 张'),
                onTap: busy
                    ? null
                    : () => perform(
                        () => showRewards(claim['request'] as String),
                      ),
              ),
          ],
        );
      },
    );
  }
}

class _BlurPainter extends CustomPainter {
  const _BlurPainter(this.rgba);
  final Uint8List rgba;

  @override
  void paint(Canvas canvas, Size size) {
    if (rgba.length != 36) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final paint = Paint()
      ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 6);
    for (var i = 0; i < 9; i++) {
      paint.color = Color.fromARGB(
        255,
        rgba[i * 4],
        rgba[i * 4 + 1],
        rgba[i * 4 + 2],
      );
      canvas.drawRect(
        Rect.fromLTWH(
          i % 3 * size.width / 3,
          i ~/ 3 * size.height / 3,
          size.width / 3,
          size.height / 3,
        ),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BlurPainter oldDelegate) =>
      !listEquals(rgba, oldDelegate.rgba);
}

class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog();

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final input = TextEditingController();

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('图库备份口令'),
    content: TextField(
      controller: input,
      obscureText: true,
      decoration: const InputDecoration(labelText: '至少 12 个字符'),
      maxLength: 256,
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, input.text),
        child: const Text('继续'),
      ),
    ],
  );
}
