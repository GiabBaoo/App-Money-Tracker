import 'dart:convert';

import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/modules/home/export_report_screen.dart';
import 'package:money_tracker_app/services/ai_action_handler.dart';
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_prompt_context.dart';
import 'package:money_tracker_app/services/ai_nlu/report_period_parser.dart';
import 'package:money_tracker_app/services/cloud_ai_consent_service.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';
import 'package:money_tracker_app/services/financial_report_loader.dart';
import 'package:money_tracker_app/services/gemini_ai_service.dart';
import 'package:money_tracker_app/services/local_qwen_service.dart';
import 'package:money_tracker_app/services/report_export_service.dart';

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

class _TrapHttpClient extends http.BaseClient {
  int callCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    callCount++;
    final req = request as http.Request;
    final envelope = {
      'candidates': [
        {
          'content': {
            'parts': [
              {
                'text': jsonEncode({
                  'intent': 'unknown',
                  'action': 'spendingReport',
                  'reportPeriod': 'month',
                  'transactions': <Object>[],
                  'missingFields': <String>[],
                  'reply': 'Báo cáo tháng 01/2027: 99.000đ (LLM đoán sai)',
                }),
              },
            ],
          },
        },
      ],
    };
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(jsonEncode(envelope))),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: req,
    );
  }
}

class _FakeFinancialReportLoader implements FinancialReportLoader {
  final List<TransactionModel> allTransactions;
  final List<BudgetModel> allBudgets;
  final List<({DateTime start, DateTime end})> requestedRanges = [];

  _FakeFinancialReportLoader({
    required this.allTransactions,
    this.allBudgets = const [],
  });

  @override
  Future<FinancialReport> loadRange({
    required DateTime start,
    required DateTime end,
    DateTime? now,
  }) async {
    requestedRanges.add((start: start, end: end));
    return FinancialReportBuilder.build(
      transactions: allTransactions,
      budgets: allBudgets,
      start: start,
      end: end,
      walletCurrencies: const {'w_vnd': 'VND'},
      now: now ?? DateTime(2027, 1, 2, 11, 15),
    );
  }

  @override
  Future<FinancialReport> loadMonth({int? year, int? month}) async {
    final current = DateTime(2027, 1, 2, 11, 15);
    final range = FinancialReportBuilder.monthRange(
      year ?? current.year,
      month ?? current.month,
    );
    return loadRange(start: range.start, end: range.end, now: current);
  }
}

