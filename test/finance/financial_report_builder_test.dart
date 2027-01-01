import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/services/financial_calculation_service.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';

TransactionModel tx(
  String id,
  String type,
  double amount,
  DateTime date, {
  String category = 'Ăn uống',
  String time = '',
  String? transferId,
  String? goalId,
  String? groupId,
  String source = 'personal',
  String walletId = 'w_vnd',
  bool deleted = false,
  String? location,
  double? latitude,
  double? longitude,
  String photoUrl = '',
}) => TransactionModel(
  id: id,
  uid: 'u1',
  type: type,
  category: category,
  categoryIconCode: 0,
  amount: amount,
  date: date,
  time: time,
  transferId: transferId,
  goalId: goalId,
  groupId: groupId,
  source: source,
  walletId: walletId,
  isDeleted: deleted,
  location: location,
  latitude: latitude,
  longitude: longitude,
  photoUrl: photoUrl,
);

void main() {
  final range = FinancialReportBuilder.monthRange(2026, 5);
  final now = DateTime(2026, 6, 15);

  final txs = <TransactionModel>[
    tx('i1', 'income', 20000000, DateTime(2026, 5, 1), category: 'Lương'),
    tx('e1', 'expense', 100000, DateTime(2026, 5, 4), time: '08:30'), // Thứ Hai
    tx('e2', 'expense', 300000, DateTime(2026, 5, 9), category: 'Mua sắm', time: '20:10'), // Thứ Bảy
    tx('e3', 'expense', 50000, DateTime(2026, 5, 10), time: '23:50'), // Chủ Nhật
    // chuyển tiền có phí 5.000
    tx('t1', 'expense', 1005000, DateTime(2026, 5, 5), category: 'Chuyển tiền', transferId: 'T1'),
    tx('t2', 'income', 1000000, DateTime(2026, 5, 5), category: 'Nhận chuyển tiền', transferId: 'T1'),
    // nạp mục tiêu
    tx('g1', 'expense', 2000000, DateTime(2026, 5, 6), category: 'Tiết kiệm', goalId: 'G1'),
    // đã xóa
    tx('d1', 'expense', 999999, DateTime(2026, 5, 7), deleted: true),
    // biên tháng
    tx('b1', 'expense', 70000, DateTime(2026, 5, 31, 23, 59, 0)), // Chủ Nhật
    tx('o1', 'expense', 11111, DateTime(2026, 6, 1)),
    tx('o2', 'expense', 22222, DateTime(2026, 4, 30, 23, 59, 59)),
  ];

  final goal = GoalModel(
    id: 'G1',
    uid: 'u1',
    title: 'Laptop',
    targetAmount: 10000000,
    currentAmount: 2000000,
    deadline: DateTime(2026, 12, 31),
  );

  BudgetModel budget(String cat, double limit) => BudgetModel(
    id: 'b$cat',
    uid: 'u1',
    category: cat,
    limitAmount: limit,
    month: 5,
    year: 2026,
  );

  FinancialReport build({
    List<TransactionModel>? t,
    DateTime? n,
    Map<String, String> wallets = const {'w_vnd': 'VND'},
  }) =>
      FinancialReportBuilder.build(
        transactions: t ?? txs,
        start: range.start,
        end: range.end,
        budgets: [budget('Ăn uống', 200000), budget('Mua sắm', 300000), budget('Tất cả', 10000000)],
        goals: [goal],
        previousTransactions: txs,
        previousRange: FinancialReportBuilder.monthRange(2026, 4),
        walletCurrencies: wallets,
        now: n ?? now,
      );

  group('FinancialReport', () {
    test('summary khớp calculatePeriodMetrics và loại transfer/goal/deleted', () {
      final r = build();
      final inRange = FinancialCalculationService.filterByRange(txs, range.start, range.end);
      final m = FinancialCalculationService.calculatePeriodMetrics(inRange);
      expect(r.summary.totalIncome, m.totalIncome);
      expect(r.summary.totalExpense, m.totalExpense);
      expect(r.summary.netCashFlow, m.netCashFlow);
      // chi hoạt động: 100k+300k+50k+70k = 520k; + phí 5k
      expect(r.summary.totalIncome, 20000000);
      expect(r.summary.transferFeeTotal, 5000);
      expect(r.summary.totalExpense, 525000);
      expect(r.summary.expenseCount, 4);
      expect(r.summary.incomeCount, 1);
    });

    test('tổng danh mục + phí = tổng chi (không double-count)', () {
      final r = build();
      expect(r.categories.expenseCategorizedTotal + r.summary.transferFeeTotal, r.summary.totalExpense);
      expect(r.categories.expenseCategories.first.category, 'Mua sắm');
      expect(r.categories.expenseCategories.first.amount, 300000);
      final share = r.categories.expenseCategories.fold<double>(0, (s, c) => s + c.sharePct);
      expect(share, closeTo(100, 1e-9));
    });

    test('ranh giới tháng: 31/5 23:59 vào kỳ, 1/6 và 30/4 ra ngoài', () {
      final r = build();
      final ids = r.transactions.map((e) => e.id).toSet();
      expect(ids.contains('b1'), isTrue);
      expect(ids.contains('o1'), isFalse);
      expect(ids.contains('o2'), isFalse);
      expect(ids.contains('d1'), isFalse);
    });

    test('giao dịch gắn kind, metadata đếm loại trừ', () {
      final r = build();
      expect(r.transactions.firstWhere((e) => e.id == 't1').kind, 'transfer');
      expect(r.transactions.firstWhere((e) => e.id == 'g1').kind, 'savings_goal');
      expect(r.metadata.excludedTransfers, 2);
      expect(r.metadata.excludedSavingsGoal, 1);
      expect(r.metadata.excludedDeleted, 1);
      expect(r.transactions.where((e) => e.isOperating).length, 5);
    });

    test('savingsRate = null khi không có thu nhập', () {
      final r = build(t: [tx('e', 'expense', 1000, DateTime(2026, 5, 3))]);
      expect(r.summary.savingsRate, isNull);
      final r2 = build();
      expect(r2.summary.savingsRate, isNotNull);
    });

    test('ngân sách: spent không gồm transfer/goal/phí, status đúng', () {
      final r = build();
      final food = r.budgets.items.firstWhere((b) => b.category == 'Ăn uống');
      expect(food.spent, 220000); // 100k + 50k + 70k
      expect(food.status, 'over');
      final shop = r.budgets.items.firstWhere((b) => b.category == 'Mua sắm');
      expect(shop.status, 'near'); // 300k/300k = 100%, chưa vượt
      final all = r.budgets.items.firstWhere((b) => b.category == 'Tất cả');
      expect(all.spent, 520000);
      expect(r.budgets.overBudgetCount, 1);
    });

    test('mục tiêu: nạp ròng trong kỳ và trạng thái', () {
      final r = build();
      final g = r.goals.items.single;
      expect(g.netContributionInPeriod, 2000000);
      expect(r.goals.totalNetContribution, 2000000);
      expect(g.requiredMonthly, greaterThan(0));
      expect(['on_track', 'behind'], contains(g.status));
    });

    test('hành vi chi tiêu: trung bình ngày, cuối tuần, khung giờ', () {
      final r = build(n: DateTime(2026, 6, 15)); // kỳ đã kết thúc => 31 ngày
      expect(r.behavior.elapsedDays, 31);
      expect(r.behavior.dailyAverageExpense, closeTo(520000 / 31, 1e-9));
      expect(r.behavior.expenseByTimeOfDay['morning'], 100000);
      expect(r.behavior.expenseByTimeOfDay['evening'], 300000);
      expect(r.behavior.expenseByTimeOfDay['night'], 50000);
      expect(r.behavior.expenseByTimeOfDay['unknown'], 70000);
      expect(r.behavior.weekendExpenseSharePct, closeTo(420000 / 520000 * 100, 1e-9)); // e2(T7)+e3(CN)+b1(CN)
      expect(r.behavior.peakExpenseAmount, 300000);
      expect(r.behavior.noSpendDays, 31 - 4);
      expect(r.behavior.largestExpenses.first.id, 'e2');
    });

    test('kỳ đang diễn ra: chia theo số ngày đã qua', () {
      final r = build(n: DateTime(2026, 5, 10, 12));
      expect(r.behavior.elapsedDays, 10);
    });

    test('dataVersion ổn định theo dữ liệu, đổi khi dữ liệu đổi', () {
      final a = build(n: DateTime(2026, 6, 15, 1));
      final b = build(n: DateTime(2026, 6, 15, 9));
      expect(a.metadata.dataVersion, b.metadata.dataVersion);
      final c = build(t: [...txs, tx('x', 'expense', 1, DateTime(2026, 5, 20))]);
      expect(c.metadata.dataVersion, isNot(a.metadata.dataVersion));
    });

    test('expenseChangePct tính theo kỳ trước', () {
      final r = build();
      // tháng 4: chỉ o2 = 22.222 chi
      expect(r.summary.expenseChangePct, closeTo((525000 - 22222) / 22222 * 100, 1e-6));
      expect(r.summary.incomeChangePct, isNull);
    });

    test('toJson encode được và khớp summary', () {
      final r = build();
      final json = jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>;
      expect(json['metadata']['schemaVersion'], 1);
      expect(json['summary']['totalExpense'], 525000);
      expect(json['transactions'], isA<List>());
    });

    test('khớp pipeline StatisticsScreen (filter range -> !isAssetReallocation)', () {
      final r = build();
      final filteredAll = txs.where((t) => !t.date.isBefore(range.start) && !t.date.isAfter(range.end)).toList();
      final actual = filteredAll.where((t) => !t.isAssetReallocation && !t.isDeleted).toList();
      final expenseTx = actual.where((t) => !t.isIncome).fold<double>(0, (s, t) => s + t.amount);
      expect(r.categories.expenseCategorizedTotal, expenseTx);
    });

    test('fromJson/toJson round-trip, giữ nguyên schemaVersion và xử lý null/thiếu field', () {
      final r = build();
      final raw = jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>;
      final restored = FinancialReport.fromJson(raw);

      expect(restored.metadata.schemaVersion, kFinancialReportSchemaVersion);
      expect(restored.metadata.currency, 'VND');
      expect(restored.metadata.dataVersion, r.metadata.dataVersion);
      expect(restored.metadata.totalTransactionsInPeriod, r.metadata.totalTransactionsInPeriod);
      expect(restored.metadata.excludedDeleted, r.metadata.excludedDeleted);
      expect(restored.summary.totalIncome, r.summary.totalIncome);
      expect(restored.summary.totalExpense, r.summary.totalExpense);
      expect(restored.summary.transferFeeTotal, r.summary.transferFeeTotal);
      expect(restored.summary.incomeChangePct, isNull);
      expect(restored.categories.expenseCategories.length, r.categories.expenseCategories.length);
      expect(restored.behavior.dailyTotals.length, r.behavior.dailyTotals.length);
      expect(restored.behavior.peakExpenseDay, r.behavior.peakExpenseDay);
      expect(restored.budgets.items.length, r.budgets.items.length);
      expect(restored.goals.items.length, r.goals.items.length);
      expect(restored.transactions.length, r.transactions.length);

      // Missing/partial JSON falls back safely without throwing.
      final partial = FinancialReport.fromJson({'metadata': {'schemaVersion': 1}});
      expect(partial.metadata.schemaVersion, 1);
      expect(partial.metadata.currency, 'VND');
      expect(partial.summary.savingsRate, isNull);
      expect(partial.behavior.peakExpenseDay, isNull);
      expect(partial.transactions, isEmpty);
    });

    test('không rò rỉ PII (UID, GPS, ảnh hóa đơn) trong JSON mặc định', () {
      final withPii = [
        tx(
          'p1',
          'expense',
          150000,
          DateTime(2026, 5, 12),
          location: 'Quan 1, HCM',
          latitude: 10.77,
          longitude: 106.70,
          photoUrl: 'https://example.com/receipt.jpg',
        ),
      ];
      final encoded = jsonEncode(build(t: withPii).toJson());
      for (final forbidden in [
        '"uid"',
        '"latitude"',
        '"longitude"',
        '"location"',
        '"photoUrl"',
        '"photoStoragePath"',
        '"photoLocalPath"',
      ]) {
        expect(encoded.contains(forbidden), isFalse, reason: 'Found $forbidden in report JSON');
      }
      expect(encoded.contains('receipt.jpg'), isFalse);
      expect(encoded.contains('Quan 1, HCM'), isFalse);
    });

    test('dữ liệu rỗng (không có giao dịch)', () {
      final r = build(t: const []);
      expect(r.summary.totalIncome, 0);
      expect(r.summary.totalExpense, 0);
      expect(r.summary.netCashFlow, 0);
      expect(r.summary.transferFeeTotal, 0);
      expect(r.summary.savingsRate, isNull);
      expect(r.summary.operatingTransactionCount, 0);
      expect(r.categories.expenseCategories, isEmpty);
      expect(r.categories.incomeCategories, isEmpty);
      expect(r.behavior.elapsedDays, 31);
      expect(r.behavior.noSpendDays, 31);
      expect(r.behavior.dailyAverageExpense, 0);
      expect(r.behavior.peakExpenseDay, isNull);
      expect(r.behavior.dailyTotals, isEmpty);
      expect(r.transactions, isEmpty);
    });

    test('giao dịch quỹ nhóm (source=fund) được giữ như StatisticsScreen', () {
      final fundTxs = [
        tx(
          'f1',
          'expense',
          400000,
          DateTime(2026, 5, 8),
          category: 'Ăn uống',
          source: 'fund',
          groupId: 'grp_travel',
        ),
        tx(
          'f2',
          'income',
          1000000,
          DateTime(2026, 5, 8),
          category: 'Quỹ nhóm',
          source: 'fund',
          groupId: 'grp_travel',
        ),
        // groupId prefix transfer_ phải bị loại như chuyển tiền nội bộ
        tx(
          'f3',
          'expense',
          500000,
          DateTime(2026, 5, 9),
          category: 'Khác',
          groupId: 'transfer_99',
        ),
      ];
      final r = build(t: fundTxs);
      final statsMetrics = FinancialCalculationService.calculatePeriodMetrics(
        FinancialCalculationService.filterByRange(fundTxs, range.start, range.end),
      );
      expect(r.summary.totalExpense, statsMetrics.totalExpense);
      expect(r.summary.totalIncome, statsMetrics.totalIncome);
      expect(r.summary.totalExpense, 400000);
      expect(r.summary.totalIncome, 1000000);
      expect(r.metadata.excludedTransfers, 1);
      expect(r.transactions.firstWhere((e) => e.id == 'f1').isOperating, isTrue);
      expect(r.transactions.firstWhere((e) => e.id == 'f3').kind, 'transfer');
    });

    test('rút tiền từ mục tiêu tiết kiệm giảm netContribution và không tính thu nhập', () {
      final goalTxs = [
        tx('gd', 'expense', 3000000, DateTime(2026, 5, 3), category: 'Tiết kiệm', goalId: 'G1'),
        tx('gw', 'income', 1000000, DateTime(2026, 5, 10), category: 'Rút tiết kiệm', goalId: 'G1'),
      ];
      final r = build(t: goalTxs);
      expect(r.summary.totalIncome, 0);
      expect(r.summary.totalExpense, 0);
      expect(r.goals.items.single.netContributionInPeriod, 2000000);
      expect(r.goals.totalNetContribution, 2000000);
      expect(r.metadata.excludedSavingsGoal, 2);
    });

    test('chuyển tiền không phí và vế đơn lẻ không bị tính nhầm thành phí', () {
      final transferTxs = [
        // Chuyển tiền 0 phí
        tx('a1', 'expense', 500000, DateTime(2026, 5, 2), category: 'Chuyển tiền', transferId: 'T_ZERO'),
        tx('a2', 'income', 500000, DateTime(2026, 5, 2), category: 'Nhận chuyển tiền', transferId: 'T_ZERO'),
        // Chuyển tiền chỉ có 1 vế đi (chưa ghép cặp)
        tx('b1', 'expense', 800000, DateTime(2026, 5, 3), category: 'Chuyển tiền', transferId: 'T_UNPAIRED'),
      ];
      final r = build(t: transferTxs);
      expect(r.summary.transferFeeTotal, 0);
      expect(r.summary.totalExpense, 0);
      expect(r.summary.totalIncome, 0);
      expect(r.metadata.excludedTransfers, 3);
    });

    test('ranh giới cuối tháng tới mili-giây 23:59:59.999 và loại 00:00:00 ngày kế tiếp', () {
      final boundaryTxs = [
        tx('m_start', 'expense', 10000, DateTime(2026, 5, 1, 0, 0, 0, 0)),
        tx('m_end_ms', 'expense', 20000, DateTime(2026, 5, 31, 23, 59, 59, 999)),
        tx('next_start', 'expense', 30000, DateTime(2026, 6, 1, 0, 0, 0, 0)),
        tx('prev_end_ms', 'expense', 40000, DateTime(2026, 4, 30, 23, 59, 59, 999)),
      ];
      final r = build(t: boundaryTxs);
      final ids = r.transactions.map((e) => e.id).toSet();
      expect(ids, {'m_start', 'm_end_ms'});
      expect(r.summary.totalExpense, 30000);
    });

    test('chặn tiền tệ không phải VND và không cộng lẫn giao dịch ví khác tiền tệ', () {
      expect(
        () => FinancialReportBuilder.build(
          transactions: txs,
          start: range.start,
          end: range.end,
          currency: 'USD',
          now: now,
        ),
        throwsA(isA<UnsupportedError>()),
      );

      final mixedTxs = [
        tx('v1', 'expense', 100000, DateTime(2026, 5, 5), walletId: 'w_vnd'),
        tx('u1', 'expense', 20, DateTime(2026, 5, 6), walletId: 'w_usd'),
      ];
      expect(
        () => FinancialReportBuilder.build(
          transactions: mixedTxs,
          start: range.start,
          end: range.end,
          walletCurrencies: {'w_vnd': 'VND', 'w_usd': 'USD'},
          now: now,
        ),
        throwsA(isA<UnsupportedError>()),
      );

      // Ví USD không phát sinh giao dịch trong kỳ thì báo cáo VND vẫn hợp lệ.
      final vndOnly = [
        tx('v1', 'expense', 100000, DateTime(2026, 5, 5), walletId: 'w_vnd'),
      ];
      final ok = FinancialReportBuilder.build(
        transactions: vndOnly,
        start: range.start,
        end: range.end,
        walletCurrencies: {'w_vnd': 'VND', 'w_usd': 'USD'},
        now: now,
      );
      expect(ok.summary.totalExpense, 100000);
    });

    group('xác minh tiền tệ ví chặt chẽ (Phase B hardening)', () {
      test('1. walletCurrencies rỗng bị chặn khi có giao dịch hoạt động, nhưng hợp lệ khi kỳ rỗng', () {
        expect(
          () => FinancialReportBuilder.build(
            transactions: [
              tx('v1', 'expense', 100000, DateTime(2026, 5, 5), walletId: 'w_vnd'),
            ],
            start: range.start,
            end: range.end,
            walletCurrencies: const {},
            now: now,
          ),
          throwsA(
            isA<ReportCurrencyValidationException>()
                .having((e) => e.transactionId, 'transactionId', 'v1'),
          ),
        );

        // Kỳ không có giao dịch hoạt động (hoặc chỉ có giao dịch đã xóa mềm) không cộng nhầm tiền tệ.
        final emptyPeriod = FinancialReportBuilder.build(
          transactions: [
            tx('del1', 'expense', 50000, DateTime(2026, 5, 5), walletId: '', deleted: true),
          ],
          start: range.start,
          end: range.end,
          walletCurrencies: const {},
          now: now,
        );
        expect(emptyPeriod.summary.totalExpense, 0);
        expect(emptyPeriod.metadata.excludedDeleted, 1);
      });

      test('2. giao dịch có walletId rỗng bị chặn thay vì ngầm giả định VND', () {
        expect(
          () => FinancialReportBuilder.build(
            transactions: [
              tx('legacy_empty', 'expense', 100000, DateTime(2026, 5, 5), walletId: ''),
            ],
            start: range.start,
            end: range.end,
            walletCurrencies: const {'w_vnd': 'VND'},
            now: now,
          ),
          throwsA(
            isA<ReportCurrencyValidationException>()
                .having((e) => e.transactionId, 'transactionId', 'legacy_empty')
                .having((e) => e.walletId, 'walletId', ''),
          ),
        );
      });

      test('3. walletId không tồn tại trong walletCurrencies (hoặc kỳ trước) bị chặn', () {
        expect(
          () => FinancialReportBuilder.build(
            transactions: [
              tx('orphan_tx', 'expense', 120000, DateTime(2026, 5, 6), walletId: 'w_missing'),
            ],
            start: range.start,
            end: range.end,
            walletCurrencies: const {'w_vnd': 'VND'},
            now: now,
          ),
          throwsA(
            isA<ReportCurrencyValidationException>()
                .having((e) => e.transactionId, 'transactionId', 'orphan_tx')
                .having((e) => e.walletId, 'walletId', 'w_missing'),
          ),
        );

        // Cả giao dịch kỳ trước dùng để tính % thay đổi cũng phải xác minh được tiền tệ.
        final prevRange = FinancialReportBuilder.monthRange(2026, 4);
        expect(
          () => FinancialReportBuilder.build(
            transactions: [
              tx('cur_ok', 'expense', 120000, DateTime(2026, 5, 6), walletId: 'w_vnd'),
            ],
            previousTransactions: [
              tx('prev_unknown', 'expense', 80000, DateTime(2026, 4, 10), walletId: 'w_ghost'),
            ],
            previousRange: prevRange,
            start: range.start,
            end: range.end,
            walletCurrencies: const {'w_vnd': 'VND'},
            now: now,
          ),
          throwsA(
            isA<ReportCurrencyValidationException>()
                .having((e) => e.transactionId, 'transactionId', 'prev_unknown'),
          ),
        );
      });

      test('4. ví được xác nhận VND (kể cả khoảng trắng/chữ thường) lập báo cáo bình thường', () {
        final report = FinancialReportBuilder.build(
          transactions: [
            tx('ok1', 'expense', 75000, DateTime(2026, 5, 10), walletId: 'w_cash'),
          ],
          start: range.start,
          end: range.end,
          walletCurrencies: const {'w_cash': ' vnd '},
          now: now,
        );
        expect(report.summary.totalExpense, 75000);
        expect(report.metadata.currency, 'VND');
      });

      test('5. ví xác nhận khác VND tiếp tục bị từ chối với UnsupportedError', () {
        expect(
          () => FinancialReportBuilder.build(
            transactions: [
              tx('eur_tx', 'income', 500, DateTime(2026, 5, 10), walletId: 'w_eur'),
            ],
            start: range.start,
            end: range.end,
            walletCurrencies: const {'w_eur': 'EUR'},
            now: now,
          ),
          throwsA(isA<UnsupportedError>()),
        );
      });

      test('6. kịch bản ví đã xóa mềm / dữ liệu cũ theo mô hình dữ liệu thực tế', () {
        // Ví đã xóa mềm (isDeleted=1) vẫn còn bản ghi trong bảng SQLite `wallets` kèm `currency`:
        // nếu là VND thì giao dịch tham chiếu ví đó hợp lệ; nếu là USD thì vẫn bị chặn;
        // nếu ví bị xóa cứng mất khỏi bảng `wallets` thì bị chặn bởi ReportCurrencyValidationException.
        final softDeletedVndReport = FinancialReportBuilder.build(
          transactions: [
            tx('tx_soft_del_wallet', 'expense', 90000, DateTime(2026, 5, 11), walletId: 'w_deleted_vnd'),
          ],
          start: range.start,
          end: range.end,
          walletCurrencies: const {
            'w_active': 'VND',
            'w_deleted_vnd': 'VND',
          },
          now: now,
        );
        expect(softDeletedVndReport.summary.totalExpense, 90000);

        expect(
          () => FinancialReportBuilder.build(
            transactions: [
              tx('tx_soft_del_usd', 'expense', 50, DateTime(2026, 5, 11), walletId: 'w_deleted_usd'),
            ],
            start: range.start,
            end: range.end,
            walletCurrencies: const {
              'w_active': 'VND',
              'w_deleted_usd': 'USD',
            },
            now: now,
          ),
          throwsA(isA<UnsupportedError>()),
        );

        expect(
          () => FinancialReportBuilder.build(
            transactions: [
              tx('tx_hard_del', 'expense', 90000, DateTime(2026, 5, 11), walletId: 'w_hard_deleted'),
            ],
            start: range.start,
            end: range.end,
            walletCurrencies: const {'w_active': 'VND'},
            now: now,
          ),
          throwsA(isA<ReportCurrencyValidationException>()),
        );
      });
    });

    test('đối chiếu đầy đủ FinancialReport với FinancialCalculationService và StatisticsScreen', () {
      final dataset = [
        ...txs,
        tx('f_grp', 'expense', 150000, DateTime(2026, 5, 14), category: 'Du lịch', source: 'fund', groupId: 'grp_1'),
      ];
      final r = FinancialReportBuilder.build(
        transactions: dataset,
        start: range.start,
        end: range.end,
        budgets: [budget('Ăn uống', 200000)],
        goals: [goal],
        walletCurrencies: const {'w_vnd': 'VND'},
        now: now,
      );
      final inRange = FinancialCalculationService.filterByRange(dataset, range.start, range.end);
      final metrics = FinancialCalculationService.calculatePeriodMetrics(inRange);
      final expCats = FinancialCalculationService.calculateCategoryTotals(inRange, income: false);
      final daily = FinancialCalculationService.calculateDailyTotals(inRange);

      expect(r.summary.totalIncome, metrics.totalIncome);
      expect(r.summary.totalExpense, metrics.totalExpense);
      expect(r.summary.transferFeeTotal, metrics.transferFeeTotal);
      expect(r.summary.netCashFlow, metrics.netCashFlow);
      expect(r.categories.expenseCategories.length, expCats.length);
      for (var i = 0; i < expCats.length; i++) {
        expect(r.categories.expenseCategories[i].category, expCats[i].category);
        expect(r.categories.expenseCategories[i].amount, expCats[i].total);
        expect(r.categories.expenseCategories[i].count, expCats[i].count);
        expect(r.categories.expenseCategories[i].sharePct, closeTo(expCats[i].sharePct, 1e-9));
      }
      expect(r.behavior.dailyTotals.length, daily.length);
      for (var i = 0; i < daily.length; i++) {
        expect(r.behavior.dailyTotals[i].date, daily[i].date);
        expect(r.behavior.dailyTotals[i].expense, daily[i].expense);
        expect(r.behavior.dailyTotals[i].income, daily[i].income);
      }

      // Danh sách trả về từ FinancialReport phải là immutable.
      expect(() => r.transactions.add(r.transactions.first), throwsUnsupportedError);
      expect(() => r.categories.expenseCategories.clear(), throwsUnsupportedError);
      expect(() => r.behavior.expenseByWeekday[1] = 0, throwsUnsupportedError);
    });
  });
}
