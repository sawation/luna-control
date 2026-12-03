import 'subscription_types.dart';

final Subscription subscription = _Unavailable();

class _Unavailable implements Subscription {
  @override
  bool get supported => false;
  @override
  bool get confirmed => false;
  @override
  Future<List<AccountChoice>> accounts() async => [];
  @override
  Future<String?> activeId() async => null;
  @override
  Future<(String?, String?)> selection() async => (null, null);
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const ProviderError('ChatGPT 订阅连接尚未启用，消息已保存在本机。');
}
