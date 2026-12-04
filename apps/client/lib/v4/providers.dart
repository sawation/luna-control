import 'dart:convert';

import 'subscription.dart';
export 'subscription_types.dart' show ProviderError;

class AIMessage {
  const AIMessage({required this.fromUser, required this.text});
  final bool fromUser;
  final String text;
}

/// Deliberately accepts text only. Callers choose recent context, summaries
/// and explicitly selected memories. No filesystem access or database handles.
class AIRequest {
  AIRequest({
    required this.message,
    this.persona = '',
    List<String> memories = const [],
    List<AIMessage> history = const [],
    List<String> tasks = const [],
    List<String> rewards = const [],
    Map<String, Object?> roleplay = const {},
    this.allowTransfer = false,
  }) : memories = List.unmodifiable(memories),
       history = List.unmodifiable(history),
       tasks = List.unmodifiable(tasks),
       rewards = List.unmodifiable(rewards),
       roleplay = Map.unmodifiable(roleplay);

  final String message, persona;
  final List<String> memories, tasks, rewards;
  final List<AIMessage> history;
  final Map<String, Object?> roleplay;
  final bool allowTransfer;

  AIRequest approvedForTransfer() => AIRequest(
    message: message,
    persona: persona,
    memories: memories,
    history: history,
    tasks: tasks,
    rewards: rewards,
    roleplay: roleplay,
    allowTransfer: true,
  );

  Map<String, dynamic> get context => {
    if (persona.isNotEmpty) 'persona': persona,
    if (memories.isNotEmpty) 'memories': memories,
    if (tasks.isNotEmpty) 'tasks': tasks,
    if (rewards.isNotEmpty) 'rewards': rewards,
    if (roleplay.isNotEmpty) 'roleplay': roleplay,
  };

  List<Map<String, String>> get messages => [
    for (final turn in history)
      {'role': turn.fromUser ? 'user' : 'assistant', 'content': turn.text},
    {'role': 'user', 'content': message},
  ];
}

abstract class AIProvider {
  const AIProvider();
  String get id;
  String get name;
  String get status;
  Stream<String> streamReply(AIRequest request);
}

class ManualProvider extends AIProvider {
  const ManualProvider();
  @override
  String get id => 'manual';
  @override
  String get name => '手动传递';
  @override
  String get status => '本地预览并复制消息，回复可粘贴导入';
  static String exportRequest(AIRequest request) =>
      const JsonEncoder.withIndent('  ')
          .convert({'context': request.context, 'messages': request.messages});
  static String importReply(String value) {
    final result = value.trim();
    if (result.isEmpty || result.length > 250000) {
      throw const FormatException('请输入 1 至 250000 个字符。');
    }
    return result;
  }

  @override
  Stream<String> streamReply(AIRequest request) =>
      Stream.error(const ProviderError('请预览并复制这条消息，收到回复后手动导入。'));
}

class MockProvider extends AIProvider {
  const MockProvider();
  @override
  String get id => 'mock';
  @override
  String get name => '本地模拟';
  @override
  String get status => '用于检查聊天界面和消息保存';
  @override
  Stream<String> streamReply(AIRequest request) async* {
    yield '【本地模拟】';
    yield '已收到「${request.message}」。';
  }
}

class GrokSubscriptionProvider extends AIProvider {
  const GrokSubscriptionProvider();
  @override
  String get id => 'grok';
  @override
  String get name => 'Grok 订阅';
  @override
  String get status => '等待确认本应用的 xAI 客户端资格及订阅计费边界';
  @override
  Stream<String> streamReply(AIRequest request) =>
      Stream.error(ProviderError(status));
}

class ChatGPTSubscriptionProvider extends AIProvider {
  const ChatGPTSubscriptionProvider();
  @override
  String get id => 'chatgpt';
  @override
  String get name => 'ChatGPT 订阅';
  @override
  String get status => '需要在设备上连接 ChatGPT 并确认用量设置';
  @override
  Stream<String> streamReply(AIRequest request) async* {
    if (!request.allowTransfer) {
      throw const ProviderError('请预览并同意本次发送的内容。');
    }
    yield* subscription.send(request.messages, request.context);
  }
}

const providerChoices = <AIProvider>[
  ManualProvider(),
  ChatGPTSubscriptionProvider(),
  GrokSubscriptionProvider(),
  MockProvider(),
];

AIProvider aiProvider(String id) => providerChoices.firstWhere(
  (p) => p.id == id,
  orElse: () => throw const FormatException('未知的 AI 服务。'),
);
