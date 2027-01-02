import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_log_sanitizer.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_prompt_context.dart';
import 'package:money_tracker_app/services/cloud_ai_consent_service.dart';
import 'package:money_tracker_app/services/gemini_ai_service.dart';
import 'package:money_tracker_app/services/gemini_transport.dart';

class _MemKeyStorage implements AiKeyValueStorage {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({required String key}) async => values.remove(key);
}

class _MemConsentStore implements CloudAiConsentStore {
  final Map<String, bool> values = <String, bool>{};

  @override
  Future<bool?> readBool(String key) async => values[key];

  @override
  Future<void> writeBool(String key, bool value) async => values[key] = value;

  @override
  Future<void> deleteKey(String key) async => values.remove(key);
}

class _MockGeminiHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.Request req, int callIndex) handler;
  final List<http.Request> requests = <http.Request>[];

  _MockGeminiHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    final idx = requests.length;
    requests.add(req);
    final resp = await handler(req, idx);
    return http.StreamedResponse(
      Stream<List<int>>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: req,
    );
  }
}

http.Response _okGeminiResponse(String text) {
  final payload = {
    'candidates': [
      {
        'content': {
          'parts': [
            {'text': text},
          ],
        },
      },
    ],
  };
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Map<String, dynamic> _samplePayload() => <String, dynamic>{
  'contents': [
    {
      'role': 'user',
      'parts': [
        {'text': 'xin chào'},
      ],
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secretKey = 'AIzaSyTransportTestSecretKey12345';

  final config = AiConfigService();
  final consent = CloudAiConsentService();
  final gemini = GeminiAiService();
  final capturedLogs = <String>[];
  late bool isOnline;

  Future<void> enableFullCloudAccess({
    String uid = 'uid_transport_test',
    CloudAiFeature feature = CloudAiFeature.chat,
    String apiKey = secretKey,
  }) async {
    SessionManager.instance.activate(uid);
    await config.init();
    await config.setEngineMode(AiConfigService.engineModeCloud);
    await config.setApiKey(apiKey);
    await consent.grant(feature);
    isOnline = true;
  }

  setUp(() {
    capturedLogs.clear();
    isOnline = true;
    SessionManager.instance.end();
    config.configureForTesting(storage: _MemKeyStorage());
    consent.configureForTesting(store: _MemConsentStore());
    AiLogSanitizer.setLogSinkForTesting(capturedLogs.add);
    gemini.setHttpClientForTesting(null);
    gemini.setOnlineProviderForTesting(() => isOnline);
    gemini.setContextProvidersForTesting(
      financialContextProvider: () async => '',
      promptContextProvider: (now) async => AiPromptContext.empty(now),
    );
    gemini.clearHistory();
  });

  tearDown(() {
    AiLogSanitizer.setLogSinkForTesting(null);
    gemini.setHttpClientForTesting(null);
    gemini.setOnlineProviderForTesting(null);
    gemini.setContextProvidersForTesting();
    gemini.clearHistory();
    SessionManager.instance.end();
    config.resetForTesting();
    consent.resetForTesting();
  });

  group('GeminiTransport - Single HTTP boundary & testConnection', () {
    test(
      'chỉ duy nhất lib/services/gemini_transport.dart tham chiếu host Gemini API',
      () {
        final libDir = Directory('lib');
        final matchingFiles = <String>[];
        for (final entity in libDir.listSync(recursive: true)) {
          if (entity is File && entity.path.endsWith('.dart')) {
            final content = entity.readAsStringSync();
            if (content.contains('generativelanguage.googleapis.com')) {
              matchingFiles.add(entity.path.replaceAll('\\', '/'));
            }
          }
        }
        expect(matchingFiles, equals(['lib/services/gemini_transport.dart']));
      },
    );

    test(
      'inject http.Client qua constructor: đúng URI, header x-goog-api-key, không query string',
      () async {
        await enableFullCloudAccess();
        final mockClient = _MockGeminiHttpClient((req, idx) async {
          return _okGeminiResponse('OK_FROM_TRANSPORT');
        });
        final transport = GeminiTransport(
          client: mockClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => isOnline,
        );

        final resp = await transport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'transport_unit',
          candidateModels: const [GeminiTransport.primaryModel],
        );

        expect(resp.isSuccess, isTrue);
        expect(resp.text, 'OK_FROM_TRANSPORT');
        expect(mockClient.requests, hasLength(1));
        final req = mockClient.requests.single;
        expect(req.url.host, 'generativelanguage.googleapis.com');
        expect(
          req.url.path,
          '/v1beta/models/${GeminiTransport.primaryModel}:generateContent',
        );
        expect(req.url.query, isEmpty);
        expect(req.headers['x-goog-api-key'], secretKey);
        expect(req.headers['Content-Type'], 'application/json');
      },
    );

    test(
      'testConnection giữ nguyên hành vi: không đòi consent/mode, failover 3 model, log sanitized',
      () async {
        // Chưa đăng nhập, đang Local mode, chưa có consent -> customApiKey vẫn test được
        final mockClient = _MockGeminiHttpClient((req, idx) async {
          if (idx == 0) {
            return http.Response('{"error":"quota $secretKey"}', 429);
          }
          if (idx == 1) {
            throw SocketException('Failed lookup ?key=$secretKey');
          }
          return _okGeminiResponse('Pong');
        });

        final transport = GeminiTransport(
          client: mockClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => false,
        );

        expect(await transport.testConnection(), isFalse);
        expect(mockClient.requests, isEmpty);

        expect(
          await transport.testConnection(customApiKey: secretKey),
          isTrue,
        );
        expect(mockClient.requests, hasLength(3));
        expect(
          mockClient.requests[0].url.path,
          contains(GeminiTransport.primaryModel),
        );
        expect(
          mockClient.requests[1].url.path,
          contains(GeminiTransport.fallbackModel),
        );
        expect(
          mockClient.requests[2].url.path,
          contains(GeminiTransport.secondaryFallbackModel),
        );
        for (final req in mockClient.requests) {
          expect(req.url.query, isEmpty);
          expect(req.headers['x-goog-api-key'], secretKey);
        }

        final logs = capturedLogs.join('\n');
        expect(logs, contains('op=test_connection'));
        expect(logs, contains('cid=corr_'));
        expect(logs, isNot(contains(secretKey)));
      },
    );
  });

  group('GeminiTransport - Pre-attempt gate trước MỖI attempt (5 điều kiện)', () {
    test('chặn ngay từ attempt 1 (0 HTTP) khi thiếu bất kỳ điều kiện nào', () async {
      final mockClient = _MockGeminiHttpClient((req, idx) async {
        fail('Không được gọi HTTP khi pre-attempt check fail');
      });
      final transport = GeminiTransport(
        client: mockClient,
        configService: config,
        consentService: consent,
        isOnlineProvider: () => isOnline,
      );

      // 1. Unauthenticated
      var res = await transport.generateContent(
        bodyPayload: _samplePayload(),
        feature: CloudAiFeature.chat,
        operation: 'pre_gate',
        candidateModels: const [GeminiTransport.primaryModel],
      );
      expect(res.denialReason, CloudAiAccessDenialReason.unauthenticated);

      // 2. Local mode
      SessionManager.instance.activate('uid_pre_gate');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeLocal);
      res = await transport.generateContent(
        bodyPayload: _samplePayload(),
        feature: CloudAiFeature.chat,
        operation: 'pre_gate',
        candidateModels: const [GeminiTransport.primaryModel],
      );
      expect(res.denialReason, CloudAiAccessDenialReason.localModeActive);

      // 3. Consent OFF
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey(secretKey);
      res = await transport.generateContent(
        bodyPayload: _samplePayload(),
        feature: CloudAiFeature.chat,
        operation: 'pre_gate',
        candidateModels: const [GeminiTransport.primaryModel],
      );
      expect(res.denialReason, CloudAiAccessDenialReason.consentNotGranted);

      // 4. Offline
      await consent.grant(CloudAiFeature.chat);
      isOnline = false;
      res = await transport.generateContent(
        bodyPayload: _samplePayload(),
        feature: CloudAiFeature.chat,
        operation: 'pre_gate',
        candidateModels: const [GeminiTransport.primaryModel],
      );
      expect(res.denialReason, CloudAiAccessDenialReason.offline);

      // 5. Missing API key
      isOnline = true;
      await config.clearApiKey();
      res = await transport.generateContent(
        bodyPayload: _samplePayload(),
        feature: CloudAiFeature.chat,
        operation: 'pre_gate',
        candidateModels: const [GeminiTransport.primaryModel],
      );
      expect(res.denialReason, CloudAiAccessDenialReason.missingApiKey);

      expect(mockClient.requests, isEmpty);
    });

    test(
      'chặn trước attempt 2 (retry SocketException) khi mất mạng, thu hồi consent, đổi mode, đổi UID hoặc xóa key',
      () async {
        Future<GeminiTransportResponse> runRetryScenario(
          Future<void> Function() mutateBetweenAttempts,
        ) async {
          await enableFullCloudAccess(uid: 'uid_retry_gate');
          final mockClient = _MockGeminiHttpClient((req, idx) async {
            if (idx == 0) {
              await mutateBetweenAttempts();
              throw const SocketException('Simulated transient disconnect');
            }
            fail('Không được gửi attempt retry thứ 2 sau khi gate bị vô hiệu hóa');
          });
          final transport = GeminiTransport(
            client: mockClient,
            configService: config,
            consentService: consent,
            isOnlineProvider: () => isOnline,
          );
          final res = await transport.generateContent(
            bodyPayload: _samplePayload(),
            feature: CloudAiFeature.chat,
            operation: 'retry_gate',
            candidateModels: const [
              GeminiTransport.primaryModel,
              GeminiTransport.fallbackModel,
            ],
            retryPolicy: const GeminiRetryPolicy.nluCompatibility(
              retryDelay: Duration.zero,
            ),
          );
          expect(mockClient.requests, hasLength(1));
          return res;
        }

        // Mất mạng trước retry -> chặn ở pre-attempt 2 với offline
        final offlineRes = await runRetryScenario(() async {
          isOnline = false;
        });
        expect(offlineRes.denialReason, CloudAiAccessDenialReason.offline);

        // Thu hồi consent trước retry
        final consentRes = await runRetryScenario(() async {
          await consent.revoke(CloudAiFeature.chat);
        });
        expect(
          consentRes.denialReason,
          CloudAiAccessDenialReason.consentNotGranted,
        );

        // Đổi sang Local mode trước retry
        final modeRes = await runRetryScenario(() async {
          await config.setEngineMode(AiConfigService.engineModeLocal);
        });
        expect(modeRes.denialReason, CloudAiAccessDenialReason.localModeActive);

        // Đổi UID/epoch trước retry
        final uidRes = await runRetryScenario(() async {
          SessionManager.instance.beginSwitch();
          SessionManager.instance.activate('uid_other_account');
        });
        expect(uidRes.denialReason, CloudAiAccessDenialReason.unauthenticated);

        // Xóa API key trước retry
        final keyRes = await runRetryScenario(() async {
          await config.clearApiKey();
        });
        expect(keyRes.denialReason, CloudAiAccessDenialReason.missingApiKey);
      },
    );

    test(
      'chặn trước failover model thứ 2 khi mất mạng sau 503 ở model thứ 1',
      () async {
        await enableFullCloudAccess();
        final mockClient = _MockGeminiHttpClient((req, idx) async {
          if (idx == 0) {
            // Mất mạng sau khi nhận 503 từ model 1 -> không được failover sang model 2
            isOnline = false;
            return http.Response('{"error":"unavailable"}', 503);
          }
          fail('Không được failover sang model thứ 2 khi đang offline');
        });
        final transport = GeminiTransport(
          client: mockClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => isOnline,
        );

        final res = await transport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'failover_offline_gate',
          candidateModels: const [
            GeminiTransport.primaryModel,
            GeminiTransport.fallbackModel,
          ],
          retryPolicy: const GeminiRetryPolicy.nluCompatibility(
            retryDelay: Duration.zero,
          ),
        );

        expect(res.isDenied, isTrue);
        expect(res.denialReason, CloudAiAccessDenialReason.offline);
        expect(mockClient.requests, hasLength(1));
      },
    );
  });

  group('GeminiTransport - Post-response gate & không bỏ response vì mất mạng', () {
    test(
      'sau response: hủy phản hồi nếu mất consent, đổi mode, đổi UID/epoch hoặc mất key trong lúc đang bay',
      () async {
        Future<GeminiTransportResponse> runInFlightMutation(
          Future<void> Function() mutateInFlight,
        ) async {
          await enableFullCloudAccess(uid: 'uid_post_gate');
          final started = Completer<void>();
          final release = Completer<http.Response>();

          final mockClient = _MockGeminiHttpClient((req, idx) async {
            if (!started.isCompleted) started.complete();
            return release.future;
          });
          final transport = GeminiTransport(
            client: mockClient,
            configService: config,
            consentService: consent,
            isOnlineProvider: () => isOnline,
          );

          final future = transport.generateContent(
            bodyPayload: _samplePayload(),
            feature: CloudAiFeature.chat,
            operation: 'post_gate',
            candidateModels: const [GeminiTransport.primaryModel],
          );
          await started.future;
          await mutateInFlight();
          release.complete(_okGeminiResponse('SECRET_RESPONSE_MUST_DROP'));

          final res = await future;
          expect(res.isSuccess, isFalse);
          expect(res.text, isNull);
          return res;
        }

        // 1. Revoke consent
        final r1 = await runInFlightMutation(() async {
          await consent.revoke(CloudAiFeature.chat);
        });
        expect(r1.denialReason, CloudAiAccessDenialReason.consentNotGranted);

        // 2. Switch to Local mode
        final r2 = await runInFlightMutation(() async {
          await config.setEngineMode(AiConfigService.engineModeLocal);
        });
        expect(r2.denialReason, CloudAiAccessDenialReason.localModeActive);

        // 3. UID/epoch changed
        final r3 = await runInFlightMutation(() async {
          SessionManager.instance.beginSwitch();
          SessionManager.instance.activate('uid_post_gate_other');
        });
        expect(r3.denialReason, CloudAiAccessDenialReason.unauthenticated);

        // 4. API key cleared
        final r4 = await runInFlightMutation(() async {
          await config.clearApiKey();
        });
        expect(r4.denialReason, CloudAiAccessDenialReason.missingApiKey);
      },
    );

    test(
      'sau response: KHÔNG bỏ phản hồi hợp lệ chỉ vì thiết bị mất mạng trong lúc chờ response (Transport + GeminiAiService)',
      () async {
        // 1. Kiểm thử trực tiếp trên GeminiTransport
        await enableFullCloudAccess(uid: 'uid_offline_after_resp');
        final started = Completer<void>();
        final release = Completer<http.Response>();

        final mockClient = _MockGeminiHttpClient((req, idx) async {
          if (!started.isCompleted) started.complete();
          return release.future;
        });
        final transport = GeminiTransport(
          client: mockClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => isOnline,
        );

        final transportFuture = transport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'offline_after_resp',
          candidateModels: const [GeminiTransport.primaryModel],
        );
        await started.future;
        // Mất mạng ngay khi request đã gửi xong và response sắp về
        isOnline = false;
        release.complete(_okGeminiResponse('VALID_RESPONSE_DESPITE_OFFLINE'));

        final transportRes = await transportFuture;
        expect(transportRes.isSuccess, isTrue);
        expect(transportRes.isDenied, isFalse);
        expect(transportRes.text, 'VALID_RESPONSE_DESPITE_OFFLINE');

        // 2. Kiểm thử end-to-end qua GeminiAiService (chat, OCR, voice, advice)
        await enableFullCloudAccess(
          uid: 'uid_offline_e2e',
          feature: CloudAiFeature.chat,
        );
        await consent.grant(CloudAiFeature.receiptOcr);
        await consent.grant(CloudAiFeature.voice);

        // 2a. parseNaturalLanguage
        isOnline = true;
        gemini.setHttpClientForTesting(
          _MockGeminiHttpClient((req, idx) async {
            isOnline = false;
            return _okGeminiResponse(
              '{"actionType":"generalChat","reply":"PHAN_HOI_CHAT_VAN_GIU","needs_amount":false,"transactions":[]}',
            );
          }),
        );
        final chatRes = await gemini.parseNaturalLanguage('xin chào cloud');
        expect(chatRes.isSuccess, isTrue);
        expect(chatRes.aiReply, 'PHAN_HOI_CHAT_VAN_GIU');

        // 2b. parseReceiptImage
        isOnline = true;
        gemini.setHttpClientForTesting(
          _MockGeminiHttpClient((req, idx) async {
            isOnline = false;
            return _okGeminiResponse(
              '{"actionType":"recordTransaction","reply":"OCR_VAN_GIU","needs_amount":false,"transactions":[]}',
            );
          }),
        );
        final ocrRes = await gemini.parseReceiptImage(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]),
        );
        expect(ocrRes.isSuccess, isTrue);
        expect(ocrRes.aiReply, 'OCR_VAN_GIU');

        // 2c. transcribeAudioWithResult
        isOnline = true;
        gemini.setHttpClientForTesting(
          _MockGeminiHttpClient((req, idx) async {
            isOnline = false;
            return _okGeminiResponse('Ăn phở bò 50k');
          }),
        );
        final voiceRes = await gemini.transcribeAudioWithResult(
          Uint8List.fromList(List<int>.filled(4096, 3)),
        );
        expect(voiceRes.isDenied, isFalse);
        expect(voiceRes.text, 'Ăn phở bò 50k');

        // 2d. askFinancialAdvice
        isOnline = true;
        gemini.setHttpClientForTesting(
          _MockGeminiHttpClient((req, idx) async {
            isOnline = false;
            return _okGeminiResponse('Lời khuyên tài chính vẫn giữ nguyên');
          }),
        );
        final adviceRes = await gemini.askFinancialAdvice('Nên tiết kiệm gì?');
        expect(adviceRes, 'Lời khuyên tài chính vẫn giữ nguyên');
      },
    );
  });

  group('GeminiTransport - Error classification, timeout & failover', () {
    test(
      '401 dừng ngay không failover, TimeoutException failover sang model tiếp theo và log đã sanitize',
      () async {
        await enableFullCloudAccess();

        // 401 -> không failover
        final authClient = _MockGeminiHttpClient((req, idx) async {
          return http.Response('{"error":"invalid key $secretKey"}', 401);
        });
        final authTransport = GeminiTransport(
          client: authClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
        );
        final authRes = await authTransport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'auth_check',
          candidateModels: const [
            GeminiTransport.primaryModel,
            GeminiTransport.fallbackModel,
          ],
          retryPolicy: const GeminiRetryPolicy.nluCompatibility(
            retryDelay: Duration.zero,
          ),
        );
        expect(authRes.isSuccess, isFalse);
        expect(authRes.errorKind, AiErrorKind.auth);
        expect(authRes.error?.type, GeminiTransportErrorType.unauthenticated);
        expect(authClient.requests, hasLength(1));

        // 403 -> tách riêng forbidden và không failover
        final forbiddenClient = _MockGeminiHttpClient((req, idx) async {
          return http.Response('{"error":"api disabled $secretKey"}', 403);
        });
        final forbiddenTransport = GeminiTransport(
          client: forbiddenClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
        );
        final forbiddenRes = await forbiddenTransport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'forbidden_check',
          candidateModels: const [
            GeminiTransport.primaryModel,
            GeminiTransport.fallbackModel,
          ],
          retryPolicy: const GeminiRetryPolicy.nluCompatibility(
            retryDelay: Duration.zero,
          ),
        );
        expect(forbiddenRes.isSuccess, isFalse);
        expect(forbiddenRes.error?.type, GeminiTransportErrorType.forbidden);
        expect(forbiddenRes.error?.statusCode, 403);
        expect(forbiddenClient.requests, hasLength(1));

        // Timeout ở model 1 -> failover sang model 2 thành công
        final timeoutClient = _MockGeminiHttpClient((req, idx) async {
          if (idx == 0) {
            throw TimeoutException(
              'Timed out https://generativelanguage.googleapis.com?key=$secretKey',
            );
          }
          return _okGeminiResponse('OK_AFTER_TIMEOUT');
        });
        final timeoutTransport = GeminiTransport(
          client: timeoutClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
        );
        final timeoutRes = await timeoutTransport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'timeout_check',
          candidateModels: const [
            GeminiTransport.primaryModel,
            GeminiTransport.fallbackModel,
          ],
          retryPolicy: const GeminiRetryPolicy.nluCompatibility(
            retryDelay: Duration.zero,
          ),
        );
        expect(timeoutRes.isSuccess, isTrue);
        expect(timeoutRes.text, 'OK_AFTER_TIMEOUT');
        expect(timeoutRes.modelUsed, GeminiTransport.fallbackModel);
        expect(timeoutClient.requests, hasLength(2));

        final allLogs = capturedLogs.join('\n');
        expect(allLogs, contains('kind=auth'));
        expect(allLogs, contains('kind=timeout'));
        expect(allLogs, contains('elapsedMs='));
        expect(allLogs, contains('cid=corr_'));
        expect(allLogs, isNot(contains(secretKey)));
        expect(allLogs, isNot(contains('?key=')));
      },
    );

    test(
      'typed error mapping đầy đủ cho 400, 401, 403, 404, 429, 5xx và empty/malformed response',
      () async {
        await enableFullCloudAccess();

        final statusCases = <int, GeminiTransportErrorType>{
          400: GeminiTransportErrorType.invalidRequest,
          401: GeminiTransportErrorType.unauthenticated,
          403: GeminiTransportErrorType.forbidden,
          404: GeminiTransportErrorType.modelNotFound,
          429: GeminiTransportErrorType.rateLimited,
          500: GeminiTransportErrorType.serverUnavailable,
          503: GeminiTransportErrorType.serverUnavailable,
        };

        for (final entry in statusCases.entries) {
          final client = _MockGeminiHttpClient((req, idx) async {
            return http.Response('{"error":"code ${entry.key}"}', entry.key);
          });
          final transport = GeminiTransport(
            client: client,
            configService: config,
            consentService: consent,
            isOnlineProvider: () => true,
            delayProvider: (_) async {},
          );
          final res = await transport.generateContent(
            bodyPayload: _samplePayload(),
            feature: CloudAiFeature.chat,
            operation: 'typed_status_${entry.key}',
            candidateModels: const [GeminiTransport.primaryModel],
            retryPolicy: const GeminiRetryPolicy(
              maxAttemptsPerModel: 1,
              maxTotalAttempts: 1,
              failoverOnRateLimit: false,
              failoverOnServerError: false,
              failoverOnNotFound: false,
              failoverOnBadRequest: false,
            ),
          );
          expect(res.isSuccess, isFalse);
          expect(res.error?.type, entry.value, reason: 'HTTP ${entry.key}');
          expect(res.error?.statusCode, entry.key);
          expect(res.error?.correlationId, startsWith('corr_'));
          expect(res.error?.userMessage, isNotEmpty);
        }

        // Empty candidates
        final emptyClient = _MockGeminiHttpClient((req, idx) async {
          return http.Response('{"candidates":[]}', 200);
        });
        final emptyRes =
            await GeminiTransport(
              client: emptyClient,
              configService: config,
              consentService: consent,
              isOnlineProvider: () => true,
            ).generateContent(
              bodyPayload: _samplePayload(),
              feature: CloudAiFeature.chat,
              operation: 'empty_candidates',
              candidateModels: const [GeminiTransport.primaryModel],
              retryPolicy: const GeminiRetryPolicy.standard(),
            );
        expect(emptyRes.isSuccess, isFalse);
        expect(
          emptyRes.error?.type,
          GeminiTransportErrorType.emptyOrInvalidResponse,
        );

        // Malformed JSON
        final badJsonClient = _MockGeminiHttpClient((req, idx) async {
          return http.Response('{not-valid-json', 200);
        });
        final badJsonRes =
            await GeminiTransport(
              client: badJsonClient,
              configService: config,
              consentService: consent,
              isOnlineProvider: () => true,
            ).generateContent(
              bodyPayload: _samplePayload(),
              feature: CloudAiFeature.chat,
              operation: 'malformed_json',
              candidateModels: const [GeminiTransport.primaryModel],
              retryPolicy: const GeminiRetryPolicy.standard(),
            );
        expect(badJsonRes.isSuccess, isFalse);
        expect(
          badJsonRes.error?.type,
          GeminiTransportErrorType.emptyOrInvalidResponse,
        );
      },
    );

    test(
      '429 đọc Retry-After (giây & HTTP-date), clamp hữu hạn và standard policy không failover sang model khác',
      () async {
        await enableFullCloudAccess();

        final fixedNow = DateTime.utc(2027, 1, 2, 6, 0, 0);
        expect(
          GeminiTransport.parseRetryAfter('7', now: fixedNow),
          const Duration(seconds: 7),
        );
        expect(
          GeminiTransport.parseRetryAfter(
            HttpDate.format(fixedNow.add(const Duration(seconds: 12))),
            now: fixedNow,
          ),
          const Duration(seconds: 12),
        );
        expect(
          GeminiTransport.parseRetryAfter('-5', now: fixedNow),
          Duration.zero,
        );
        expect(GeminiTransport.parseRetryAfter('invalid', now: fixedNow), isNull);

        // 1. 429 với Retry-After dạng số giây (quá lớn -> bị clamp theo maxRetryAfter), retry đúng model hiện tại
        final recordedDelays = <Duration>[];
        final retryAfterClient = _MockGeminiHttpClient((req, idx) async {
          if (idx == 0) {
            return http.Response(
              '{"error":"rate_limited"}',
              429,
              headers: {'retry-after': '120'},
            );
          }
          return _okGeminiResponse('OK_AFTER_RETRY_AFTER');
        });
        final transport = GeminiTransport(
          client: retryAfterClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
          delayProvider: (d) async => recordedDelays.add(d),
          clockProvider: () => fixedNow,
        );

        final okRes = await transport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'retry_after_seconds',
          candidateModels: const [
            GeminiTransport.primaryModel,
            GeminiTransport.fallbackModel,
          ],
          retryPolicy: const GeminiRetryPolicy.standard(
            maxAttemptsPerModel: 2,
            maxRetryAfter: Duration(seconds: 15),
          ),
        );
        expect(okRes.isSuccess, isTrue);
        expect(okRes.text, 'OK_AFTER_RETRY_AFTER');
        expect(recordedDelays, equals([const Duration(seconds: 15)]));
        expect(retryAfterClient.requests, hasLength(2));
        expect(
          retryAfterClient.requests[1].url.path,
          contains(GeminiTransport.primaryModel),
        );

        // 2. 429 liên tục với HTTP-date: standard policy không failover sang model thứ 2 và trả về retryAfter typed
        recordedDelays.clear();
        final httpDateHeader = HttpDate.format(
          fixedNow.add(const Duration(seconds: 9)),
        );
        final quotaExhaustedClient = _MockGeminiHttpClient((req, idx) async {
          return http.Response(
            '{"error":"quota_exhausted"}',
            429,
            headers: {'Retry-After': httpDateHeader},
          );
        });
        final quotaTransport = GeminiTransport(
          client: quotaExhaustedClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
          delayProvider: (d) async => recordedDelays.add(d),
          clockProvider: () => fixedNow,
        );

        final errRes = await quotaTransport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'retry_after_http_date',
          candidateModels: const [
            GeminiTransport.primaryModel,
            GeminiTransport.fallbackModel,
          ],
          retryPolicy: const GeminiRetryPolicy.standard(maxAttemptsPerModel: 2),
        );
        expect(errRes.isSuccess, isFalse);
        expect(errRes.error?.type, GeminiTransportErrorType.rateLimited);
        expect(errRes.error?.retryAfter, const Duration(seconds: 9));
        expect(recordedDelays, equals([const Duration(seconds: 9)]));
        // Chỉ thử model 1 (2 lần), KHÔNG failover sang fallbackModel với cùng quota
        expect(quotaExhaustedClient.requests, hasLength(2));
        expect(
          quotaExhaustedClient.requests.every(
            (r) => r.url.path.contains(GeminiTransport.primaryModel),
          ),
          isTrue,
        );
      },
    );

    test(
      'backoff mũ hữu hạn bị giới hạn trần và không bao giờ retry vô hạn',
      () async {
        await enableFullCloudAccess();

        const policy = GeminiRetryPolicy(
          maxAttemptsPerModel: 99, // bị clamp về hardCapAttemptsPerModel (5)
          maxTotalAttempts: 99, // bị clamp về hardCapTotalAttempts (12)
          initialBackoff: Duration(milliseconds: 100),
          maxBackoff: Duration(milliseconds: 350),
          retryOnServerError: true,
          failoverOnServerError: true,
        );
        expect(policy.computeBackoff(0), const Duration(milliseconds: 100));
        expect(policy.computeBackoff(1), const Duration(milliseconds: 200));
        expect(policy.computeBackoff(2), const Duration(milliseconds: 350));
        expect(policy.computeBackoff(3), const Duration(milliseconds: 350));

        final recordedDelays = <Duration>[];
        final always503Client = _MockGeminiHttpClient((req, idx) async {
          return http.Response('{"error":"unavailable"}', 503);
        });
        final transport = GeminiTransport(
          client: always503Client,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
          delayProvider: (d) async => recordedDelays.add(d),
        );

        final res = await transport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'bounded_backoff',
          candidateModels: const [GeminiTransport.primaryModel],
          retryPolicy: policy,
        );

        expect(res.isSuccess, isFalse);
        expect(res.error?.type, GeminiTransportErrorType.serverUnavailable);
        expect(
          always503Client.requests,
          hasLength(GeminiRetryPolicy.hardCapAttemptsPerModel),
        );
        expect(
          recordedDelays,
          equals([
            const Duration(milliseconds: 100),
            const Duration(milliseconds: 200),
            const Duration(milliseconds: 350),
            const Duration(milliseconds: 350),
          ]),
        );
      },
    );

    test(
      'cancellation ngăn attempt đầu tiên, ngăn retry/failover và đánh thức ngay khi đang chờ backoff',
      () async {
        await enableFullCloudAccess();

        // 1. Đã cancel trước khi gửi -> 0 HTTP
        final preCancelledToken = GeminiCancellationToken()..cancel();
        final neverCalledClient = _MockGeminiHttpClient((req, idx) async {
          fail('Không được gọi HTTP khi token đã cancelled');
        });
        final preRes =
            await GeminiTransport(
              client: neverCalledClient,
              configService: config,
              consentService: consent,
              isOnlineProvider: () => true,
            ).generateContent(
              bodyPayload: _samplePayload(),
              feature: CloudAiFeature.chat,
              operation: 'pre_cancel',
              candidateModels: const [GeminiTransport.primaryModel],
              cancellationToken: preCancelledToken,
            );
        expect(preRes.isCancelled, isTrue);
        expect(preRes.error?.type, GeminiTransportErrorType.cancelled);
        expect(neverCalledClient.requests, isEmpty);

        // 2. Cancel ngay khi đang chờ Retry-After/backoff -> dừng ngay, không gửi attempt 2 hay failover
        final midToken = GeminiCancellationToken();
        final waitStarted = Completer<void>();
        final neverFinishDelay = Completer<void>();

        final cancelMidClient = _MockGeminiHttpClient((req, idx) async {
          if (idx == 0) {
            return http.Response(
              '{"error":"rate_limited"}',
              429,
              headers: {'retry-after': '30'},
            );
          }
          fail('Không được gửi retry/failover sau khi cancellationToken bị hủy');
        });

        final midTransport = GeminiTransport(
          client: cancelMidClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
          delayProvider: (d) {
            if (!waitStarted.isCompleted) waitStarted.complete();
            return neverFinishDelay.future;
          },
        );

        final midFuture = midTransport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'cancel_during_backoff',
          candidateModels: const [
            GeminiTransport.primaryModel,
            GeminiTransport.fallbackModel,
          ],
          retryPolicy: const GeminiRetryPolicy.standard(maxAttemptsPerModel: 2),
          cancellationToken: midToken,
        );

        await waitStarted.future;
        midToken.cancel();

        final midRes = await midFuture;
        expect(midRes.isCancelled, isTrue);
        expect(midRes.error?.type, GeminiTransportErrorType.cancelled);
        expect(cancelMidClient.requests, hasLength(1));

        // 3. Cancel trong lúc request in-flight -> bỏ response, không trả text
        final inFlightToken = GeminiCancellationToken();
        final reqStarted = Completer<void>();
        final releaseResp = Completer<http.Response>();
        final inFlightClient = _MockGeminiHttpClient((req, idx) async {
          if (!reqStarted.isCompleted) reqStarted.complete();
          return releaseResp.future;
        });

        final inFlightFuture =
            GeminiTransport(
              client: inFlightClient,
              configService: config,
              consentService: consent,
              isOnlineProvider: () => true,
            ).generateContent(
              bodyPayload: _samplePayload(),
              feature: CloudAiFeature.chat,
              operation: 'cancel_in_flight',
              candidateModels: const [GeminiTransport.primaryModel],
              cancellationToken: inFlightToken,
            );

        await reqStarted.future;
        inFlightToken.cancel();
        releaseResp.complete(_okGeminiResponse('MUST_BE_DISCARDED_ON_CANCEL'));

        final inFlightRes = await inFlightFuture;
        expect(inFlightRes.isCancelled, isTrue);
        expect(inFlightRes.text, isNull);
      },
    );

    test(
      'nhiều request đồng thời không dùng nhầm API key, phiên UID/epoch, consent hay cancellation token',
      () async {
        const keyA = 'AIzaSyConcurrentUserAKey11112222';
        const keyB = 'AIzaSyConcurrentUserBKey33334444';

        // 1. Concurrent UID A -> chuyển sang UID B giữa chừng -> gọi UID B song song
        await enableFullCloudAccess(
          uid: 'uid_concurrent_A',
          feature: CloudAiFeature.chat,
          apiKey: keyA,
        );

        final reqAStarted = Completer<void>();
        final releaseA = Completer<http.Response>();
        final releaseB = Completer<http.Response>();

        final switchClient = _MockGeminiHttpClient((req, idx) async {
          if (idx == 0) {
            if (!reqAStarted.isCompleted) reqAStarted.complete();
            return releaseA.future;
          }
          return releaseB.future;
        });

        final transport = GeminiTransport(
          client: switchClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
        );

        final futureA = transport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'concurrent_A',
          candidateModels: const [GeminiTransport.primaryModel],
        );
        await reqAStarted.future;

        // Đổi sang UID B với key riêng khi request A vẫn đang bay
        SessionManager.instance.beginSwitch();
        await enableFullCloudAccess(
          uid: 'uid_concurrent_B',
          feature: CloudAiFeature.chat,
          apiKey: keyB,
        );

        final futureB = transport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'concurrent_B',
          candidateModels: const [GeminiTransport.primaryModel],
        );

        // Hoàn tất cả hai phản hồi theo thứ tự A trước, B sau
        releaseA.complete(_okGeminiResponse('RESPONSE_BELONGS_TO_A'));
        releaseB.complete(_okGeminiResponse('RESPONSE_BELONGS_TO_B'));

        final resA = await futureA;
        final resB = await futureB;

        // Header từng request đúng key của phiên lúc gọi
        expect(switchClient.requests, hasLength(2));
        expect(switchClient.requests[0].headers['x-goog-api-key'], keyA);
        expect(switchClient.requests[1].headers['x-goog-api-key'], keyB);

        // A bị từ chối vì phiên đã đổi; B thành công với đúng dữ liệu của B
        expect(resA.isDenied, isTrue);
        expect(resA.denialReason, CloudAiAccessDenialReason.unauthenticated);
        expect(resA.text, isNull);
        expect(resB.isSuccess, isTrue);
        expect(resB.text, 'RESPONSE_BELONGS_TO_B');

        // 2. Cùng UID: 2 request song song (chat & receiptOcr), chỉ revoke receiptOcr + chỉ cancel token 1
        await consent.grant(CloudAiFeature.receiptOcr);
        final chatStarted = Completer<void>();
        final ocrStarted = Completer<void>();
        final releaseChat = Completer<http.Response>();
        final releaseOcr = Completer<http.Response>();

        final featureClient = _MockGeminiHttpClient((req, idx) async {
          if (idx == 0) {
            if (!chatStarted.isCompleted) chatStarted.complete();
            return releaseChat.future;
          }
          if (!ocrStarted.isCompleted) ocrStarted.complete();
          return releaseOcr.future;
        });

        final featureTransport = GeminiTransport(
          client: featureClient,
          configService: config,
          consentService: consent,
          isOnlineProvider: () => true,
        );

        final chatFuture = featureTransport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.chat,
          operation: 'concurrent_chat',
          candidateModels: const [GeminiTransport.primaryModel],
        );
        final ocrFuture = featureTransport.generateContent(
          bodyPayload: _samplePayload(),
          feature: CloudAiFeature.receiptOcr,
          operation: 'concurrent_ocr',
          candidateModels: const [GeminiTransport.primaryModel],
        );

        await Future.wait([chatStarted.future, ocrStarted.future]);
        await consent.revoke(CloudAiFeature.receiptOcr);

        releaseChat.complete(_okGeminiResponse('CHAT_STILL_OK'));
        releaseOcr.complete(_okGeminiResponse('OCR_MUST_BE_DROPPED'));

        final chatRes = await chatFuture;
        final ocrRes = await ocrFuture;
        expect(chatRes.isSuccess, isTrue);
        expect(chatRes.text, 'CHAT_STILL_OK');
        expect(ocrRes.isDenied, isTrue);
        expect(ocrRes.denialReason, CloudAiAccessDenialReason.consentNotGranted);
        expect(ocrRes.text, isNull);
      },
    );
  });
}
