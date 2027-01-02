import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/services/ai_insights/deterministic_local_insight_provider.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_context.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_facts.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_models.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_prompt_builder.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_validator.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';

TransactionModel _tx(
  String id,
  String type,
  double amount,
  DateTime date, {
  String uid = 'uid_sensitive_4501',
  String category = 'Ăn uống',
  String time = '10:00',
  String description = '',
  String walletId = 'wallet_secret_vcb',
  String? location,
  double? latitude,
  double? longitude,
  String photoUrl = '',
  String photoStoragePath = '',
  String photoLocalPath = '',
}) => TransactionModel(
  id: id,
  uid: uid,
  type: type,
  category: category,
  categoryIconCode: 0,
  amount: amount,
  date: date,
  time: time,
  description: description,
  walletId: walletId,
  location: location,
  latitude: latitude,
  longitude: longitude,
  photoUrl: photoUrl,
  photoStoragePath: photoStoragePath,
  photoLocalPath: photoLocalPath,
);

FinancialReport _buildRichReport({
  String currency = 'VND',
  bool includePrevious = true,
  List<TransactionModel>? transactions,
  List<BudgetModel>? budgets,
  List<GoalModel>? goals,
}) {
  final range = FinancialReportBuilder.monthRange(2026, 5);
  final prevRange = FinancialReportBuilder.monthRange(2026, 4);
  final defaultTxs = <TransactionModel>[
    _tx(
      'tx_inc_salary',
      'income',
      20000000,
      DateTime(2026, 5, 1),
      category: 'Lương Công Ty XYZ',
      description: 'STK 0123456789 lương tháng 5',
    ),
    _tx(
      'tx_exp_custom_1',
      'expense',
      4500000,
      DateTime(2026, 5, 4),
      category: 'Quỹ riêng chữa bệnh nội bộ',
      time: '19:30',
      description: 'Khám tại phòng khám bí mật',
      location: '72 Lê Thánh Tôn, Quận 1',
      latitude: 10.7782,
      longitude: 106.7018,
      photoUrl: 'https://storage.example.com/receipt_secret.jpg',
      photoStoragePath: 'users/uid_sensitive_4501/receipts/r1.jpg',
      photoLocalPath: '/data/local/receipt_secret.jpg',
    ),
    _tx(
      'tx_exp_weekend_1',
      'expense',
      2500000,
      DateTime(2026, 5, 9), // Saturday
      category: 'Giải trí cuối tuần bí mật',
      time: '14:00',
      description: 'Đi chơi với Nguyễn Văn B - 0909123456',
    ),
    _tx(
      'tx_exp_weekend_2',
      'expense',
      1500000,
      DateTime(2026, 5, 10), // Sunday
      category: 'Ăn uống',
      time: '12:00',
    ),
  ];

  final prevTxs = includePrevious
      ? <TransactionModel>[
          _tx(
            'tx_prev_inc',
            'income',
            18000000,
            DateTime(2026, 4, 1),
            category: 'Lương Công Ty XYZ',
          ),
          _tx(
            'tx_prev_exp',
            'expense',
            6000000,
            DateTime(2026, 4, 5),
            category: 'Ăn uống',
          ),
        ]
      : const <TransactionModel>[];

  final defaultBudgets = <BudgetModel>[
    BudgetModel(
      id: 'budget_secret_1',
      uid: 'uid_sensitive_4501',
      category: 'Quỹ riêng chữa bệnh nội bộ',
      limitAmount: 3000000,
      month: 5,
      year: 2026,
    ),
    BudgetModel(
      id: 'budget_secret_2',
      uid: 'uid_sensitive_4501',
      category: 'Ăn uống',
      limitAmount: 1800000,
      month: 5,
      year: 2026,
    ),
  ];

  final defaultGoals = <GoalModel>[
    GoalModel(
      id: 'goal_secret_1',
      uid: 'uid_sensitive_4501',
      title: 'Mua nhà bí mật Quận 2',
      targetAmount: 100000000,
      currentAmount: 35000000,
      deadline: DateTime(2027, 5, 1),
      iconCode: 0,
      colorValue: 0,
    ),
  ];

  return FinancialReportBuilder.build(
    transactions: transactions ?? defaultTxs,
    start: range.start,
    end: range.end,
    previousTransactions: prevTxs,
    previousRange: includePrevious ? prevRange : null,
    budgets: budgets ?? defaultBudgets,
    goals: goals ?? defaultGoals,
    walletCurrencies: const <String, String>{'wallet_secret_vcb': 'VND'},
    currency: currency,
    now: DateTime(2026, 5, 20),
  );
}

