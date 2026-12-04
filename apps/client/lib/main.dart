import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import 'device_page.dart';
import 'luna_icons.dart';
import 'ui.dart';
import 'v4/archive_page.dart';
import 'v4/bedtime/page.dart';
import 'v4/bedtime/scheduler.dart';
import 'v4/chat/pages.dart';
import 'v4/chat/platform_reminders.dart';
import 'v4/chat/store.dart';
import 'v4/day_summary.dart';
import 'v4/local_database.dart';
import 'v4/tasks/pages.dart';
import 'v4/tasks/store.dart';
import 'v4/usage/store.dart';
import 'v4/usage/usage_page.dart';
import 'v4/usage/windows_monitor.dart';
import 'v4/vault/vault_page.dart';
import 'v4/vault/vault_store.dart';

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

class _LocalWorkspaceState extends State<LocalWorkspace> with WidgetsBindingObserver {
  Timer? reminderClock;
  WindowsUsageMonitor? windowsUsage;
  late final summary = DaySummary(widget.db);
  late final bedtime = BedtimeScheduler(widget.db);
  late final bedtimeReady = bedtime.initialize();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(startReminders());
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      windowsUsage = WindowsUsageMonitor(widget.db)..start();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(checkBedtimeRoute()));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(checkBedtimeRoute());
  }

  Future<void> checkBedtimeRoute() async {
    if (!mounted || kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      const channel = MethodChannel('luna/usage');
      if (await channel.invokeMethod<bool>('takeBedtimeRequest') == true && mounted) {
        await Navigator.push<void>(context, MaterialPageRoute(
          builder: (_) => BedtimePage(db: widget.db, serviceAvailable: true),
        ));
      }
    } on PlatformException {
      // The regular app-time entry remains available.
    } on MissingPluginException {
      // Some local builds only provide the Flutter view.
    }
  }
  Future<void> startReminders() async {
    final store = ChatStore(widget.db);
    await store.initialize();
    if (!mounted) return;
    final reminders = PlatformReminders(store);
    await deliverReminder(reminders);
    if (!mounted) return;
    reminderClock = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(deliverReminder(reminders));
    });
  }

  Future<void> deliverReminder(PlatformReminders reminders) async {
    final now = DateTime.now();
    try {
      await reminders.deliverInApp(now);
    } on PlatformException {
      // The in-app reminder has already been recorded.
    } on MissingPluginException {
      // A platform without the notification bridge still has in-app reminders.
    }
    try {
      if (mounted) await summary.deliver(now);
      await bedtimeReady;
      if (!mounted) return;
      final upcoming = await bedtime.takeWarning(now);
      if (upcoming != null) {
        final body = '作息将在 ${stamp(upcoming.starts.toIso8601String())} 开始。';
        await widget.db.transaction((tx) => ChatStore.addCard(
          tx, key: 'bedtime-warning:${upcoming.key}', kind: 'reminder', body: body,
        ));
        await reminders.showBedtime(body);
      }
    } on DatabaseException {
      // The next reminder tick can retry a failed local report.
    } on PlatformException {
      // The local reminder is already recorded if OS delivery is unavailable.
    } on MissingPluginException {
      // The local reminder remains visible on platforms without the native bridge.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
          final tasks = progress.tasks;
          return Column(
            children: [
              if (progress.persona != null || progress.message != null) ...[
                Panel(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    onTap: () => navigate(1),
                    leading: CircleAvatar(
                      backgroundImage: progress.avatar == null
                          ? null
                          : MemoryImage(progress.avatar!),
                      child: progress.avatar == null
                          ? const Icon(LunaIcons.moonStars)
                          : null,
                    ),
                    title: Text(progress.persona ?? '最近回复'),
                    subtitle: progress.message == null
                        ? null
                        : Text(
                            progress.message!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    section(context, '今日进度'),
                    Text(
                      '日语 ${tasks['studyDone']} / ${tasks['studyTotal']} · 运动 ${tasks['fitnessDone']} / ${tasks['fitnessTotal']}',
                    ),
                    Text('积分 ${tasks['points']}'),
                    if (tasks['plan'] != null) Text('当前计划 · ${tasks['plan']}'),
                    if (progress.minutes != null)
                      Text('娱乐剩余 ${progress.minutes} 分钟'),
                    if (progress.inventory != null)
                      Text('收藏库 ${progress.inventory} 张'),
                    if (tasks['lastReward'] != null)
                      Text('最近奖励 · ${tasks['lastReward']}'),
                    for (final name in (tasks['tasks'] as List).take(3))
                      Text(name as String),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ],
  );

  Future<_DashboardSummary> dashboard() async {
    final tasks = TaskStore(widget.db);
    final chats = ChatStore(widget.db);
    final usage = UsageStore(widget.db);
    await tasks.initialize();
    await chats.initialize();
    await usage.initialize();
    final points = await tasks.metrics();
    final active = await chats.activePersonaId();
    final persona = active > 0
        ? await chats.profile(active)
        : <String, String>{};
    final avatar = active > 0 ? await chats.art(active, 'avatar') : null;
    final recent = await widget.db.query(
      'v4_chat_messages',
      columns: ['body'],
      where: "role='assistant'",
      orderBy: 'id DESC',
      limit: 1,
    );
    final totals = await usage.balances(DateTime.now());
    final minutes = totals.isEmpty
        ? null
        : totals.fold<int>(0, (sum, row) => sum + UsageStore.left(row)) ~/
              60000;
    int? inventory;
    if (!kIsWeb &&
        [
          TargetPlatform.android,
          TargetPlatform.windows,
        ].contains(defaultTargetPlatform)) {
      await VaultStore.ensureSchema(widget.db);
      final rows = await widget.db.rawQuery(
        'SELECT COUNT(*) AS total FROM vault_item',
      );
      inventory = rows.single['total'] as int;
    }
    return (
      tasks: points,
      avatar: avatar,
      persona: persona['name'],
      message: recent.firstOrNull?['body'] as String?,
      minutes: minutes,
      inventory: inventory,
    );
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

  Widget windowsLimitBanner(WindowsUsageMonitor monitor) =>
      ValueListenableBuilder<WindowsLimitNotice?>(
        valueListenable: monitor.notice,
        builder: (context, notice, _) {
          if (notice == null) return const SizedBox.shrink();
          return MaterialBanner(
            content: Text('${notice.title} 的今日额度已用完。'),
            actions: [
              TextButton(
                onPressed: () => monitor.dismiss(notice),
                child: const Text('关闭提醒'),
              ),
              TextButton(
                onPressed: () async {
                  try {
                    final released = await monitor.release(notice);
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          released ? '今天的额度提醒已解除。' : '额度提醒已过期或设置已变化。',
                        ),
                      ),
                    );
                  } on DatabaseException {
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('无法保存解除设置，请重试。')),
                    );
                  }
                },
                child: const Text('今天解除'),
              ),
            ],
          );
        },
      );

  Widget windowsBedtimeBanner(WindowsUsageMonitor monitor) =>
      ValueListenableBuilder<BedtimeWindow?>(
        valueListenable: monitor.bedtimeNotice,
        builder: (context, period, _) => period == null
            ? const SizedBox.shrink()
            : MaterialBanner(
                content: const Text('已进入作息时段。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.push<void>(context, MaterialPageRoute(
                      builder: (_) => BedtimePage(db: widget.db, serviceAvailable: true),
                    )),
                    child: const Text('查看作息及解除选项'),
                  ),
                ],
              ),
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
          child: Column(
            children: [
              if (windowsUsage case final monitor?) windowsLimitBanner(monitor),
              if (windowsUsage case final monitor?) windowsBedtimeBanner(monitor),
              Expanded(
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
            ],
          ),
        ),
      );
      return Scaffold(
        appBar: wide ? null : AppBar(title: const Text('Luna Control')),
        body: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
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

typedef _DashboardSummary = ({
  LocalRow tasks,
  Uint8List? avatar,
  String? persona,
  String? message,
  int? minutes,
  int? inventory,
});
