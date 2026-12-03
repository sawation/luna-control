import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../subscription_types.dart';

const issuer = 'https://auth.openai.com';
const resource = 'https://api.openai.com/v1';
const scope =
    'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct';
const usageScope = 'chatgpt.tokens.use.direct';
const authorizePath = '/api/accounts/authorize';
const tokenPath = '/api/accounts/oauth/token';
const callbackPath = '/auth/callback';
const _dynamicClient = 'dynamic_agent_client';

String secureNonce() {
  final random = Random.secure();
  return base64Url
      .encode(List.generate(32, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

String stableHostId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return 'urn:uuid:${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class AuthorizationAttempt {
  AuthorizationAttempt({
    required this.port,
    required this.hostId,
    this.clientId,
    this.tokenHint,
    this.loginHint,
  }) : state = secureNonce(),
       nonce = secureNonce(),
       verifier = secureNonce();

  final int port;
  final String hostId, state, nonce, verifier;
  final String? clientId, tokenHint, loginHint;

  Uri get redirect =>
      Uri(scheme: 'http', host: '127.0.0.1', port: port, path: callbackPath);

  Uri get url => Uri.parse('$issuer$authorizePath').replace(
    queryParameters: {
      'client_id': clientId ?? _dynamicClient,
      if (clientId == null) 'agent_name_hint': 'Luna Control',
      'ext_agent_host_id': hostId,
      if (tokenHint != null) 'id_token_hint': tokenHint,
      if (loginHint != null) 'login_hint': loginHint,
      'response_type': 'code',
      'redirect_uri': redirect.toString(),
      'scope': scope,
      'resource': resource,
      'state': state,
      'nonce': nonce,
      'code_challenge_method': 'S256',
      'code_challenge': base64Url
          .encode(sha256.convert(ascii.encode(verifier)).bytes)
          .replaceAll('=', ''),
    },
  );

  bool recognizes(Uri uri) =>
      uri.path == callbackPath &&
      uri.queryParametersAll['state']?.length == 1 &&
      uri.queryParameters['state'] == state;

  Map<String, String> exchange(Uri callback) {
    if (!recognizes(callback)) throw const ProviderError('本次授权回调无效。');
    if (callback.queryParameters.containsKey('error')) {
      throw const ProviderError('ChatGPT 授权已取消或被拒绝。');
    }
    final parameters = callback.queryParametersAll;
    final issued = parameters['client_id']?.singleOrNull;
    final code = parameters['code']?.singleOrNull;
    final client = issued ?? clientId;
    if (code == null ||
        code.isEmpty ||
        code.length > 4096 ||
        client == null ||
        !RegExp(r'^oaiapp_[A-Za-z0-9_-]{1,200}$').hasMatch(client) ||
        (clientId != null && clientId != client) ||
        (parameters['client_id']?.length ?? 0) > 1) {
      throw const ProviderError('ChatGPT 注册或授权回调不完整。');
    }
    return {
      'grant_type': 'authorization_code',
      'client_id': client,
      'code': code,
      'code_verifier': verifier,
      'redirect_uri': redirect.toString(),
      'resource': resource,
    };
  }
}

Stream<String> responseText(Stream<List<int>> bytes) async* {
  final data = <String>[];
  var length = 0;
  await for (final line
      in bytes
          .timeout(const Duration(seconds: 45))
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
    if (line.startsWith('data:')) {
      final value = line.substring(5).trimLeft();
      length += value.length;
      if (length > 2 * 1024 * 1024) {
        throw const ProviderError('ChatGPT 流式事件过大。');
      }
      data.add(value);
      continue;
    }
    if (line.isNotEmpty || data.isEmpty) continue;
    final raw = data.join('\n');
    length = 0;
    data.clear();
    if (raw == '[DONE]') break;
    final event = jsonDecode(raw);
    if (event is! Map) throw const ProviderError('ChatGPT 返回了无效的流式事件。');
    switch (event['type']) {
      case 'response.output_text.delta':
        if (event['delta'] is String) yield event['delta'] as String;
      case 'response.completed':
        return;
      case 'response.failed' || 'response.incomplete' || 'error':
        throw const ProviderError('ChatGPT 未完成这次回复，请检查额度或稍后重试。');
    }
  }
  throw const ProviderError('ChatGPT 回复连接提前结束，原消息已保留。');
}
