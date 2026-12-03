import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'luna_icons.dart';

import 'api.dart';
import 'ble/controller.dart';
import 'ble/device.dart';
import 'ble/history.dart';
import 'cache.dart';
import 'device_page.dart';
import 'dashboard.dart';
import 'messages_page.dart';
import 'profile_pages.dart';
import 'tasks_page.dart';
import 'ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LunaApp());
}

class LunaApp extends StatefulWidget {
  const LunaApp({super.key});

  @override
  State<LunaApp> createState() => _LunaAppState();
}

class _LunaAppState extends State<LunaApp> {
  final api = LunaApi();
  final cache = LocalCache();
  StreamSubscription<void>? subscription;
  bool ready = false;
  String? user;
  bool dim = false;

  @override
  void initState() {
    super.initState();
    unawaited(initialize());
  }

  Future<void> initialize() async {
    await api.initialize();
    subscription = api.changes.listen((_) {
      if (user != api.userId && mounted) updateUser();
    });
    if (mounted) {
      setState(() {
        ready = true;
        user = api.userId;
      });
    }
  }

  void updateUser() => setState(() {
    user = api.userId;
    if (user == null) dim = false;
  });

  @override
  void dispose() {
    unawaited(subscription?.cancel());
    api.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors =
        ColorScheme.fromSeed(
          seedColor: purple,
          brightness: Brightness.dark,
        ).copyWith(
          primary: high,
          onPrimary: const Color(0xff361144),
          surface: surface,
          onSurface: ink,
          outline: line,
          secondary: pink,
          error: const Color(0xffffaec6),
        );
    return MaterialApp(
      title: 'Luna Control',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: colors,
        scaffoldBackgroundColor: dim
            ? const Color(0xff1c1229)
            : const Color(0xff100b18),
        textTheme: textStyles,
        fontFamilyFallback: const ['Noto Sans SC'],
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: surface,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: line),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: line),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 12,
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            textStyle: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
        navigationBarTheme: const NavigationBarThemeData(
          backgroundColor: surface,
          indicatorColor: Color(0xff49285a),
        ),
        navigationRailTheme: const NavigationRailThemeData(
          backgroundColor: surface,
          indicatorColor: Color(0xff49285a),
          groupAlignment: -.75,
        ),
      ),
      home: !ready
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : user == null
          ? LoginPage(api: api, signedIn: updateUser)
          : Workspace(
              key: ValueKey(user),
              api: api,
              cache: cache,
              themeChanged: (value) {
                if (value != dim) setState(() => dim = value);
              },
            ),
    );
  }
}

class LoginPage extends StatefulWidget {
  final LunaApi api;
  final VoidCallback signedIn;

  const LoginPage({super.key, required this.api, required this.signedIn});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final email = TextEditingController();
  final password = TextEditingController();
  late final endpoint = TextEditingController(text: widget.api.root.toString());
  bool register = false;
  bool busy = false;
  bool advanced = false;
  String? error;

