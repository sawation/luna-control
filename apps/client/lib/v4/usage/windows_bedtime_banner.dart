import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../bedtime/scheduler.dart';
import 'windows_monitor.dart';

class WindowsBedtimeBanner extends StatelessWidget {
  const WindowsBedtimeBanner({
    super.key,
    required this.monitor,
    required this.openDetails,
  });

  final WindowsUsageMonitor monitor;
  final VoidCallback openDetails;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<BedtimeWindow?>(
    valueListenable: monitor.bedtimeNotice,
    builder: (context, period, _) => period == null
        ? const SizedBox.shrink()
        : MaterialBanner(
            content: const Text('已进入作息时段。'),
            actions: [
              TextButton(
                onPressed: () async {
                  try {
                    await monitor.safetyExitBedtime(period);
                  } on DatabaseException {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('无法保存作息解除记录，请重试。')),
                      );
                    }
                  }
                },
                child: const Text('立即安全退出作息'),
              ),
              TextButton(
                onPressed: openDetails,
                child: const Text('查看作息及解除选项'),
              ),
            ],
          ),
  );
}
