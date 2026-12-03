import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'device_page.dart';
import 'luna_icons.dart';
import 'ui.dart';
import 'v4/archive_page.dart';
import 'v4/local_database.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LunaApp());
}

class LunaApp extends StatefulWidget {
  const LunaApp({super.key, this.openDatabase});

  final Future<Database> Function()? openDatabase;

  @override
  State<LunaApp> createState() => _LunaAppState();
}

class _LunaAppState extends State<LunaApp> {
  late Future<Database> database = _open();

  Future<Database> _open() => widget.openDatabase?.call() ?? openLocalDatabase();

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Luna Control',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: purple,
        brightness: Brightness.dark,
      ).copyWith(
        primary: high,
        onPrimary: const Color(0xff361144),
        secondary: pink,
        surface: surface,
        onSurface: ink,
        outline: line,
      ),
      scaffoldBackgroundColor: const Color(0xff100b18),
      textTheme: textStyles,
      fontFamilyFallback: const ['Noto Sans SC'],
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: OutlineInputBorder(),
      ),
    ),
    home: FutureBuilder<Database>(
      future: database,
      builder: (context, snapshot) {
        if (snapshot.hasData) return LocalWorkspace(db: snapshot.data!);
        return Scaffold(
          body: Center(
            child: snapshot.hasError
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('无法打开本地数据库。'),
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed: () => setState(() => database = _open()),
                        child: const Text('重试'),
                      ),
                    ],
                  )
                : const CircularProgressIndicator(semanticsLabel: '正在打开本地数据库'),
          ),
        );
      },
    ),
  );
}

class LocalWorkspace extends StatefulWidget {
  const LocalWorkspace({super.key, required this.db});

  final Database db;

  @override
  State<LocalWorkspace> createState() => _LocalWorkspaceState();
}

class _LocalWorkspaceState extends State<LocalWorkspace> {
  int selected = 0;

  static const destinations = [
    (name: '首页', icon: LunaIcons.house),
    (name: '数据', icon: LunaIcons.gear),
    (name: '设备', icon: LunaIcons.bluetooth),
  ];

  void navigate(int index) => setState(() => selected = index);

  Widget home() => PageBody(
    children: [
      const Heading('首页', caption: '本地工作区'),
      Panel(
        accent: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(LunaIcons.moonStars, size: 32, color: high),
            const SizedBox(height: 12),
            Text('Luna Control', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text('本地数据库已就绪。'),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () => navigate(1),
              icon: const Icon(LunaIcons.gear),
              label: const Text('管理本地数据'),
            ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 780;
      final content = DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(.8, -1),
            radius: 1.3,
            colors: [Color(0x66492360), Color(0x00100b18)],
          ),
        ),
        child: SafeArea(
          child: KeyedSubtree(
            key: ValueKey(selected),
            child: switch (selected) {
              0 => home(),
              1 => ArchivePage(db: widget.db),
              _ => LocalDevicePage(db: widget.db),
            },
          ),
        ),
      );
      return Scaffold(
        appBar: wide ? null : AppBar(title: const Text('Luna Control')),
        body: wide
            ? Row(
                children: [
                  NavigationRail(
                    extended: constraints.maxWidth >= 1060,
                    selectedIndex: selected,
                    onDestinationSelected: navigate,
                    leading: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Icon(LunaIcons.moonStars, size: 32, color: high),
                    ),
                    destinations: [
                      for (final item in destinations)
                        NavigationRailDestination(
                          icon: Icon(item.icon),
                          label: Text(item.name),
                        ),
                    ],
                  ),
                  Expanded(child: content),
                ],
              )
            : content,
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: selected,
                onDestinationSelected: navigate,
                destinations: [
                  for (final item in destinations)
                    NavigationDestination(icon: Icon(item.icon), label: item.name),
                ],
              ),
      );
    },
  );
}
