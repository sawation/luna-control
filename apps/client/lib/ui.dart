import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'api.dart';

const ink = Color(0xfff5e9ff);
const muted = Color(0xffbea9ca);
const surface = Color(0xff1c1229);
const card = Color(0xff291936);
const line = Color(0xff4b3258);
const purple = Color(0xffa855f7);
const pink = Color(0xffec4899);
const high = Color(0xfff0abfc);

const definitions = {
  'pending': '待完成',
  'reviewing': '待审核',
  'revision': '待补充',
  'completed': '已完成',
  'paused': '已暂停',
  'cancelled': '已取消',
  'easy': '简单',
  'normal': '普通',
  'hard': '困难',
  'connected': '已连接',
  'disconnected': '已断开',
  'battery_read': '读取电量',
};

TextTheme get textStyles => const TextTheme(
  headlineMedium: TextStyle(
    fontSize: 30,
    height: 1.2,
    fontWeight: FontWeight.w600,
  ),
  titleLarge: TextStyle(fontSize: 20, height: 1.4, fontWeight: FontWeight.w600),
  titleMedium: TextStyle(
    fontSize: 16,
    height: 1.5,
    fontWeight: FontWeight.w600,
  ),
  bodyMedium: TextStyle(fontSize: 14, height: 1.43),
  bodySmall: TextStyle(fontSize: 12, height: 1.33, color: muted),
);

String stamp(Object? raw) {
  final value = raw is String ? DateTime.tryParse(raw)?.toLocal() : null;
  if (value == null) return '—';
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.month}月${value.day}日 ${two(value.hour)}:${two(value.minute)}';
}

List<Json> rows(Object? value) => (value as List? ?? []).cast<Json>();

class Panel extends StatelessWidget {
  final Widget child;
  final bool accent;
  final ImageProvider? background;
  final EdgeInsetsGeometry padding;

  const Panel({
    super.key,
    required this.child,
    this.accent = false,
    this.background,
    this.padding = const EdgeInsets.all(24),
  });

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: padding,
    decoration: BoxDecoration(
      color: card.withValues(alpha: .9),
      gradient: accent
          ? const LinearGradient(
              colors: [Color(0xff3d2055), Color(0xff251537), Color(0xff35162e)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            )
          : null,
      image: background == null
          ? null
          : DecorationImage(
              image: background!,
              fit: BoxFit.cover,
              opacity: .2,
              onError: (_, _) {},
            ),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: accent ? const Color(0xff664179) : line),
    ),
    child: child,
  );
}

class PageBody extends StatelessWidget {
  final List<Widget> children;

  const PageBody({super.key, required this.children});

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 48),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1056),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ),
  );
}

class Heading extends StatelessWidget {
  final String title;
  final String? caption;
  final Widget? action;

  const Heading(this.title, {super.key, this.caption, this.action});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.headlineMedium),
              if (caption != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(caption!, style: const TextStyle(color: muted)),
                ),
            ],
          ),
        ),
        if (action != null) ...[const SizedBox(width: 8), action!],
      ],
    ),
  );
}

Widget section(BuildContext context, String title) => Padding(
  padding: const EdgeInsets.only(bottom: 12),
  child: Text(title, style: Theme.of(context).textTheme.titleLarge),
);

Widget field(
  TextEditingController controller,
  String label, {
  int lines = 1,
  bool obscure = false,
  TextInputType? keyboard,
}) => TextField(
  controller: controller,
  maxLines: lines,
  obscureText: obscure,
  keyboardType: keyboard,
  decoration: InputDecoration(labelText: label),
);

Future<PlatformFile?> pickImage() => FilePicker.pickFile(
  type: FileType.custom,
  allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
);

Future<String> uploadImage(LunaApi api, PlatformFile image) async {
  final length = await image.length();
  if (length != null && length > 8 * 1024 * 1024) {
    throw const ApiException('图片不得超过 8 MB');
  }
  return (await api.upload(image.name, await image.readAsBytes()))['id']
      as String;
}

Widget messageImage(BuildContext context, LunaApi api, String path) => InkWell(
  onTap: () => showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      child: InteractiveViewer(
        child: Image.network(
          api.resolve(path).toString(),
          errorBuilder: (_, _, _) => const Padding(
            padding: EdgeInsets.all(24),
            child: Text('图片已过期或无法读取'),
          ),
        ),
      ),
    ),
  ),
  child: Padding(
    padding: const EdgeInsets.only(top: 8),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 192, maxWidth: 272),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.network(
          api.resolve(path).toString(),
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) =>
              const Text('图片已过期或无法读取', style: TextStyle(color: muted)),
        ),
      ),
    ),
  ),
);

void inform(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));

String errorText(Object error) {
  final raw = '$error';
  return raw.startsWith('Bad state: ') ? raw.substring(11) : raw;
}
