import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_context.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_models.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_service.dart';
import 'package:money_tracker_app/services/ai_log_sanitizer.dart';
import 'package:money_tracker_app/services/cloud_ai_consent_service.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';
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

class _MockHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.Request req, int callIndex) handler;
  final List<http.Request> requests = <http.Request>[];

  _MockHttpClient(this.handler);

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

http.Response _okGeminiJsonResponse(Map<String, dynamic> structuredBody) {
  final payload = <String, dynamic>{
    'candidates': <Map<String, dynamic>>[
      <String, dynamic>{
        'content': <String, dynamic>{
          'parts': <Map<String, dynamic>>[
            <String, dynamic>{'text': jsonEncode(structuredBody)},
          ],
        },
      },
    ],
  };
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    200,
    headers: const <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}

Map<String, dynamic> _validGeminiInsightsPayload({
  String id = 'cloud_top_spending',
}) => <String, dynamic>{
  'schemaVersion': 1,
  'insights': <Map<String, dynamic>>[
    <String, dynamic>{
      'id': id,
      'type': 'spending_pattern',
      'severity': 'warning',
      'title': 'Chi tiêu tập trung cao ở {{categories.expense[0].name}}',
      'bodyTemplate':
          '{{categories.expense[0].name}} chiếm {{categories.expense[0].sharePct}} tổng chi với mức {{categories.expense[0].amount}}, trên tổng chi kỳ {{summary.totalExpense}}.',
      'factRefs': <String>[
        'categories.expense[0].name',
        'categories.expense[0].sharePct',
        'categories.expense[0].amount',
        'summary.totalExpense',
      ],
      'recommendation':
          'Rà soát định kỳ các khoản thuộc {{categories.expense[0].name}} để tối ưu ngân sách.',
      'confidence': 'high',
    },
  ],
};

