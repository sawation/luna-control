import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:luna_control/v4/siwc/protocol.dart';
import 'package:luna_control/v4/subscription_types.dart';

void main() {
  test('new registration exchanges only the matching state and issued client', () {
    final state = AuthorizationAttempt(port: 8912, hostId: stableHostId());
    final params = state.url.queryParameters;
    expect(state.url.host, 'auth.openai.com');
    expect(params['client_id'], 'dynamic_agent_client');
    expect(params['resource'], 'https://api.openai.com/v1');
    expect(params['redirect_uri'], 'http://127.0.0.1:8912/auth/callback');
    expect(params['code_challenge_method'], 'S256');
    expect(params['code_challenge'], isNot(state.verifier));
    expect(state.nonce, isNot(state.state));

    final callback = state.redirect.replace(
      queryParameters: {
        'state': state.state,
        'code': 'test-code',
        'client_id': 'oaiapp_fixture',
      },
    );
    final form = state.exchange(callback);
    expect(form['code_verifier'], state.verifier);
    expect(form['redirect_uri'], params['redirect_uri']);
    expect(form['client_id'], 'oaiapp_fixture');

    for (final invalid in [
      callback.replace(path: '/another'),
      callback.replace(
        queryParameters: {'state': 'different', 'code': 'test-code'},
      ),
      callback.replace(
        queryParameters: {'state': state.state, 'code': 'test-code'},
      ),
      callback.replace(
        query:
            'state=${state.state}&state=duplicate&code=test-code&client_id=oaiapp_fixture',
      ),
    ]) {
      expect(() => state.exchange(invalid), throwsA(isA<ProviderError>()));
    }
  });

  test('returning registration refuses a substituted client', () {
    final state = AuthorizationAttempt(
      port: 8913,
      hostId: stableHostId(),
      clientId: 'oaiapp_original',
    );
    final callback = state.redirect.replace(
      queryParameters: {'state': state.state, 'code': 'test-code'},
    );
    expect(state.exchange(callback)['client_id'], 'oaiapp_original');
    expect(
      () => state.exchange(
        callback.replace(
          queryParameters: {
            ...callback.queryParameters,
            'client_id': 'oaiapp_different',
          },
        ),
      ),
      throwsA(isA<ProviderError>()),
    );
  });

  test('SSE completes only after an explicit completed event', () async {
    final data = utf8.encode(
      'data: {"type":"response.output_text.delta","delta":"日"}\n\n'
      'data: {"type":"response.completed"}\n\n',
    );
    expect(
      await responseText(
        Stream.fromIterable([data.sublist(0, 51), data.sublist(51)]),
      ).toList(),
      ['日'],
    );
    final truncated = utf8.encode(
      'data: {"type":"response.output_text.delta","delta":"partial"}\n\n',
    );
    await expectLater(
      responseText(Stream.value(truncated)),
      emitsInOrder(['partial', emitsError(isA<ProviderError>())]),
    );
  });
}
