import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/services/ai_insights/financial_insight_context.dart';
import 'package:money_tracker_app/services/financial_calculation_service.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';

TransactionModel _tx(
  String id,
  String type,
  double amount,
  DateTime date, {
  String uid = 'uid_sensitive_998877',
  String category = 'Ăn uống',
  String time = '09:15',
  String description = '',
  String? transferId,
  String? goalId,
  String walletId = 'wallet_vietcombank_01',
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
  transferId: transferId,
  goalId: goalId,
  walletId: walletId,
  location: location,
  latitude: latitude,
  longitude: longitude,
  photoUrl: photoUrl,
  photoStoragePath: photoStoragePath,
  photoLocalPath: photoLocalPath,
);

FinancialReport _buildSampleReport({
  DateTime? now,
  List<TransactionModel>? transactions,
  List<TransactionModel>? previousTransactions,
  List<BudgetModel>? budgets,
  List<GoalModel>? goals,
  String currency = 'VND',
}) {
  final range = FinancialReportBuilder.monthRange(2026, 5);
  final prevRange = FinancialReportBuilder.monthRange(2026, 4);
  final defaultTxs = <TransactionModel>[
    _tx(
      'tx_inc_1',
      'income',
      25000000,
      DateTime(2026, 5, 1),
      category: 'Tiền lương',
      description: 'Lương tháng 5 công ty ABC - STK 0123456789',
    ),
    _tx(
      'tx_inc_2',
      'income',
      3500000,
      DateTime(2026, 5, 15),
      category: 'Freelance bí mật cho khách hàng X',
      description: 'Chuyển khoản qua Techcombank',
    ),
    _tx(
      'tx_exp_1',
      'expense',
      1500000,
      DateTime(2026, 5, 4),
      category: 'Mua sắm',
      time: '19:30',
      description: 'Mua đồ tại Vincom Đồng Khởi',
      location: '72 Lê Thánh Tôn, Quận 1, TP.HCM',
      latitude: 10.7782,
      longitude: 106.7018,
      photoUrl: 'https://storage.example.com/receipts/tx_exp_1.jpg',
      photoStoragePath: 'users/uid_sensitive_998877/receipts/tx_exp_1.jpg',
      photoLocalPath: '/data/user/0/app/files/tx_exp_1.jpg',
    ),
    _tx(
      'tx_exp_2',
      'expense',
      800000,
      DateTime(2026, 5, 9), // Thứ Bảy
      category: 'Ăn uống',
      time: '12:15',
      description: 'Ăn trưa với đối tác Nguyễn Văn A - 0901234567',
    ),
    _tx(
      'tx_exp_3',
      'expense',
      450000,
      DateTime(2026, 5, 10), // Chủ Nhật
      category: 'Quỹ riêng đi chữa bệnh',
      time: '08:00',
      description: 'Khám định kỳ phòng khám tư',
    ),
    _tx(
      'tx_tr_out',
      'expense',
      2005000,
      DateTime(2026, 5, 6),
      category: 'Chuyển tiền',
      transferId: 'TR_01',
    ),
    _tx(
      'tx_tr_in',
      'income',
      2000000,
      DateTime(2026, 5, 6),
      category: 'Nhận chuyển tiền',
      transferId: 'TR_01',
    ),
    _tx(
      'tx_goal_1',
      'expense',
      3000000,
      DateTime(2026, 5, 8),
      category: 'Tiết kiệm',
      goalId: 'goal_secret_id_1',
    ),
  ];

  final defaultPrevTxs = <TransactionModel>[
    _tx('prev_inc', 'income', 20000000, DateTime(2026, 4, 1), category: 'Lương'),
    _tx('prev_exp', 'expense', 2000000, DateTime(2026, 4, 10), category: 'Ăn uống'),
  ];

  final defaultBudgets = <BudgetModel>[
    BudgetModel(
      id: 'budget_secret_1',
      uid: 'uid_sensitive_998877',
      category: 'Ăn uống',
      limitAmount: 1000000,
      month: 5,
      year: 2026,
    ),
    BudgetModel(
      id: 'budget_secret_2',
      uid: 'uid_sensitive_998877',
      category: 'Quỹ riêng đi chữa bệnh',
      limitAmount: 400000,
      month: 5,
      year: 2026,
    ),
    BudgetModel(
      id: 'budget_secret_all',
      uid: 'uid_sensitive_998877',
      category: 'Tất cả',
      limitAmount: 10000000,
      month: 5,
      year: 2026,
    ),
  ];

  final defaultGoals = <GoalModel>[
    GoalModel(
      id: 'goal_secret_id_1',
      uid: 'uid_sensitive_998877',
      title: 'Mua nhà trả góp Vinhomes Grand Park',
      targetAmount: 500000000,
      currentAmount: 120000000,
      deadline: DateTime(2028, 5, 1),
      note: 'Ghi chú cá nhân không được lộ',
    ),
    GoalModel(
      id: 'goal_secret_id_2',
      uid: 'uid_sensitive_998877',
      title: 'Quỹ khẩn cấp gia đình 6 tháng',
      targetAmount: 60000000,
      currentAmount: 60000000,
      deadline: DateTime(2026, 12, 31),
    ),
  ];

  return FinancialReportBuilder.build(
    transactions: transactions ?? defaultTxs,
    start: range.start,
    end: range.end,
    budgets: budgets ?? defaultBudgets,
    goals: goals ?? defaultGoals,
    previousTransactions: previousTransactions ?? defaultPrevTxs,
    previousRange: prevRange,
    walletCurrencies: const {'wallet_vietcombank_01': 'VND'},
    now: now ?? DateTime(2026, 6, 15, 10, 30),
    currency: currency,
  );
}

void _collectAllKeysAndValues(
  dynamic node,
  List<String> keysOut,
  List<String> stringValuesOut,
) {
  if (node is Map) {
    for (final entry in node.entries) {
      keysOut.add(entry.key.toString());
      _collectAllKeysAndValues(entry.value, keysOut, stringValuesOut);
    }
  } else if (node is List) {
    for (final item in node) {
      _collectAllKeysAndValues(item, keysOut, stringValuesOut);
    }
  } else if (node is String) {
    stringValuesOut.add(node);
  }
}

void main() {
  group('1. Mapping chính xác từ FinancialReport', () {
    test('ánh xạ đúng period, currency, contextVersion và summary', () {
      final report = _buildSampleReport();
      final context = FinancialInsightContext.fromReport(report);
      final json = context.toJson();

      expect(context.contextVersion, kFinancialInsightContextVersion);
      expect(json['contextVersion'], kFinancialInsightContextVersion);
      expect(context.currency, 'VND');
      expect(json['currency'], 'VND');

      expect(context.period.start, report.metadata.periodStart);
      expect(context.period.end, report.metadata.periodEnd);
      expect(context.period.elapsedDays, report.behavior.elapsedDays);
      expect(json['period'], {
        'start': '2026-05-01',
        'end': '2026-05-31',
        'elapsedDays': 31,
      });

      expect(context.summary.totalIncome, report.summary.totalIncome);
      expect(context.summary.totalExpense, report.summary.totalExpense);
      expect(context.summary.netCashFlow, report.summary.netCashFlow);
      expect(context.summary.transferFeeTotal, report.summary.transferFeeTotal);
      expect(context.summary.savingsRate, report.summary.savingsRate);
      expect(
        context.summary.operatingTransactionCount,
        report.summary.operatingTransactionCount,
      );
      expect(context.summary.incomeCount, report.summary.incomeCount);
      expect(context.summary.expenseCount, report.summary.expenseCount);
      expect(context.summary.expenseChangePct, report.summary.expenseChangePct);
      expect(context.summary.incomeChangePct, report.summary.incomeChangePct);
    });

    test('giới hạn tối đa 8 danh mục chi và 8 danh mục thu, giữ đúng thứ tự và ẩn danh fail-closed', () {
      final manyTxs = <TransactionModel>[
        for (var i = 1; i <= 12; i++)
          _tx(
            'e_$i',
            'expense',
            (13 - i) * 100000.0,
            DateTime(2026, 5, i),
            category: i == 1 ? 'Ăn uống' : 'Chi riêng $i',
          ),
        for (var i = 1; i <= 10; i++)
          _tx(
            'i_$i',
            'income',
            (11 - i) * 500000.0,
            DateTime(2026, 5, i),
            category: i == 1 ? 'Tiền lương' : 'Thu riêng $i',
          ),
      ];

      final report = _buildSampleReport(
        transactions: manyTxs,
        budgets: const [],
        goals: const [],
      );
      final context = FinancialInsightContext.fromReport(report);

      expect(report.categories.expenseCategories.length, 12);
      expect(report.categories.incomeCategories.length, 10);
      expect(context.categories.expense.length, 8);
      expect(context.categories.income.length, 8);

      for (var i = 0; i < 8; i++) {
        final srcExp = report.categories.expenseCategories[i];
        final dstExp = context.categories.expense[i];
        expect(dstExp.name, 'Danh mục tùy chỉnh #${i + 1}');
        expect(dstExp.amount, srcExp.amount);
        expect(dstExp.sharePct, srcExp.sharePct);
        expect(dstExp.count, srcExp.count);

        final srcInc = report.categories.incomeCategories[i];
        final dstInc = context.categories.income[i];
        expect(dstInc.name, 'Danh mục tùy chỉnh #${9 + i}');
        expect(dstInc.amount, srcInc.amount);
        expect(dstInc.sharePct, srcInc.sharePct);
        expect(dstInc.count, srcInc.count);
      }

      // Kiểm tra JSON category item chỉ có đúng 4 key trong allowlist (không có averageAmount/maxAmount).
      final firstExpJson =
          (context.toJson()['categories']['expense'] as List).first
              as Map<String, dynamic>;
      expect(firstExpJson.keys.toSet(), {'name', 'amount', 'sharePct', 'count'});
    });

    test('giữ nguyên chỉ số behavior, budget và goal theo allowlist', () {
      final report = _buildSampleReport();
      final context = FinancialInsightContext.fromReport(report);

      expect(
        context.behavior.dailyAverageExpense,
        report.behavior.dailyAverageExpense,
      );
      expect(context.behavior.peakExpenseDay, report.behavior.peakExpenseDay);
      expect(
        context.behavior.peakExpenseAmount,
        report.behavior.peakExpenseAmount,
      );
      expect(context.behavior.noSpendDays, report.behavior.noSpendDays);
      expect(
        context.behavior.averageExpenseTransaction,
        report.behavior.averageExpenseTransaction,
      );
      expect(
        context.behavior.weekendExpenseSharePct,
        report.behavior.weekendExpenseSharePct,
      );
      expect(
        context.behavior.expenseByWeekday,
        report.behavior.expenseByWeekday,
      );
      expect(
        context.behavior.expenseByTimeOfDay,
        report.behavior.expenseByTimeOfDay,
      );

      // Budgets: 'Ăn uống' đứng thứ 2 trong expenseCategories (#2), 'Quỹ riêng đi chữa bệnh' đứng thứ 3 (#3).
      expect(context.budgets.overBudgetCount, report.budgets.overBudgetCount);
      expect(context.budgets.nearLimitCount, report.budgets.nearLimitCount);
      expect(context.budgets.items.length, report.budgets.items.length);
      expect(context.budgets.items[0].category, 'Danh mục tùy chỉnh #2');
      expect(context.budgets.items[1].category, 'Danh mục tùy chỉnh #3');
      expect(context.budgets.items[2].category, startsWith('Danh mục tùy chỉnh #'));
      for (var i = 0; i < report.budgets.items.length; i++) {
        expect(context.budgets.items[i].limit, report.budgets.items[i].limit);
        expect(context.budgets.items[i].spent, report.budgets.items[i].spent);
        expect(
          context.budgets.items[i].usagePct,
          report.budgets.items[i].usagePct,
        );
        expect(context.budgets.items[i].status, report.budgets.items[i].status);
      }

      // Goals: tiêu đề gốc luôn thay bằng Mục tiêu #1, #2...
      expect(
        context.goals.totalNetContribution,
        report.goals.totalNetContribution,
      );
      expect(context.goals.items.length, 2);
      expect(context.goals.items[0].label, 'Mục tiêu #1');
      expect(context.goals.items[1].label, 'Mục tiêu #2');
      for (var i = 0; i < report.goals.items.length; i++) {
        expect(
          context.goals.items[i].progressPct,
          report.goals.items[i].progressPct,
        );
        expect(context.goals.items[i].status, report.goals.items[i].status);
        expect(
          context.goals.items[i].daysRemaining,
          report.goals.items[i].daysRemaining,
        );
        expect(
          context.goals.items[i].requiredMonthly,
          report.goals.items[i].requiredMonthly,
        );
        expect(
          context.goals.items[i].netContributionInPeriod,
          report.goals.items[i].netContributionInPeriod,
        );
      }
    });
  });

  group('2. Privacy & recursive denylist', () {
    test('duyệt đệ quy mọi key và value không rò rỉ trường cấm hay dữ liệu nhạy cảm', () {
      final longCategory = 'Danh mục siêu dài tiếng Việt có dấu ăâđêôơư ' * 8;
      final specialCategory = 'Café "Sài Gòn" <script>&%#\$@!\n\t/\\';
      final report = _buildSampleReport(
        transactions: [
          _tx(
            'tx_pii_1',
            'expense',
            900000,
            DateTime(2026, 5, 5),
            category: 'Ăn uống', // trùng tên hệ thống — vẫn phải fail-closed
            description: 'Chuyển khoản 0901234567 email user@example.com',
            location: '123 Nguyễn Huệ, Quận 1',
            latitude: 10.7743,
            longitude: 106.7035,
            photoUrl: 'https://cdn.example.com/secret.png',
            photoStoragePath: 'receipts/secret.png',
            photoLocalPath: 'C:/private/secret.png',
          ),
          _tx(
            'tx_pii_2',
            'expense',
            600000,
            DateTime(2026, 5, 6),
            category: longCategory,
          ),
          _tx(
            'tx_pii_3',
            'expense',
            300000,
            DateTime(2026, 5, 7),
            category: specialCategory,
          ),
          _tx(
            'tx_pii_4',
            'income',
            15000000,
            DateTime(2026, 5, 1),
            category: 'Tiền lương', // trùng tên hệ thống — vẫn phải fail-closed
          ),
        ],
        budgets: [
          BudgetModel(
            id: 'b_pii_1',
            uid: 'uid_sensitive_998877',
            category: specialCategory,
            limitAmount: 500000,
            month: 5,
            year: 2026,
          ),
          BudgetModel(
            id: 'b_pii_all',
            uid: 'uid_sensitive_998877',
            category: 'Tất cả',
            limitAmount: 5000000,
            month: 5,
            year: 2026,
          ),
        ],
        goals: [
          GoalModel(
            id: 'g_pii_1',
            uid: 'uid_sensitive_998877',
            title: 'Trả nợ ngân hàng Vietcombank chi nhánh Thủ Đức',
            targetAmount: 100000000,
            currentAmount: 25000000,
            deadline: DateTime(2027, 1, 1),
            note: 'Mã hồ sơ vay VCB-99999',
          ),
        ],
      );

      final context = FinancialInsightContext.fromReport(report);
      final encoded = jsonEncode(context.toJson());
      final decoded = jsonDecode(encoded);

      final allKeys = <String>[];
      final allStrings = <String>[];
      _collectAllKeysAndValues(decoded, allKeys, allStrings);

      final lowerKeys = allKeys.map((k) => k.toLowerCase()).toSet();
      const forbiddenKeys = <String>{
        'uid',
        'userid',
        'email',
        'phone',
        'accountnumber',
        'id',
        'transactionid',
        'walletid',
        'walletname',
        'bankname',
        'categoryid',
        'goalid',
        'budgetid',
        'description',
        'note',
        'memo',
        'merchant',
        'location',
        'address',
        'latitude',
        'longitude',
        'gps',
        'coordinates',
        'photourl',
        'photostoragepath',
        'photolocalpath',
        'imageurl',
        'transactions',
        'largestexpenses',
        'dailytotals',
        'apikey',
        'token',
        'credential',
        'authorization',
        'generatedat',
        'dataversion',
        'schemaversion',
        'title',
        'cachekey',
      };

      for (final key in forbiddenKeys) {
        expect(
          lowerKeys.contains(key),
          isFalse,
          reason: 'Phát hiện key bị cấm "$key" trong JSON context',
        );
      }

      // Kiểm tra mọi giá trị nhạy cảm và tên gốc không xuất hiện trong JSON.
      final forbiddenSubstrings = <String>[
        'uid_sensitive_998877',
        'tx_pii_1',
        'wallet_vietcombank_01',
        '0901234567',
        'user@example.com',
        '123 Nguyễn Huệ',
        'secret.png',
        'b_pii_1',
        'g_pii_1',
        'Vinhomes',
        'Vietcombank',
        'VCB-99999',
        'Ăn uống',
        'Tiền lương',
        'Tất cả',
        'Danh mục siêu dài',
        'Sài Gòn',
        '<script>',
      ];
      for (final secret in forbiddenSubstrings) {
        expect(
          encoded.contains(secret),
          isFalse,
          reason: 'Phát hiện dữ liệu gốc "$secret" bị rò rỉ trong JSON',
        );
      }

      // Xác nhận toàn bộ nhãn danh mục chỉ là nhãn ẩn danh trung tính.
      for (final item in context.categories.expense) {
        expect(item.name, matches(RegExp(r'^Danh mục tùy chỉnh #\d+$')));
      }
      for (final item in context.categories.income) {
        expect(item.name, matches(RegExp(r'^Danh mục tùy chỉnh #\d+$')));
      }
      for (final item in context.budgets.items) {
        expect(item.category, matches(RegExp(r'^Danh mục tùy chỉnh #\d+$')));
      }
    });

    test('lọc bỏ key lạ bị tiêm vào expenseByWeekday và expenseByTimeOfDay', () {
      final crafted = FinancialReport(
        metadata: ReportMetadata(
          schemaVersion: 1,
          generatedAt: DateTime(2026, 5, 31),
          periodStart: DateTime(2026, 5, 1),
          periodEnd: DateTime(2026, 5, 31),
          currency: 'VND',
          dataVersion: 'ver_crafted',
          totalTransactionsInPeriod: 0,
          excludedTransfers: 0,
          excludedSavingsGoal: 0,
          excludedDeleted: 0,
        ),
        summary: const FinancialSummary(
          totalIncome: 0,
          totalExpense: 0,
          netCashFlow: 0,
          transferFeeTotal: 0,
          savingsRate: null,
          operatingTransactionCount: 0,
          incomeCount: 0,
          expenseCount: 0,
        ),
        categories: const CategoryAnalysis(
          expenseCategories: [],
          incomeCategories: [],
          expenseCategorizedTotal: 0,
        ),
        behavior: SpendingBehavior(
          elapsedDays: 31,
          dailyAverageExpense: 0,
          peakExpenseDay: null,
          peakExpenseAmount: 0,
          noSpendDays: 31,
          averageExpenseTransaction: 0,
          expenseByWeekday: const {7: 100, 1: 50, 99: 9999, 0: 8888},
          weekendExpenseSharePct: 0,
          expenseByTimeOfDay: const {
            'night': 200,
            'morning': 100,
            'uid': 12345,
            'merchant_secret': 555,
          },
          largestExpenses: const [],
          dailyTotals: const [],
        ),
        budgets: BudgetAnalysis.empty,
        goals: GoalAnalysis.empty,
        transactions: const [],
      );

      final context = FinancialInsightContext.fromReport(crafted);
      expect(context.behavior.expenseByWeekday.keys.toList(), [1, 7]);
      expect(context.behavior.expenseByTimeOfDay.keys.toList(), [
        'morning',
        'night',
      ]);
      final encoded = jsonEncode(context.toJson());
      expect(encoded.contains('uid'), isFalse);
      expect(encoded.contains('merchant_secret'), isFalse);
      expect(encoded.contains('"99"'), isFalse);
    });
  });

  group('3. Toàn vẹn dữ liệu, bất biến và không tính lại', () {
    test('không tính lại và không làm tròn các metric có phần thập phân', () {
      final fractionalReport = FinancialReport(
        metadata: ReportMetadata(
          schemaVersion: 1,
          generatedAt: DateTime(2026, 5, 31, 23, 59),
          periodStart: DateTime(2026, 5, 1),
          periodEnd: DateTime(2026, 5, 31, 23, 59, 59, 999),
          currency: 'VND',
          dataVersion: 'ver_fraction',
          totalTransactionsInPeriod: 3,
          excludedTransfers: 0,
          excludedSavingsGoal: 0,
          excludedDeleted: 0,
        ),
        summary: const FinancialSummary(
          totalIncome: 12345678.5,
          totalExpense: 8230452.25,
          netCashFlow: 4115226.25,
          transferFeeTotal: 3300.75,
          savingsRate: 33.3333333333,
          operatingTransactionCount: 3,
          incomeCount: 1,
          expenseCount: 2,
          expenseChangePct: -14.2857142857,
          incomeChangePct: 7.1428571428,
        ),
        categories: const CategoryAnalysis(
          expenseCategorizedTotal: 8227151.5,
          expenseCategories: [
            CategoryBreakdownItem(
              category: 'Ăn uống',
              amount: 5000000.25,
              sharePct: 60.7743821912,
              count: 2,
              averageAmount: 2500000.125,
              maxAmount: 3000000.25,
            ),
          ],
          incomeCategories: [
            CategoryBreakdownItem(
              category: 'Lương',
              amount: 12345678.5,
              sharePct: 100.0,
              count: 1,
              averageAmount: 12345678.5,
              maxAmount: 12345678.5,
            ),
          ],
        ),
        behavior: SpendingBehavior(
          elapsedDays: 31,
          dailyAverageExpense: 265498.4596774,
          peakExpenseDay: DateTime(2026, 5, 14),
          peakExpenseAmount: 3000000.25,
          noSpendDays: 29,
          averageExpenseTransaction: 4113575.75,
          expenseByWeekday: const {1: 123456.78, 6: 987654.32},
          weekendExpenseSharePct: 41.23456789,
          expenseByTimeOfDay: const {'morning': 111111.11, 'evening': 222222.22},
          largestExpenses: const [],
          dailyTotals: [
            DailyTotal(
              date: DateTime(2026, 5, 14),
              income: 0,
              expense: 3000000.25,
            ),
          ],
        ),
        budgets: const BudgetAnalysis(
          overBudgetCount: 0,
          nearLimitCount: 1,
          items: [
            BudgetAnalysisItem(
              category: 'Ăn uống',
              limit: 6000000.5,
              spent: 5000000.25,
              remaining: 1000000.25,
              usagePct: 83.3333375,
              status: 'near',
            ),
          ],
        ),
        goals: GoalAnalysis(
          totalNetContribution: 1500000.5,
          items: [
            GoalAnalysisItem(
              title: 'Mục tiêu bí mật',
              target: 10000000,
              current: 1999999.9,
              progressPct: 19.999999,
              deadline: DateTime(2027, 5, 1),
              daysRemaining: 335,
              netContributionInPeriod: 1500000.5,
              requiredMonthly: 716417.910447,
              status: 'on_track',
            ),
          ],
        ),
        transactions: const [],
      );

      final context = FinancialInsightContext.fromReport(fractionalReport);
      final json = context.toJson();

      // Giá trị trong DTO và JSON phải khớp bit-for-bit, không làm tròn như FinancialReport.toJson().
      expect(json['summary']['totalIncome'], 12345678.5);
      expect(json['summary']['totalExpense'], 8230452.25);
      expect(json['summary']['netCashFlow'], 4115226.25);
      expect(json['summary']['transferFeeTotal'], 3300.75);
      expect(json['summary']['savingsRate'], 33.3333333333);
      expect(json['summary']['expenseChangePct'], -14.2857142857);
      expect(json['summary']['incomeChangePct'], 7.1428571428);

      expect(json['categories']['expense'][0]['amount'], 5000000.25);
      expect(json['categories']['expense'][0]['sharePct'], 60.7743821912);

      expect(json['behavior']['dailyAverageExpense'], 265498.4596774);
      expect(json['behavior']['peakExpenseAmount'], 3000000.25);
      expect(json['behavior']['averageExpenseTransaction'], 4113575.75);
      expect(json['behavior']['weekendExpenseSharePct'], 41.23456789);
      expect(json['behavior']['expenseByWeekday']['1'], 123456.78);
      expect(json['behavior']['expenseByTimeOfDay']['morning'], 111111.11);

      expect(json['budgets']['items'][0]['limit'], 6000000.5);
      expect(json['budgets']['items'][0]['spent'], 5000000.25);
      expect(json['budgets']['items'][0]['usagePct'], 83.3333375);

      expect(json['goals']['totalNetContribution'], 1500000.5);
      expect(json['goals']['items'][0]['progressPct'], 19.999999);
      expect(json['goals']['items'][0]['requiredMonthly'], 716417.910447);
      expect(json['goals']['items'][0]['netContributionInPeriod'], 1500000.5);
    });

    test('bất biến (immutable) và không làm mutate FinancialReport đầu vào', () {
      final mutableWeekday = <int, double>{1: 100000, 2: 200000};
      final mutableTod = <String, double>{'morning': 100000};
      final mutableExpCats = <CategoryBreakdownItem>[
        const CategoryBreakdownItem(
          category: 'Cat A',
          amount: 100000,
          sharePct: 100,
          count: 1,
          averageAmount: 100000,
          maxAmount: 100000,
        ),
      ];
      final report = FinancialReport(
        metadata: ReportMetadata(
          schemaVersion: 1,
          generatedAt: DateTime(2026, 5, 31),
          periodStart: DateTime(2026, 5, 1),
          periodEnd: DateTime(2026, 5, 31),
          currency: 'VND',
          dataVersion: 'ver_immut',
          totalTransactionsInPeriod: 1,
          excludedTransfers: 0,
          excludedSavingsGoal: 0,
          excludedDeleted: 0,
        ),
        summary: const FinancialSummary(
          totalIncome: 0,
          totalExpense: 100000,
          netCashFlow: -100000,
          transferFeeTotal: 0,
          savingsRate: null,
          operatingTransactionCount: 1,
          incomeCount: 0,
          expenseCount: 1,
        ),
        categories: CategoryAnalysis(
          expenseCategories: mutableExpCats,
          incomeCategories: const [],
          expenseCategorizedTotal: 100000,
        ),
        behavior: SpendingBehavior(
          elapsedDays: 31,
          dailyAverageExpense: 3225.8,
          peakExpenseDay: DateTime(2026, 5, 2),
          peakExpenseAmount: 100000,
          noSpendDays: 30,
          averageExpenseTransaction: 100000,
          expenseByWeekday: mutableWeekday,
          weekendExpenseSharePct: 0,
          expenseByTimeOfDay: mutableTod,
          largestExpenses: const [],
          dailyTotals: const [],
        ),
        budgets: BudgetAnalysis.empty,
        goals: GoalAnalysis.empty,
        transactions: const [],
      );

      final beforeSnapshot = jsonEncode(report.toJson());
      final context = FinancialInsightContext.fromReport(report);
      final afterSnapshot = jsonEncode(report.toJson());
      expect(afterSnapshot, beforeSnapshot);

      // Mutation vào collections đầu vào sau khi tạo context không ảnh hưởng context.
      mutableWeekday[1] = 9999999;
      mutableTod['morning'] = 9999999;
      mutableExpCats.clear();
      expect(context.behavior.expenseByWeekday[1], 100000);
      expect(context.behavior.expenseByTimeOfDay['morning'], 100000);
      expect(context.categories.expense.length, 1);

      // Mọi list/map public trên context phải unmodifiable.
      expect(
        () => context.categories.expense.clear(),
        throwsUnsupportedError,
      );
      expect(
        () => context.categories.income.add(context.categories.expense.first),
        throwsUnsupportedError,
      );
      expect(
        () => context.behavior.expenseByWeekday[1] = 0,
        throwsUnsupportedError,
      );
      expect(
        () => context.behavior.expenseByTimeOfDay['morning'] = 0,
        throwsUnsupportedError,
      );
      expect(
        () => context.budgets.items.clear(),
        throwsUnsupportedError,
      );
      expect(
        () => context.goals.items.clear(),
        throwsUnsupportedError,
      );

      // Mutation vào output của toJson() không ảnh hưởng lần gọi sau.
      final json1 = context.toJson();
      (json1['summary'] as Map)['totalExpense'] = -1.0;
      (json1['behavior']['expenseByWeekday'] as Map)['1'] = -1.0;
      expect(context.toJson()['summary']['totalExpense'], 100000);
      expect(context.toJson()['behavior']['expenseByWeekday']['1'], 100000);
    });

    test('xử lý ổn định report rỗng, trường nullable null và không cần session/I/O', () {
      final emptyReport = _buildSampleReport(
        transactions: const [],
        previousTransactions: const [],
        budgets: const [],
        goals: const [],
      );

      final context = FinancialInsightContext.fromReport(emptyReport);
      final json = context.toJson();

      expect(context.summary.savingsRate, isNull);
      expect(context.summary.expenseChangePct, isNull);
      expect(context.summary.incomeChangePct, isNull);
      expect(context.behavior.peakExpenseDay, isNull);
      expect(json['behavior']['peakExpenseDay'], isNull);
      expect(context.categories.expense, isEmpty);
      expect(context.categories.income, isEmpty);
      expect(context.budgets.items, isEmpty);
      expect(context.goals.items, isEmpty);
      expect(() => jsonEncode(json), returnsNormally);
    });
  });

  group('4. Quy tắc tiền tệ VND-only (fail-closed)', () {
    FinancialReport reportWithCurrency(String currency) {
      final base = _buildSampleReport(transactions: const [], budgets: const [], goals: const []);
      return FinancialReport(
        metadata: ReportMetadata(
          schemaVersion: base.metadata.schemaVersion,
          generatedAt: base.metadata.generatedAt,
          periodStart: base.metadata.periodStart,
          periodEnd: base.metadata.periodEnd,
          currency: currency,
          dataVersion: base.metadata.dataVersion,
          totalTransactionsInPeriod: 0,
          excludedTransfers: 0,
          excludedSavingsGoal: 0,
          excludedDeleted: 0,
        ),
        summary: base.summary,
        categories: base.categories,
        behavior: base.behavior,
        budgets: base.budgets,
        goals: base.goals,
        transactions: base.transactions,
      );
    }

    test('chấp nhận VND (kể cả chữ thường/khoảng trắng) và chuẩn hóa thành VND', () {
      final ctx1 = FinancialInsightContext.fromReport(reportWithCurrency('VND'));
      final ctx2 = FinancialInsightContext.fromReport(reportWithCurrency(' vnd '));
      expect(ctx1.currency, 'VND');
      expect(ctx2.currency, 'VND');
    });

    test('từ chối tiền tệ khác VND hoặc không xác định bằng UnsupportedInsightCurrencyException', () {
      for (final invalid in ['USD', 'EUR', 'JPY', 'UNKNOWN', '', '   ']) {
        expect(
          () => FinancialInsightContext.fromReport(reportWithCurrency(invalid)),
          throwsA(
            isA<UnsupportedInsightCurrencyException>().having(
              (e) => e.currency,
              'currency',
              invalid,
            ),
          ),
          reason: 'Currency "$invalid" phải bị từ chối',
        );
      }
    });
  });

  group('5. Determinism, versioning và local-only cache key', () {
    test('cùng dữ liệu báo cáo (dù generatedAt khác nhau) cho JSON giống hệt nhau', () {
      final reportA = _buildSampleReport(now: DateTime(2026, 6, 15, 8, 0));
      final reportB = _buildSampleReport(now: DateTime(2026, 6, 15, 22, 45));

      final jsonA = jsonEncode(FinancialInsightContext.fromReport(reportA).toJson());
      final jsonB = jsonEncode(FinancialInsightContext.fromReport(reportB).toJson());

      expect(jsonA, jsonB);
    });

    test('thứ tự key weekday và timeOfDay ổn định bất kể thứ tự map đầu vào', () {
      FinancialReport reportWithOrders(
        Map<int, double> weekdays,
        Map<String, double> tod,
      ) => FinancialReport(
        metadata: ReportMetadata(
          schemaVersion: 1,
          generatedAt: DateTime(2026, 5, 31),
          periodStart: DateTime(2026, 5, 1),
          periodEnd: DateTime(2026, 5, 31),
          currency: 'VND',
          dataVersion: 'ver_order',
          totalTransactionsInPeriod: 0,
          excludedTransfers: 0,
          excludedSavingsGoal: 0,
          excludedDeleted: 0,
        ),
        summary: const FinancialSummary(
          totalIncome: 0,
          totalExpense: 0,
          netCashFlow: 0,
          transferFeeTotal: 0,
          savingsRate: null,
          operatingTransactionCount: 0,
          incomeCount: 0,
          expenseCount: 0,
        ),
        categories: const CategoryAnalysis(
          expenseCategories: [],
          incomeCategories: [],
          expenseCategorizedTotal: 0,
        ),
        behavior: SpendingBehavior(
          elapsedDays: 31,
          dailyAverageExpense: 0,
          peakExpenseDay: null,
          peakExpenseAmount: 0,
          noSpendDays: 31,
          averageExpenseTransaction: 0,
          expenseByWeekday: weekdays,
          weekendExpenseSharePct: 0,
          expenseByTimeOfDay: tod,
          largestExpenses: const [],
          dailyTotals: const [],
        ),
        budgets: BudgetAnalysis.empty,
        goals: GoalAnalysis.empty,
        transactions: const [],
      );

      final r1 = reportWithOrders(
        {7: 70, 3: 30, 1: 10},
        {'unknown': 5, 'morning': 1, 'evening': 3},
      );
      final r2 = reportWithOrders(
        {1: 10, 7: 70, 3: 30},
        {'evening': 3, 'unknown': 5, 'morning': 1},
      );

      expect(
        jsonEncode(FinancialInsightContext.fromReport(r1).toJson()),
        jsonEncode(FinancialInsightContext.fromReport(r2).toJson()),
      );
    });

    test('cache key ổn định, phân biệt mọi chiều tham số và không chứa raw uid', () {
      const uid = 'firebase_uid_secret_123456';
      final report = _buildSampleReport();
      final context = FinancialInsightContext.fromReport(report);

      final baseKey = FinancialInsightCacheKey.fromReport(
        uid: uid,
        report: report,
        locale: 'vi_VN',
        promptVersion: 'v1',
        modelFamily: 'gemini-2.5-flash',
      );
      final sameKey = FinancialInsightCacheKey.fromReport(
        uid: uid,
        report: report,
        locale: 'VI_VN', // normalize case
        promptVersion: 'v1',
        modelFamily: 'GEMINI-2.5-FLASH',
      );
      expect(baseKey, sameKey);

      // Không lộ raw uid dạng plaintext trong cache key hay context JSON.
      expect(baseKey.contains(uid), isFalse);
      expect(jsonEncode(context.toJson()).contains(uid), isFalse);
      expect(jsonEncode(context.toJson()).contains(baseKey), isFalse);

      // Đổi từng tham số đều tạo khóa khác nhau.
      final diffUid = FinancialInsightCacheKey.build(
        uid: 'other_user_uid',
        dataVersion: report.metadata.dataVersion,
        locale: 'vi_VN',
        promptVersion: 'v1',
        modelFamily: 'gemini-2.5-flash',
      );
      final diffDataVersion = FinancialInsightCacheKey.build(
        uid: uid,
        dataVersion: '${report.metadata.dataVersion}_changed',
        locale: 'vi_VN',
        promptVersion: 'v1',
        modelFamily: 'gemini-2.5-flash',
      );
      final diffLocale = FinancialInsightCacheKey.build(
        uid: uid,
        dataVersion: report.metadata.dataVersion,
        locale: 'en_US',
        promptVersion: 'v1',
        modelFamily: 'gemini-2.5-flash',
      );
      final diffPromptVersion = FinancialInsightCacheKey.build(
        uid: uid,
        dataVersion: report.metadata.dataVersion,
        locale: 'vi_VN',
        promptVersion: 'v2',
        modelFamily: 'gemini-2.5-flash',
      );
      final diffContextVersion = FinancialInsightCacheKey.build(
        uid: uid,
        dataVersion: report.metadata.dataVersion,
        locale: 'vi_VN',
        promptVersion: 'v1',
        contextVersion: kFinancialInsightContextVersion + 1,
        modelFamily: 'gemini-2.5-flash',
      );
      final diffModelFamily = FinancialInsightCacheKey.build(
        uid: uid,
        dataVersion: report.metadata.dataVersion,
        locale: 'vi_VN',
        promptVersion: 'v1',
        modelFamily: 'qwen-local',
      );
      final noModelFamily = FinancialInsightCacheKey.build(
        uid: uid,
        dataVersion: report.metadata.dataVersion,
        locale: 'vi_VN',
        promptVersion: 'v1',
      );

      final allDistinct = <String>{
        baseKey,
        diffUid,
        diffDataVersion,
        diffLocale,
        diffPromptVersion,
        diffContextVersion,
        diffModelFamily,
        noModelFamily,
      };
      expect(allDistinct.length, 8);

      // Không bị va chạm ranh giới chuỗi (delimiter collision).
      final k1 = FinancialInsightCacheKey.build(
        uid: 'a|b',
        dataVersion: 'c',
        locale: 'vi',
        promptVersion: 'v1',
      );
      final k2 = FinancialInsightCacheKey.build(
        uid: 'a',
        dataVersion: 'b|c',
        locale: 'vi',
        promptVersion: 'v1',
      );
      expect(k1, isNot(k2));

      // Tham số bắt buộc rỗng bị từ chối rõ ràng.
      expect(
        () => FinancialInsightCacheKey.build(
          uid: '   ',
          dataVersion: 'dv',
          locale: 'vi',
          promptVersion: 'v1',
        ),
        throwsArgumentError,
      );
      expect(
        () => FinancialInsightCacheKey.build(
          uid: uid,
          dataVersion: '',
          locale: 'vi',
          promptVersion: 'v1',
        ),
        throwsArgumentError,
      );
      expect(
        () => FinancialInsightCacheKey.build(
          uid: uid,
          dataVersion: 'dv',
          locale: '',
          promptVersion: 'v1',
        ),
        throwsArgumentError,
      );
      expect(
        () => FinancialInsightCacheKey.build(
          uid: uid,
          dataVersion: 'dv',
          locale: 'vi',
          promptVersion: '',
        ),
        throwsArgumentError,
      );
      expect(
        () => FinancialInsightCacheKey.build(
          uid: uid,
          dataVersion: 'dv',
          locale: 'vi',
          promptVersion: 'v1',
          contextVersion: 0,
        ),
        throwsArgumentError,
      );
    });
  });
}
