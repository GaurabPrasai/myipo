import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myipo/models/account.dart';
import 'package:myipo/models/ipo.dart';
import 'package:myipo/services/ipo_api_service.dart';

Account _account({
  String id = 'acc-1',
  String dpClientId = '146',
  String username = '00123456',
  String password = 'secret-password',
  String demat = '1301120000123456',
  String boid = '00123456',
  bool isVerified = true,
  bool passwordExpired = false,
  bool accountExpired = false,
  bool dematExpired = false,
}) =>
    Account(
      id: id,
      name: 'Test Holder',
      boid: boid,
      demat: demat,
      dpClientId: dpClientId,
      dpName: 'Test Capital',
      username: username,
      crn: 'CRN123',
      pin: '1234',
      password: password,
      isActive: true,
      isVerified: isVerified,
      passwordExpired: passwordExpired,
      accountExpired: accountExpired,
      dematExpired: dematExpired,
    );

Ipo _ipo({String id = '900'}) => Ipo(
  id: id,
  companyName: 'Mock Hydropower Ltd',
  symbol: 'MHL',
  type: 'IPO',
  openDate: DateTime(2026, 12, 1),
  closeDate: DateTime(2026, 12, 30),
  sharePrice: 100,
  minShares: 10,
  status: 'open',
);

http.Response _json(
  Object body, {
  int status = 200,
  Map<String, String> headers = const {},
}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8', ...headers},
    );

