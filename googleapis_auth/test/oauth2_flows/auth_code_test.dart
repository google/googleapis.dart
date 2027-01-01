// Copyright 2021 Google LLC
//
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file or at
// https://developers.google.com/open-source/licenses/bsd

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:googleapis_auth/googleapis_auth.dart';
import 'package:googleapis_auth/src/known_uris.dart';
import 'package:googleapis_auth/src/oauth2_flows/auth_code.dart';
import 'package:googleapis_auth/src/oauth2_flows/authorization_code_grant_manual_flow.dart';
import 'package:googleapis_auth/src/oauth2_flows/authorization_code_grant_server_flow.dart';
import 'package:http/http.dart';
import 'package:test/test.dart';

import '../test_utils.dart';

typedef RequestHandler = Future<Response> Function(Request _);

class CustomAuthEndpoints extends AuthEndpoints {
  @override
  Uri get authorizationEndpoint => Uri.https('example.com', '/auth');

  @override
  Uri get tokenEndpoint => Uri.https('example.com', '/token');
}

final _browserFlowRedirectMatcher = predicate<String>((object) {
  if (object.startsWith('redirect_uri=')) {
    final url = Uri.parse(
      Uri.decodeComponent(object.substring('redirect_uri='.length)),
    );
    expect(url.scheme, 'http');
    expect(url.host, 'localhost');
    return true;
  }
  return false;
});

