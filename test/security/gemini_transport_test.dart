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
            retryDelay: Duration.zero,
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
          retryDelay: Duration.zero,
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
          retryDelay: Duration.zero,
        );
        expect(authRes.isSuccess, isFalse);
        expect(authRes.errorKind, AiErrorKind.auth);
        expect(authClient.requests, hasLength(1));

        // Timeout ở model 1 -> failover sang model 2 thành công
        final timeoutClient = _MockGeminiHttpClient((req, idx) async {
          if (idx == 0) {
            throw TimeoutException('Timed out https://generativelanguage.googleapis.com?key=$secretKey');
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
          retryDelay: Duration.zero,
        );
        expect(timeoutRes.isSuccess, isTrue);
        expect(timeoutRes.text, 'OK_AFTER_TIMEOUT');
        expect(timeoutRes.modelUsed, GeminiTransport.fallbackModel);
        expect(timeoutClient.requests, hasLength(2));

        final allLogs = capturedLogs.join('\n');
        expect(allLogs, contains('kind=auth'));
        expect(allLogs, contains('kind=timeout'));
        expect(allLogs, contains('cid=corr_'));
        expect(allLogs, isNot(contains(secretKey)));
        expect(allLogs, isNot(contains('?key=')));
      },
    );
  });
}
