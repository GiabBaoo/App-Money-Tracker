import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/core/theme/app_theme.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/modules/home/financial_insights_screen.dart';
import 'package:money_tracker_app/modules/home/statistics_screen.dart';
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_context.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_service.dart';
import 'package:money_tracker_app/services/cloud_ai_consent_service.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';
import 'package:money_tracker_app/services/financial_report_loader.dart';
import 'package:money_tracker_app/services/gemini_transport.dart';
import 'package:money_tracker_app/services/language_service.dart';
import 'package:money_tracker_app/widgets/mono_bottom_sheet.dart';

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

class _FakeFinancialReportLoader extends FinancialReportLoader {
  _FakeFinancialReportLoader({
    required this.onLoadMonth,
    this.onLoadRange,
  });

  final Future<FinancialReport> Function(int year, int month) onLoadMonth;
  final Future<FinancialReport> Function(DateTime start, DateTime end)?
  onLoadRange;

  final List<({int year, int month})> loadedMonths = <({int year, int month})>[];
  final List<({DateTime start, DateTime end})> loadedRanges =
      <({DateTime start, DateTime end})>[];

  @override
  Future<FinancialReport> loadMonth({int? year, int? month}) {
    final y = year ?? 2026;
    final m = month ?? 5;
    loadedMonths.add((year: y, month: m));
    return onLoadMonth(y, m);
  }