void main() {
  final clientId = ClientId('id', 'secret');
  final scopes = ['s1', 's2'];
  const authEndpoints = GoogleAuthEndpoints();

  // Validation + Responses from the authorization server.

  RequestHandler successFullResponse({
    required bool manual,
    AuthEndpoints authEndpoints = const GoogleAuthEndpoints(),
  }) => (Request request) async {
    expect(request.method, 'POST');
    expect(request.url, authEndpoints.tokenEndpoint);
    expect(
      request.headers,
      containsPair(
        'content-type',
        startsWith('application/x-www-form-urlencoded'),
      ),
    );

    final pairs = request.body.split('&');
    expect(pairs, hasLength(6));

    expect(
      pairs,
      containsAll([
        'grant_type=authorization_code',
        'code=mycode',
        'client_id=id',
        'client_secret=secret',
        allOf(
          startsWith('code_verifier='),
          hasLength(142), // happens to be the output length as implemented!
        ),
        if (manual) 'redirect_uri=urn%3Aietf%3Awg%3Aoauth%3A2.0%3Aoob',
        if (!manual) _browserFlowRedirectMatcher,
      ]),
    );

    final result = {
      'token_type': 'Bearer',
      'access_token': 'tokendata',
      'expires_in': 3600,
      'refresh_token': 'my-refresh-token',
      'id_token': 'my-id-token',
      'scope': 's1 s2',
    };
    return Response(jsonEncode(result), 200, headers: jsonContentType);
  };

  Future<Response> invalidResponse(Request request) async {
    // Missing expires_in field!
    final result = {
      'token_type': 'Bearer',
      'access_token': 'tokendata',
      'refresh_token': 'my-refresh-token',
      'id_token': 'my-id-token',
    };
    return Response(jsonEncode(result), 200, headers: jsonContentType);
  }

  // Validation functions for user prompt and access credentials.

  void validateAccessCredentials(AccessCredentials credentials) {
    expect(credentials.accessToken.data, 'tokendata');
    expect(credentials.accessToken.type, 'Bearer');
    expect(credentials.scopes, ['s1', 's2']);
    expect(credentials.refreshToken, 'my-refresh-token');
    expect(credentials.idToken, 'my-id-token');
    expectExpiryOneHourFromNow(credentials.accessToken);
  }

  Uri validateUserPromptUri(String url, {bool manual = false}) {
    final uri = Uri.parse(url);
    expect(uri.scheme, googleOauth2AuthorizationEndpoint.scheme);
    expect(uri.authority, googleOauth2AuthorizationEndpoint.authority);
    expect(uri.path, googleOauth2AuthorizationEndpoint.path);
    expect(uri.queryParameters, {
      'client_id': clientId.identifier,
      'response_type': 'code',
      'scope': 's1 s2',
      'redirect_uri': isNotEmpty,
      'code_challenge': hasLength(43),
      'code_challenge_method': 'S256',
      if (!manual) 'state': hasLength(32),
    });

    final redirectUri = Uri.parse(uri.queryParameters['redirect_uri']!);

    if (manual) {
      expect('$redirectUri', 'urn:ietf:wg:oauth:2.0:oob');
    } else {
      expect(uri.queryParameters['state'], isNotNull);
      expect(redirectUri.scheme, 'http');
      expect(redirectUri.host, 'localhost');
    }

    return redirectUri;
  }

  Uri validateUserPromptUriWithCustomEndpoints(
    String url, {
    bool manual = false,
  }) {
    final uri = Uri.parse(url);
    final authEndpoints = CustomAuthEndpoints();
    expect(uri.scheme, authEndpoints.authorizationEndpoint.scheme);
    expect(uri.authority, authEndpoints.authorizationEndpoint.authority);
    expect(uri.path, authEndpoints.authorizationEndpoint.path);
    expect(uri.queryParameters, {
      'client_id': clientId.identifier,
      'response_type': 'code',
      'scope': 's1 s2',
      'redirect_uri': isNotEmpty,
      'code_challenge': hasLength(43),
      'code_challenge_method': 'S256',
      if (!manual) 'state': hasLength(32),
    });

    final redirectUri = Uri.parse(uri.queryParameters['redirect_uri']!);

    if (manual) {
      expect('$redirectUri', 'urn:ietf:wg:oauth:2.0:oob');
    } else {
      expect(uri.queryParameters['state'], isNotNull);
      expect(redirectUri.scheme, 'http');
      expect(redirectUri.host, 'localhost');
    }

    return redirectUri;
  }

  group('Authorization Code Flow', () {
    group('AuthorizationCodeGrantManualFlow', () {
      Future<String> manualUserPrompt(String url) async {
        validateUserPromptUri(url, manual: true);
        return 'mycode';
      }

      Future<String> manualUserPromptWithCustomEndpoints(String url) async {
        validateUserPromptUriWithCustomEndpoints(url, manual: true);
        return 'mycode';
      }

      test('successful run', () async {
        final flow = AuthorizationCodeGrantManualFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(successFullResponse(manual: true), expectClose: false),
          manualUserPrompt,
        );
        validateAccessCredentials(await flow.run());
      });

      test('successful run with custom endpoints', () async {
        final authEndpoints = CustomAuthEndpoints();
        final flow = AuthorizationCodeGrantManualFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(
            successFullResponse(manual: true, authEndpoints: authEndpoints),
            expectClose: false,
          ),
          manualUserPromptWithCustomEndpoints,
        );
        validateAccessCredentials(await flow.run());
      });

      test('throws on user exception', () async {
        // We use a TransportException here for convenience.
        Future<String> manualUserPromptError(String url) =>
            Future.error(TransportException());

        final flow = AuthorizationCodeGrantManualFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(successFullResponse(manual: true), expectClose: false),
          manualUserPromptError,
        );
        await expectLater(flow.run(), throwsA(isTransportException));
      });

      test('throws on transport exception', () async {
        final flow = AuthorizationCodeGrantManualFlow(
          authEndpoints,
          clientId,
          scopes,
          transportFailure,
          manualUserPrompt,
        );
        await expectLater(flow.run(), throwsA(isTransportException));
      });

      test('throws on invalid server response', () async {
        final flow = AuthorizationCodeGrantManualFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(invalidResponse, expectClose: false),
          manualUserPrompt,
        );
        await expectLater(flow.run(), throwsA(isServerRequestFailedException));
      });
    });

    group('AuthorizationCodeGrantServerFlow', () {
      Future<void> callRedirectionEndpoint(Uri authCodeCall) async {
        final ioClient = HttpClient();

        final closeMe = expectAsync0(ioClient.close);

        try {
          final request = await ioClient.getUrl(authCodeCall);
          final response = await request.close();
          await response.drain<void>();
        } finally {
          closeMe();
        }
      }

      Future<(int, String)> callRedirectionEndpointForPage(
        Uri authCodeCall,
      ) async {
        final ioClient = HttpClient();
        try {
          final request = await ioClient.getUrl(authCodeCall);
          final response = await request.close();
          final body = await utf8.decodeStream(response);
          return (response.statusCode, body);
        } finally {
          ioClient.close();
        }
      }

      Future<void> postToRedirectionEndpoint(Uri authCodeCall) async {
        final ioClient = HttpClient();

        final closeMe = expectAsync0(ioClient.close);

        try {
          final request = await ioClient.postUrl(authCodeCall);
          final response = await request.close();
          await response.drain<void>();
        } finally {
          closeMe();
        }
      }

      void userPrompt(String url) {
        final redirectUri = validateUserPromptUri(url);
        final authCodeCall = Uri(
          scheme: redirectUri.scheme,
          host: redirectUri.host,
          port: redirectUri.port,
          path: redirectUri.path,
          queryParameters: {
            'state': Uri.parse(url).queryParameters['state'],
            'code': 'mycode',
          },
        );
        callRedirectionEndpoint(authCodeCall);
      }

      void userPromptInvalidHttpVerb(String url) {
        final redirectUri = validateUserPromptUri(url);
        final authCodeCall = Uri(
          scheme: redirectUri.scheme,
          host: redirectUri.host,
          port: redirectUri.port,
          path: redirectUri.path,
          queryParameters: {
            'state': Uri.parse(url).queryParameters['state'],
            'code': 'mycode',
          },
        );
        postToRedirectionEndpoint(authCodeCall);
      }

      void userPromptNonMatchingState(String url) {
        final redirectUri = validateUserPromptUri(url);
        final authCodeCall = Uri(
          scheme: redirectUri.scheme,
          host: redirectUri.host,
          port: redirectUri.port,
          path: redirectUri.path,
          queryParameters: {'state': 'not-the-right-state', 'code': 'mycode'},
        );
        callRedirectionEndpoint(authCodeCall);
      }

      void userPromptInvalidAuthCodeCallback(String url) {
        final redirectUri = validateUserPromptUri(url);
        final authCodeCall = Uri(
          scheme: redirectUri.scheme,
          host: redirectUri.host,
          port: redirectUri.port,
          path: redirectUri.path,
          queryParameters: {
            'state': Uri.parse(url).queryParameters['state'],
            'error': 'failed to authenticate',
          },
        );
        callRedirectionEndpoint(authCodeCall);
      }

      test('successful run', () async {
        final flow = AuthorizationCodeGrantServerFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(successFullResponse(manual: false), expectClose: false),
          expectAsync1(userPrompt),
        );
        validateAccessCredentials(await flow.run());
      });

      test('throws on transport exception', () async {
        final flow = AuthorizationCodeGrantServerFlow(
          authEndpoints,
          clientId,
          scopes,
          transportFailure,
          expectAsync1(userPrompt),
        );
        await expectLater(flow.run(), throwsA(isTransportException));
      });

      test('throws for non-GET request', () async {
        final flow = AuthorizationCodeGrantServerFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(successFullResponse(manual: false), expectClose: false),
          expectAsync1(userPromptInvalidHttpVerb),
        );
        await expectLater(
          flow.run,
          throwsA(
            isA<AuthorizationCallbackException>().having(
              (e) => e.toString(),
              'message',
              '''AuthorizationCallbackException: Invalid response from server (expected GET request callback, got: POST).''',
            ),
          ),
        );
      });

      test('throws for request with invalid state parameter', () async {
        final flow = AuthorizationCodeGrantServerFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(successFullResponse(manual: false), expectClose: false),
          expectAsync1(userPromptNonMatchingState),
        );
        await expectLater(
          flow.run,
          throwsA(
            isA<AuthorizationCallbackException>().having(
              (e) => e.toString(),
              'message',
              'AuthorizationCallbackException: '
                  'Invalid response from server (state did not match).',
            ),
          ),
        );
      });

      test('throws on invalid server response', () async {
        final flow = AuthorizationCodeGrantServerFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(invalidResponse, expectClose: false),
          expectAsync1(userPrompt),
        );
        await expectLater(flow.run(), throwsA(isServerRequestFailedException));
      });

      test('throws on failed authentication', () async {
        final flow = AuthorizationCodeGrantServerFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(successFullResponse(manual: false), expectClose: false),
          expectAsync1(userPromptInvalidAuthCodeCallback),
        );
        await expectLater(flow.run(), throwsA(isUserConsentException));
      });

      test(
        'serves customErrorPage with status 500 on failed callback',
        () async {
          const errorPage = '<html><body>custom error</body></html>';
          late Future<(int, String)> page;
          void prompt(String url) {
            final redirectUri = validateUserPromptUri(url);
            page = callRedirectionEndpointForPage(
              Uri(
                scheme: redirectUri.scheme,
                host: redirectUri.host,
                port: redirectUri.port,
                path: redirectUri.path,
                queryParameters: {
                  'state': Uri.parse(url).queryParameters['state'],
                  'error': 'access_denied',
                },
              ),
            );
          }

          final flow = AuthorizationCodeGrantServerFlow(
            authEndpoints,
            clientId,
            scopes,
            mockClient(successFullResponse(manual: false), expectClose: false),
            prompt,
            customErrorPage: errorPage,
          );
          await expectLater(flow.run(), throwsA(isUserConsentException));
          expect(await page, (500, errorPage));
        },
      );

      test('serves an empty 500 response without customErrorPage', () async {
        late Future<(int, String)> page;
        void prompt(String url) {
          final redirectUri = validateUserPromptUri(url);
          page = callRedirectionEndpointForPage(
            Uri(
              scheme: redirectUri.scheme,
              host: redirectUri.host,
              port: redirectUri.port,
              path: redirectUri.path,
              queryParameters: {
                'state': Uri.parse(url).queryParameters['state'],
                'error': 'access_denied',
              },
            ),
          );
        }

        final flow = AuthorizationCodeGrantServerFlow(
          authEndpoints,
          clientId,
          scopes,
          mockClient(successFullResponse(manual: false), expectClose: false),
          prompt,
        );
        await expectLater(flow.run(), throwsA(isUserConsentException));
        expect(await page, (500, ''));
      });
    }, testOn: '!browser');

    group('obtainAccessCredentialsViaCodeExchange universeDomain', () {
      test('rejects default GoogleAuthEndpoints for non-default universe', () {
        expect(
          obtainAccessCredentialsViaCodeExchange(
            neverClient,
            clientId,
            'mycode',
            universeDomain: 's3nsapis.fr',
          ),
          throwsArgumentError,
        );
      });

      test('normalizes universeDomain with custom AuthEndpoints', () async {
        final customEndpoints = CustomAuthEndpoints();
        final credentials = await obtainAccessCredentialsViaCodeExchange(
          routeMockClient({
            '${customEndpoints.tokenEndpoint}': (_) => jsonResponse({
              'token_type': 'Bearer',
              'access_token': 'tokendata',
              'expires_in': 3600,
              'refresh_token': 'my-refresh-token',
              'scope': 's1 s2',
            }),
          }, count: 1),
          clientId,
          'mycode',
          authEndpoints: customEndpoints,
          universeDomain: 'S3NSAPIS.FR',
        );
        expect(credentials.universeDomain, 's3nsapis.fr');
        expect(credentials.accessToken.data, 'tokendata');
      });
    });
  });
}
