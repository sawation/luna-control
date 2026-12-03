import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'luna_icons.dart';

import 'api.dart';
import 'ble/controller.dart';
import 'cache.dart';
import 'ui.dart';

class Dashboard extends StatefulWidget {
  final LunaApi api;
  final LocalCache cache;
  final DeviceController device;
  final ValueChanged<int> navigate;

  const Dashboard({
    super.key,
    required this.api,
    required this.cache,
    required this.device,
    required this.navigate,
  });

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  Json data = {};
  Timer? clock;
  StreamSubscription<void>? live;
  bool loading = true;
  bool busy = false;
  bool offline = false;
  String? error;
  bool _loaded = false;
  bool _reading = false;
  bool _refreshAgain = false;
  int minutes = 25;

  @override
  void initState() {
    super.initState();
    live = widget.api.changes.listen((_) => unawaited(load()));
    clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (data['timer'] != null && mounted) setState(() {});
    });
    unawaited(load());
  }

  Future<void> load() async {
    final user = widget.api.userId;
    if (user == null) return;
    if (_reading) {
      _refreshAgain = true;
      return;
    }
    _reading = true;
    if (!_loaded) {
      unawaited(
        widget.cache
            .dashboard(user)
            .then((snapshot) {
              if (mounted && !_loaded && snapshot != null) {
                setState(() {
                  data = snapshot;
                  offline = true;
                });
              }
            })
            .catchError((Object _) {}),
      );
    }
    final local = DateTime.now();
    final midnight = DateTime(
      local.year,
      local.month,
      local.day,
    ).toUtc().toIso8601String();
    try {
      final result = await widget.api.request(
        '/dashboard?today=${Uri.encodeQueryComponent(midnight)}',
      ) as Json;
      if (mounted) {
        setState(() {
          data = result;
          offline = false;
          error = null;
          _loaded = true;
        });
      }
      unawaited(widget.cache.save(user, result).catchError((Object _) {}));
    } catch (failure) {
      if (mounted) {
        setState(() {
          error = errorText(failure);
          offline = data.isNotEmpty;
        });
      }
    } finally {
      if (mounted) setState(() => loading = false);
      _reading = false;
      if (_refreshAgain && mounted) {
        _refreshAgain = false;
        unawaited(load());
      }
    }
  }

  Future<void> changeTimer(String? active) async {
    setState(() => busy = true);
    try {
      if (active == null) {
        await widget.api.request(
          '/timers',
          method: 'POST',
          data: {'minutes': minutes},
        );
      } else {
        await widget.api.request('/timers/$active/stop', method: 'POST');
      }
      await load();
    } catch (failure) {
      if (mounted) inform(context, errorText(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    unawaited(live?.cancel());
    clock?.cancel();
    super.dispose();
  }

  String duration(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds ~/ 60 % 60).toString().padLeft(2, '0');
    final rest = (seconds % 60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$rest' : '$minutes:$rest';
  }

  @override
  Widget build(BuildContext context) {
    final persona = data['persona'] as Json? ?? {};
    final latest = data['latest_message'] as Json?;
    final review = data['review'] as Json?;
    final timer = data['timer'] as Json?;
    final rawEnd = DateTime.tryParse(timer?['ends_at'] as String? ?? '');
    final rawStart = DateTime.tryParse(timer?['started_at'] as String? ?? '');
    final total = timer == null ? minutes * 60 : (timer['minutes'] as int) * 60;
    final remaining = rawEnd == null
        ? total
        : rawEnd.difference(DateTime.now()).inSeconds.clamp(0, total);
    final elapsed = total - remaining;
    final timerId = remaining > 0 ? (timer?['id'] as String?) : null;
    final running = timerId != null;
    final name = persona['name'] as String? ?? 'Luna';
    return PageBody(
      children: [
        Heading(
          data['display_name'] as String? ?? 'Luna Control',
          caption: '今天的计划与进度',
          action: IconButton(
            tooltip: '刷新首页',
            onPressed: load,
            icon: const Icon(LunaIcons.arrowClockwise),
          ),
        ),
        if (offline || error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              offline ? '当前离线，显示已缓存的概览。' : error!,
              style: const TextStyle(color: muted),
            ),
          ),
        if (loading && data.isEmpty)
          const Padding(
            padding: EdgeInsets.only(bottom: 16),
            child: LinearProgressIndicator(),
          ),
        Panel(
          accent: true,
          background: persona['background_url'] is String
              ? NetworkImage(
                  widget.api
                      .resolve(persona['background_url'] as String)
                      .toString(),
                )
              : null,
          child: LayoutBuilder(
            builder: (context, box) {
              final dial = Semantics(
                label: '剩余 ${duration(remaining)}',
                child: SizedBox.square(
                  dimension: 172,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: CircularProgressIndicator(
                          value: running ? elapsed / total : 0,
                          strokeWidth: 7,
                          strokeCap: StrokeCap.round,
                          color: high,
                          backgroundColor: const Color(0xff67447a),
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            duration(remaining),
                            style: const TextStyle(
                              fontSize: 36,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          Text(
                            running ? '剩余时间' : '计划时长',
                            style: const TextStyle(color: muted),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
              final details = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '专注计时',
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    running
                        ? '进行中 · 已用 ${duration(elapsed)}'
                        : rawEnd != null
                        ? '计划已结束'
                        : '准备开始',
                    style: const TextStyle(color: muted),
                  ),
                  if (rawStart != null && rawEnd != null)
                    Text(
                      '${stamp(timer!['started_at'])} 至 ${stamp(timer['ends_at'])}',
                      style: const TextStyle(color: muted),
                    ),
                  const SizedBox(height: 16),
                  if (!running)
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final preset in [15, 25, 45, 60])
                          ChoiceChip(
                            label: Text('$preset 分钟'),
                            selected: minutes == preset,
                            onSelected: (_) => setState(() => minutes = preset),
                          ),
                      ],
                    ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: offline || busy || loading
                        ? null
                        : () => changeTimer(timerId),
                    child: Text(
                      busy
                          ? '正在保存…'
                          : running
                          ? '结束计划'
                          : '开始专注',
                    ),
                  ),
                ],
              );
              return box.maxWidth < 460
                  ? Column(
                      children: [
                        dial,
                        const SizedBox(height: 24),
                        Align(alignment: Alignment.centerLeft, child: details),
                      ],
                    )
                  : Row(
                      children: [
                        Expanded(child: details),
                        const SizedBox(width: 24),
                        dial,
                      ],
                    );
            },
          ),
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, box) {
            final size = (box.maxWidth - 16) / 3;
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final metric in [
                  (
                    title: '今日任务',
                    value: data['completed_today'],
                    icon: LunaIcons.checkSquare,
                  ),
                  (
                    title: '自律积分',
                    value: data['points'],
                    icon: LunaIcons.sparkle,
                  ),
                  (
                    title: '连续打卡',
                    value: data['streak'],
                    icon: LunaIcons.calendarCheck,
                  ),
                ])
                  SizedBox(
                    width: size,
                    child: Panel(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(metric.icon, color: high, size: 18),
                          const SizedBox(height: 8),
                          Text(
                            metric.title,
                            style: const TextStyle(color: muted),
                          ),
                          Text(
                            '${metric.value ?? '—'}',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    backgroundColor: const Color(0xff54316b),
                    foregroundImage: persona['avatar_url'] is String
                        ? NetworkImage(
                            widget.api
                                .resolve(persona['avatar_url'] as String)
                                .toString(),
                          )
                        : null,
                    child: const Icon(LunaIcons.moonStars, color: high),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      name,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  TextButton(
                    onPressed: () => widget.navigate(1),
                    child: Text(
                      '留言${(data['unread'] ?? 0) != 0 ? ' · ${data['unread']}' : ''}',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                latest == null
                    ? '暂无新留言'
                    : "${latest['sender'] == 'mock' ? 'Mock 模拟 · ' : ''}${latest['body']}",
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              if (review != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    "最近审核 · ${review['approved'] == true ? '已通过' : '待补充'} ${review['note'] ?? ''}",
                    style: const TextStyle(color: muted),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ListenableBuilder(
          listenable: widget.device,
          builder: (context, _) => Panel(
            child: Row(
              children: [
                const Icon(LunaIcons.bluetooth, color: high),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    widget.device.active == null
                        ? '蓝牙锁盒未连接'
                        : "${widget.device.active!.name} · ${widget.device.simulated ? '模拟连接' : '已连接'}",
                  ),
                ),
                TextButton(
                  onPressed: () => widget.navigate(3),
                  child: const Text('管理设备'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
