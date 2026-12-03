import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../ui.dart';
import '../chat/shared.dart';
import '../subscription.dart';

class SubscriptionPanel extends StatefulWidget {
  const SubscriptionPanel({super.key});

  @override
  State<SubscriptionPanel> createState() => _SubscriptionPanelState();
}

class _SubscriptionPanelState extends State<SubscriptionPanel> {
  late Future<(List<AccountChoice>, String?, String?)> state = load();
  bool busy = false;
  String? notice;

  Future<(List<AccountChoice>, String?, String?)> load() async => (
    await subscription.accounts(),
    await subscription.activeId(),
    (await subscription.selection()).$1,
  );

  Future<void> perform(Future<void> Function() run) async {
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await run();
    } on ProviderError catch (failure) {
      if (mounted) setState(() => notice = failure.message);
    } catch (_) {
      if (mounted) setState(() => notice = '授权操作未完成，请检查系统安全存储和网络。');
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          state = load();
        });
      }
    }
  }

  Future<void> chooseModel() async {
    final items = await subscription.models();
    if (!mounted) return;
    final model = await showDialog<ModelChoice>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('可用模型'),
        children: [
          for (final item in items)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, item),
              child: Text(item.label),
            ),
        ],
      ),
    );
    if (model == null || !mounted) return;
    String? effort;
    if (model.efforts.isNotEmpty) {
      final selection = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('推理强度'),
          children: [
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, 'default'),
              child: const Text('模型默认'),
            ),
            for (final level in model.efforts)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, level),
                child: Text(level),
              ),
          ],
        ),
      );
      if (selection == null) return;
      if (selection != 'default') effort = selection;
    }
    await subscription.selectModel(model.id, effort);
  }

  @override
  Widget build(BuildContext context) {
    if (!subscription.supported) {
      return const Text(
        '此平台使用手动转交或模拟回复。ChatGPT 系统授权在 Android 和 Windows 客户端验证。',
      );
    }
    return FutureBuilder(
      future: state,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const Text('本机账号安全存储不可用。');
        final values = snapshot.data;
        if (values == null) return const LinearProgressIndicator();
        final (accounts, current, model) = values;
        final active = accounts
            .where((account) => account.id == current)
            .firstOrNull;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            section(context, 'ChatGPT 授权'),
            const Text('当前额度与恢复时间：未知。通过 ChatGPT 用量设置查看。'),
            if (notice != null) Text(notice!),
            if (busy) const LinearProgressIndicator(),
            for (final account in accounts)
              ListTile(
                title: Text(account.label),
                selected: account.id == current,
                subtitle: Text(account.connected ? '本机已保存会话' : '等待重新连接'),
                onTap: busy
                    ? null
                    : () => perform(
                        () => account.connected
                            ? subscription.select(account.id)
                            : subscription.signIn(clientId: account.id),
                      ),
                trailing: IconButton(
                  tooltip: '重新授权',
                  icon: const Icon(Icons.refresh),
                  onPressed: busy
                      ? null
                      : () => perform(
                          () => subscription.signIn(clientId: account.id),
                        ),
                ),
              ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => perform(() => subscription.signIn()),
              child: const Text('Continue with ChatGPT'),
            ),
            TextButton(
              onPressed: busy
                  ? null
                  : () => launchUrl(
                      Uri.parse('https://chatgpt.com/settings/usage'),
                      mode: LaunchMode.externalApplication,
                    ),
              child: const Text('打开 ChatGPT 用量设置'),
            ),
            if (active?.connected == true) ...[
              OutlinedButton(
                onPressed: busy ? null : () => perform(chooseModel),
                child: Text(model == null ? '选择模型' : '模型 · $model'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('本次运行已确认使用订阅额度'),
                subtitle: const Text('请先在 ChatGPT 用量中关闭此应用的 credits 使用和自动购买。'),
                value: subscription.confirmed,
                onChanged: busy
                    ? null
                    : (value) => perform(() async {
                        if (value &&
                            !await confirmChatAction(
                              context,
                              '确认 ChatGPT 用量设置',
                              '我已在 ChatGPT 中限制 Luna Control 使用额外 credits。额度耗尽时我希望保留消息，并在额度恢复后手动重试。',
                              action: '确认已配置',
                            )) {
                          return;
                        }
                        await subscription.confirmPlanOnly(value);
                      }),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => perform(() async {
                        final revoked = await subscription.signOut();
                        if (mounted) {
                          setState(
                            () => notice = revoked
                                ? '已退出并撤销续期会话。'
                                : '已在本机退出。可在 ChatGPT 设置中确认远程授权状态。',
                          );
                        }
                      }),
                child: const Text('退出当前账号'),
              ),
            ],
          ],
        );
      },
    );
  }
}
