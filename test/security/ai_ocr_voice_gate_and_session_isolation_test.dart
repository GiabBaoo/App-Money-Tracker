import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_financial_context_service.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_prompt_context.dart';
import 'package:money_tracker_app/services/cloud_ai_consent_service.dart';
import 'package:money_tracker_app/services/gemini_ai_service.dart';
import 'package:money_tracker_app/services/local_qwen_service.dart';
import 'package:money_tracker_app/services/voice_service.dart';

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

class _ControlledHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.Request req, int index) handler;
  int callCount = 0;

  _ControlledHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    final idx = callCount++;
    final resp = await handler(req, idx);
    return http.StreamedResponse(
      Stream<List<int>>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: req,
    );
  }
}

http.Response _geminiOkResponse(String text) {
  final envelope = {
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
    utf8.encode(jsonEncode(envelope)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MemKeyStorage keyStorage;
  late _MemConsentStore consentStore;
  final config = AiConfigService();
  final consent = CloudAiConsentService();
  final gemini = GeminiAiService();
  final qwen = LocalQwenService();

  setUp(() {
    keyStorage = _MemKeyStorage();
    consentStore = _MemConsentStore();
    SessionManager.instance.end();
    config.configureForTesting(storage: keyStorage);
    consent.configureForTesting(store: consentStore);
    gemini.setHttpClientForTesting(null);
    gemini.setOnlineProviderForTesting(() => true);
    gemini.setContextProvidersForTesting(
      financialContextProvider: () async => '',
      promptContextProvider: (now) async => AiPromptContext.empty(now),
    );
    gemini.clearHistory();
    qwen.setHttpClientForTesting(null);
    qwen.setContextProvidersForTesting(
      financialContextProvider: () async => '',
      promptContextProvider: (now) async => AiPromptContext.empty(now),
    );
    qwen.clearHistory();
    AiFinancialContextService().invalidateCache();
  });

  tearDown(() {
    gemini.setHttpClientForTesting(null);
    gemini.setOnlineProviderForTesting(null);
    gemini.setContextProvidersForTesting();
    gemini.clearHistory();
    qwen.setHttpClientForTesting(null);
    qwen.setContextProvidersForTesting();
    qwen.clearHistory();
    SessionManager.instance.end();
    config.resetForTesting();
    consent.resetForTesting();
  });

  group('F2 - Gate OCR & Voice tại network boundary + Local mode protection', () {
    final sampleImage = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
    final sampleAudio = Uint8List.fromList(List<int>.filled(4096, 7));

    test('cloud OCR bị chặn (0 HTTP) khi consent receipt_ocr OFF hoặc chỉ bật Chat consent', () async {
      SessionManager.instance.activate('uid_ocr_gate');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyValidUserKeyForOcrTest1234');
      // Bật Chat consent nhưng KHÔNG bật receiptOcr
      await consent.grant(CloudAiFeature.chat);

      final client = _ControlledHttpClient((req, idx) async {
        fail('Không được gửi HTTP khi receiptOcr consent đang OFF');
      });
      gemini.setHttpClientForTesting(client);

      final res = await gemini.parseReceiptImage(sampleImage);
      expect(res.isSuccess, isFalse);
      expect(res.cloudDenialReason, CloudAiAccessDenialReason.consentNotGranted);
      expect(res.consentRequiredFeature, CloudAiFeature.receiptOcr);
      expect(client.callCount, 0);
    });

    test('cloud Voice bị chặn (0 HTTP) khi consent voice OFF; local parser vẫn hoạt động', () async {
      SessionManager.instance.activate('uid_voice_gate');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyValidUserKeyForVoiceTest1234');

      final client = _ControlledHttpClient((req, idx) async {
        fail('Không được gửi HTTP khi voice consent đang OFF');
      });
      gemini.setHttpClientForTesting(client);

      final res = await gemini.transcribeAudioWithResult(sampleAudio);
      expect(res.text, isNull);
      expect(res.denialReason, CloudAiAccessDenialReason.consentNotGranted);
      expect(client.callCount, 0);

      // Local voice command parser vẫn hoạt động mà không cần Cloud consent.
      final localParsed = VoiceService().parseVoiceCommand('ăn bún bò 35k');
      expect(localParsed, isNotNull);
      expect(localParsed!['amount'], 35000.0);
    });

    test('chế độ local_qwen không bao giờ gọi Gemini OCR hay Voice dù đã lưu key & bật consent', () async {
      SessionManager.instance.activate('uid_local_mode');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyStoredKeyWhileLocal123456');
      await consent.grant(CloudAiFeature.receiptOcr);
      await consent.grant(CloudAiFeature.voice);
      // Chuyển về Local Qwen
      await config.setEngineMode(AiConfigService.engineModeLocal);

      final client = _ControlledHttpClient((req, idx) async {
        fail('Local mode không bao giờ được gọi Gemini HTTP');
      });
      gemini.setHttpClientForTesting(client);

      final ocrRes = await gemini.parseReceiptImage(sampleImage);
      expect(ocrRes.isSuccess, isFalse);
      expect(ocrRes.cloudDenialReason, CloudAiAccessDenialReason.localModeActive);

      final voiceRes = await gemini.transcribeAudioWithResult(sampleAudio);
      expect(voiceRes.text, isNull);
      expect(voiceRes.denialReason, CloudAiAccessDenialReason.localModeActive);
      expect(client.callCount, 0);
    });

    test('revoke consent giữa chừng ngăn retry/failover tiếp tục gửi HTTP (OCR và Voice)', () async {
      SessionManager.instance.activate('uid_revoke_midflight');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyRevokeMidFlightTestKey1234');
      await consent.grant(CloudAiFeature.receiptOcr);
      await consent.grant(CloudAiFeature.voice);

      // OCR: model đầu tiên trả 503 và user revoke consent trước khi failover sang model thứ 2.
      final ocrClient = _ControlledHttpClient((req, idx) async {
        if (idx == 0) {
          await consent.revoke(CloudAiFeature.receiptOcr);
          return http.Response('{"error":"unavailable"}', 503);
        }
        fail('Không được failover sang model thứ 2 sau khi đã revoke consent OCR');
      });
      gemini.setHttpClientForTesting(ocrClient);

      final ocrRes = await gemini.parseReceiptImage(sampleImage);
      expect(ocrRes.isSuccess, isFalse);
      expect(ocrRes.cloudDenialReason, CloudAiAccessDenialReason.consentNotGranted);
      expect(ocrClient.callCount, 1);

      // Voice: model đầu tiên trả 404 và user revoke consent trước khi failover.
      final voiceClient = _ControlledHttpClient((req, idx) async {
        if (idx == 0) {
          await consent.revoke(CloudAiFeature.voice);
          return http.Response('{"error":"not_found"}', 404);
        }
        fail('Không được failover sang model thứ 2 sau khi đã revoke consent Voice');
      });
      gemini.setHttpClientForTesting(voiceClient);

      final voiceRes = await gemini.transcribeAudioWithResult(sampleAudio);
      expect(voiceRes.text, isNull);
      expect(voiceRes.denialReason, CloudAiAccessDenialReason.consentNotGranted);
      expect(voiceClient.callCount, 1);
    });
  });

  group('F5 - Cách ly lịch sử AI theo session & bảo vệ in-flight request', () {
    test('Gemini và LocalQwen clear history khi logout và đổi tài khoản A -> B, giữ nguyên trong cùng UID', () async {
      SessionManager.instance.activate('uid_session_A');

      gemini.addToHistory('user', 'Tin nhắn riêng tư của A');
      gemini.addToHistory('model', 'Phản hồi riêng tư của A');
      qwen.addToHistory('user', 'Qwen tin nhắn của A');
      qwen.addToHistory('assistant', 'Qwen phản hồi của A');

      // Cùng UID activate lại (idempotent / rebuild) KHÔNG làm mất history
      SessionManager.instance.activate('uid_session_A');
      expect(gemini.conversationHistory.length, 2);
      expect(qwen.conversationHistory.length, 2);

      // Logout -> xóa sạch history của cả Gemini và LocalQwen
      SessionManager.instance.end();
      expect(gemini.conversationHistory, isEmpty);
      expect(qwen.conversationHistory, isEmpty);

      // Tài khoản A ghi lại, sau đó chuyển sang tài khoản B -> B không thấy history của A
      SessionManager.instance.activate('uid_session_A');
      gemini.addToHistory('user', 'Bí mật A2');
      qwen.addToHistory('user', 'Qwen bí mật A2');

      SessionManager.instance.beginSwitch();
      SessionManager.instance.activate('uid_session_B');
      expect(gemini.conversationHistory, isEmpty);
      expect(qwen.conversationHistory, isEmpty);

      // Voice parse sau khi đổi phiên không dùng history cũ của A (kể cả khi gửi Cloud).
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSySessionBPersonalKey123456');
      await consent.grant(CloudAiFeature.chat);

      String? capturedBodyForB;
      final clientB = _ControlledHttpClient((req, idx) async {
        capturedBodyForB = req.body;
        return _geminiOkResponse(
          '{"actionType":"generalChat","reply":"Chào B","needs_amount":false,"transactions":[]}',
        );
      });
      gemini.setHttpClientForTesting(clientB);

      final voiceParse = await gemini.parseNaturalLanguage(
        'xin chào trợ lý',
        conversationHistory: const [],
      );
      expect(voiceParse.isSuccess, isTrue);
      expect(capturedBodyForB, isNotNull);
      expect(capturedBodyForB!.contains('Bí mật A2'), isFalse);
      expect(
        gemini.conversationHistory.any((m) => m['text']!.contains('Bí mật A2')),
        isFalse,
      );
    });

    test('in-flight Gemini request bắt đầu ở session A không được ghi history vào session B', () async {
      SessionManager.instance.activate('uid_inflight_A');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyInFlightKeyAccountA1234567');
      await consent.grant(CloudAiFeature.chat);

      final requestStarted = Completer<void>();
      final releaseResponse = Completer<http.Response>();

      final client = _ControlledHttpClient((req, idx) async {
        if (!requestStarted.isCompleted) {
          requestStarted.complete();
        }
        return releaseResponse.future;
      });
      gemini.setHttpClientForTesting(client);

      final futureA = gemini.parseNaturalLanguage('ăn bún chả 60k');
      await requestStarted.future;

      // Trong lúc request A đang chờ phản hồi, đổi sang tài khoản B
      SessionManager.instance.beginSwitch();
      SessionManager.instance.activate('uid_inflight_B');
      expect(gemini.conversationHistory, isEmpty);

      // Giờ response của A mới trả về
      releaseResponse.complete(
        _geminiOkResponse(
          '{"actionType":"generalChat","reply":"Phản hồi thuộc về A","needs_amount":false,"transactions":[]}',
        ),
      );

      final resA = await futureA;
      expect(resA.isSuccess, isFalse);
      // History của B tuyệt đối không bị ô nhiễm bởi tin nhắn hay phản hồi của A!
      expect(gemini.conversationHistory, isEmpty);
    });

    test('in-flight LocalQwen request bắt đầu ở session A không được ghi history vào session B', () async {
      SessionManager.instance.activate('uid_qwen_inflight_A');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeLocal);

      final requestStarted = Completer<void>();
      final releaseResponse = Completer<http.Response>();

      final qwenClient = _ControlledHttpClient((req, idx) async {
        if (!requestStarted.isCompleted) {
          requestStarted.complete();
        }
        return releaseResponse.future;
      });
      qwen.setHttpClientForTesting(qwenClient);

      final futureA = qwen.queryLocalQwen('mua cà phê 30k');
      await requestStarted.future;

      // Đổi sang B trước khi Qwen trả về
      SessionManager.instance.beginSwitch();
      SessionManager.instance.activate('uid_qwen_inflight_B');
      expect(qwen.conversationHistory, isEmpty);

      releaseResponse.complete(
        http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'message': {
                'content':
                    '{"actionType":"generalChat","aiReply":"Phản hồi Qwen của A","transactions":[]}',
              },
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );

      final resA = await futureA;
      expect(resA, isNull);
      expect(qwen.conversationHistory, isEmpty);
    });

    test('thu hồi consent khi Cloud Chat/OCR/Voice request đang chạy: phản hồi bị hủy, không hiển thị và không lưu history', () async {
      SessionManager.instance.activate('uid_revoke_inflight');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyRevokeInFlightSecretKey999');
      await consent.grant(CloudAiFeature.chat);
      await consent.grant(CloudAiFeature.receiptOcr);
      await consent.grant(CloudAiFeature.voice);

      // 1. Cloud Chat: revoke trong lúc request đang chờ HTTP response
      final chatStarted = Completer<void>();
      final chatRelease = Completer<http.Response>();
      gemini.setHttpClientForTesting(
        _ControlledHttpClient((req, idx) async {
          if (!chatStarted.isCompleted) chatStarted.complete();
          return chatRelease.future;
        }),
      );

      final chatFuture = gemini.parseNaturalLanguage('hỏi tài chính cloud');
      await chatStarted.future;
      await consent.revoke(CloudAiFeature.chat);

      chatRelease.complete(
        _geminiOkResponse(
          '{"actionType":"generalChat","reply":"PHAN_HOI_KHONG_DUOC_HIEN_THI","needs_amount":false,"transactions":[]}',
        ),
      );

      final chatResult = await chatFuture;
      expect(chatResult.isSuccess, isFalse);
      expect(
        chatResult.cloudDenialReason,
        CloudAiAccessDenialReason.consentNotGranted,
      );
      expect(
        chatResult.aiReply.contains('PHAN_HOI_KHONG_DUOC_HIEN_THI'),
        isFalse,
      );
      expect(gemini.conversationHistory, isEmpty);

      // 2. Cloud OCR: revoke trong lúc request đang chờ HTTP response
      final ocrStarted = Completer<void>();
      final ocrRelease = Completer<http.Response>();
      gemini.setHttpClientForTesting(
        _ControlledHttpClient((req, idx) async {
          if (!ocrStarted.isCompleted) ocrStarted.complete();
          return ocrRelease.future;
        }),
      );

      final ocrFuture = gemini.parseReceiptImage(
        Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]),
      );
      await ocrStarted.future;
      await consent.revoke(CloudAiFeature.receiptOcr);
      ocrRelease.complete(
        _geminiOkResponse(
          '{"actionType":"recordTransaction","reply":"OCR_SECRET_REPLY","needs_amount":false,"transactions":[]}',
        ),
      );

      final ocrResult = await ocrFuture;
      expect(ocrResult.isSuccess, isFalse);
      expect(
        ocrResult.cloudDenialReason,
        CloudAiAccessDenialReason.consentNotGranted,
      );
      expect(ocrResult.aiReply.contains('OCR_SECRET_REPLY'), isFalse);

      // 3. Cloud Voice: revoke trong lúc request đang chờ HTTP response
      final voiceStarted = Completer<void>();
      final voiceRelease = Completer<http.Response>();
      gemini.setHttpClientForTesting(
        _ControlledHttpClient((req, idx) async {
          if (!voiceStarted.isCompleted) voiceStarted.complete();
          return voiceRelease.future;
        }),
      );

      final voiceFuture = gemini.transcribeAudioWithResult(
        Uint8List.fromList(List<int>.filled(4096, 5)),
      );
      await voiceStarted.future;
      await consent.revoke(CloudAiFeature.voice);
      voiceRelease.complete(_geminiOkResponse('TRANSCRIPT_KHONG_DUOC_TRA_VE'));

      final voiceResult = await voiceFuture;
      expect(voiceResult.text, isNull);
      expect(
        voiceResult.denialReason,
        CloudAiAccessDenialReason.consentNotGranted,
      );
    });

    test('chuyển Local -> Cloud không gửi nội dung đã chat ở Local lên Google Gemini', () async {
      SessionManager.instance.activate('uid_local_to_cloud');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeLocal);

      // Chat thật qua LocalQwenService ở chế độ Local
      qwen.setHttpClientForTesting(
        _ControlledHttpClient((req, idx) async {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'message': {
                  'content':
                      '{"actionType":"generalChat","aiReply":"BI_MAT_LOCAL_REPLY_67890","transactions":[]}',
                },
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final localRes = await gemini.parseNaturalLanguage(
        'BI_MAT_LOCAL_USER_12345',
      );
      expect(localRes.isSuccess, isTrue);
      expect(localRes.aiReply, 'BI_MAT_LOCAL_REPLY_67890');
      expect(gemini.conversationHistory, isNotEmpty);

      // Chuyển từ Local -> Cloud Gemini trong cùng UID
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyLocalToCloudTestKey123456');
      await consent.grant(CloudAiFeature.chat);

      // Ngay sau khi chuyển mode, lịch sử Local đã bị xóa sạch khỏi GeminiAiService
      expect(gemini.conversationHistory, isEmpty);

      String? sentBodyToGemini;
      gemini.setHttpClientForTesting(
        _ControlledHttpClient((req, idx) async {
          sentBodyToGemini = req.body;
          return _geminiOkResponse(
            '{"actionType":"generalChat","reply":"Chào bạn từ Cloud","needs_amount":false,"transactions":[]}',
          );
        }),
      );

      final cloudRes = await gemini.parseNaturalLanguage('xin chào cloud');
      expect(cloudRes.isSuccess, isTrue);
      expect(sentBodyToGemini, isNotNull);
      expect(sentBodyToGemini!.contains('BI_MAT_LOCAL_USER_12345'), isFalse);
      expect(sentBodyToGemini!.contains('BI_MAT_LOCAL_REPLY_67890'), isFalse);
    });

    test('file ghi âm tạm luôn được xóa sau khi xử lý (kể cả khi bị chặn consent, lỗi mạng, quá ngắn hoặc thành công)', () async {
      final voiceService = VoiceService();
      final tempDir = await Directory.systemTemp.createTemp('mono_voice_test_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      Future<File> createAudioFile(String name, int sizeBytes) async {
        final f = File('${tempDir.path}/$name');
        await f.writeAsBytes(Uint8List(sizeBytes));
        expect(await f.exists(), isTrue);
        return f;
      }

      // Case 1: Bị chặn do Voice consent OFF -> vẫn xóa file tạm, 0 HTTP
      SessionManager.instance.activate('uid_temp_audio');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyTempAudioTestKey12345678');

      final blockedClient = _ControlledHttpClient((req, idx) async {
        fail('Không được gọi HTTP khi Voice consent OFF');
      });
      gemini.setHttpClientForTesting(blockedClient);

      final blockedFile = await createAudioFile('blocked.m4a', 4096);
      final blockedRes = await voiceService.processRecordedAudioFileForTesting(
        blockedFile,
      );
      expect(blockedRes, isNull);
      expect(blockedClient.callCount, 0);
      expect(await blockedFile.exists(), isFalse);

      // Case 2: File quá ngắn (< 2048 bytes) -> vẫn xóa file tạm, 0 HTTP
      await consent.grant(CloudAiFeature.voice);
      final shortFile = await createAudioFile('short.m4a', 512);
      final shortRes = await voiceService.processRecordedAudioFileForTesting(
        shortFile,
      );
      expect(shortRes, isNull);
      expect(await shortFile.exists(), isFalse);

      // Case 3: Lỗi mạng (SocketException) trong lúc transcribe -> vẫn xóa file tạm
      gemini.setHttpClientForTesting(
        _ControlledHttpClient((req, idx) async {
          throw const SocketException('Simulated network error');
        }),
      );
      final errorFile = await createAudioFile('error.m4a', 4096);
      final errorRes = await voiceService.processRecordedAudioFileForTesting(
        errorFile,
      );
      expect(errorRes, isNull);
      expect(await errorFile.exists(), isFalse);

      // Case 4: Phiên âm thành công -> trả transcript và vẫn xóa file tạm
      gemini.setHttpClientForTesting(
        _ControlledHttpClient((req, idx) async {
          return _geminiOkResponse('Đổ xăng 50k');
        }),
      );
      final okFile = await createAudioFile('ok.m4a', 4096);
      final okRes = await voiceService.processRecordedAudioFileForTesting(
        okFile,
      );
      expect(okRes, 'Đổ xăng 50k');
      expect(await okFile.exists(), isFalse);
    });
  });
}