TransactionModel _tx(
  String id,
  String type,
  double amount,
  DateTime date, {
  String category = 'Ăn uống',
  String description = 'Giao dịch mẫu',
  String? transferId,
}) => TransactionModel(
  id: id,
  uid: 'uid_report_test',
  type: type,
  category: category,
  categoryIconCode: 0,
  amount: amount,
  date: date,
  description: description,
  transferId: transferId,
  walletId: 'w_vnd',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fixedNow = DateTime(2027, 1, 2, 11, 15);

  final sampleTxs = <TransactionModel>[
    // Tháng 12/2026: thu 12.000.000đ, chi hoạt động 650.000đ + phí chuyển khoản 5.000đ = 655.000đ
    _tx(
      'dec_inc',
      'income',
      12000000,
      DateTime(2026, 12, 5),
      category: 'Tiền lương',
      description: 'Lương tháng 12/2026',
    ),
    _tx(
      'dec_exp_1',
      'expense',
      450000,
      DateTime(2026, 12, 15),
      category: 'Ăn uống',
      description: 'Ăn tối tháng 12',
    ),
    _tx(
      'dec_exp_2',
      'expense',
      200000,
      DateTime(2026, 12, 28),
      category: 'Di chuyển',
      description: 'Đổ xăng cuối năm',
    ),
    _tx(
      'dec_tr_out',
      'expense',
      1005000,
      DateTime(2026, 12, 20),
      category: 'Chuyển tiền',
      transferId: 'T_DEC',
    ),
    _tx(
      'dec_tr_in',
      'income',
      1000000,
      DateTime(2026, 12, 20),
      category: 'Nhận chuyển tiền',
      transferId: 'T_DEC',
    ),
    // Tháng 06/2026 (để test báo cáo cả năm 2026)
    _tx(
      'jun_exp',
      'expense',
      1000000,
      DateTime(2026, 6, 10),
      category: 'Mua sắm',
      description: 'Mua đồ tháng 6',
    ),
    // Tháng 01/2027 (kỳ hiện tại — tuyệt đối không được lẫn vào tháng 12/2026 hay năm 2026)
    _tx(
      'jan_exp',
      'expense',
      99000,
      DateTime(2027, 1, 1),
      category: 'Ăn uống',
      description: 'Cà phê năm mới',
    ),
  ];

  group('1. ReportPeriodParser — phân tích kỳ báo cáo tất định bằng code cục bộ', () {
    test('parse chính xác tất cả định dạng chuẩn tại ngày 02/01/2027', () {
      final p1 = ReportPeriodParser.parse(
        'xuất báo cáo tài chính tháng 12 năm 2026',
        now: fixedNow,
      );
      expect(p1.isResolved, isTrue);
      expect(p1.canonicalPeriodKey, '2026-12');
      expect(p1.rangeDisplay, '01/12/2026 – 31/12/2026');

      final p2 = ReportPeriodParser.parse('báo cáo tháng 12/2026', now: fixedNow);
      expect(p2.isResolved, isTrue);
      expect(p2.canonicalPeriodKey, '2026-12');
      expect(p2.rangeDisplay, '01/12/2026 – 31/12/2026');

      // Tránh nhận nhầm "4 năm" trong "tháng 4 năm 2026" thành "nhiều năm"
      final p2b = ReportPeriodParser.parse(
        'báo cáo tháng 4 năm 2026',
        now: fixedNow,
      );
      expect(p2b.isResolved, isTrue);
      expect(p2b.canonicalPeriodKey, '2026-04');
      expect(p2b.rangeDisplay, '01/04/2026 – 30/04/2026');

      // "tháng 12" không kèm năm ngày 02/01/2027 = tháng 12 gần nhất đã qua (12/2026)
      final p3 = ReportPeriodParser.parse('báo cáo tháng 12', now: fixedNow);
      expect(p3.isResolved, isTrue);
      expect(p3.canonicalPeriodKey, '2026-12');
      expect(p3.rangeDisplay, '01/12/2026 – 31/12/2026');

      // "tháng 1" không kèm năm ngày 02/01/2027 = tháng 1 đang diễn ra (01/2027)
      final p3Ongoing = ReportPeriodParser.parse('báo cáo tháng 1', now: fixedNow);
      expect(p3Ongoing.isResolved, isTrue);
      expect(p3Ongoing.canonicalPeriodKey, '2027-01');
      expect(p3Ongoing.rangeDisplay, '01/01/2027 – 31/01/2027');

      final p4 = ReportPeriodParser.parse('báo cáo tháng trước', now: fixedNow);
      expect(p4.isResolved, isTrue);
      expect(p4.canonicalPeriodKey, '2026-12');
      expect(p4.rangeDisplay, '01/12/2026 – 31/12/2026');

      final p5 = ReportPeriodParser.parse('báo cáo tháng này', now: fixedNow);
      expect(p5.isResolved, isTrue);
      expect(p5.canonicalPeriodKey, 'month');
      expect(p5.rangeDisplay, '01/01/2027 – 31/01/2027');

      final p6 = ReportPeriodParser.parse('xuất báo cáo năm 2026', now: fixedNow);
      expect(p6.isResolved, isTrue);
      expect(p6.canonicalPeriodKey, '2026');
      expect(p6.rangeDisplay, '01/01/2026 – 31/12/2026');
    });

    test('"tháng 12" không kèm năm xử lý đúng cả khi đang ở tháng 12 và khi đang ở giữa năm', () {
      final midDec = ReportPeriodParser.parse(
        'tháng 12 tôi chi bao nhiêu',
        now: DateTime(2026, 12, 15),
      );
      expect(midDec.canonicalPeriodKey, '2026-12');
      expect(midDec.rangeDisplay, '01/12/2026 – 31/12/2026');

      final midJune = ReportPeriodParser.parse(
        'tháng 12 tôi chi bao nhiêu',
        now: DateTime(2026, 6, 15),
      );
      expect(midJune.canonicalPeriodKey, '2025-12');
      expect(midJune.rangeDisplay, '01/12/2025 – 31/12/2025');

      final pastMonthSameYear = ReportPeriodParser.parse(
        'tháng 3 tôi chi bao nhiêu',
        now: DateTime(2026, 6, 15),
      );
      expect(pastMonthSameYear.canonicalPeriodKey, '2026-03');
      expect(pastMonthSameYear.rangeDisplay, '01/03/2026 – 31/03/2026');
    });

    test('loại kỳ chưa hỗ trợ, quý không hợp lệ hoặc kỳ tương lai trả unsupported và hỏi lại', () {
      for (final query in [
        'báo cáo 6 tháng đầu năm',
        'báo cáo từ ngày 05/12/2026 đến 20/12/2026',
        'báo cáo tháng 13 năm 2026',
        'xuất báo cáo tháng 5 năm 2028',
        'báo cáo năm 2029',
        'xuất báo cáo quý 5',
        'báo cáo quy 5 nam 2026',
        'báo cáo Q5/2026',
        'báo cáo quý 0',
        'báo cáo quý V',
        'xuất báo cáo quý 2 năm 2027',
        'báo cáo Q3/2027',
        'báo cáo quý sau',
      ]) {
        final p = ReportPeriodParser.parse(query, now: fixedNow);
        expect(p.isUnsupported, isTrue, reason: '"$query" phải trả unsupported');
        expect(p.clarifyMessage, isNotEmpty);
      }
    });

    test('parse chính xác báo cáo theo QUÝ (có dấu, không dấu, La Mã, chữ, Qx/YYYY, tương đối) tại ngày 02/01/2027', () {
      for (final q4Phrase in [
        'quý 4',
        'quy 4',
        'quý IV',
        'quy iv',
        'quý tư',
        'quy tu',
        'quý bốn',
        'quý 4 năm 2026',
        'quy 4 nam 2026',
        'quý 4/2026',
        'quy 4/2026',
        'Q4/2026',
        'q4/2026',
        'quý trước',
        'quy truoc',
      ]) {
        final p = ReportPeriodParser.parse('báo cáo $q4Phrase', now: fixedNow);
        expect(p.isResolved, isTrue, reason: '"$q4Phrase" phải resolve');
        expect(p.kind, ReportPeriodKind.quarter);
        expect(p.canonicalPeriodKey, '2026-Q4', reason: q4Phrase);
        expect(p.rangeDisplay, '01/10/2026 – 31/12/2026', reason: q4Phrase);
        expect(p.start, DateTime(2026, 10, 1));
        expect(p.end, DateTime(2026, 12, 31, 23, 59, 59, 999));
      }

      // Quý này (02/01/2027) -> 01/01/2027 – 02/01/2027
      for (final currentQ in ['quý này', 'quy nay', 'quý 1', 'quý I', 'quý nhất']) {
        final p = ReportPeriodParser.parse('báo cáo $currentQ', now: fixedNow);
        expect(p.isResolved, isTrue, reason: currentQ);
        expect(p.canonicalPeriodKey, '2027-Q1', reason: currentQ);
        expect(p.rangeDisplay, '01/01/2027 – 02/01/2027', reason: currentQ);
      }

      // Kiểm tra ranh giới đầy đủ 4 quý năm 2026
      expect(
        ReportPeriodParser.parse('báo cáo quý 1 năm 2026', now: fixedNow).rangeDisplay,
        '01/01/2026 – 31/03/2026',
      );
      expect(
        ReportPeriodParser.parse('báo cáo quý 2 năm 2026', now: fixedNow).rangeDisplay,
        '01/04/2026 – 30/06/2026',
      );
      expect(
        ReportPeriodParser.parse('báo cáo quý 3 năm 2026', now: fixedNow).rangeDisplay,
        '01/07/2026 – 30/09/2026',
      );
      expect(
        ReportPeriodParser.parse('báo cáo quý 4 năm 2026', now: fixedNow).rangeDisplay,
        '01/10/2026 – 31/12/2026',
      );

      // Giữa năm (15/05/2026): quý 4 không ghi năm = quý 4/2025; quý 2 = đang diễn ra
      final midMay = DateTime(2026, 5, 15);
      expect(
        ReportPeriodParser.parse('quý 4 tôi chi bao nhiêu', now: midMay).rangeDisplay,
        '01/10/2025 – 31/12/2025',
      );
      expect(
        ReportPeriodParser.parse('quý 2 tôi chi bao nhiêu', now: midMay).rangeDisplay,
        '01/04/2026 – 15/05/2026',
      );
    });
  });

  group('2. Regression bug 02/01/2027 — Cloud Gemini, Local Qwen, Export & Câu hỏi thường', () {
    late _FakeFinancialReportLoader fakeLoader;
    late _TrapHttpClient trapClient;
    final config = AiConfigService();
    final consent = CloudAiConsentService();
    final gemini = GeminiAiService();
    final qwen = LocalQwenService();

    setUp(() async {
      fakeLoader = _FakeFinancialReportLoader(allTransactions: sampleTxs);
      trapClient = _TrapHttpClient();

      SessionManager.instance.end();
      config.configureForTesting(storage: _MemKeyStorage());
      consent.configureForTesting(store: _MemConsentStore());
      SessionManager.instance.activate('uid_report_test');
      await config.init();

      gemini.setHttpClientForTesting(trapClient);
      gemini.setOnlineProviderForTesting(() => true);
      gemini.setContextProvidersForTesting(
        financialContextProvider: () async =>
            '=== Tháng 1/2027 ===\n• Tổng chi = 99.000đ',
        promptContextProvider: (_) async => AiPromptContext.empty(fixedNow),
      );
      gemini.setReportEnvironmentForTesting(
        nowProvider: () => fixedNow,
        reportLoader: fakeLoader,
      );
      qwen.setHttpClientForTesting(trapClient);
    });

    tearDown(() {
      gemini.setHttpClientForTesting(null);
      gemini.setOnlineProviderForTesting(null);
      gemini.setContextProvidersForTesting();
      gemini.setReportEnvironmentForTesting();
      qwen.setHttpClientForTesting(null);
      SessionManager.instance.end();
      config.resetForTesting();
      consent.resetForTesting();
    });

    test('Cloud Gemini: "xuất báo cáo tài chính tháng 12 năm 2026" dùng đúng kỳ 01/12/2026 – 31/12/2026 từ FinancialReportLoader, không để LLM đoán', () async {
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyFakeKeyForReportTest123456');
      await consent.grant(CloudAiFeature.chat);

      final res = await gemini.parseNaturalLanguage(
        'xuất báo cáo tài chính tháng 12 năm 2026',
      );

      expect(trapClient.callCount, 0);
      expect(res.actionType, AiActionType.spendingReport);
      expect(res.reportPeriod, '2026-12');
      expect(res.navigationTarget, 'exportReport');
      expect(res.spendingReport, isNotNull);
      expect(res.spendingReport!.totalIncome, 12000000);
      expect(res.spendingReport!.totalExpense, 655000); // gồm 5.000 phí chuyển khoản
      expect(res.spendingReport!.rangeDisplay, '01/12/2026 – 31/12/2026');
      expect(res.aiReply, contains('01/12/2026 – 31/12/2026'));
      expect(res.aiReply, contains('655.000'));
      expect(res.aiReply, isNot(contains('01/2027')));
      expect(res.aiReply, isNot(contains('99.000')));
    });

    test('Local Qwen: "xuất báo cáo tài chính tháng 12 năm 2026" và "tháng 12 tôi chi bao nhiêu" trả đúng số liệu tháng 12/2026', () async {
      await config.setEngineMode(AiConfigService.engineModeLocal);

      final exportRes = await qwen.parseNaturalLanguage(
        'xuất báo cáo tài chính tháng 12 năm 2026',
      );
      expect(trapClient.callCount, 0);
      expect(exportRes.actionType, AiActionType.spendingReport);
      expect(exportRes.spendingReport!.totalExpense, 655000);
      expect(exportRes.aiReply, contains('01/12/2026 – 31/12/2026'));

      final askRes = await qwen.parseNaturalLanguage(
        'tháng 12 tôi chi bao nhiêu',
      );
      expect(trapClient.callCount, 0);
      expect(askRes.actionType, AiActionType.spendingQuery);
      expect(askRes.spendingQueryResult, isNotNull);
      expect(askRes.spendingQueryResult!.totalAmount, 655000);
      expect(askRes.aiReply, contains('01/12/2026 – 31/12/2026'));
      expect(askRes.aiReply, isNot(contains('99.000')));
    });

    test('Cloud Gemini: "tháng 12 tôi chi bao nhiêu" và "năm 2026 tôi chi bao nhiêu" lấy đúng kỳ từ FinancialReportLoader', () async {
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyFakeKeyForQueryTest1234567');
      await consent.grant(CloudAiFeature.chat);

      final decRes = await gemini.parseNaturalLanguage(
        'tháng 12 tôi chi bao nhiêu',
      );
      expect(trapClient.callCount, 0);
      expect(decRes.actionType, AiActionType.spendingQuery);
      expect(decRes.spendingQueryResult!.totalAmount, 655000);
      expect(decRes.aiReply, contains('01/12/2026 – 31/12/2026'));

      final yearRes = await gemini.parseNaturalLanguage(
        'báo cáo tài chính năm 2026',
      );
      expect(trapClient.callCount, 0);
      expect(yearRes.actionType, AiActionType.spendingReport);
      expect(yearRes.spendingReport!.totalExpense, 1655000); // 655k + 1.000k tháng 6
      expect(yearRes.spendingReport!.totalIncome, 12000000);
      expect(yearRes.aiReply, contains('01/01/2026 – 31/12/2026'));
    });

    test('kỳ không có dữ liệu nói rõ và KHÔNG thay bằng tháng 01/2027; kỳ chưa hỗ trợ hỏi lại', () async {
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyFakeKeyForEmptyTest1234567');
      await consent.grant(CloudAiFeature.chat);

      // Tháng 11/2026 không có giao dịch nào
      final emptyReport = await gemini.parseNaturalLanguage(
        'xuất báo cáo tài chính tháng 11 năm 2026',
      );
      expect(trapClient.callCount, 0);
      expect(emptyReport.actionType, AiActionType.spendingReport);
      expect(emptyReport.spendingReport!.isEmptyPeriod, isTrue);
      expect(emptyReport.spendingReport!.totalExpense, 0);
      expect(emptyReport.spendingReport!.totalIncome, 0);
      expect(emptyReport.aiReply, contains('01/11/2026 – 30/11/2026'));
      expect(emptyReport.aiReply, contains('Chưa có giao dịch'));
      expect(emptyReport.aiReply, isNot(contains('99.000')));

      final emptyQuery = await gemini.parseNaturalLanguage(
        'tháng 11 tôi chi bao nhiêu',
      );
      expect(emptyQuery.actionType, AiActionType.spendingQuery);
      expect(emptyQuery.spendingQueryResult!.totalAmount, 0);
      expect(emptyQuery.aiReply, contains('01/11/2026 – 30/11/2026'));
      expect(emptyQuery.aiReply, contains('chưa có ghi chép chi tiêu'));

      // Kỳ chưa hỗ trợ (6 tháng đầu năm) và quý không hợp lệ (quý 5) -> hỏi lại, không đổi sang tháng 01/2027
      final unsupported = await gemini.parseNaturalLanguage(
        'xuất báo cáo tài chính 6 tháng đầu năm',
      );
      expect(trapClient.callCount, 0);
      expect(unsupported.actionType, AiActionType.generalChat);
      expect(unsupported.spendingReport, isNull);
      expect(unsupported.aiReply, contains('chưa hỗ trợ'));
      expect(unsupported.aiReply, isNot(contains('01/2027')));

      final invalidQuarter = await gemini.parseNaturalLanguage(
        'xuất báo cáo tài chính quý 5',
      );
      expect(trapClient.callCount, 0);
      expect(invalidQuarter.actionType, AiActionType.generalChat);
      expect(invalidQuarter.spendingReport, isNull);
      expect(invalidQuarter.aiReply, contains('không hợp lệ'));

      final futureQuarter = await gemini.parseNaturalLanguage(
        'báo cáo quý 2 năm 2027',
      );
      expect(trapClient.callCount, 0);
      expect(futureQuarter.actionType, AiActionType.generalChat);
      expect(futureQuarter.spendingReport, isNull);
      expect(futureQuarter.aiReply, contains('chưa diễn ra'));
    });

    test('báo cáo & hỏi chi tiêu theo QUÝ (gồm giao dịch ngày đầu & cuối quý, bỏ ngân sách tháng)', () async {
      final quarterTxs = <TransactionModel>[
        // Ngay trước quý 4/2026 -> phải bị LOẠI
        _tx('before_q4', 'expense', 777000, DateTime(2026, 9, 30, 23, 59, 59, 999)),
        // Ngày ĐẦU quý 4/2026 (01/10/2026 00:00:00) -> phải ĐƯỢC TÍNH
        _tx(
          'q4_first_day',
          'expense',
          300000,
          DateTime(2026, 10, 1, 0, 0, 0),
          category: 'Ăn uống',
          description: 'Ăn sáng đầu quý 4',
        ),
        // Giữa quý 4/2026
        _tx(
          'q4_mid',
          'income',
          15000000,
          DateTime(2026, 11, 15, 10, 0, 0),
          category: 'Tiền lương',
        ),
        // Ngày CUỐI quý 4/2026 (31/12/2026 23:59:59.999) -> phải ĐƯỢC TÍNH
        _tx(
          'q4_last_day',
          'expense',
          500000,
          DateTime(2026, 12, 31, 23, 59, 59, 999),
          category: 'Mua sắm',
          description: 'Mua sắm cuối năm',
        ),
        // Ngay sau quý 4/2026 (01/01/2027 00:00:00) -> thuộc quý 1/2027, phải bị LOẠI khỏi quý 4/2026
        _tx('after_q4', 'expense', 99000, DateTime(2027, 1, 1, 0, 0, 0)),
      ];
      final monthlyBudgets = <BudgetModel>[
        BudgetModel(
          id: 'b_oct',
          uid: 'uid_report_test',
          category: 'Ăn uống',
          limitAmount: 500000,
          month: 10,
          year: 2026,
        ),
        BudgetModel(
          id: 'b_dec',
          uid: 'uid_report_test',
          category: 'Mua sắm',
          limitAmount: 400000,
          month: 12,
          year: 2026,
        ),
      ];
      final qLoader = _FakeFinancialReportLoader(
        allTransactions: quarterTxs,
        allBudgets: monthlyBudgets,
      );
      gemini.setReportEnvironmentForTesting(
        nowProvider: () => fixedNow,
        reportLoader: qLoader,
      );

      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyFakeKeyForQuarterTest1234');
      await consent.grant(CloudAiFeature.chat);

      // 1. Xem / xuất báo cáo quý 4/2026 (Cloud Gemini)
      final q4Report = await gemini.parseNaturalLanguage(
        'xuất báo cáo tài chính quý 4 năm 2026',
      );
      expect(trapClient.callCount, 0);
      expect(q4Report.actionType, AiActionType.spendingReport);
      expect(q4Report.reportPeriod, '2026-Q4');
      expect(q4Report.spendingReport!.totalExpense, 800000); // 300k + 500k (không gồm 777k và 99k)
      expect(q4Report.spendingReport!.totalIncome, 15000000);
      expect(q4Report.spendingReport!.canonicalReport!.budgets.items, isEmpty);
      expect(q4Report.aiReply, contains('01/10/2026 – 31/12/2026'));
      expect(q4Report.aiReply, contains('Ngân sách'));
      expect(q4Report.aiReply, isNot(contains('777.000')));
      expect(q4Report.aiReply, isNot(contains('99.000')));

      // 2. Hỏi chi tiêu "quý IV tôi chi bao nhiêu" (Cloud) & "quy truoc toi chi bao nhieu" (Local Qwen)
      final q4Ask = await gemini.parseNaturalLanguage('quý IV tôi chi bao nhiêu');
      expect(q4Ask.actionType, AiActionType.spendingQuery);
      expect(q4Ask.spendingQueryResult!.totalAmount, 800000);
      expect(q4Ask.aiReply, contains('01/10/2026 – 31/12/2026'));

      await config.setEngineMode(AiConfigService.engineModeLocal);
      final qPrevLocal = await qwen.parseNaturalLanguage(
        'quy truoc toi chi bao nhieu',
      );
      expect(qPrevLocal.actionType, AiActionType.spendingQuery);
      expect(qPrevLocal.spendingQueryResult!.totalAmount, 800000);
      expect(qPrevLocal.aiReply, contains('01/10/2026 – 31/12/2026'));

      // 3. Quý này trên 02/01/2027 = 01/01/2027 – 02/01/2027 (chỉ gồm 99k ngày 01/01/2027)
      final thisQuarter = await qwen.parseNaturalLanguage('báo cáo quý này');
      expect(thisQuarter.actionType, AiActionType.spendingReport);
      expect(thisQuarter.reportPeriod, '2027-Q1');
      expect(thisQuarter.spendingReport!.totalExpense, 99000);
      expect(thisQuarter.aiReply, contains('01/01/2027 – 02/01/2027'));

      // 4. Kiểm tra cả 4 định dạng xuất JSON, CSV, Excel, PDF cho kỳ 3 tháng (bỏ ngân sách tháng)
      final exporter = ReportExportService();
      final jsonOut = await AiActionHandler().exportCanonicalReportForPeriod(
        query: 'xuất báo cáo Q4/2026',
        format: ReportExportFormat.json,
        now: fixedNow,
        reportLoader: qLoader,
        exportService: exporter,
      );
      expect(jsonOut.fileName, 'report_01_10_2026_to_31_12_2026.json');
      final jsonMap =
          jsonDecode(utf8.decode(jsonOut.bytes)) as Map<String, dynamic>;
      expect(jsonMap['metadata']['periodStart'], '2026-10-01');
      expect(jsonMap['metadata']['periodEnd'], '2026-12-31');
      expect(jsonMap['summary']['totalExpense'], 800000);
      expect((jsonMap['budgets']['items'] as List), isEmpty);

      final csvOut = await AiActionHandler().exportCanonicalReportForPeriod(
        query: 'xuất báo cáo quý tư',
        format: ReportExportFormat.csv,
        now: fixedNow,
        reportLoader: qLoader,
        exportService: exporter,
      );
      expect(csvOut.fileName, 'report_01_10_2026_to_31_12_2026.csv');
      final csvText = utf8.decode(csvOut.bytes);
      expect(csvText, contains('2026-10-01'));
      expect(csvText, contains('2026-12-31'));
      expect(csvText, isNot(contains('BUDGET_SUMMARY')));
      expect(csvText, isNot(contains('BUDGETS')));

      final excelOut = await AiActionHandler().exportCanonicalReportForPeriod(
        query: 'xuất báo cáo quý 4/2026',
        format: ReportExportFormat.excel,
        now: fixedNow,
        reportLoader: qLoader,
        exportService: exporter,
      );
      expect(excelOut.fileName, 'report_01_10_2026_to_31_12_2026.xlsx');
      final workbook = Excel.decodeBytes(excelOut.bytes);
      expect(workbook.tables.containsKey('Summary'), isTrue);
      expect(workbook.tables.containsKey('Categories'), isTrue);
      expect(workbook.tables.containsKey('Daily Breakdown'), isTrue);
      expect(workbook.tables.containsKey('Budget'), isFalse);

      final pdfOut = await AiActionHandler().exportCanonicalReportForPeriod(
        query: 'xuất báo cáo quý 4 năm 2026',
        format: ReportExportFormat.pdf,
        now: fixedNow,
        reportLoader: qLoader,
        exportService: exporter,
      );
      expect(pdfOut.fileName, 'report_01_10_2026_to_31_12_2026.pdf');
      expect(pdfOut.report.budgets.items, isEmpty);
      expect(pdfOut.bytes.length, greaterThan(1000));
      expect(utf8.decode(pdfOut.bytes.sublist(0, 5)), '%PDF-');
    });

    test('file xuất từ ReportExportService + FinancialReportLoader mang đúng khoảng ngày và số liệu tháng 12/2026', () async {
      final exported = await AiActionHandler().exportCanonicalReportForPeriod(
        query: 'xuất báo cáo tài chính tháng 12 năm 2026',
        format: ReportExportFormat.json,
        now: fixedNow,
        reportLoader: fakeLoader,
        exportService: ReportExportService(),
      );

      expect(exported.fileName, 'report_01_12_2026_to_31_12_2026.json');
      final decoded =
          jsonDecode(utf8.decode(exported.bytes)) as Map<String, dynamic>;
      expect(decoded['metadata']['periodStart'], '2026-12-01');
      expect(decoded['metadata']['periodEnd'], '2026-12-31');
      expect(decoded['summary']['totalExpense'], 655000);
      expect(decoded['summary']['totalIncome'], 12000000);
    });

    testWidgets('ExportReportScreen nhận initialCustomRange và hiển thị đúng 01/12/2026 – 31/12/2026', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ExportReportScreen(
            reportLoader: fakeLoader,
            nowProvider: () => fixedNow,
            initialCustomRange: DateTimeRange(
              start: DateTime(2026, 12, 1),
              end: DateTime(2026, 12, 31),
            ),
            initialFormat: ReportExportFormat.csv,
          ),
        ),
      );
      await tester.pump();

      expect(find.textContaining('01/12/2026'), findsAtLeastNWidgets(1));
      expect(find.textContaining('31/12/2026'), findsAtLeastNWidgets(1));
    });

    test('câu ghi giao dịch có nhắc quý và số tiền (VD: "đóng học phí quý 4 5 triệu") vẫn ghi giao dịch, không nhầm thành báo cáo', () async {
      // Đặt cuối suite để UserRepository singleton listener (nếu được khởi tạo bởi CategoryUtils)
      // không nhận sự kiện SessionManager.activate của test tiếp theo khi SQLite chưa init.
      SessionManager.instance.end();
      await config.setEngineMode(AiConfigService.engineModeLocal);

      expect(
        await gemini.tryHandleDeterministicReportOrQuery(
          'đóng học phí quý 4 5 triệu',
          nowOverride: fixedNow,
        ),
        isNull,
      );
      expect(
        await gemini.tryHandleDeterministicReportOrQuery(
          'đã chi học phí quý 4 5 triệu',
          nowOverride: fixedNow,
        ),
        isNull,
      );

      final txRes = await gemini.handleLocalOfflineFallback(
        'đóng học phí quý 4 5 triệu',
      );
      expect(txRes.isSuccess, isTrue);
      expect(txRes.actionType, AiActionType.recordTransaction);
      expect(txRes.transactions, isNotEmpty);
      expect(txRes.transactions.first.type, 'expense');
      expect(txRes.transactions.first.amount, 5000000.0);
    });
  });
}