FinancialReport _sampleReport({
  double expenseAmount = 4500000,
  String currency = 'VND',
}) {
  final range = FinancialReportBuilder.monthRange(2026, 5);
  return FinancialReportBuilder.build(
    transactions: <TransactionModel>[
      TransactionModel(
        id: 'tx_inc_1',
        uid: 'uid_user_a',
        type: 'income',
        category: 'Lương Công Ty Riêng',
        categoryIconCode: 0,
        amount: 20000000,
        date: DateTime(2026, 5, 1),
        time: '09:00',
        description: 'Mô tả bí mật STK 999888777',
        walletId: 'wallet_vcb_secret',
      ),
      TransactionModel(
        id: 'tx_exp_1',
        uid: 'uid_user_a',
        type: 'expense',
        category: 'Danh mục bí mật A',
        categoryIconCode: 0,
        amount: expenseAmount,
        date: DateTime(2026, 5, 9), // Saturday
        time: '18:30',
        description: 'Chi tiêu cá nhân bí mật',
        walletId: 'wallet_vcb_secret',
      ),
    ],
    start: range.start,
    end: range.end,
    budgets: <BudgetModel>[
      BudgetModel(
        id: 'b1',
        uid: 'uid_user_a',
        category: 'Danh mục bí mật A',
        limitAmount: 3000000,
        month: 5,
        year: 2026,
      ),
    ],
    goals: <GoalModel>[
      GoalModel(
        id: 'g1',
        uid: 'uid_user_a',
        title: 'Mục tiêu mua xe bí mật',
        targetAmount: 50000000,
        currentAmount: 15000000,
        deadline: DateTime(2027, 5, 1),
        iconCode: 0,
        colorValue: 0,
      ),
    ],
    walletCurrencies: const <String, String>{'wallet_vcb_secret': 'VND'},
    currency: currency,
    now: DateTime(2026, 5, 20),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const apiKeyUserA = 'AIzaSyInsightUserASecretKey987654321';
  const apiKeyUserB = 'AIzaSyInsightUserBSecretKey123456789';

  final config = AiConfigService();
  final consent = CloudAiConsentService();
  late _MemKeyStorage keyStorage;
  late _MemConsentStore consentStore;
  late bool isOnline;
  late DateTime fakeNow;
  late List<Duration> recordedDelays;
  late List<String> capturedLogs;
  late FinancialInsightService service;
  late GeminiTransport transport;

  FinancialInsightService createService(
    _MockHttpClient client, {
    String promptVersion = 'financial_insight_v1',
    Duration cacheTtl = FinancialInsightService.defaultCacheTtl,
  }) {
    transport = GeminiTransport(
      client: client,
      configService: config,
      consentService: consent,
      sessionManager: SessionManager.instance,
      isOnlineProvider: () => isOnline,
      delayProvider: (d) async {
        recordedDelays.add(d);
      },
      clockProvider: () => fakeNow,
    );
    return FinancialInsightService(
      transport: transport,
      configService: config,
      consentService: consent,
      sessionManager: SessionManager.instance,
      clockProvider: () => fakeNow,
      cacheTtl: cacheTtl,
      promptVersion: promptVersion,
    );
  }

  Future<void> enableInsightsCloud({
    String uid = 'uid_user_a',
    String apiKey = apiKeyUserA,
  }) async {
    SessionManager.instance.activate(uid);
    await config.init();
    await config.setEngineMode(AiConfigService.engineModeCloud);
    await config.setApiKey(apiKey);
    await consent.grant(CloudAiFeature.financialInsights);
    isOnline = true;
  }

  setUp(() {
    keyStorage = _MemKeyStorage();
    consentStore = _MemConsentStore();
    isOnline = true;
    fakeNow = DateTime(2027, 1, 2, 10, 0, 0);
    recordedDelays = <Duration>[];
    capturedLogs = <String>[];
    SessionManager.instance.end();
    config.configureForTesting(storage: keyStorage);
    consent.configureForTesting(store: consentStore);
    AiLogSanitizer.setLogSinkForTesting(capturedLogs.add);
    service = createService(_MockHttpClient((_, _) async => http.Response('{}', 500)));
  });

  tearDown(() {
    service.dispose();
    AiLogSanitizer.setLogSinkForTesting(null);
    SessionManager.instance.end();
    config.resetForTesting();
    consent.resetForTesting();
  });

  group('Security & Zero-HTTP Gates (3.5, 3.8)', () {
    test('Local mode: 0 HTTP requests và trả fallback tất định bằng Dart (không dùng LocalQwen)', () async {
      final client = _MockHttpClient((_, _) async => _okGeminiJsonResponse(_validGeminiInsightsPayload()));
      service.dispose();
      service = createService(client);

      SessionManager.instance.activate('uid_user_a');
      await config.init();
      await config.setApiKey(apiKeyUserA);
      await consent.grant(CloudAiFeature.financialInsights);
      await config.setEngineMode(AiConfigService.engineModeLocal);

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      expect(client.requests, isEmpty);
      expect(result.status, FinancialInsightStatus.localInsights);
      expect(result.source, FinancialInsightSource.localDeterministic);
      expect(result.usedFallback, isTrue);
      expect(result.insights, isNotEmpty);
      expect(result.sourceLabel, 'Phân tích tự động trên thiết bị');
    });

    test('Consent financial_insights OFF (dù chat/ocr/voice ON): 0 HTTP requests và fallback local', () async {
      final client = _MockHttpClient((_, _) async => _okGeminiJsonResponse(_validGeminiInsightsPayload()));
      service.dispose();
      service = createService(client);

      SessionManager.instance.activate('uid_user_a');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey(apiKeyUserA);
      await consent.grant(CloudAiFeature.chat);
      await consent.grant(CloudAiFeature.receiptOcr);
      await consent.grant(CloudAiFeature.voice);

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      expect(client.requests, isEmpty);
      expect(result.status, FinancialInsightStatus.consentRequired);
      expect(result.source, FinancialInsightSource.localDeterministic);
      expect(result.usedFallback, isTrue);
      expect(result.insights, isNotEmpty);
    });

    test('Thiếu BYOK API key: 0 HTTP requests và trả apiKeyRequired + fallback local', () async {
      final client = _MockHttpClient((_, _) async => _okGeminiJsonResponse(_validGeminiInsightsPayload()));
      service.dispose();
      service = createService(client);

      SessionManager.instance.activate('uid_user_a');
      await config.init();
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await consent.grant(CloudAiFeature.financialInsights);

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      expect(client.requests, isEmpty);
      expect(result.status, FinancialInsightStatus.apiKeyRequired);
      expect(result.source, FinancialInsightSource.localDeterministic);
      expect(result.usedFallback, isTrue);
    });

    test('Session UID mismatch hoặc chưa đăng nhập: fail-closed unauthenticated, 0 HTTP, không trả insights', () async {
      final client = _MockHttpClient((_, _) async => _okGeminiJsonResponse(_validGeminiInsightsPayload()));
      service.dispose();
      service = createService(client);

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      // Chưa đăng nhập
      final signedOut = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
      );
      expect(client.requests, isEmpty);
      expect(signedOut.status, FinancialInsightStatus.unauthenticated);
      expect(signedOut.insights, isEmpty);
      expect(signedOut.source, isNull);

      // Đã đăng nhập uid_user_a nhưng truyền uid_user_b -> fail-closed
      await enableInsightsCloud(uid: 'uid_user_a');
      final mismatch = await service.generateInsights(
        context: context,
        uid: 'uid_user_b',
        locale: 'vi',
      );
      expect(client.requests, isEmpty);
      expect(mismatch.status, FinancialInsightStatus.unauthenticated);
      expect(mismatch.insights, isEmpty);
      expect(mismatch.source, isNull);
    });
  });

  group('Cloud Execution via GeminiTransport, Validation & Revocation', () {
    test('gọi GeminiTransport bằng header x-goog-api-key (không trên URL), render facts local và không rò dữ liệu nhạy cảm', () async {
      final client = _MockHttpClient((_, _) async => _okGeminiJsonResponse(_validGeminiInsightsPayload()));
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a', apiKey: apiKeyUserA);

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      expect(client.requests, hasLength(1));
      final req = client.requests.single;
      expect(req.url.queryParameters.containsKey('key'), isFalse);
      expect(req.url.toString(), isNot(contains(apiKeyUserA)));
      expect(req.headers['x-goog-api-key'], apiKeyUserA);

      // Payload không chứa uid, key, mô tả, tên danh mục/mục tiêu gốc.
      expect(req.body, isNot(contains('uid_user_a')));
      expect(req.body, isNot(contains(apiKeyUserA)));
      expect(req.body, isNot(contains('Danh mục bí mật A')));
      expect(req.body, isNot(contains('Mục tiêu mua xe bí mật')));
      expect(req.body, isNot(contains('wallet_vcb_secret')));
      expect(req.body, isNot(contains('STK 999888777')));

      expect(result.status, FinancialInsightStatus.cloudSuccess);
      expect(result.source, FinancialInsightSource.cloudGemini);
      expect(result.sourceLabel, 'Nhận định từ Gemini');
      expect(result.isFromCache, isFalse);
      expect(result.usedFallback, isFalse);
      expect(result.insights, hasLength(1));
      expect(result.insights.single.renderedBody, contains('4.500.000đ'));
      expect(result.insights.single.renderedBody, contains('Danh mục tùy chỉnh #1'));
    });

    test('loại insight vi phạm số do model viết; giữ insight hợp lệ; nếu rỗng thì dùng fallback', () async {
      // Trường hợp 1: 1 hợp lệ + 1 vi phạm -> loại vi phạm, giữ hợp lệ.
      final mixedPayload = <String, dynamic>{
        'schemaVersion': 1,
        'insights': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'hallucinated_1',
            'type': 'risk',
            'severity': 'warning',
            'title': 'Cảnh báo chi tiêu',
            'bodyTemplate': 'Bạn đã chi 9.000.000đ vượt mức.',
            'factRefs': <String>['summary.totalExpense'],
            'recommendation': 'Cắt giảm 2.000.000đ tháng sau.',
            'confidence': 'high',
          },
          ...(_validGeminiInsightsPayload()['insights'] as List),
        ],
      };

      var responsePayload = mixedPayload;
      final client = _MockHttpClient((_, _) async => _okGeminiJsonResponse(responsePayload));
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final mixedResult = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );
      expect(mixedResult.status, FinancialInsightStatus.cloudSuccess);
      expect(mixedResult.insights, hasLength(1));
      expect(mixedResult.insights.single.id, 'cloud_top_spending');
      expect(mixedResult.droppedInsightCount, 1);

      // Trường hợp 2: tất cả insight đều vi phạm -> fallback tất định, không ghi cache.
      responsePayload = <String, dynamic>{
        'schemaVersion': 1,
        'insights': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'bad_only',
            'type': 'risk',
            'severity': 'warning',
            'title': 'Giảm chi 30%',
            'bodyTemplate': 'Chi tiêu {{summary.totalExpense}} quá cao.',
            'factRefs': <String>['summary.totalExpense'],
            'recommendation': 'Đặt hạn mức mới.',
            'confidence': 'high',
          },
        ],
      };

      final fallbackResult = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: 'v_all_invalid',
      );
      expect(fallbackResult.status, FinancialInsightStatus.malformedResponse);
      expect(fallbackResult.source, FinancialInsightSource.localDeterministic);
      expect(fallbackResult.usedFallback, isTrue);
      expect(fallbackResult.droppedInsightCount, 1);
      expect(fallbackResult.insights, isNotEmpty);
      expect(capturedLogs.join('\n'), isNot(contains(apiKeyUserA)));
    });

    test('thu hồi consent giữa request ngăn retry kế tiếp và ngăn ghi cache', () async {
      final firstAttemptHit = Completer<void>();
      final client = _MockHttpClient((_, callIdx) async {
        if (callIdx == 0) {
          if (!firstAttemptHit.isCompleted) firstAttemptHit.complete();
          // Thu hồi consent ngay khi server trả 503 trước khi transport kịp retry.
          await consent.revoke(CloudAiFeature.financialInsights);
          return http.Response('{"error":"unavailable"}', 503);
        }
        return _okGeminiJsonResponse(_validGeminiInsightsPayload());
      });

      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      expect(client.requests, hasLength(1), reason: 'Không được retry sau khi consent bị thu hồi');
      expect(result.status, FinancialInsightStatus.consentRequired);
      expect(result.source, FinancialInsightSource.localDeterministic);
      expect(result.usedFallback, isTrue);
      expect(service.cloudCacheEntryCount, 0);
    });
  });

  group('RAM Cache (30 min TTL), Version Dimensions, Dedupe & Session Isolation', () {
    test('cache trong RAM TTL 30 phút và thu hồi consent xóa ngay cloud cache', () async {
      final client = _MockHttpClient((_, _) async => _okGeminiJsonResponse(_validGeminiInsightsPayload()));
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final r1 = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );
      expect(r1.isCloudSuccess, isTrue);
      expect(r1.isFromCache, isFalse);
      expect(client.requests, hasLength(1));
      expect(service.cloudCacheEntryCount, 1);

      // Sau 29 phút: vẫn hit cache, 0 request HTTP mới.
      fakeNow = fakeNow.add(const Duration(minutes: 29));
      final r2 = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );
      expect(r2.isCloudSuccess, isTrue);
      expect(r2.isFromCache, isTrue);
      expect(client.requests, hasLength(1));

      // Sau tổng 30 phút: TTL hết hạn -> gọi lại HTTP.
      fakeNow = fakeNow.add(const Duration(minutes: 1));
      final r3 = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );
      expect(r3.isCloudSuccess, isTrue);
      expect(r3.isFromCache, isFalse);
      expect(client.requests, hasLength(2));
      expect(service.cloudCacheEntryCount, 1);

      // Thu hồi consent -> xóa ngay RAM cloud cache!
      await consent.revoke(CloudAiFeature.financialInsights);
      expect(service.cloudCacheEntryCount, 0);

      // Khi cấp lại consent -> không được trả cache cũ trước lúc thu hồi, phải gọi request mới.
      await consent.grant(CloudAiFeature.financialInsights);
      final r4 = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );
      expect(r4.isFromCache, isFalse);
      expect(client.requests, hasLength(3));
    });

    test('cache key thay đổi theo mọi version dimension (uid, dataVersion, locale, promptVersion, contextVersion, modelFamily)', () {
      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final baseKey = FinancialInsightCacheKey.build(
        uid: 'uid_user_a',
        dataVersion: 'dv_1',
        locale: 'vi',
        promptVersion: 'financial_insight_v1',
        contextVersion: 1,
        modelFamily: 'gemini-3.6-flash',
      );
      final diffUid = FinancialInsightCacheKey.build(
        uid: 'uid_user_b',
        dataVersion: 'dv_1',
        locale: 'vi',
        promptVersion: 'financial_insight_v1',
        contextVersion: 1,
        modelFamily: 'gemini-3.6-flash',
      );
      final diffDataVersion = FinancialInsightCacheKey.build(
        uid: 'uid_user_a',
        dataVersion: 'dv_2',
        locale: 'vi',
        promptVersion: 'financial_insight_v1',
        contextVersion: 1,
        modelFamily: 'gemini-3.6-flash',
      );
      final diffLocale = FinancialInsightCacheKey.build(
        uid: 'uid_user_a',
        dataVersion: 'dv_1',
        locale: 'en',
        promptVersion: 'financial_insight_v1',
        contextVersion: 1,
        modelFamily: 'gemini-3.6-flash',
      );
      final diffPromptVersion = FinancialInsightCacheKey.build(
        uid: 'uid_user_a',
        dataVersion: 'dv_1',
        locale: 'vi',
        promptVersion: 'financial_insight_v2',
        contextVersion: 1,
        modelFamily: 'gemini-3.6-flash',
      );
      final diffContextVersion = FinancialInsightCacheKey.build(
        uid: 'uid_user_a',
        dataVersion: 'dv_1',
        locale: 'vi',
        promptVersion: 'financial_insight_v1',
        contextVersion: 2,
        modelFamily: 'gemini-3.6-flash',
      );
      final diffModelFamily = FinancialInsightCacheKey.build(
        uid: 'uid_user_a',
        dataVersion: 'dv_1',
        locale: 'vi',
        promptVersion: 'financial_insight_v1',
        contextVersion: 1,
        modelFamily: 'gemini-flash-lite-latest',
      );

      final allKeys = <String>{
        baseKey,
        diffUid,
        diffDataVersion,
        diffLocale,
        diffPromptVersion,
        diffContextVersion,
        diffModelFamily,
      };
      expect(allKeys, hasLength(7));
      expect(baseKey, isNot(contains('uid_user_a')));

      // Kiểm tra FinancialInsightService.buildCacheKey khớp theo modelFamily & promptVersion.
      final serviceKeyV1 = service.buildCacheKey(
        uid: 'uid_user_a',
        context: context,
        locale: 'vi',
        dataVersion: 'dv_1',
        modelFamily: 'gemini-3.6-flash',
      );
      expect(serviceKeyV1, baseKey);
    });

    test('in-flight deduplication: 2 lời gọi đồng thời cùng key chỉ gửi 1 HTTP request', () async {
      final gate = Completer<void>();
      final client = _MockHttpClient((_, _) async {
        await gate.future;
        return _okGeminiJsonResponse(_validGeminiInsightsPayload());
      });
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final f1 = service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );
      final f2 = service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      // Cho microtask chạy qua bước checkCloudAccess trước khi mở gate.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      gate.complete();

      final results = await Future.wait<FinancialInsightResult>(<Future<FinancialInsightResult>>[f1, f2]);
      expect(client.requests, hasLength(1));
      expect(results[0].isCloudSuccess, isTrue);
      expect(results[1].isCloudSuccess, isTrue);
      expect(service.inFlightCount, 0);
    });

    test('GeminiCancellationToken hủy request đang chờ và ngăn retry kế tiếp', () async {
      final token = GeminiCancellationToken();
      final client = _MockHttpClient((_, _) async {
        token.cancel();
        return http.Response('{"error":"server"}', 503);
      });
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
        cancellationToken: token,
      );

      expect(client.requests, hasLength(1));
      expect(result.status, FinancialInsightStatus.cancelled);
      expect(result.insights, isEmpty);
      expect(service.cloudCacheEntryCount, 0);
    });

    test('session switch không rò cache giữa UID A và UID B', () async {
      var callNum = 0;
      final client = _MockHttpClient((_, _) async {
        callNum++;
        return _okGeminiJsonResponse(
          _validGeminiInsightsPayload(id: 'cloud_call_$callNum'),
        );
      });
      service.dispose();
      service = createService(client);

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      await enableInsightsCloud(uid: 'uid_user_a', apiKey: apiKeyUserA);
      final resA = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );
      expect(resA.isCloudSuccess, isTrue);
      expect(resA.insights.single.id, 'cloud_call_1');
      expect(service.cloudCacheEntryCount, 1);

      // Đổi sang UID B -> listener session xóa cache của UID A ngay trên microtask kế tiếp.
      SessionManager.instance.beginSwitch();
      await Future<void>.delayed(Duration.zero);
      expect(service.cloudCacheEntryCount, 0);

      await enableInsightsCloud(uid: 'uid_user_b', apiKey: apiKeyUserB);
      final resB = await service.generateInsights(
        context: context,
        uid: 'uid_user_b',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );
      expect(resB.isCloudSuccess, isTrue);
      expect(resB.isFromCache, isFalse);
      expect(resB.insights.single.id, 'cloud_call_2');
      expect(client.requests, hasLength(2));
      expect(client.requests[1].headers['x-goog-api-key'], apiKeyUserB);
    });

    test('đổi phiên giữa request đang chạy bỏ qua phản hồi cũ và không ghi cache', () async {
      final gate = Completer<void>();
      final client = _MockHttpClient((_, _) async {
        await gate.future;
        return _okGeminiJsonResponse(_validGeminiInsightsPayload(id: 'stale_uid_a'));
      });
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a', apiKey: apiKeyUserA);

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final pending = service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      await Future<void>.delayed(const Duration(milliseconds: 10));
      SessionManager.instance.beginSwitch();
      SessionManager.instance.activate('uid_user_b');
      gate.complete();

      final result = await pending;
      expect(result.status, FinancialInsightStatus.cancelled);
      expect(result.insights, isEmpty);
      expect(service.cloudCacheEntryCount, 0);
    });
  });

  group('Offline, 429 (GeminiRetryPolicy.standard), Timeout & Malformed Handling', () {
    test('Offline: 0 HTTP requests và trả status offline + fallback local', () async {
      final client = _MockHttpClient((_, _) async => _okGeminiJsonResponse(_validGeminiInsightsPayload()));
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');
      isOnline = false;

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      expect(client.requests, isEmpty);
      expect(result.status, FinancialInsightStatus.offline);
      expect(result.source, FinancialInsightSource.localDeterministic);
      expect(result.usedFallback, isTrue);
      expect(result.insights, isNotEmpty);
    });

    test('HTTP 429 tuân thủ GeminiRetryPolicy.standard (Retry-After, không failover model khác) và fallback local', () async {
      final client = _MockHttpClient((_, _) async {
        return http.Response(
          '{"error":"rate_limited"}',
          429,
          headers: const <String, String>{'retry-after': '3'},
        );
      });
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      // GeminiRetryPolicy.standard: maxAttemptsPerModel=2, retryOnRateLimit=true, failoverOnRateLimit=false.
      expect(client.requests, hasLength(2));
      expect(client.requests[0].url.path, client.requests[1].url.path);
      expect(recordedDelays, equals(const <Duration>[Duration(seconds: 3)]));
      expect(result.status, FinancialInsightStatus.rateLimited);
      expect(result.source, FinancialInsightSource.localDeterministic);
      expect(result.usedFallback, isTrue);
      expect(result.insights, isNotEmpty);
      expect(service.cloudCacheEntryCount, 0);
    });

    test('Timeout trả status timeout + fallback local, không lưu cache', () async {
      final client = _MockHttpClient((_, _) async {
        throw TimeoutException('request timed out');
      });
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
        candidateModels: const <String>[GeminiTransport.primaryModel],
      );

      expect(result.status, FinancialInsightStatus.timeout);
      expect(result.source, FinancialInsightSource.localDeterministic);
      expect(result.usedFallback, isTrue);
      expect(result.insights, isNotEmpty);
      expect(service.cloudCacheEntryCount, 0);
    });

    test('Malformed JSON response trả status malformedResponse + fallback local, không rò secret trong log', () async {
      final client = _MockHttpClient((_, _) async {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode(<String, dynamic>{
              'candidates': <Map<String, dynamic>>[
                <String, dynamic>{
                  'content': <String, dynamic>{
                    'parts': <Map<String, dynamic>>[
                      <String, dynamic>{'text': 'not-json-at-all'},
                    ],
                  },
                },
              ],
            }),
          ),
          200,
          headers: const <String, String>{
            'content-type': 'application/json; charset=utf-8',
          },
        );
      });
      service.dispose();
      service = createService(client);
      await enableInsightsCloud(uid: 'uid_user_a');

      final report = _sampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final result = await service.generateInsights(
        context: context,
        uid: 'uid_user_a',
        locale: 'vi',
        dataVersion: report.metadata.dataVersion,
      );

      expect(result.status, FinancialInsightStatus.malformedResponse);
      expect(result.source, FinancialInsightSource.localDeterministic);
      expect(result.usedFallback, isTrue);
      expect(result.insights, isNotEmpty);
      expect(service.cloudCacheEntryCount, 0);
      expect(capturedLogs.join('\n'), isNot(contains(apiKeyUserA)));
      expect(capturedLogs.join('\n'), isNot(contains('uid_user_a')));
    });
  });
}
