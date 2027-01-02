import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:money_tracker_app/core/constants/api_keys.dart';
import 'package:money_tracker_app/core/errors/business_exception.dart';
import 'package:money_tracker_app/core/logging/app_logger.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_log_sanitizer.dart';
import 'package:money_tracker_app/services/cloud_ai_consent_service.dart';
import 'package:money_tracker_app/services/gemini_ai_service.dart';

class _InMemoryKeyStorage implements AiKeyValueStorage {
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
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

class _InMemoryConsentStore implements CloudAiConsentStore {
  final Map<String, bool> values = <String, bool>{};

  @override
  Future<bool?> readBool(String key) async => values[key];

  @override
  Future<void> writeBool(String key, bool value) async => values[key] = value;

  @override
  Future<void> deleteKey(String key) async => values.remove(key);
}

class _InspectingHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.Request req) handler;
  final List<http.Request> requests = <http.Request>[];

  _InspectingHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    requests.add(req);
    final resp = await handler(req);
    return http.StreamedResponse(
      Stream<List<int>>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: req,
    );
  }
}

http.Response _okGeminiText(String text) {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _InMemoryKeyStorage keyStorage;
  late _InMemoryConsentStore consentStore;
  final config = AiConfigService();
  final consent = CloudAiConsentService();
  final gemini = GeminiAiService();
  final capturedLogs = <String>[];

  setUp(() {
    capturedLogs.clear();
    keyStorage = _InMemoryKeyStorage();
    consentStore = _InMemoryConsentStore();
    SessionManager.instance.end();
    config.configureForTesting(storage: keyStorage);
    consent.configureForTesting(store: consentStore);
    gemini.setHttpClientForTesting(null);
    gemini.setOnlineProviderForTesting(() => true);
    AiLogSanitizer.setLogSinkForTesting(capturedLogs.add);
  });

  tearDown(() {
    AiLogSanitizer.setLogSinkForTesting(null);
    gemini.setHttpClientForTesting(null);
    gemini.setOnlineProviderForTesting(null);
    SessionManager.instance.end();
    config.resetForTesting();
    consent.resetForTesting();
  });

  group('F4 - BYOK per-UID lifecycle & legacy key isolation', () {
    test('không còn key mặc định từ --dart-define trong ApiKeys hoặc AiConfigService.init()', () async {
      expect(ApiKeys.defaultGeminiApiKey, isEmpty);

      SessionManager.instance.activate('uid_fresh_01');
      await config.init();

      expect(config.apiKey, isEmpty);
      expect(config.hasValidKey, isFalse);
      expect(config.hasStoredKeyForCurrentUser, isFalse);
      expect(
        keyStorage.values.containsKey(AiConfigService.legacyGlobalKeyStorageKey),
        isFalse,
      );
    });

    test('cách ly API key theo từng UID; logout xóa ngay khỏi memory; đổi về local xóa khỏi memory', () async {
      const uidA = 'user_account_A_100';
      const uidB = 'user_account_B_200';
      const keyA = 'AIzaSyFakePersonalKeyAccountA9999';

      // Chưa đăng nhập không được lưu key
      await expectLater(
        () => config.setApiKey(keyA),
        throwsA(
          isA<BusinessException>().having(
            (e) => e.code,
            'code',
            BusinessErrorCode.unauthenticated,
          ),
        ),
      );

      // UID A bật Cloud mode và lưu BYOK key
      SessionManager.instance.activate(uidA);
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey(keyA);

      expect(config.apiKey, keyA);
      expect(config.hasValidKey, isTrue);
      expect(config.hasStoredKeyForCurrentUser, isTrue);

      // Masked display không lộ key đầy đủ hay prefix
      final masked = config.getMaskedApiKey();
      expect(masked.contains(keyA), isFalse);
      expect(masked.contains('AIzaSy'), isFalse);
      expect(masked, contains('••••'));

      // Chuyển sang Local mode -> xóa ngay key khỏi memory nhưng giữ trong storage riêng của UID A
      await config.setEngineMode(AiConfigService.engineModeLocal);
      expect(config.apiKey, isEmpty);
      expect(config.hasValidKey, isFalse);
      expect(config.hasStoredKeyForCurrentUser, isTrue);

      // Bật lại Cloud mode cho UID A -> khôi phục đúng key của UID A
      await config.setEngineMode(AiConfigService.engineModeCloud);
      expect(config.apiKey, keyA);

      // Logout -> xóa key active khỏi memory ngay lập tức
      SessionManager.instance.end();
      expect(config.apiKey, isEmpty);
      expect(config.hasValidKey, isFalse);

      // UID B đăng nhập -> KHÔNG thể đọc key của UID A
      SessionManager.instance.activate(uidB);
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      expect(config.apiKey, isEmpty);
      expect(config.hasValidKey, isFalse);
      expect(config.hasStoredKeyForCurrentUser, isFalse);

      // UID A đăng nhập lại -> chỉ khôi phục khi đúng UID A ở chế độ Cloud
      SessionManager.instance.beginSwitch();
      SessionManager.instance.activate(uidA);
      await config.init();
      expect(config.apiKey, keyA);

      // Xóa key của UID A
      await config.clearApiKey();
      expect(config.apiKey, isEmpty);
      expect(config.hasStoredKeyForCurrentUser, isFalse);
    });

    test('legacy global key gemini_api_key không bao giờ bị gán nhầm cho UID hiện tại', () async {
      const legacyKey = 'AIzaSyLegacySharedKeyDoNotMigrate1234';
      keyStorage.values[AiConfigService.legacyGlobalKeyStorageKey] = legacyKey;

      SessionManager.instance.activate('uid_first_login');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);

      expect(config.apiKey, isEmpty);
      expect(config.hasValidKey, isFalse);
      expect(config.requiresApiKeyReentry, isTrue);
      // Legacy global key đã được dọn bỏ và không copy sang key của UID.
      expect(
        keyStorage.values.containsKey(AiConfigService.legacyGlobalKeyStorageKey),
        isFalse,
      );
      expect(
        keyStorage.values.containsKey(
          AiConfigService.storageKeyForUid('uid_first_login'),
        ),
        isFalse,
      );
      expect(capturedLogs.join('\n').contains(legacyKey), isFalse);
    });
  });

  group('F3 - Gemini HTTP x-goog-api-key header & redacted logging', () {
    test('mọi Gemini HTTP endpoint gửi key qua header x-goog-api-key và KHÔNG có ?key= trong URL', () async {
      const secretKey = 'AIzaSyHeaderOnlySecretKey88887777';
      SessionManager.instance.activate('uid_header_check');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey(secretKey);
      await consent.grant(CloudAiFeature.chat);
      await consent.grant(CloudAiFeature.receiptOcr);
      await consent.grant(CloudAiFeature.voice);

      final client = _InspectingHttpClient((req) async {
        if (req.body.contains('chuyển âm thanh')) {
          return _okGeminiText('Ăn phở bò 45k');
        }
        return _okGeminiText(
          '{"actionType":"generalChat","reply":"Xin chào","needs_amount":false,"transactions":[]}',
        );
      });
      gemini.setHttpClientForTesting(client);

      // 1. testConnection
      expect(await gemini.testConnection(customApiKey: secretKey), isTrue);
      // 2. parseReceiptImage
      final ocrRes = await gemini.parseReceiptImage(
        utf8.encode('fake-receipt-image-bytes'),
      );
      expect(ocrRes.isSuccess, isTrue);
      // 3. transcribeAudio
      final transcript = await gemini.transcribeAudio(
        utf8.encode('fake-audio-bytes-payload'),
      );
      expect(transcript, 'Ăn phở bò 45k');
      // 4. askFinancialAdvice
      final advice = await gemini.askFinancialAdvice('Nên tiết kiệm thế nào?');
      expect(advice, isNotEmpty);

      expect(client.requests.length, 4);
      for (final req in client.requests) {
        expect(req.url.query, isEmpty, reason: 'URL không được chứa query string');
        expect(req.url.toString().contains('key='), isFalse);
        expect(req.url.toString().contains(secretKey), isFalse);
        expect(req.headers['x-goog-api-key'], secretKey);
        expect(req.headers['Content-Type'], 'application/json');
      }
    });

    test('log lỗi và error message trả lên UI không rò rỉ API key, URL query, response body hay PII', () async {
      const secretKey = 'AIzaSyUltraSecretLeakTestKey5555';
      SessionManager.instance.activate('uid_leak_check');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey(secretKey);
      await consent.grant(CloudAiFeature.chat);

      // Mô phỏng exception có chứa key và body nhạy cảm
      final throwingClient = _InspectingHttpClient((req) async {
        throw SocketException(
          'Failed host lookup https://generativelanguage.googleapis.com?key=$secretKey body=secret_user_prompt',
        );
      });
      gemini.setHttpClientForTesting(throwingClient);

      final adviceErr = await gemini.askFinancialAdvice(
        'Lương 50 triệu tài khoản 0123456789',
      );
      expect(adviceErr.contains(secretKey), isFalse);
      expect(adviceErr.contains('SocketException'), isFalse);
      expect(adviceErr.contains('generativelanguage'), isFalse);
      expect(adviceErr.contains('0123456789'), isFalse);

      // Kiểm tra HTTP 401/429
      final authFailClient = _InspectingHttpClient((req) async {
        return http.Response(
          '{"error":{"message":"API key $secretKey invalid for uid_leak_check"}}',
          401,
        );
      });
      gemini.setHttpClientForTesting(authFailClient);

      final sendRes = await gemini.sendRequestForTesting(
        GeminiAiService.buildNluRequestPayload(
          systemInstruction: 'sys',
          userPrompt: 'bí mật cá nhân',
        ),
        apiKeyOverride: secretKey,
        requiredFeature: CloudAiFeature.chat,
        expectedUid: 'uid_leak_check',
        expectedEpoch: SessionManager.instance.epoch,
      );
      expect(sendRes.isSuccess, isFalse);
      expect(sendRes.errorMessage!.contains(secretKey), isFalse);
      expect(sendRes.errorMessage!.contains('uid_leak_check'), isFalse);

      // Toàn bộ log đã bắt không chứa key (kể cả prefix/suffix), URL query, body hay UID.
      final allLogs = capturedLogs.join('\n');
      expect(allLogs, isNotEmpty);
      expect(allLogs.contains(secretKey), isFalse);
      expect(allLogs.contains(secretKey.substring(0, 8)), isFalse);
      expect(allLogs.contains(secretKey.substring(secretKey.length - 4)), isFalse);
      expect(allLogs.contains('?key='), isFalse);
      expect(allLogs.contains('secret_user_prompt'), isFalse);
      expect(allLogs.contains('uid_leak_check'), isFalse);
      expect(allLogs.contains('cid=corr_'), isTrue);

      // Kiểm tra AppLogger.redact cũng che query key & header x-goog-api-key & AIza...
      final redacted = AppLogger.redact(
        'GET https://generativelanguage.googleapis.com/v1beta/models/m:generateContent?key=$secretKey x-goog-api-key: $secretKey',
      );
      expect(redacted.contains(secretKey), isFalse);
      expect(redacted.contains('AIzaSy'), isFalse);
    });
  });
}
