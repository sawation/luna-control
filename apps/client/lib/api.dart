import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

typedef Json = Map<String, dynamic>;

class ApiException implements Exception {
  final String message;

  const ApiException(this.message);

  @override
  String toString() => message;
}

class LunaApi {
  static const _storage = FlutterSecureStorage();
  static const _sessionKey = 'luna.session';
  final _http = http.Client();
  final _changes = StreamController<void>.broadcast();
  late Uri root;
  Json? _session;
  Future<void>? _refreshing;
  WebSocketChannel? _socket;
  Timer? _reconnect;
  int _connection = 0;
  int _sequence = 0;

  Stream<void> get changes => _changes.stream;
  String? get userId => _session?['user_id'] as String?;

  String newKey() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_sequence++}-${identityHashCode(this)}';

  static Uri get defaultEndpoint {
    const configured = String.fromEnvironment('LUNA_API');
    if (configured.isNotEmpty) return Uri.parse(configured);
    if (kIsWeb) {
      if (Uri.base.port == 7357) return Uri.parse('http://localhost:8000');
      return Uri.parse(Uri.base.origin);
    }
    return Uri.parse(
      defaultTargetPlatform == TargetPlatform.android
          ? 'http://10.0.2.2:8000'
          : 'http://127.0.0.1:8000',
    );
  }

  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    root =
        Uri.tryParse(prefs.getString('luna.endpoint') ?? '') ?? defaultEndpoint;
    if (!root.hasAuthority) root = defaultEndpoint;
    try {
      final raw = await _storage.read(key: _sessionKey);
      if (raw != null) _session = jsonDecode(raw) as Json;
    } catch (_) {
      _session = null;
    }
    if (_session != null) connect();
  }

  Future<void> configure(String endpoint) async {
    final parsed = Uri.tryParse(endpoint.trim());
    if (parsed == null ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        !['http', 'https'].contains(parsed.scheme) ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        !['', '/'].contains(parsed.path)) {
      throw const ApiException('请输入服务器地址，例如 https://luna.example.com');
    }
    final normalized = Uri.parse(parsed.origin);
    if (root != normalized) await clearSession();
    root = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('luna.endpoint', root.toString());
  }

  Uri resolve(String path) => root.resolve(path);

  Future<void> _save(Json session) async {
    _session = session;
    try {
      await _storage.write(key: _sessionKey, value: jsonEncode(session));
    } catch (_) {
      // A browser without persistent storage can still use the current session.
    }
  }

  Future<void> signIn({
    required String email,
    required String password,
    required bool register,
  }) async {
    final response = await request(
      register ? '/auth/register' : '/auth/login',
      method: 'POST',
      data: {'email': email, 'password': password},
      anonymous: true,
    );
    await _save(response as Json);
    connect();
  }

  Future<void> clearSession() async {
    _session = null;
    _connection++;
    _reconnect?.cancel();
    unawaited(_socket?.sink.close());
    _socket = null;
    try {
      await _storage.delete(key: _sessionKey);
    } catch (_) {
      // In-memory sign out still applies.
    }
    _changes.add(null);
  }

  Future<void> signOut() async {
    try {
      await request('/auth/logout', method: 'POST');
    } finally {
      await clearSession();
    }
  }

  Future<void> _refresh() {
    return _refreshing ??= _renew().whenComplete(() => _refreshing = null);
  }

  Future<void> _renew() async {
    final previous = _session;
    if (previous == null) throw const ApiException('请先登录');
    try {
      final renewed = await request(
        '/auth/refresh',
        method: 'POST',
        data: {'refresh_token': previous['refresh_token']},
        anonymous: true,
      );
      if (identical(_session, previous)) await _save(renewed as Json);
    } on ApiException {
      if (identical(_session, previous)) await clearSession();
      rethrow;
    }
  }

  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Json? data,
    bool anonymous = false,
  }) async {
    final response = await _send(() {
      final request = http.Request(method, resolve('/api$path'));
      if (data != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(data);
      }
      return request;
    }, anonymous: anonymous);
    return _read(response);
  }

  Future<Json> upload(String fileName, Uint8List bytes) async {
    final extension = fileName.split('.').last.toLowerCase();
    final subtype = switch (extension) {
      'jpg' || 'jpeg' => 'jpeg',
      'png' || 'webp' => extension,
      _ => throw const ApiException('请选择 JPEG、PNG 或 WebP 图片'),
    };
    if (bytes.length > 8 * 1024 * 1024) throw const ApiException('图片不得超过 8 MB');
    final response = await _send(
      () =>
          http.MultipartRequest('POST', resolve('/api/attachments'))
            ..files.add(
              http.MultipartFile.fromBytes(
                'file',
                bytes,
                filename: fileName,
                contentType: MediaType('image', subtype),
              ),
            ),
    );
    return _read(response) as Json;
  }

  Future<http.Response> _send(
    http.BaseRequest Function() create, {
    bool anonymous = false,
  }) async {
    Future<http.Response> send() async {
      final request = create();
      if (!anonymous && _session != null) {
        request.headers['Authorization'] =
            'Bearer ${_session!['access_token']}';
      }
      try {
        return await _http
            .send(request)
            .then(http.Response.fromStream)
            .timeout(const Duration(seconds: 20));
      } on TimeoutException {
        throw const ApiException('请求超时，请检查服务器连接');
      } on http.ClientException {
        throw const ApiException('无法访问服务器，请检查地址和网络');
      }
    }

    final used = _session;
    final response = await send();
    if (response.statusCode != 401 || anonymous || used == null) {
      return response;
    }
    if (identical(used, _session)) await _refresh();
    return send();
  }

  dynamic _read(http.Response response) {
    if (response.statusCode == 204) return null;
    dynamic data;
    try {
      data = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const ApiException('服务器响应格式无效');
    }
    if (response.statusCode >= 400) {
      final detail = data is Json ? data['detail'] : null;
      throw ApiException(detail is String ? detail : '请求未完成，请检查输入');
    }
    return data;
  }

  void connect() {
    _reconnect?.cancel();
    unawaited(_socket?.sink.close());
    final current = ++_connection;
    unawaited(_open(current));
  }

  Future<void> _open(int current) async {
    final token = _session?['access_token'];
    if (token == null) return;
    WebSocketChannel? channel;
    try {
      final address = resolve('/api/live')
          .replace(scheme: root.scheme == 'https' ? 'wss' : 'ws');
      channel = WebSocketChannel.connect(address);
      _socket = channel;
      await channel.ready.timeout(const Duration(seconds: 8));
      if (current != _connection) return;
      channel.sink.add(jsonEncode({'access_token': token}));
      await for (final raw in channel.stream) {
        if (current != _connection) break;
        final frame = jsonDecode(raw as String);
        if (frame['type'] == 'changed' || frame['type'] == 'ready') {
          _changes.add(null);
        }
      }
      if (channel.closeCode == 4401 && current == _connection) await _refresh();
    } catch (_) {
      // REST remains available if the live connection is temporarily down.
    } finally {
      unawaited(channel?.sink.close());
      if (current == _connection && _session != null) {
        _reconnect = Timer(const Duration(seconds: 4), connect);
      }
    }
  }

  void dispose() {
    _connection++;
    _reconnect?.cancel();
    unawaited(_socket?.sink.close());
    unawaited(_changes.close());
    _http.close();
  }
}