void main() {
  group('IpoApiService RAM token cache', () {
    test('reuses token within 2.5 min TTL and refreshes after expiry', () async {
      var now = DateTime(2026, 12, 22, 12, 0, 0);
      var authCalls = 0;

      final service = IpoApiService(
        now: () => now,
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/meroShare/auth/')) {
            authCalls++;
            return _json(
              {'passwordExpired': false},
              headers: {'authorization': 'jwt-$authCalls'},
            );
          }
          if (request.url.path.endsWith('/companyShare/applicableIssue/')) {
            return _json({'object': <Object>[]});
          }
          return http.Response('unexpected ${request.url}', 404);
        }),
      );

      final account = _account();
      await service.fetchOpenIpos(account: account);
      expect(authCalls, 1);

      // Still inside 2.5-minute (150,000 ms) TTL window.
      now = now.add(const Duration(seconds: 149));
      await service.fetchOpenIpos(account: account);
      expect(authCalls, 1);

      // At/past 2.5-minute TTL -> re-authenticates.
      now = now.add(const Duration(seconds: 1));
      await service.fetchOpenIpos(account: account);
      expect(authCalls, 2);
    });

    test('isolates tokens per account and respects invalidate/clear', () async {
      var authCalls = 0;
      final seenAuthHeaders = <String?>[];

      final service = IpoApiService(
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/meroShare/auth/')) {
            authCalls++;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            return _json(
              <String, Object>{},
              headers: {'authorization': 'tok-${body['username']}-$authCalls'},
            );
          }
          if (request.url.path.endsWith('/companyShare/applicableIssue/')) {
            seenAuthHeaders.add(request.headers['Authorization']);
            return _json({'object': <Object>[]});
          }
          return http.Response('unexpected ${request.url}', 404);
        }),
      );

      final a1 = _account(id: '1', username: 'user1');
      final a2 = _account(id: '2', username: 'user2');

      await service.fetchOpenIpos(account: a1);
      await service.fetchOpenIpos(account: a2);
      await service.fetchOpenIpos(account: a1);
      expect(authCalls, 2);
      expect(seenAuthHeaders, ['tok-user1-1', 'tok-user2-2', 'tok-user1-1']);

      service.invalidateToken(a1);
      await service.fetchOpenIpos(account: a1);
      expect(authCalls, 3);

      service.clearAllTokens();
      await service.fetchOpenIpos(account: a2);
      expect(authCalls, 4);
    });
  });

  group('IpoApiService expiry flags', () {
    test('propagates expiry flags and blocks applyIpo early', () async {
      final calledPaths = <String>[];
      Map<String, bool>? capturedFlags;

      final service = IpoApiService(
        wafRetryDelay: Duration.zero,
        onExpiryFlags: (
          account, {
          required bool passwordExpired,
          required bool accountExpired,
          required bool dematExpired,
        }) async {
          capturedFlags = {
            'passwordExpired': passwordExpired,
            'accountExpired': accountExpired,
            'dematExpired': dematExpired,
          };
        },
        client: MockClient((request) async {
          calledPaths.add(request.url.path);
          if (request.url.path.endsWith('/meroShare/auth/')) {
            return _json(
              {
                'passwordExpired': true,
                'accountExpired': false,
                'dematExpired': true,
              },
              headers: {'authorization': 'jwt-expired'},
            );
          }
          return http.Response('should not be called: ${request.url.path}', 500);
        }),
      );

      final result = await service.applyIpo(account: _account(), ipo: _ipo());

      expect(result.success, isFalse);
      expect(result.errorCode, 'password_expired');
      expect(result.message, contains('MeroShare password'));
      expect(result.message, contains('DEMAT account'));
      expect(calledPaths, ['/api/meroShare/auth/']);
      expect(capturedFlags, {
        'passwordExpired': true,
        'accountExpired': false,
        'dematExpired': true,
      });
    });

    test('detects accountExpired independently', () async {
      final service = IpoApiService(
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/meroShare/auth/')) {
            return _json(
              {
                'passwordExpired': false,
                'accountExpired': true,
                'dematExpired': false,
              },
              headers: {'authorization': 'jwt-acct-exp'},
            );
          }
          return http.Response('unexpected', 500);
        }),
      );

      final result = await service.applyIpo(account: _account(), ipo: _ipo());

      expect(result.success, isFalse);
      expect(result.errorCode, 'account_expired');
      expect(result.message, contains('MeroShare account expired'));
    });
  });

  group('IpoApiService WAF handling', () {
    test('retries once on WAF HTML and succeeds when second response is JSON', () async {
      var authAttempts = 0;
      final service = IpoApiService(
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/meroShare/auth/')) {
            authAttempts++;
            if (authAttempts == 1) {
              return http.Response(
                '<html><head><title>Request Rejected</title></head>'
                '<body>tspd challenge</body></html>',
                403,
              );
            }
            return _json(
              <String, Object>{},
              headers: {'authorization': 'jwt-ok'},
            );
          }
          if (request.url.path.endsWith('/companyShare/applicableIssue/')) {
            return _json({'object': <Object>[]});
          }
          return http.Response('unexpected', 404);
        }),
      );

      final issues = await service.fetchOpenIpos(account: _account());
      expect(issues, isEmpty);
      expect(authAttempts, 2);
    });

    test('throws WafChallengeException after repeated WAF HTML', () async {
      var authAttempts = 0;
      final service = IpoApiService(
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          authAttempts++;
          return http.Response(
            '<html><body>Request Rejected by go.cdsc</body></html>',
            403,
          );
        }),
      );

      await expectLater(
        () => service.fetchOpenIpos(account: _account()),
        throwsA(isA<WafChallengeException>()),
      );
      expect(authAttempts, 2);
    });
  });

  group('IpoApiService.checkResult', () {
    test('parses MeroShare ALLOTED spelling and receivedKitta', () async {
      final service = IpoApiService(
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          if (request.url.path.endsWith('/meroShare/auth/')) {
            return _json(
              <String, Object>{},
              headers: {'authorization': 'jwt-res'},
            );
          }
          if (request.url.path.endsWith('/applicantForm/active/search/')) {
            return _json({
              'object': [
                {'companyShareId': 900, 'applicantFormId': 555},
              ],
            });
          }
          if (request.url.path.endsWith('/applicantForm/report/detail/555')) {
            return _json({
              'statusName': 'ALLOTED',
              'receivedKitta': 10,
            });
          }
          return http.Response('unexpected ${request.url.path}', 404);
        }),
      );

      final result = await service.checkResult(
        account: _account(),
        ipo: _ipo(id: '900'),
      );

      expect(result.isAllotted, isTrue);
      expect(result.allottedShares, 10);
      expect(result.status, 'allotted');
    });

    test('skips active/search when applicantFormId is supplied', () async {
      final calledPaths = <String>[];
      final service = IpoApiService(
        wafRetryDelay: Duration.zero,
        client: MockClient((request) async {
          calledPaths.add(request.url.path);
          if (request.url.path.endsWith('/meroShare/auth/')) {
            return _json(
              <String, Object>{},
              headers: {'authorization': 'jwt-fast'},
            );
          }
          if (request.url.path.endsWith('/applicantForm/report/detail/777')) {
            return _json({
              'statusName': 'NOT_ALLOTED',
              'receivedKitta': 0,
            });
          }
          return http.Response('unexpected ${request.url.path}', 404);
        }),
      );

      final result = await service.checkResult(
        account: _account(),
        ipo: _ipo(id: '900'),
        applicantFormId: '777',
      );

      expect(result.isAllotted, isFalse);
      expect(result.allottedShares, isNull);
      expect(result.status, 'not_allotted');
      expect(
        calledPaths.any((p) => p.contains('active/search')),
        isFalse,
      );
      expect(
        calledPaths,
        contains('/api/meroShare/applicantForm/report/detail/777'),
      );
    });

    test(
      'classifies statusName spellings, letter cases, and non-final values',
      () async {
        final cases = <({
          Object? statusName,
          String expectedStatus,
          bool expectedAllotted,
          bool expectedPending,
          int? expectedShares,
          String? expectedMessage,
        })>[
          (
            statusName: 'ALLOTED',
            expectedStatus: 'allotted',
            expectedAllotted: true,
            expectedPending: false,
            expectedShares: 10,
            expectedMessage: null,
          ),
          (
            statusName: 'Alloted',
            expectedStatus: 'allotted',
            expectedAllotted: true,
            expectedPending: false,
            expectedShares: 10,
            expectedMessage: null,
          ),
          (
            statusName: 'Allotted',
            expectedStatus: 'allotted',
            expectedAllotted: true,
            expectedPending: false,
            expectedShares: 10,
            expectedMessage: null,
          ),
          (
            statusName: 'NOT_ALLOTED',
            expectedStatus: 'not_allotted',
            expectedAllotted: false,
            expectedPending: false,
            expectedShares: null,
            expectedMessage: null,
          ),
          (
            statusName: 'Not Allotted',
            expectedStatus: 'not_allotted',
            expectedAllotted: false,
            expectedPending: false,
            expectedShares: null,
            expectedMessage: null,
          ),
          (
            statusName: 'rejected',
            expectedStatus: 'not_allotted',
            expectedAllotted: false,
            expectedPending: false,
            expectedShares: null,
            expectedMessage: 'Application was rejected.',
          ),
          (
            statusName: 'BLOCKED_APPROVE',
            expectedStatus: 'pending',
            expectedAllotted: false,
            expectedPending: true,
            expectedShares: null,
            expectedMessage:
                'No result in MeroShare yet (status: BLOCKED_APPROVE).',
          ),
          (
            statusName: '',
            expectedStatus: 'pending',
            expectedAllotted: false,
            expectedPending: true,
            expectedShares: null,
            expectedMessage: 'No result in MeroShare yet.',
          ),
          (
            statusName: null,
            expectedStatus: 'pending',
            expectedAllotted: false,
            expectedPending: true,
            expectedShares: null,
            expectedMessage: 'No result in MeroShare yet.',
          ),
        ];

        for (final c in cases) {
          final service = IpoApiService(
            wafRetryDelay: Duration.zero,
            client: MockClient((request) async {
              if (request.url.path.endsWith('/meroShare/auth/')) {
                return _json(
                  <String, Object>{},
                  headers: {'authorization': 'jwt-case'},
                );
              }
              if (request.url.path.endsWith('/applicantForm/report/detail/777')) {
                return _json({
                  'statusName': c.statusName,
                  'receivedKitta': 10,
                });
              }
              return http.Response('unexpected ${request.url.path}', 404);
            }),
          );

          final result = await service.checkResult(
            account: _account(),
            ipo: _ipo(id: '900'),
            applicantFormId: '777',
          );

          expect(
            result.status,
            c.expectedStatus,
            reason: 'statusName=${c.statusName}',
          );
          expect(
            result.isAllotted,
            c.expectedAllotted,
            reason: 'statusName=${c.statusName}',
          );
          expect(
            result.isPending,
            c.expectedPending,
            reason: 'statusName=${c.statusName}',
          );
          expect(
            result.allottedShares,
            c.expectedShares,
            reason: 'statusName=${c.statusName}',
          );
          if (c.expectedMessage != null) {
            expect(
              result.message,
              c.expectedMessage,
              reason: 'statusName=${c.statusName}',
            );
          }
        }
      },
    );

    test('parses string receivedKitta only when allotted', () async {
      IpoApiService serviceWith(String statusName, String kitta) =>
          IpoApiService(
            wafRetryDelay: Duration.zero,
            client: MockClient((request) async {
              if (request.url.path.endsWith('/meroShare/auth/')) {
                return _json(
                  <String, Object>{},
                  headers: {'authorization': 'jwt-kitta'},
                );
              }
              if (request.url.path.endsWith('/applicantForm/report/detail/777')) {
                return _json({
                  'statusName': statusName,
                  'receivedKitta': kitta,
                });
              }
              return http.Response('unexpected ${request.url.path}', 404);
            }),
          );

      final allotted = await serviceWith('Allotted', '15').checkResult(
        account: _account(),
        ipo: _ipo(id: '900'),
        applicantFormId: '777',
      );
      expect(allotted.isAllotted, isTrue);
      expect(allotted.status, 'allotted');
      expect(allotted.allottedShares, 15);

      final notAllotted = await serviceWith('NOT_ALLOTED', '15').checkResult(
        account: _account(),
        ipo: _ipo(id: '900'),
        applicantFormId: '777',
      );
      expect(notAllotted.isAllotted, isFalse);
      expect(notAllotted.status, 'not_allotted');
      expect(notAllotted.allottedShares, isNull);
    });

    test(
      'finds older application via migrated search and migrated detail',
      () async {
        final calledPaths = <String>[];
        Map<String, dynamic>? migratedBody;

        final service = IpoApiService(
          wafRetryDelay: Duration.zero,
          client: MockClient((request) async {
            calledPaths.add(request.url.path);
            if (request.url.path.endsWith('/meroShare/auth/')) {
              return _json(
                <String, Object>{},
                headers: {'authorization': 'jwt-old'},
              );
            }
            if (request.url.path.endsWith('/applicantForm/active/search/')) {
              return _json({'object': <Object>[]});
            }
            if (request.url.path.endsWith(
              '/meroShare/migrated/applicantForm/search/',
            )) {
              expect(request.method, 'POST');
              migratedBody = jsonDecode(request.body) as Map<String, dynamic>;
              return _json({
                'object': [
                  {'companyShareId': 900, 'applicantFormId': 888},
                ],
              });
            }
            if (request.url.path.endsWith(
              '/meroShare/migrated/applicantForm/report/888',
            )) {
              expect(request.method, 'GET');
              return _json({
                'statusName': 'Allotted',
                'receivedKitta': '20',
              });
            }
            return http.Response('unexpected ${request.url.path}', 404);
          }),
        );

        final result = await service.checkResult(
          account: _account(),
          ipo: _ipo(id: '900'),
        );

        expect(result.status, 'allotted');
        expect(result.isAllotted, isTrue);
        expect(result.isPending, isFalse);
        expect(result.allottedShares, 20);
        expect(
          calledPaths,
          contains('/api/meroShare/migrated/applicantForm/search/'),
        );
        expect(
          calledPaths,
          contains('/api/meroShare/migrated/applicantForm/report/888'),
        );
        expect(migratedBody, isNotNull);
        expect(migratedBody!['page'], 1);
        expect(migratedBody!['size'], 200);
        expect(migratedBody!['searchRoleViewConstants'], 'VIEW');
        expect(migratedBody!['filterFieldParams'], isA<List<Object?>>());
        expect(migratedBody!['filterDateParams'], [
          {
            'key': 'appliedDate',
            'condition': '',
            'alias': '',
            'value': '',
          },
        ]);
      },
    );

    test(
      'returns not_applied without message when not in active or older list',
      () async {
        final service = IpoApiService(
          wafRetryDelay: Duration.zero,
          client: MockClient((request) async {
            if (request.url.path.endsWith('/meroShare/auth/')) {
              return _json(
                <String, Object>{},
                headers: {'authorization': 'jwt-none'},
              );
            }
            if (request.url.path.endsWith('/applicantForm/active/search/')) {
              return _json({'object': <Object>[]});
            }
            if (request.url.path.endsWith(
              '/meroShare/migrated/applicantForm/search/',
            )) {
              return _json({'object': <Object>[]});
            }
            return http.Response('unexpected ${request.url.path}', 404);
          }),
        );

        final result = await service.checkResult(
          account: _account(),
          ipo: _ipo(id: '900'),
        );

        expect(result.status, 'not_applied');
        expect(result.isAllotted, isFalse);
        expect(result.isPending, isFalse);
        expect(result.allottedShares, isNull);
        expect(result.message, isNull);
      },
    );

    test(
      'returns not_applied with message when older search fails',
      () async {
        final service = IpoApiService(
          wafRetryDelay: Duration.zero,
          client: MockClient((request) async {
            if (request.url.path.endsWith('/meroShare/auth/')) {
              return _json(
                <String, Object>{},
                headers: {'authorization': 'jwt-old-err'},
              );
            }
            if (request.url.path.endsWith('/applicantForm/active/search/')) {
              return _json({'object': <Object>[]});
            }
            if (request.url.path.endsWith(
              '/meroShare/migrated/applicantForm/search/',
            )) {
              return http.Response('Server error', 500);
            }
            return http.Response('unexpected ${request.url.path}', 404);
          }),
        );

        final result = await service.checkResult(
          account: _account(),
          ipo: _ipo(id: '900'),
        );

        expect(result.status, 'not_applied');
        expect(result.isAllotted, isFalse);
        expect(result.isPending, isFalse);
        expect(
          result.message,
          'No recent application found. Older ones could not be checked.',
        );
      },
    );

    test(
      'skipActiveSearch makes no active request and checks older list',
      () async {
        final calledPaths = <String>[];
        final service = IpoApiService(
          wafRetryDelay: Duration.zero,
          client: MockClient((request) async {
            calledPaths.add(request.url.path);
            if (request.url.path.endsWith('/meroShare/auth/')) {
              return _json(
                <String, Object>{},
                headers: {'authorization': 'jwt-skip'},
              );
            }
            if (request.url.path.endsWith(
              '/meroShare/migrated/applicantForm/search/',
            )) {
              return _json({
                'object': [
                  {'companyShareId': 900, 'applicantFormId': 889},
                ],
              });
            }
            if (request.url.path.endsWith(
              '/meroShare/migrated/applicantForm/report/889',
            )) {
              return _json({
                'statusName': 'BLOCKED_APPROVE',
                'receivedKitta': 0,
              });
            }
            return http.Response('unexpected ${request.url.path}', 404);
          }),
        );

        final result = await service.checkResult(
          account: _account(),
          ipo: _ipo(id: '900'),
          skipActiveSearch: true,
        );

        expect(
          calledPaths.any((p) => p.contains('active/search')),
          isFalse,
        );
        expect(
          calledPaths,
          contains('/api/meroShare/migrated/applicantForm/search/'),
        );
        expect(result.status, 'pending');
        expect(result.isPending, isTrue);
        expect(
          result.message,
          'No result in MeroShare yet (status: BLOCKED_APPROVE).',
        );
      },
    );

    test(
      'returns error without checking older list when active search fails',
      () async {
        final calledPaths = <String>[];
        final service = IpoApiService(
          wafRetryDelay: Duration.zero,
          client: MockClient((request) async {
            calledPaths.add(request.url.path);
            if (request.url.path.endsWith('/meroShare/auth/')) {
              return _json(
                <String, Object>{},
                headers: {'authorization': 'jwt-act-err'},
              );
            }
            if (request.url.path.endsWith('/applicantForm/active/search/')) {
              return http.Response('Server error', 500);
            }
            return http.Response('unexpected ${request.url.path}', 404);
          }),
        );

        final result = await service.checkResult(
          account: _account(),
          ipo: _ipo(id: '900'),
        );

        expect(result.status, 'error');
        expect(result.isAllotted, isFalse);
        expect(result.isPending, isFalse);
        expect(
          calledPaths.any((p) => p.contains('migrated/applicantForm/search')),
          isFalse,
        );
      },
    );
  });
}
