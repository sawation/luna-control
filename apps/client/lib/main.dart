import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'device_page.dart';
import 'luna_icons.dart';
import 'ui.dart';
import 'v4/archive_page.dart';
import 'v4/chat/pages.dart';
import 'v4/chat/store.dart';
import 'v4/local_database.dart';
import 'v4/tasks/pages.dart';
import 'v4/tasks/store.dart';
import 'v4/usage/usage_page.dart';
import 'v4/usage/windows_monitor.dart';
import 'v4/vault/vault_page.dart';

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

  Future<Database> _open() =>
      widget.openDatabase?.call() ?? openLocalDatabase();

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Luna Control',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme:
          ColorScheme.fromSeed(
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
  Timer? reminderClock;
  WindowsUsageMonitor? windowsUsage;

  @override
  void initState() {
    super.initState();
    unawaited(startReminders());
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      windowsUsage = WindowsUsageMonitor(widget.db)..start();
    }
  }

  Future<void> startReminders() async {
    final store = ChatStore(widget.db);
    await store.initialize();
    if (!mounted) return;
    await store.deliverDue(DateTime.now());
    if (!mounted) return;
    reminderClock = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(store.deliverDue(DateTime.now()));
    });
  }

  @override
  void dispose() {
    reminderClock?.cancel();
    windowsUsage?.dispose();
    super.dispose();
  }

  int selected = 0;

  static const destinations = [
    (name: '首页', icon: LunaIcons.house),
    (name: '聊天', icon: LunaIcons.chatCircle),
    (name: '收藏', icon: LunaIcons.image),
    (name: '数据', icon: LunaIcons.gear),
    (name: '设备', icon: LunaIcons.bluetooth),
    (name: '设置', icon: LunaIcons.gear),
    (name: '任务', icon: LunaIcons.checkSquare),
    (name: '应用时间', icon: LunaIcons.chartBar),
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
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () => navigate(6),
                  icon: const Icon(LunaIcons.checkSquare),
                  label: const Text('计划与任务'),
                ),
                OutlinedButton.icon(
                  onPressed: () => navigate(3),
                  icon: const Icon(LunaIcons.gear),
                  label: const Text('管理本地数据'),
                ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      FutureBuilder(
        future: dashboard(),
        builder: (context, snapshot) {
          final progress = snapshot.data;
          if (progress == null) return const SizedBox.shrink();
          return Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section(context, '今日进度'),
                Text(
                  '日语 ${progress['studyDone']} / ${progress['studyTotal']} · 运动 ${progress['fitnessDone']} / ${progress['fitnessTotal']}',
                ),
                Text('积分 ${progress['points']}'),
                if (progress['plan'] != null)
                  Text('当前计划 · ${progress['plan']}'),
              ],
            ),
          );
        },
      ),
    ],
  );

  Future<LocalRow> dashboard() async {
    final store = TaskStore(widget.db);
    await store.initialize();
    return store.metrics();
  }

  Future<void> morePages() async {
    final next = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final index in [7, 3, 4, 5])
              ListTile(
                leading: Icon(destinations[index].icon),
                title: Text(destinations[index].name),
                onTap: () => Navigator.pop(context, index),
              ),
          ],
        ),
      ),
    );
    if (next != null && mounted) navigate(next);
  }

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
              1 => ChatPage(db: widget.db),
              2 => VaultPage(db: widget.db),
              3 => ArchivePage(db: widget.db),
              4 => LocalDevicePage(db: widget.db),
              5 => PersonaMemoryPage(db: widget.db),
              6 => TasksPage(db: widget.db),
              _ => UsagePage(db: widget.db, windowsMonitor: windowsUsage),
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
                selectedIndex: [0, 1, 6, 2].contains(selected)
                    ? [0, 1, 6, 2].indexOf(selected)
                    : 4,
                onDestinationSelected: (index) {
                  if (index < 4) {
                    navigate([0, 1, 6, 2][index]);
                  } else {
                    morePages();
                  }
                },
                destinations: [
                  for (final item in [
                    destinations[0],
                    destinations[1],
                    destinations[6],
                    destinations[2],
                  ])
                    NavigationDestination(
                      icon: Icon(item.icon),
                      label: item.name,
                    ),
                  const NavigationDestination(
                    icon: Icon(Icons.more_horiz),
                    label: '更多',
                  ),
                ],
              ),
      );
    },
  );
}