Map<String, dynamic> _validInsightJson({
  String id = 'ins_top_cat',
  String type = 'spending_pattern',
  String severity = 'info',
  String title = 'Nhóm chi dẫn đầu trong kỳ',
  String bodyTemplate =
      '{{categories.expense[0].name}} chiếm {{categories.expense[0].sharePct}} tổng chi với mức {{categories.expense[0].amount}}.',
  List<String> factRefs = const <String>[
    'categories.expense[0].name',
    'categories.expense[0].sharePct',
    'categories.expense[0].amount',
  ],
  String recommendation =
      'Theo dõi sát nhóm {{categories.expense[0].name}} để cân đối ngân sách.',
  String confidence = 'high',
}) => <String, dynamic>{
  'id': id,
  'type': type,
  'severity': severity,
  'title': title,
  'bodyTemplate': bodyTemplate,
  'factRefs': factRefs,
  'recommendation': recommendation,
  'confidence': confidence,
};

void main() {
  group('FinancialInsightPromptBuilder (3.1, 3.2)', () {
    test(
      'chỉ nhận FinancialInsightContext, tách system/user và không rò forbidden fields hay custom labels',
      () {
        final report = _buildRichReport();
        final context = FinancialInsightContext.fromReport(report);

        final built = FinancialInsightPromptBuilder.build(
          context: context,
          locale: 'vi_VN',
        );

        expect(built.locale, 'vi');
        expect(built.promptVersion, FinancialInsightPromptBuilder.promptVersion);
        expect(built.systemInstruction, isNotEmpty);
        expect(built.systemInstruction, contains('NOT a licensed financial advisor'));

        final payload = built.toGeminiRequestPayload();
        expect(payload['system_instruction'], isA<Map>());
        expect(payload['contents'], isA<List>());
        expect(payload['generationConfig']['responseMimeType'], 'application/json');
        expect(payload['generationConfig']['responseSchema'], isA<Map>());

        final userJson = jsonDecode(built.userPayloadJson) as Map<String, dynamic>;
        expect(
          userJson.keys.toSet(),
          equals({'promptVersion', 'locale', 'availableFactRefs', 'context'}),
        );

        final serialized = jsonEncode(payload);
        // Cấm toàn bộ trường nhạy cảm, raw IDs, tên danh mục/mục tiêu gốc, mô tả, GPS, ảnh.
        const forbiddenSubstrings = <String>[
          'uid_sensitive_4501',
          'wallet_secret_vcb',
          'tx_exp_custom_1',
          'budget_secret_1',
          'goal_secret_1',
          'Lương Công Ty XYZ',
          'Quỹ riêng chữa bệnh nội bộ',
          'Giải trí cuối tuần bí mật',
          'Mua nhà bí mật Quận 2',
          'STK 0123456789',
          '72 Lê Thánh Tôn',
          '0909123456',
          'receipt_secret.jpg',
          'largestExpenses',
          'dailyTotals',
          'photoUrl',
          'photoStoragePath',
          'photoLocalPath',
          'latitude',
          'longitude',
          'walletId',
        ];
        for (final forbidden in forbiddenSubstrings) {
          expect(
            serialized,
            isNot(contains(forbidden)),
            reason: 'Payload không được chứa "$forbidden"',
          );
        }

        // Danh mục & mục tiêu vẫn ẩn danh trong payload.
        expect(serialized, contains('Danh mục tùy chỉnh #1'));
        expect(serialized, contains('Mục tiêu #1'));
      },
    );

    test('từ chối locale rỗng hoặc không hỗ trợ, và VND-only fail-closed', () {
      final context = FinancialInsightContext.fromReport(_buildRichReport());

      expect(
        () => FinancialInsightPromptBuilder.build(context: context, locale: ''),
        throwsArgumentError,
      );
      expect(
        () => FinancialInsightPromptBuilder.build(context: context, locale: 'fr'),
        throwsArgumentError,
      );

      final builtEn = FinancialInsightPromptBuilder.build(
        context: context,
        locale: 'en-US',
      );
      expect(builtEn.locale, 'en');

      final usdReportJson = _buildRichReport().toJson();
      (usdReportJson['metadata'] as Map<String, dynamic>)['currency'] = 'USD';
      final usdReport = FinancialReport.fromJson(usdReportJson);
      expect(
        () => FinancialInsightContext.fromReport(usdReport),
        throwsA(isA<UnsupportedInsightCurrencyException>()),
      );
    });
  });

  group('FinancialInsightValidator (3.3, 3.4)', () {
    test('parse hợp lệ, render số từ facts local và giữ danh mục/mục tiêu ẩn danh', () {
      final context = FinancialInsightContext.fromReport(_buildRichReport());
      final raw = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'insights': <Map<String, dynamic>>[
          _validInsightJson(),
          _validInsightJson(
            id: 'ins_goal',
            type: 'saving_opportunity',
            severity: 'positive',
            title: 'Tiến độ {{goals.items[0].label}}',
            bodyTemplate:
                '{{goals.items[0].label}} đạt {{goals.items[0].progressPct}} và tổng thu kỳ này là {{summary.totalIncome}}.',
            factRefs: const <String>[
              'goals.items[0].label',
              'goals.items[0].progressPct',
              'summary.totalIncome',
            ],
            recommendation:
                'Duy trì đóng góp đều đặn cho {{goals.items[0].label}}.',
            confidence: 'medium',
          ),
        ],
      });

      final resVi = FinancialInsightValidator.parseAndValidate(
        rawText: raw,
        context: context,
        locale: 'vi',
      );
      expect(resVi.isValid, isTrue);
      expect(resVi.droppedCount, 0);
      expect(resVi.insights, hasLength(2));

      final first = resVi.insights.first;
      expect(first.renderedBody, contains('Danh mục tùy chỉnh #1'));
      expect(first.renderedBody, contains('4.500.000đ'));
      expect(first.renderedBody, isNot(contains('Quỹ riêng chữa bệnh nội bộ')));
      expect(first.resolvedFacts['categories.expense[0].amount']?.rawValue, 4500000.0);

      final second = resVi.insights[1];
      expect(second.renderedTitle, 'Tiến độ Mục tiêu #1');
      expect(second.renderedBody, contains('35%'));
      expect(second.renderedBody, contains('20.000.000đ'));
      expect(second.renderedBody, isNot(contains('Mua nhà bí mật Quận 2')));

      // Locale EN định dạng VND bằng dấu phẩy + VND.
      final resEn = FinancialInsightValidator.parseAndValidate(
        rawText: raw,
        context: context,
        locale: 'en',
      );
      expect(resEn.isValid, isTrue);
      expect(resEn.insights.first.renderedBody, contains('4,500,000 VND'));
    });

    test('schema parser strict: từ chối JSON lỗi, sai schemaVersion, unknown root field, empty list', () {
      final context = FinancialInsightContext.fromReport(_buildRichReport());

      expect(
        FinancialInsightValidator.parseAndValidate(
          rawText: '{not valid json',
          context: context,
          locale: 'vi',
        ).rejectionReasons,
        contains(InsightRejectionReason.invalidJson),
      );

      expect(
        FinancialInsightValidator.parseAndValidate(
          rawText: jsonEncode({'schemaVersion': 2, 'insights': [_validInsightJson()]}),
          context: context,
          locale: 'vi',
        ).rejectionReasons,
        contains(InsightRejectionReason.unsupportedSchemaVersion),
      );

      expect(
        FinancialInsightValidator.parseAndValidate(
          rawText: jsonEncode({
            'schemaVersion': 1,
            'insights': [_validInsightJson()],
            'extraSummaryOverride': {'totalExpense': 1},
          }),
          context: context,
          locale: 'vi',
        ).rejectionReasons,
        contains(InsightRejectionReason.unknownRootField),
      );

      expect(
        FinancialInsightValidator.parseAndValidate(
          rawText: jsonEncode({'schemaVersion': 1, 'insights': []}),
          context: context,
          locale: 'vi',
        ).rejectionReasons,
        contains(InsightRejectionReason.emptyInsightsList),
      );
    });

    test('loại bỏ insight có unknown enum, unknown field, duplicate id, factRef ngoài allowlist hoặc null', () {
      final reportNoPrev = _buildRichReport(includePrevious: false);
      final context = FinancialInsightContext.fromReport(reportNoPrev);

      final itemUnknownField = _validInsightJson(id: 'bad_field')
        ..['rawAmount'] = 999999;
      final itemUnknownEnum = _validInsightJson(
        id: 'bad_enum',
        type: 'crypto_advice',
      );
      final itemUnknownSeverity = _validInsightJson(
        id: 'bad_sev',
        severity: 'critical',
      );
      final itemUnallowlistedRef = _validInsightJson(
        id: 'bad_ref',
        bodyTemplate: 'Chi lớn nhất {{largestExpenses[0].amount}}.',
        factRefs: const ['largestExpenses[0].amount'],
      );
      final itemNullRef = _validInsightJson(
        id: 'null_ref',
        bodyTemplate: 'Thay đổi {{summary.expenseChangePct}}.',
        factRefs: const ['summary.expenseChangePct'],
      );
      final itemUndeclaredPlaceholder = _validInsightJson(
        id: 'undeclared_ph',
        bodyTemplate: 'Tổng chi {{summary.totalExpense}}.',
        factRefs: const ['summary.totalIncome'],
      );
      final itemMalformedBrace = _validInsightJson(
        id: 'bad_brace',
        bodyTemplate: 'Tổng chi {summary.totalExpense}.',
        factRefs: const ['summary.totalExpense'],
      );
      final validKeep = _validInsightJson(id: 'valid_one');
      final duplicateId = _validInsightJson(id: 'valid_one');

      final raw = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'insights': <Map<String, dynamic>>[
          itemUnknownField,
          itemUnknownEnum,
          itemUnknownSeverity,
          itemUnallowlistedRef,
          itemNullRef,
          itemUndeclaredPlaceholder,
          itemMalformedBrace,
          validKeep,
          duplicateId,
        ],
      });

      final result = FinancialInsightValidator.parseAndValidate(
        rawText: raw,
        context: context,
        locale: 'vi',
      );

      expect(result.isValid, isTrue);
      expect(result.insights, hasLength(1));
      expect(result.insights.single.id, 'valid_one');
      expect(result.droppedCount, 8);
      expect(
        result.rejectionReasons,
        containsAll(<InsightRejectionReason>[
          InsightRejectionReason.unknownItemField,
          InsightRejectionReason.unknownEnum,
          InsightRejectionReason.unallowlistedFactRef,
          InsightRejectionReason.undeclaredPlaceholderRef,
          InsightRejectionReason.malformedPlaceholder,
          InsightRejectionReason.duplicateId,
        ]),
      );
    });

    test('chống bịa số nghiêm ngặt: loại insight có số do model viết ở title, bodyTemplate hoặc recommendation', () {
      final context = FinancialInsightContext.fromReport(_buildRichReport());

      final violations = <Map<String, dynamic>>[
        // Số trong title
        _validInsightJson(
          id: 'num_in_title',
          title: 'Top 1 nhóm chi tiêu lớn',
        ),
        // Số trong bodyTemplate (dù trùng số thật trong context vẫn bị cấm viết tay!)
        _validInsightJson(
          id: 'num_in_body',
          bodyTemplate: 'Tổng chi là 8.500.000đ trên {{summary.totalIncome}}.',
          factRefs: const ['summary.totalIncome'],
        ),
        // Số trong recommendation
        _validInsightJson(
          id: 'num_in_rec',
          recommendation: 'Hãy tiết kiệm ít nhất 500k mỗi tuần.',
        ),
        // Ký hiệu % / VND viết tay
        _validInsightJson(
          id: 'pct_symbol',
          recommendation: 'Cố gắng giảm chi theo tỷ lệ % hợp lý.',
        ),
        // Chữ số Unicode fullwidth / phân số
        _validInsightJson(
          id: 'unicode_digit',
          bodyTemplate: 'Nhóm {{categories.expense[0].name}} chiếm ½ tổng chi.',
          factRefs: const ['categories.expense[0].name'],
        ),
        // Số viết bằng chữ tiếng Việt
        _validInsightJson(
          id: 'vi_written_num',
          recommendation: 'Cắt giảm khoảng năm triệu đồng trong kỳ tới.',
        ),
        // Số viết bằng chữ tiếng Việt (phần trăm / thời hạn)
        _validInsightJson(
          id: 'vi_written_pct',
          bodyTemplate: 'Tỷ trọng tăng hai mươi phần trăm so với kỳ trước.',
          factRefs: const ['summary.totalExpense'],
        ),
        // Số viết bằng chữ tiếng Anh
        _validInsightJson(
          id: 'en_written_num',
          recommendation: 'Aim to cut spending by twenty percent next month.',
        ),
        // Nhãn ẩn danh viết tay (#1 chứa chữ số) thay vì dùng placeholder
        _validInsightJson(
          id: 'literal_hash_num',
          bodyTemplate: 'Danh mục tùy chỉnh #1 đang chi cao.',
          factRefs: const ['categories.expense[0].name'],
        ),
      ];

      final raw = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'insights': violations,
      });

      final result = FinancialInsightValidator.parseAndValidate(
        rawText: raw,
        context: context,
        locale: 'vi',
      );

      expect(result.isValid, isFalse);
      expect(result.insights, isEmpty);
      expect(result.droppedCount, violations.length);
      expect(
        result.rejectionReasons,
        contains(InsightRejectionReason.hallucinatedNumericClaim),
      );
      expect(
        result.rejectionReasons,
        contains(InsightRejectionReason.noValidInsightsRemaining),
      );
    });

    test('KHÔNG loại nhầm câu tự nhiên hợp lệ (tiếng Việt và tiếng Anh)', () {
      final context = FinancialInsightContext.fromReport(_buildRichReport());

      const validCases = <Map<String, String>>[
        {
          'id': 'ok_mot_so',
          'locale': 'vi',
          'title': 'Cân đối một số khoản chi chính',
          'body':
              'Một số khoản chi trong {{categories.expense[0].name}} chiếm {{categories.expense[0].sharePct}} tổng chi.',
          'rec': 'Rà soát lại một số khoản chi chưa thực sự cần thiết.',
        },
        {
          'id': 'ok_mot_cach',
          'locale': 'vi',
          'title': 'Duy trì nhịp chi tiêu ổn định',
          'body':
              'Tổng chi {{summary.totalExpense}} cho thấy bạn đang chi tiêu một cách hợp lý trên tổng thu {{summary.totalIncome}}.',
          'rec': 'Tiếp tục chi tiêu một cách hợp lý trong kỳ tiếp theo.',
        },
        {
          'id': 'ok_nam_truoc_cuoi_nam',
          'locale': 'vi',
          'title': 'Theo dõi xu hướng đến cuối năm',
          'body':
              'Nhịp chi {{summary.totalExpense}} cần được đặt trong kế hoạch dự phòng cuối năm và đối chiếu so với năm trước.',
          'rec': 'Giữ quỹ dự phòng ổn định từ nay tới cuối năm.',
        },
        {
          'id': 'ok_ba_me_ty_le',
          'locale': 'vi',
          'title': 'Tỷ lệ tiết kiệm và chi tiêu gia đình',
          'body':
              'Tỷ lệ tiết kiệm đạt {{summary.savingsRate}}, hỗ trợ tốt cho kế hoạch chăm lo gia đình và ba mẹ.',
          'rec': 'Duy trì tỷ trọng tiết kiệm hiện tại cho các kế hoạch cùng ba mẹ.',
        },
        {
          'id': 'ok_en_natural',
          'locale': 'en',
          'title': 'Spending concentration in one of your categories',
          'body':
              'One of your categories ({{categories.expense[0].name}}) accounts for {{categories.expense[0].sharePct}} of categorized expenses.',
          'rec':
              'Review one way to trim discretionary items so your savings percentage stays healthy this quarter.',
        },
      ];

      for (final c in validCases) {
        final raw = jsonEncode(<String, dynamic>{
          'schemaVersion': 1,
          'insights': <Map<String, dynamic>>[
            _validInsightJson(
              id: c['id']!,
              title: c['title']!,
              bodyTemplate: c['body']!,
              factRefs: const <String>[
                'categories.expense[0].name',
                'categories.expense[0].sharePct',
                'summary.totalExpense',
                'summary.totalIncome',
                'summary.savingsRate',
              ],
              recommendation: c['rec']!,
            ),
          ],
        });

        final res = FinancialInsightValidator.parseAndValidate(
          rawText: raw,
          context: context,
          locale: c['locale']!,
        );
        expect(
          res.isValid,
          isTrue,
          reason: 'Câu hợp lệ "${c['id']}" phải được chấp nhận (reasons=${res.rejectionReasons})',
        );
        expect(res.insights, hasLength(1));
      }
    });

    test('PHẢI LOẠI các câu chứa số tiền, phần trăm, thời hạn viết bằng chữ hoặc số', () {
      final context = FinancialInsightContext.fromReport(_buildRichReport());

      const forbiddenPhrases = <String>[
        'tiết kiệm năm trăm nghìn',
        'giảm mười phần trăm',
        'trong ba tháng tới',
        '500k',
        'tiết kiệm hai tỷ đồng',
        'cắt giảm một tỷ trong kỳ',
        'giảm chi phí vnđ',
        'save five hundred thousand',
        'reduce spending by ten percent',
        'build reserves over three months',
      ];

      for (var i = 0; i < forbiddenPhrases.length; i++) {
        final phrase = forbiddenPhrases[i];
        final raw = jsonEncode(<String, dynamic>{
          'schemaVersion': 1,
          'insights': <Map<String, dynamic>>[
            _validInsightJson(
              id: 'reject_case_$i',
              title: 'Gợi ý điều chỉnh chi tiêu',
              bodyTemplate: 'Tổng chi kỳ này là {{summary.totalExpense}}.',
              factRefs: const <String>['summary.totalExpense'],
              recommendation: 'Khuyến nghị: $phrase.',
            ),
          ],
        });

        final res = FinancialInsightValidator.parseAndValidate(
          rawText: raw,
          context: context,
          locale: 'vi',
        );
        expect(
          res.isValid,
          isFalse,
          reason: 'Cụm vi phạm "$phrase" phải bị loại bỏ',
        );
        expect(
          res.rejectionReasons,
          contains(InsightRejectionReason.hallucinatedNumericClaim),
          reason: 'Cụm "$phrase" phải bị loại vì hallucinatedNumericClaim',
        );
      }
    });

    test('AI output không thể sửa đổi hay ghi đè facts trong FinancialInsightContext', () {
      final context = FinancialInsightContext.fromReport(_buildRichReport());
      final beforeJson = jsonEncode(context.toJson());

      final raw = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'insights': <Map<String, dynamic>>[_validInsightJson()],
      });

      final result = FinancialInsightValidator.parseAndValidate(
        rawText: raw,
        context: context,
        locale: 'vi',
      );
      expect(result.isValid, isTrue);
      expect(jsonEncode(context.toJson()), beforeJson);
      expect(
        () => result.insights.first.factRefs.add('tampered'),
        throwsUnsupportedError,
      );
      expect(
        () => result.insights.first.resolvedFacts['tampered'] =
            const InsightFactValue(
              ref: 'tampered',
              type: InsightFactType.integer,
              rawValue: 0,
              formattedValue: '0',
            ),
        throwsUnsupportedError,
      );
    });
  });

  group('DeterministicLocalInsightProvider (3.7)', () {
    const provider = DeterministicLocalInsightProvider();

    test('sinh insights tất định giống hệt nhau giữa các lần chạy, không tự bịa số, giữ ẩn danh', () {
      final context = FinancialInsightContext.fromReport(_buildRichReport());

      final run1 = provider.generate(context: context, locale: 'vi');
      final run2 = provider.generate(context: context, locale: 'vi');

      expect(run1, isNotEmpty);
      expect(run1.length, lessThanOrEqualTo(kMaxInsightsPerResponse));
      expect(run1.length, run2.length);

      for (var i = 0; i < run1.length; i++) {
        expect(run1[i].id, run2[i].id);
        expect(run1[i].renderedTitle, run2[i].renderedTitle);
        expect(run1[i].renderedBody, run2[i].renderedBody);
        expect(run1[i].renderedRecommendation, run2[i].renderedRecommendation);
        expect(run1[i].source, FinancialInsightSource.localDeterministic);
        expect(run1[i].factRefs, isNotEmpty);
        // Không lộ tên danh mục/mục tiêu gốc.
        expect(run1[i].renderedBody, isNot(contains('Quỹ riêng chữa bệnh nội bộ')));
        expect(run1[i].renderedBody, isNot(contains('Mua nhà bí mật Quận 2')));
        // Mọi template local cũng tuân thủ quy tắc không chứa số viết tay ngoài placeholder.
        final catalog = FinancialInsightFactCatalog.fromContext(
          context,
          locale: 'vi',
        );
        for (final ref in run1[i].factRefs) {
          expect(catalog.contains(ref), isTrue);
        }
        for (final tpl in <String>[
          run1[i].title,
          run1[i].bodyTemplate,
          run1[i].recommendation,
        ]) {
          final stripped = tpl.replaceAll(RegExp(r'\{\{[^{}]+\}\}'), ' ');
          expect(
            FinancialInsightValidator.containsModelWrittenNumber(stripped),
            isFalse,
            reason: 'Local template "$tpl" không được chứa số cố định ngoài placeholder',
          );
        }
      }

      // Kiểm tra các quy tắc quan trọng được kích hoạt trên dữ liệu mẫu:
      final ids = run1.map((e) => e.id).toSet();
      expect(ids, contains('local_over_budget'));
      expect(ids, contains('local_healthy_savings'));
      expect(ids, contains('local_top_expense_category'));
      expect(ids, contains('local_expense_trend_up'));
      expect(ids, contains('local_weekend_share'));
      expect(ids, contains('local_no_spend_days'));

      // Hỗ trợ locale EN và phân biệt nhãn nguồn rõ ràng.
      final runEn = provider.generate(context: context, locale: 'en');
      expect(runEn, isNotEmpty);
      expect(
        FinancialInsightSource.localDeterministic.displayLabel(locale: 'vi'),
        'Phân tích tự động trên thiết bị',
      );
      expect(
        FinancialInsightSource.cloudGemini.displayLabel(locale: 'vi'),
        'Nhận định từ Gemini',
      );
      expect(
        FinancialInsightSource.localDeterministic.displayLabel(locale: 'en'),
        'On-device deterministic analysis',
      );
      expect(
        FinancialInsightSource.cloudGemini.displayLabel(locale: 'en'),
        'Gemini AI Insights',
      );
    });

    test('trả danh sách rỗng khi context không có hoạt động tài chính nào', () {
      final emptyReport = _buildRichReport(
        transactions: const <TransactionModel>[],
        budgets: const <BudgetModel>[],
        goals: const <GoalModel>[],
        includePrevious: false,
      );
      final emptyContext = FinancialInsightContext.fromReport(emptyReport);
      expect(provider.generate(context: emptyContext, locale: 'vi'), isEmpty);
    });
  });
}