  @override
  Future<FinancialReport> loadRange({
    required DateTime start,
    required DateTime end,
    DateTime? now,
  }) {
    loadedRanges.add((start: start, end: end));
    if (onLoadRange != null) {
      return onLoadRange!(start, end);
    }
    return onLoadMonth(start.year, start.month);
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

Map<String, dynamic> _validCloudPayload({
  String id = 'cloud_insight_1',
  String title = 'Chi tiêu nổi bật ở {{categories.expense[0].name}}',
}) => <String, dynamic>{
  'schemaVersion': 1,
  'insights': <Map<String, dynamic>>[
    <String, dynamic>{
      'id': id,
      'type': 'spending_pattern',
      'severity': 'warning',
      'title': title,
      'bodyTemplate':
          '{{categories.expense[0].name}} chiếm {{categories.expense[0].sharePct}} với mức {{categories.expense[0].amount}} trên tổng chi {{summary.totalExpense}}.',
      'factRefs': <String>[
        'categories.expense[0].name',
        'categories.expense[0].sharePct',
        'categories.expense[0].amount',
        'summary.totalExpense',
      ],
      'recommendation':
          'Rà soát định kỳ nhóm {{categories.expense[0].name}} để tối ưu chi tiêu.',
      'confidence': 'high',
    },
  ],
};

FinancialReport _buildSampleReport({
  required int year,
  required int month,
  String uid = 'uid_user_a',
  double income = 20000000,
  double expense = 4500000,
  bool includeBudget = true,
  bool includeGoal = true,
  bool empty = false,
}) {
  final range = FinancialReportBuilder.monthRange(year, month);
  if (empty) {
    return FinancialReportBuilder.build(
      transactions: const <TransactionModel>[],
      start: range.start,
      end: range.end,
      now: DateTime(year, month, 20),
    );
  }
  return FinancialReportBuilder.build(
    transactions: <TransactionModel>[
      TransactionModel(
        id: 'tx_inc_${year}_$month',
        uid: uid,
        type: 'income',
        category: 'Lương Công Ty Bí Mật',
        categoryIconCode: 0,
        amount: income,
        date: DateTime(year, month, 2),
        time: '09:00',
        description: 'Ghi chú lương bí mật',
        walletId: 'wallet_secret_1',
      ),
      TransactionModel(
        id: 'tx_exp_${year}_$month',
        uid: uid,
        type: 'expense',
        category: 'Danh mục nhạy cảm A',
        categoryIconCode: 0,
        amount: expense,
        date: DateTime(year, month, 9),
        time: '19:30',
        description: 'Chi tiêu nhạy cảm',
        walletId: 'wallet_secret_1',
      ),
    ],
    start: range.start,
    end: range.end,
    budgets: includeBudget
        ? <BudgetModel>[
            BudgetModel(
              id: 'b_${year}_$month',
              uid: uid,
              category: 'Danh mục nhạy cảm A',
              limitAmount: 3000000,
              month: month,
              year: year,
            ),
          ]
        : const <BudgetModel>[],
    goals: includeGoal
        ? <GoalModel>[
            GoalModel(
              id: 'g_${year}_$month',
              uid: uid,
              title: 'Mục tiêu mua nhà bí mật',
              targetAmount: 50000000,
              currentAmount: 15000000,
              deadline: DateTime(year + 1, month, 1),
              iconCode: 0,
              colorValue: 0,
            ),
          ]
        : const <GoalModel>[],
    walletCurrencies: const <String, String>{'wallet_secret_1': 'VND'},
    now: DateTime(year, month, 20),
  );
}

FinancialReport _buildMultiMonthReport() {
  final start = DateTime(2026, 3, 1);
  final end = DateTime(2026, 5, 31, 23, 59, 59, 999);
  return FinancialReportBuilder.build(
    transactions: <TransactionModel>[
      TransactionModel(
        id: 'tx_mm_1',
        uid: 'uid_user_a',
        type: 'expense',
        category: 'Ăn uống',
        categoryIconCode: 0,
        amount: 2500000,
        date: DateTime(2026, 4, 12),
        time: '12:00',
        description: 'Ăn trưa',
        walletId: 'w1',
      ),
    ],
    start: start,
    end: end,
    budgets: const <BudgetModel>[],
    walletCurrencies: const <String, String>{'w1': 'VND'},
    now: DateTime(2026, 5, 20),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final config = AiConfigService();
  final consent = CloudAiConsentService();
  late _MemKeyStorage keyStorage;
  late _MemConsentStore consentStore;

  final fixedNow = DateTime(2026, 5, 20, 10, 30);
  const testApiKey = 'AIzaSySecretUiTestKey_9876543210_DO_NOT_LEAK';

  setUp(() async {
    SessionManager.instance.end();
    keyStorage = _MemKeyStorage();
    consentStore = _MemConsentStore();
    config.configureForTesting(storage: keyStorage);
    consent.configureForTesting(store: consentStore);
    await LanguageService.instance.setLanguage('vi');
    SessionManager.instance.activate('uid_user_a');
    await config.init();
  });

  tearDown(() async {
    await LanguageService.instance.setLanguage('vi');
    SessionManager.instance.end();
    config.resetForTesting();
    consent.resetForTesting();
  });

  FinancialInsightService buildInsightService({
    required _MockHttpClient httpClient,
    bool Function()? isOnlineProvider,
  }) {
    final transport = GeminiTransport(
      client: httpClient,
      configService: config,
      consentService: consent,
      sessionManager: SessionManager.instance,
      isOnlineProvider: isOnlineProvider ?? () => true,
      delayProvider: (_) async {},
    );
    return FinancialInsightService(
      transport: transport,
      configService: config,
      consentService: consent,
      sessionManager: SessionManager.instance,
      clockProvider: () => fixedNow,
    );
  }

  Widget wrapApp(
    Widget home, {
    ThemeMode themeMode = ThemeMode.light,
    TextScaler textScaler = TextScaler.noScaling,
  }) {
    return LanguageScope(
      service: LanguageService.instance,
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: themeMode,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: child!,
        ),
        home: home,
      ),
    );
  }

  group('Phase 4.6 — Financial Insights UI Widget Tests (Checklist 4.7)', () {
    testWidgets(
      '1. Entry point trong StatisticsScreen hiển thị đúng, mở màn hình chi tiết và Back an toàn (0 cloud call khi mở)',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            StatisticsScreen(
              transactionsStream: Stream<List<TransactionModel>>.value(
                <TransactionModel>[
                  TransactionModel(
                    id: 'tx_stat_1',
                    uid: 'uid_user_a',
                    type: 'expense',
                    category: 'Ăn uống',
                    categoryIconCode: 0,
                    amount: 120000,
                    date: DateTime.now(),
                    description: 'Phở',
                    walletId: 'w1',
                  ),
                ],
              ),
              financialInsightsBuilder: (_) => FinancialInsightsScreen(
                reportLoader: loader,
                insightService: insightService,
                nowProvider: () => fixedNow,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final entryCard = find.byKey(
          const Key('statistics_financial_insights_entry_card'),
        );
        await tester.scrollUntilVisible(
          entryCard,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(entryCard, findsOneWidget);
        expect(find.text('Phân tích tài chính AI'), findsOneWidget);

        await tester.tap(entryCard);
        await tester.pumpAndSettle();

        expect(find.byType(FinancialInsightsScreen), findsOneWidget);
        expect(find.byKey(const Key('insights_state_idle')), findsOneWidget);
        expect(find.byKey(const Key('insights_facts_section')), findsOneWidget);
        // Không tự gọi cloud khi mở màn hình!
        expect(httpClient.requests, isEmpty);

        // Quay lại StatisticsScreen
        await tester.tap(find.byKey(const Key('insights_back_btn')));
        await tester.pumpAndSettle();
        expect(find.byType(StatisticsScreen), findsOneWidget);
      },
    );

    testWidgets(
      '2. Consent OFF (dù Chat/OCR/Voice ON) hiển thị consent required + fallback local, 0 HTTP request',
      (tester) async {
        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.chat);
        await consent.grant(CloudAiFeature.receiptOcr);
        await consent.grant(CloudAiFeature.voice);
        // financialInsights mặc định OFF

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Facts đã tách rõ & tên danh mục/mục tiêu vẫn ẩn danh
        expect(find.textContaining('Danh mục tùy chỉnh #1'), findsWidgets);
        expect(find.textContaining('Mục tiêu #1'), findsWidgets);
        expect(find.textContaining('Danh mục nhạy cảm A'), findsNothing);
        expect(find.textContaining('Mục tiêu mua nhà bí mật'), findsNothing);
        // Không lộ raw API key trên màn hình
        expect(find.textContaining(testApiKey), findsNothing);
        expect(httpClient.requests, isEmpty);

        // Bấm nút phân tích -> fallback local, 0 HTTP
        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();

        expect(httpClient.requests, isEmpty);
        expect(
          find.byKey(const Key('insights_state_consent_required')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('insights_source_local')), findsOneWidget);
        expect(find.text('Phân tích tự động trên thiết bị'), findsOneWidget);
      },
    );

    testWidgets(
      '3. Grant consent + BYOK hợp lệ hiển thị loading rồi cloud success (nhãn Gemini đúng, không tự gọi khi mở)',
      (tester) async {
        final completer = Completer<http.Response>();
        final httpClient = _MockHttpClient((req, idx) => completer.future);
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Chưa bấm nút -> 0 request cloud
        expect(httpClient.requests, isEmpty);
        expect(find.byKey(const Key('insights_state_idle')), findsOneWidget);

        // Bấm nút phân tích -> hiện loading
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pump();

        expect(find.byKey(const Key('insights_loading_state')), findsOneWidget);
        expect(httpClient.requests, hasLength(1));

        // Hoàn tất phản hồi cloud
        completer.complete(_okGeminiJsonResponse(_validCloudPayload()));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('insights_source_cloud')), findsOneWidget);
        expect(find.text('Nhận định từ Gemini'), findsOneWidget);
        expect(find.byKey(const Key('insight_item_cloud_insight_1')), findsOneWidget);
        expect(find.textContaining('4.500.000'), findsWidgets);
        expect(find.textContaining(testApiKey), findsNothing);
      },
    );

    testWidgets(
      '4. Thiếu BYOK API key hiển thị CTA mở Cài đặt AI + local fallback, 0 HTTP request',
      (tester) async {
        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await consent.grant(CloudAiFeature.financialInsights);
        // Không cấu hình API key

        var openedAiSettings = 0;
        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
              onOpenAiSettings: () => openedAiSettings++,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();

        expect(httpClient.requests, isEmpty);
        expect(
          find.byKey(const Key('insights_state_api_key_required')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('insights_source_local')), findsOneWidget);

        final cta = find.byKey(const Key('insights_open_ai_settings_btn'));
        expect(cta, findsOneWidget);
        await tester.ensureVisible(cta);
        await tester.tap(cta);
        await tester.pump();
        expect(openedAiSettings, 1);
      },
    );

    testWidgets(
      '5. Chế độ Local (Local Qwen active) hiển thị nhãn phân tích trên thiết bị đúng, 0 HTTP',
      (tester) async {
        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeLocal);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();

        expect(httpClient.requests, isEmpty);
        expect(find.byKey(const Key('insights_state_local_only')), findsOneWidget);
        expect(find.byKey(const Key('insights_source_local')), findsOneWidget);
        expect(find.text('Phân tích tự động trên thiết bị'), findsOneWidget);
        expect(find.textContaining('không dùng Local Qwen'), findsOneWidget);
      },
    );

    testWidgets(
      '6. Offline / 429 rate limited / timeout / malformed response / server error đều hiển thị fallback kèm lý do an toàn',
      (tester) async {
        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        // 6a. Offline
        final offlineHttp = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final offlineSvc = buildInsightService(
          httpClient: offlineHttp,
          isOnlineProvider: () => false,
        );
        addTearDown(offlineSvc.dispose);

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: offlineSvc,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();
        expect(offlineHttp.requests, isEmpty);
        expect(find.byKey(const Key('insights_state_offline')), findsOneWidget);
        expect(find.byKey(const Key('insights_source_local')), findsOneWidget);

        // 6b. Rate limited (429) — không tự retry vô hạn
        final rateHttp = _MockHttpClient(
          (req, idx) async => http.Response(
            '{"error":{"message":"Quota exceeded"}}',
            429,
            headers: const {'retry-after': '1'},
          ),
        );
        final rateSvc = buildInsightService(httpClient: rateHttp);
        addTearDown(rateSvc.dispose);

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              key: const ValueKey('rate_429'),
              reportLoader: loader,
              insightService: rateSvc,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('insights_state_rate_limited')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('insights_source_local')), findsOneWidget);

        // 6c. Timeout
        final timeoutHttp = _MockHttpClient(
          (req, idx) => Future<http.Response>.error(
            TimeoutException('Simulated timeout $testApiKey'),
          ),
        );
        final timeoutSvc = buildInsightService(httpClient: timeoutHttp);
        addTearDown(timeoutSvc.dispose);

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              key: const ValueKey('timeout_case'),
              reportLoader: loader,
              insightService: timeoutSvc,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('insights_state_error')), findsOneWidget);
        expect(find.textContaining('quá thời gian chờ'), findsOneWidget);
        expect(find.textContaining(testApiKey), findsNothing);

        // 6d. Malformed / hallucinated response bị validator từ chối -> fallback local
        final hallucinatedHttp = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(<String, dynamic>{
            'schemaVersion': 1,
            'insights': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'bad_1',
                'type': 'risk',
                'severity': 'warning',
                'title': 'Cảnh báo bịa số',
                'bodyTemplate': 'Bạn đã tiêu 99999999 đồng tháng này.',
                'factRefs': <String>['summary.totalExpense'],
                'recommendation': 'Giảm ngay 5000000 đồng.',
                'confidence': 'high',
              },
            ],
          }),
        );
        final hallucinatedSvc = buildInsightService(
          httpClient: hallucinatedHttp,
        );
        addTearDown(hallucinatedSvc.dispose);

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              key: const ValueKey('malformed_case'),
              reportLoader: loader,
              insightService: hallucinatedSvc,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('insights_state_error')), findsOneWidget);
        expect(find.textContaining('không đạt kiểm định'), findsOneWidget);
        expect(find.textContaining('99999999'), findsNothing);
        expect(find.byKey(const Key('insights_source_local')), findsOneWidget);

        // 6e. Unavailable (500) -> không lộ raw error hay key
        final errorHttp = _MockHttpClient(
          (req, idx) async => http.Response(
            'Internal raw error with $testApiKey',
            500,
          ),
        );
        final errorSvc = buildInsightService(httpClient: errorHttp);
        addTearDown(errorSvc.dispose);

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              key: const ValueKey('server_500_case'),
              reportLoader: loader,
              insightService: errorSvc,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('insights_state_error')), findsOneWidget);
        expect(find.textContaining(testApiKey), findsNothing);
        expect(find.textContaining('Internal raw error'), findsNothing);
      },
    );

    testWidgets(
      '7. Empty / insufficient data hiển thị trạng thái rỗng rõ ràng',
      (tester) async {
        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeLocal);
        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async =>
              _buildSampleReport(year: y, month: m, empty: true),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('insights_state_empty')), findsOneWidget);
      },
    );

    testWidgets(
      '8. Unsupported currency fail-closed, vô hiệu hóa nút phân tích và 0 HTTP request',
      (tester) async {
        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async =>
              throw UnsupportedInsightCurrencyException('USD'),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('insights_state_unsupported_currency')),
          findsOneWidget,
        );
        final btn = tester.widget<ElevatedButton>(
          find.byKey(const Key('insights_analyze_button')),
        );
        expect(btn.onPressed, isNull);
        expect(httpClient.requests, isEmpty);
      },
    );

    testWidgets(
      '9. Revoke consent khi đang ở màn hình (kể cả đang loading và sau cloud success) cập nhật UI ngay và chặn request mới',
      (tester) async {
        final completer = Completer<http.Response>();
        final httpClient = _MockHttpClient((req, idx) {
          if (idx == 0) {
            return Future<http.Response>.value(
              _okGeminiJsonResponse(_validCloudPayload()),
            );
          }
          return completer.future;
        });
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 9a. Cloud success -> tắt switch consent -> xóa ngay cloud narrative và hiện consent required
        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('insights_source_cloud')), findsOneWidget);
        expect(httpClient.requests, hasLength(1));

        await tester.ensureVisible(
          find.byKey(const Key('insights_consent_switch')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_consent_switch')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('insights_source_cloud')), findsNothing);
        expect(
          find.byKey(const Key('insights_state_consent_required')),
          findsOneWidget,
        );

        // Bấm phân tích tiếp sau khi thu hồi -> 0 request cloud mới
        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();
        expect(httpClient.requests, hasLength(1));

        // 9b. Bật lại consent -> đang loading -> thu hồi ngay -> dừng loading & bỏ qua response cũ
        await tester.ensureVisible(
          find.byKey(const Key('insights_consent_switch')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_consent_switch')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pump();
        expect(find.byKey(const Key('insights_loading_state')), findsOneWidget);
        expect(httpClient.requests, hasLength(2));

        await consent.revoke(CloudAiFeature.financialInsights);
        await tester.pump();
        expect(find.byKey(const Key('insights_loading_state')), findsNothing);
        expect(
          find.byKey(const Key('insights_state_consent_required')),
          findsOneWidget,
        );

        // Response cũ hoàn tất muộn không được phép ghi đè UI
        completer.complete(
          _okGeminiJsonResponse(
            _validCloudPayload(id: 'stale_after_revoke', title: 'Stale cloud'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('insights_source_cloud')), findsNothing);
        expect(find.textContaining('Stale cloud'), findsNothing);
      },
    );

    testWidgets(
      '10. Đổi kỳ Tháng này <-> Tháng trước hủy & bỏ qua stale result và không tự gọi cloud',
      (tester) async {
        final month5Completer = Completer<http.Response>();
        final httpClient = _MockHttpClient((req, idx) => month5Completer.future);
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(
            year: y,
            month: m,
            expense: m == 5 ? 4500000 : 1800000,
          ),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(loader.loadedMonths.last, (year: 2026, month: 5));

        // Bấm phân tích cho Tháng này (đang in-flight)
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pump();
        expect(find.byKey(const Key('insights_loading_state')), findsOneWidget);
        expect(httpClient.requests, hasLength(1));

        // Chuyển sang Tháng trước trong lúc request cũ đang chạy
        await tester.tap(find.byKey(const Key('period_last_month')));
        await tester.pumpAndSettle();
        expect(loader.loadedMonths.last, (year: 2026, month: 4));

        // Response cũ của tháng 5 về muộn -> bị bỏ qua hoàn toàn
        month5Completer.complete(
          _okGeminiJsonResponse(
            _validCloudPayload(
              id: 'stale_may_insight',
              title: 'STALE_MAY_INSIGHT',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('STALE_MAY_INSIGHT'), findsNothing);
        expect(find.byKey(const Key('insights_state_idle')), findsOneWidget);
        expect(find.textContaining('1.800.000'), findsWidgets);
        // Không tự gọi cloud cho Tháng trước
        expect(httpClient.requests, hasLength(1));
      },
    );

    testWidgets(
      '11. Logout / đổi tài khoản xóa ngay insight của user trước',
      (tester) async {
        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(
            _validCloudPayload(
              id: 'user_a_cloud',
              title: 'USER_A_PRIVATE_INSIGHT',
            ),
          ),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async {
            final activeUid = SessionManager.instance.uidOrNull ?? 'none';
            return _buildSampleReport(
              year: y,
              month: m,
              uid: activeUid,
              expense: activeUid == 'uid_user_a' ? 4500000 : 900000,
            );
          },
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();
        expect(find.textContaining('USER_A_PRIVATE_INSIGHT'), findsOneWidget);

        // Chuyển sang tài khoản B
        SessionManager.instance.beginSwitch();
        SessionManager.instance.activate('uid_user_b');
        await tester.pumpAndSettle();

        expect(find.textContaining('USER_A_PRIVATE_INSIGHT'), findsNothing);
        expect(find.byKey(const Key('insights_source_cloud')), findsNothing);
        expect(find.textContaining('900.000'), findsWidgets);

        // Đăng xuất -> unauthenticated, không còn facts/insights
        SessionManager.instance.end();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('insights_state_unauthenticated')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('insights_facts_section')), findsNothing);
      },
    );

    testWidgets(
      '12. Double tap chống gửi trùng request (in-flight dedupe) + nút Hủy thủ công',
      (tester) async {
        final completer = Completer<http.Response>();
        final httpClient = _MockHttpClient((req, idx) => completer.future);
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final analyzeBtn = find.byKey(const Key('insights_analyze_button'));
        await tester.tap(analyzeBtn);
        await tester.tap(analyzeBtn, warnIfMissed: false);
        await tester.pump();

        expect(httpClient.requests, hasLength(1));
        expect(find.byKey(const Key('insights_loading_state')), findsOneWidget);

        // Bấm Hủy thủ công -> chuyển trạng thái cancelled
        final cancelBtn = find.byKey(const Key('insights_cancel_loading_btn'));
        await tester.ensureVisible(cancelBtn);
        await tester.pump();
        await tester.tap(cancelBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('insights_state_cancelled')),
          findsOneWidget,
        );

        completer.complete(_okGeminiJsonResponse(_validCloudPayload()));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('insights_source_cloud')), findsNothing);
      },
    );

    testWidgets(
      '13. Multi-month budget limitation notice hiển thị đúng copy bắt buộc (vi/en)',
      (tester) async {
        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
          onLoadRange: (s, e) async => _buildMultiMonthReport(),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
              initialCustomRange: DateTimeRange(
                start: DateTime(2026, 3, 1),
                end: DateTime(2026, 5, 31),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final notice = find.byKey(const Key('multi_month_budget_notice'));
        await tester.scrollUntilVisible(
          notice,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        expect(notice, findsOneWidget);
        expect(
          find.text(
            'Phần tổng quan ngân sách hiện chỉ hỗ trợ báo cáo trong cùng một tháng. Báo cáo kỳ nhiều tháng sẽ không bao gồm dữ liệu ngân sách.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '14. Privacy details bottom sheet chỉ có đúng 1 drag handle (không nested/duplicate handle)',
      (tester) async {
        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(_validCloudPayload()),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('insights_privacy_details_btn')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('mono_bottom_sheet_drag_handle')),
          findsOneWidget,
        );
        expect(find.byType(MonoBottomSheetContainer), findsOneWidget);
        expect(
          find.byKey(const Key('insights_sheet_privacy_policy_btn')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '15. Hỗ trợ EN localization, Dark theme, màn hình nhỏ 360x640 và text scaling 1.8x không overflow',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await LanguageService.instance.setLanguage('en');
        await config.setEngineMode(AiConfigService.engineModeCloud);
        await config.setApiKey(testApiKey);
        await consent.grant(CloudAiFeature.financialInsights);

        final httpClient = _MockHttpClient(
          (req, idx) async => _okGeminiJsonResponse(
            _validCloudPayload(
              id: 'en_cloud_1',
              title: 'Top spending in {{categories.expense[0].name}}',
            ),
          ),
        );
        final insightService = buildInsightService(httpClient: httpClient);
        addTearDown(insightService.dispose);

        final loader = _FakeFinancialReportLoader(
          onLoadMonth: (y, m) async => _buildSampleReport(year: y, month: m),
        );

        await tester.pumpWidget(
          wrapApp(
            FinancialInsightsScreen(
              reportLoader: loader,
              insightService: insightService,
              nowProvider: () => fixedNow,
            ),
            themeMode: ThemeMode.dark,
            textScaler: const TextScaler.linear(1.8),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('AI Financial Insights'), findsOneWidget);
        expect(find.text('This month'), findsOneWidget);
        expect(find.text('Last month'), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(const Key('insights_analyze_button')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('insights_analyze_button')));
        await tester.pumpAndSettle();

        expect(find.text('Gemini AI Insights'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
