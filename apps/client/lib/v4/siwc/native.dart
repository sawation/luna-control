import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:jose/jose.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../subscription_types.dart';
import 'protocol.dart';

final Subscription subscription = SiwcSubscription();

class SiwcSubscription implements Subscription {
  static const _storage = FlutterSecureStorage();
  static const _storageKey = 'luna.siwc.accounts.v1';
  static const _permissionKey = 'luna.siwc.host.v1';
  static const _discovery = '$issuer/.well-known/openid-configuration';
  static const _token = '$issuer$tokenPath';
  final _confirmed = <String>{};
  final _activeStreams = <http.Client>{};

  void _stopStreams() {
    for (final client in _activeStreams) {
      client.close();
    }
    _activeStreams.clear();
  }

  Future<void> _serial = Future.value();

  @override
  bool get supported => Platform.isAndroid || Platform.isWindows;
  @override
  bool get confirmed => _confirmed.isNotEmpty;

  Future<T> _locked<T>(Future<T> Function() operation) {
    if (!supported) {
      return Future.error(const ProviderError('此平台没有启用 ChatGPT 系统授权。'));
    }
    final result = _serial.then((_) async {
      final support = await getApplicationSupportDirectory();
      await support.create(recursive: true);
      final file = await File('${support.path}/siwc.lock')
          .open(mode: FileMode.append);
      try {
        await file.lock(FileLock.blockingExclusive);
        return await operation();
      } finally {
        await file.close();
      }
    });
    _serial = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Map<String, dynamic>> _read() async {
    final state = await _storage.read(key: _storageKey);
    return state == null
        ? {'records': <String, dynamic>{}}
        : _object(jsonDecode(state));
  }

  Future<void> _write(Map<String, dynamic> state) =>
      _storage.write(key: _storageKey, value: jsonEncode(state));

  Map<String, dynamic> _object(Object? data) {
    if (data is! Map<String, dynamic>) {
      throw const ProviderError('ChatGPT 响应格式无效。');
    }
    return data;
  }

  Map<String, dynamic> _records(Map<String, dynamic> state) =>
      _object(state['records']);
  Map<String, dynamic> _active(Map<String, dynamic> state) {
    final record = _records(state)[state['active']];
    if (record == null) throw const ProviderError('请先连接一个 ChatGPT 账号。');
    return _object(record);
  }

  Future<http.Response> _request(
    String uri, {
    Map<String, String>? form,
    String? token,
  }) async {
    final client = http.Client();
    try {
      final request = http.Request(
        form == null ? 'GET' : 'POST',
        Uri.parse(uri),
      )..followRedirects = false;
      if (form != null) request.bodyFields = form;
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
      return await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 25));
    } on http.ClientException {
      throw const ProviderError('ChatGPT 连接失败，请检查网络后重试。');
    } on TimeoutException {
      throw const ProviderError('连接 ChatGPT 超时，请稍后重试。');
    } finally {
      client.close();
    }
  }

  ProviderError _failure(int status) => switch (status) {
    401 => const ProviderError('ChatGPT 授权已过期或撤销，请重新连接。'),
    402 ||
    429 => const ProviderError('ChatGPT 当前额度不可用或请求频率受限。请在 ChatGPT 用量中查看。'),
    403 => const ProviderError('ChatGPT 账号或工作区未授权此操作。'),
    _ => ProviderError('ChatGPT 请求失败（HTTP $status）。'),
  };

  Future<Map<String, dynamic>> _json(
    String uri, {
    Map<String, String>? form,
    String? token,
  }) async {
    final response = await _request(uri, form: form, token: token);
    if (response.statusCode != 200) throw _failure(response.statusCode);
    return _object(jsonDecode(response.body));
  }

  String _trustedAuthEndpoint(Object? value) {
    final url = value is String ? Uri.tryParse(value) : null;
    if (url == null ||
        url.origin != issuer ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        url.hasQuery) {
      throw const ProviderError('官方授权配置中的地址无法验证。');
    }
    return url.toString();
  }

  @override
  Future<List<AccountChoice>> accounts() => _locked(() async {
    final records = _records(await _read());
    return [
      for (final entry in records.entries)
        AccountChoice(
          entry.key,
          _object(entry.value)['label'] as String,
          _object(entry.value)['refresh'] != null,
        ),
    ];
  });

  @override
  Future<String?> activeId() =>
      _locked(() async => (await _read())['active'] as String?);

  @override
  Future<void> signIn({String? clientId}) => _locked(() async {
    final state = await _read();
    final records = _records(state);
    final previous = clientId == null ? null : _object(records[clientId]);
    var host = await _storage.read(key: _permissionKey);
    if (host == null) {
      host = stableHostId();
      await _storage.write(key: _permissionKey, value: host);
    }
    final listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final attempt = AuthorizationAttempt(
      port: listener.port,
      hostId: host,
      clientId: clientId,
      tokenHint: previous?['identity'] as String?,
      loginHint: previous?['email'] as String?,
    );
    final callback = Completer<Uri>();
    final requests = listener.listen((request) async {
      request.response.headers.set('Cache-Control', 'no-store');
      final matches =
          request.method == 'GET' && attempt.recognizes(request.uri);
      request.response.statusCode = matches ? 200 : 404;
      request.response.write(
        matches
            ? 'Return to Luna Control to finish sign-in.'
            : 'Invalid callback.',
      );
      await request.response.close();
      if (matches && !callback.isCompleted) callback.complete(request.uri);
    });
    Map<String, String> form;
    try {
      if (!await launchUrl(attempt.url, mode: LaunchMode.externalApplication)) {
        throw const ProviderError('无法打开系统浏览器。');
      }
      final uri = await callback.future.timeout(
        const Duration(minutes: 4),
        onTimeout: () => throw const ProviderError('ChatGPT 授权等待超时。'),
      );
      form = attempt.exchange(uri);
    } finally {
      await requests.cancel();
      await listener.close(force: true);
    }
    final issued = form['client_id']!;
    final tokens = await _json(_token, form: form);
    final identity = tokens['id_token'];
    if (identity is! String ||
        identity.length > 20000 ||
        identity.split('.').length != 3) {
      throw const ProviderError('ChatGPT 返回的身份凭据无效。');
    }
    final configuration = await _json(_discovery);
    final jwks = await _json(_trustedAuthEndpoint(configuration['jwks_uri']));
    final keys = JsonWebKeyStore()..addKeySet(JsonWebKeySet.fromJson(jwks));
    final jwt = await JsonWebToken.decodeAndVerify(
      identity,
      keys,
      allowedArguments: ['RS256'],
    );
    final claims = jwt.claims;
    final subject = claims.subject;
    final audience = claims.audience ?? [];
    final known =
        (previous ??
        _object(records[issued] ?? <String, dynamic>{}))['subject'];
    if (claims.issuer?.toString() != issuer ||
        !audience.contains(issued) ||
        (audience.length > 1 && claims['azp'] != issued) ||
        claims.expiry?.isAfter(DateTime.now()) != true ||
        (claims.notBefore?.isAfter(DateTime.now()) ?? false) ||
        claims['nonce'] != attempt.nonce ||
        subject == null ||
        subject.isEmpty ||
        (known is String && known != subject)) {
      throw const ProviderError('ChatGPT 身份验证失败。');
    }
    final email = claims['email'] is String ? claims['email'] : null;
    final exchange = _tokens(tokens, requireScope: true);
    records[issued] = {
      ...exchange,
      'subject': subject,
      'label': email ?? 'ChatGPT 账号',
      'email': email,
      'identity': identity,
      'model': null,
      'effort': null,
    };
    _stopStreams();
    _confirmed.remove(issued);
    state['active'] = issued;
    await _write(state);
  });

  Map<String, dynamic> _tokens(
    Map<String, dynamic> response, {
    required bool requireScope,
  }) {
    if (response['access_token'] is! String ||
        (response['access_token'] as String).isEmpty ||
        response['refresh_token'] is! String ||
        (response['refresh_token'] as String).isEmpty ||
        response['expires_in'] is! int ||
        (response['expires_in'] as int) < 1 ||
        response['token_type'] is! String ||
        (response['token_type'] as String).toLowerCase() != 'bearer') {
      throw const ProviderError('ChatGPT 返回的会话不完整。');
    }
    final raw = response['scope'];
    if ((requireScope || raw != null) &&
        (raw is! String || !raw.split(' ').contains(usageScope))) {
      throw const ProviderError('此账号未授予订阅用量权限。');
    }
    return {
      'access': response['access_token'],
      'refresh': response['refresh_token'],
      'expires':
          DateTime.now().millisecondsSinceEpoch +
          (response['expires_in'] as int) * 1000,
    };
  }

  Future<String> _validToken(Map<String, dynamic> state) async {
    final active = _active(state);
    final id = state['active'] as String;
    if (active['refresh'] is! String) {
      throw const ProviderError('请先重新连接 ChatGPT。');
    }
    if ((active['expires'] as int) >
        DateTime.now().millisecondsSinceEpoch + 90000) {
      return active['access'] as String;
    }
    final response = await _json(
      _token,
      form: {
        'grant_type': 'refresh_token',
        'client_id': id,
        'refresh_token': active['refresh'] as String,
        'resource': resource,
      },
    );
    active.addAll(_tokens(response, requireScope: false));
    await _write(state);
    return active['access'] as String;
  }

  @override
  Future<void> select(String id) => _locked(() async {
    final state = await _read();
    if (!_records(state).containsKey(id)) {
      throw const ProviderError('找不到该 ChatGPT 账号。');
    }
    _stopStreams();
    state['active'] = id;
    _confirmed.clear();
    await _write(state);
  });

  @override
  Future<bool> signOut() => _locked(() async {
    final state = await _read();
    final record = _active(state);
    final id = state['active'] as String;
    _stopStreams();
    _confirmed.remove(id);
    var revoked = false;
    final token = record['refresh'];
    if (token is String) {
      try {
        final configuration = await _json(_discovery);
        final path = _trustedAuthEndpoint(configuration['revocation_endpoint']);
        revoked =
            (await _request(
              path,
              form: {
                'token': token,
                'token_type_hint': 'refresh_token',
                'client_id': id,
              },
            )).statusCode ==
            200;
      } catch (_) {
        revoked = false;
      }
    }
    for (final field in [
      'access',
      'refresh',
      'identity',
      'expires',
      'model',
      'effort',
    ]) {
      record.remove(field);
    }
    state.remove('active');
    await _write(state);
    return revoked;
  });

  Future<List<ModelChoice>> _models(Map<String, dynamic> state) async {
    final response = await _json(
      '$resource/models',
      token: await _validToken(state),
    );
    final models = response['models'];
    if (models is! List) throw const ProviderError('无法读取 ChatGPT 的可用模型。');
    return [
      for (final model in models.whereType<Map>())
        if (model['visibility'] == 'list' && model['slug'] is String)
          ModelChoice(
            model['slug'] as String,
            model['display_name'] as String? ?? model['slug'] as String,
            [
              for (final effort
                  in (model['supported_reasoning_levels'] as List? ?? [])
                      .whereType<Map>())
                if (effort['effort'] is String) effort['effort'] as String,
            ],
          ),
    ];
  }

  @override
  Future<List<ModelChoice>> models() =>
      _locked(() async => _models(await _read()));

  @override
  Future<(String?, String?)> selection() => _locked(() async {
    final state = await _read();
    if (state['active'] == null) return (null, null);
    final record = _active(state);
    return (record['model'] as String?, record['effort'] as String?);
  });

  @override
  Future<void> selectModel(String id, String? effort) => _locked(() async {
    final state = await _read();
    final selected = (await _models(state))
        .where((model) => model.id == id)
        .firstOrNull;
    if (selected == null ||
        (effort != null && !selected.efforts.contains(effort))) {
      throw const ProviderError('该模型或推理强度当前不可用。');
    }
    final active = _active(state);
    active['model'] = id;
    active['effort'] = effort;
    await _write(state);
  });

  @override
  Future<void> confirmPlanOnly(bool value) => _locked(() async {
    final state = await _read();
    final id = state['active'] as String?;
    if (id == null) throw const ProviderError('请先连接 ChatGPT。');
    if (value) {
      _confirmed.add(id);
    } else {
      _stopStreams();
      _confirmed.remove(id);
    }
  });

  @override
  Stream<String> send(
    List<Map<String, String>> messages,
    Map<String, dynamic> context,
  ) async* {
    final ready = await _locked(() async {
      final state = await _read();
      if (!_confirmed.contains(state['active'])) {
        throw const ProviderError('请先在设置中确认已限制 ChatGPT credits。');
      }
      final record = _active(state);
      final model = record['model'] as String?;
      if (model == null) throw const ProviderError('请先选择可用的 ChatGPT 模型。');
      final token = await _validToken(state);
      final client = http.Client();
      _activeStreams.add(client);
      return (
        token: token,
        model: model,
        effort: record['effort'] as String?,
        client: client,
      );
    });
    final client = ready.client;
    try {
      final request = http.Request('POST', Uri.parse('$resource/responses'))
        ..followRedirects = false
        ..headers.addAll({
          'Content-Type': 'application/json',
          'Authorization': 'Bearer ${ready.token}',
        })
        ..body = jsonEncode({
          'model': ready.model,
          'stream': true,
          'store': false,
          if (ready.effort != null) 'reasoning': {'effort': ready.effort},
          'input': [
            if (context.isNotEmpty)
              {
                'role': 'user',
                'content': 'Luna Control 本地对话背景：${jsonEncode(context)}',
              },
            ...messages,
          ],
        });
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 25));
      if (response.statusCode != 200) throw _failure(response.statusCode);
      yield* responseText(response.stream);
    } on http.ClientException {
      throw const ProviderError('ChatGPT 网络错误，原消息已保留。');
    } on TimeoutException {
      throw const ProviderError('ChatGPT 连接超时，原消息已保留。');
    } finally {
      _activeStreams.remove(client);
      client.close();
    }
  }
}