  Future<void> submit() async {
    if (busy) return;
    if (!email.text.contains('@') || password.text.length < 10) {
      setState(() => error = '请输入有效邮箱和至少 10 个字符的密码');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.api.configure(endpoint.text);
      await widget.api.signIn(
        email: email.text.trim(),
        password: password.text,
        register: register,
      );
      if (mounted) widget.signedIn();
    } catch (failure) {
      if (mounted) setState(() => error = errorText(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    endpoint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(-.65, -.9),
          radius: 1.35,
          colors: [Color(0xff3b204f), Color(0xff100b18)],
        ),
      ),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 448),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Row(
                  children: [
                    Icon(LunaIcons.moonStars, color: high, size: 32),
                    SizedBox(width: 12),
                    Text(
                      'Luna Control',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 32),
                Panel(
                  accent: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Heading(
                        register ? '创建账号' : '登录',
                        caption: '进入你的专注计划、任务和留言。',
                      ),
                      field(email, '邮箱', keyboard: TextInputType.emailAddress),
                      const SizedBox(height: 12),
                      TextField(
                        controller: password,
                        obscureText: true,
                        onSubmitted: (_) => submit(),
                        decoration: const InputDecoration(labelText: '密码'),
                      ),
                      if (advanced) ...[
                        const SizedBox(height: 12),
                        field(endpoint, '服务器地址', keyboard: TextInputType.url),
                      ],
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            error!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: busy ? null : submit,
                        child: Text(
                          busy
                              ? '正在处理…'
                              : register
                              ? '创建账号'
                              : '登录',
                        ),
                      ),
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        children: [
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => setState(() {
                                    register = !register;
                                    error = null;
                                  }),
                            child: Text(register ? '已有账号，登录' : '创建账号'),
                          ),
                          TextButton(
                            onPressed: () =>
                                setState(() => advanced = !advanced),
                            child: const Text('服务器地址'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

const _nav = <({String label, IconData icon})>[
  (label: '首页', icon: LunaIcons.house),
  (label: '留言', icon: LunaIcons.chatCircle),
  (label: '任务', icon: LunaIcons.checkSquare),
  (label: '设备', icon: LunaIcons.bluetooth),
  (label: '设置', icon: LunaIcons.gear),
  (label: '人格', icon: LunaIcons.sparkle),
  (label: '历史', icon: LunaIcons.chartBar),
];

class Workspace extends StatefulWidget {
  final LunaApi api;
  final LocalCache cache;
  final ValueChanged<bool> themeChanged;

  const Workspace({
    super.key,
    required this.api,
    required this.cache,
    required this.themeChanged,
  });

  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> {
  late final devices = DeviceController(_LegacyDeviceHistory(widget.api));
  int page = 0;

  @override
  void initState() {
    super.initState();
    unawaited(loadTheme());
  }

  Future<void> loadTheme() async {
    try {
      final data = await widget.api.request('/settings') as Json;
      if (mounted) widget.themeChanged(data['theme'] == 'dim');
    } catch (_) {}
  }

  void navigate(int newPage) => setState(() => page = newPage);

  @override
  void dispose() {
    devices.dispose();
    super.dispose();
  }

  Widget content() => switch (page) {
    0 => Dashboard(
      api: widget.api,
      cache: widget.cache,
      device: devices,
      navigate: navigate,
    ),
    1 => MessagesPage(api: widget.api),
    2 => TasksPage(api: widget.api),
    3 => DevicePage(controller: devices),
    4 => SettingsPage(
      api: widget.api,
      cache: widget.cache,
      navigate: navigate,
      themeChanged: widget.themeChanged,
    ),
    5 => PersonaPage(api: widget.api),
    _ => HistoryPage(api: widget.api),
  };

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 780;
      final contentView = DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(.8, -1),
            radius: 1.2,
            colors: [Color(0x5e492360), Color(0x00100b18)],
          ),
        ),
        child: SafeArea(
          child: ColoredBox(
            color: Colors.transparent,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              switchInCurve: const Cubic(.22, 1, .36, 1),
              child: KeyedSubtree(key: ValueKey(page), child: content()),
            ),
          ),
        ),
      );
      return Scaffold(
        appBar: wide
            ? null
            : AppBar(
                backgroundColor: surface,
                title: const Row(
                  children: [
                    Icon(LunaIcons.moonStars, color: high),
                    SizedBox(width: 8),
                    Text('Luna Control'),
                  ],
                ),
                leading: page >= 5
                    ? BackButton(onPressed: () => navigate(4))
                    : null,
              ),
        body: wide
            ? Row(
                children: [
                  NavigationRail(
                    extended: constraints.maxWidth >= 1060,
                    selectedIndex: page,
                    onDestinationSelected: navigate,
                    leading: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Icon(LunaIcons.moonStars, size: 32, color: high),
                    ),
                    destinations: [
                      for (final entry in _nav)
                        NavigationRailDestination(
                          icon: Icon(entry.icon),
                          label: Text(entry.label),
                        ),
                    ],
                  ),
                  const VerticalDivider(width: 1, thickness: 1, color: line),
                  Expanded(child: contentView),
                ],
              )
            : contentView,
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: page >= 5 ? 4 : page,
                onDestinationSelected: navigate,
                destinations: [
                  for (final entry in _nav.take(5))
                    NavigationDestination(
                      icon: Icon(entry.icon),
                      label: entry.label,
                    ),
                ],
              ),
      );
    },
  );
}

class _LegacyDeviceHistory implements DeviceHistory {
  const _LegacyDeviceHistory(this.api);
  final LunaApi api;

  @override
  Future<Map<String, Object?>> snapshot() async =>
      await api.request('/devices') as Json;

  @override
  Future<void> record(NearbyDevice device, String mode, String action, int? battery) async {
    await api.request('/devices/actions', method: 'POST', data: {
      'client_key': device.id,
      'name': device.name,
      'mode': mode,
      'battery': battery,
      'action': action == 'connection_lost' ? 'disconnected' : action,
    });
  }
}
