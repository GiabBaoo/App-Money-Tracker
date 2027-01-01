import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/budget_model.dart';
import '../models/financial_report.dart';
import '../models/goal_model.dart';
import '../models/transaction_model.dart';
import '../utils/finance_precision.dart';
import 'financial_calculation_service.dart';

/// Lỗi xác minh tiền tệ khi lập báo cáo tài chính (ví dụ: thiếu ánh xạ ví,
/// giao dịch không gắn `walletId`, hoặc không tìm thấy ví để xác nhận VND).
class ReportCurrencyValidationException extends StateError {
  final String transactionId;
  final String walletId;

  ReportCurrencyValidationException({
    required this.transactionId,
    required this.walletId,
    required String message,
  }) : super(message);

  @override
  String toString() => 'ReportCurrencyValidationException: $message';
}

/// Lắp ráp [FinancialReport] từ dữ liệu đã có. Hàm thuần (không I/O), mọi phép tính
/// tiền đi qua [FinancialCalculationService].
class FinancialReportBuilder {
  const FinancialReportBuilder._();

  static const String allBudgetCategory = 'Tất cả';

  /// Khoảng tháng chuẩn (end = 23:59:59.999 để không sót giao dịch cuối tháng theo ms SQLite).
  static ({DateTime start, DateTime end}) monthRange(int year, int month) => (
    start: DateTime(year, month, 1),
    end: DateTime(year, month + 1, 0, 23, 59, 59, 999),
  );

  /// [transactions]: toàn bộ giao dịch (có thể gồm ngoài kỳ/đã xóa).
  /// [previousTransactions]: giao dịch để so sánh kỳ trước (tùy chọn).
  /// [walletCurrencies]: ánh xạ `walletId -> currency` để chặn cộng lẫn tiền tệ khác VND.
  static FinancialReport build({
    required List<TransactionModel> transactions,
    required DateTime start,
    required DateTime end,
    List<BudgetModel> budgets = const [],
    List<GoalModel> goals = const [],
    List<TransactionModel> previousTransactions = const [],
    ({DateTime start, DateTime end})? previousRange,
    Map<String, String> walletCurrencies = const {},
    DateTime? now,
    String currency = 'VND',
  }) {
    final normalizedCurrency = currency.trim().toUpperCase();
    if (normalizedCurrency != 'VND') {
      throw UnsupportedError(
        'MVP chỉ hỗ trợ tiền tệ VND, không hỗ trợ: $currency',
      );
    }

    final current = now ?? DateTime.now();

    final deletedInRange = transactions
        .where(
          (tx) =>
              tx.isDeleted && !tx.date.isBefore(start) && !tx.date.isAfter(end),
        )
        .length;
    final inRange = FinancialCalculationService.filterByRange(
      transactions,
      start,
      end,
    );
    _assertSingleCurrencyVnd(inRange, walletCurrencies, normalizedCurrency);
    final operating = FinancialCalculationService.operationalOnly(inRange);

    // ── Summary ──
    final m = FinancialCalculationService.calculatePeriodMetrics(
      inRange,
      currency: normalizedCurrency,
    );
    double? expenseChange;
    double? incomeChange;
    if (previousRange != null) {
      final prevInRange = FinancialCalculationService.filterByRange(
        previousTransactions,
        previousRange.start,
        previousRange.end,
      );
      _assertSingleCurrencyVnd(
        prevInRange,
        walletCurrencies,
        normalizedCurrency,
      );
      final prev = FinancialCalculationService.calculatePeriodMetrics(
        prevInRange,
        currency: normalizedCurrency,
      );
      if (prev.totalExpense > 0) {
        expenseChange =
            (m.totalExpense - prev.totalExpense) / prev.totalExpense * 100;
      }
      if (prev.totalIncome > 0) {
        incomeChange =
            (m.totalIncome - prev.totalIncome) / prev.totalIncome * 100;
      }
    }
    final summary = FinancialSummary(
      totalIncome: m.totalIncome,
      totalExpense: m.totalExpense,
      netCashFlow: m.netCashFlow,
      transferFeeTotal: m.transferFeeTotal,
      savingsRate: m.totalIncome > 0 ? m.savingsRate : null,
      operatingTransactionCount: m.transactionCount,
      incomeCount: operating.where((t) => t.isIncome).length,
      expenseCount: operating.where((t) => !t.isIncome).length,
      expenseChangePct: expenseChange,
      incomeChangePct: incomeChange,
    );

    // ── Categories ──
    final expCats = FinancialCalculationService.calculateCategoryTotals(
      inRange,
      income: false,
      currency: normalizedCurrency,
    );
    final incCats = FinancialCalculationService.calculateCategoryTotals(
      inRange,
      income: true,
      currency: normalizedCurrency,
    );
    final expCatTotal = expCats.fold<double>(
      0.0,
      (s, c) => FinancePrecision.add(s, c.total, currency: normalizedCurrency),
    );
    final incCatTotal = incCats.fold<double>(
      0.0,
      (s, c) => FinancePrecision.add(s, c.total, currency: normalizedCurrency),
    );
    final categories = CategoryAnalysis(
      expenseCategorizedTotal: expCatTotal,
      expenseCategories: List.unmodifiable(
        expCats.map((c) => CategoryBreakdownItem.from(c, expCatTotal)),
      ),
      incomeCategories: List.unmodifiable(
        incCats.map((c) => CategoryBreakdownItem.from(c, incCatTotal)),
      ),
    );

    // ── Transactions ──
    final items = List<TransactionReportItem>.unmodifiable(
      (inRange.toList()
            ..sort((a, b) {
              final c = a.date.compareTo(b.date);
              return c != 0 ? c : a.createdAt.compareTo(b.createdAt);
            }))
          .map(_toItem),
    );

    final behavior = _buildBehavior(
      operating,
      items,
      start,
      end,
      current,
      normalizedCurrency,
    );
    final budgetAnalysis = _buildBudgets(
      budgets,
      inRange,
      start,
      end,
      normalizedCurrency,
    );
    final goalAnalysis = _buildGoals(
      goals,
      inRange,
      current,
      normalizedCurrency,
    );

    final metaBase = ReportMetadata(
      schemaVersion: kFinancialReportSchemaVersion,
      generatedAt: current,
      periodStart: start,
      periodEnd: end,
      currency: normalizedCurrency,
      dataVersion: '',
      totalTransactionsInPeriod: inRange.length,
      excludedTransfers: inRange.where((t) => t.isTransfer).length,
      excludedSavingsGoal: inRange
          .where((t) => !t.isTransfer && t.isSavingsGoal)
          .length,
      excludedDeleted: deletedInRange,
    );
    final draft = FinancialReport(
      metadata: metaBase,
      summary: summary,
      categories: categories,
      behavior: behavior,
      budgets: budgetAnalysis,
      goals: goalAnalysis,
      transactions: items,
    );
    final version = sha1
        .convert(utf8.encode(jsonEncode({
          'meta': {
            'schema': kFinancialReportSchemaVersion,
            'start': metaBase.toJson()['periodStart'],
            'end': metaBase.toJson()['periodEnd'],
            'currency': normalizedCurrency,
          },
          'body': draft.bodyJson(),
        })))
        .toString();
    return FinancialReport(
      metadata: metaBase.copyWith(dataVersion: version),
      summary: summary,
      categories: categories,
      behavior: behavior,
      budgets: budgetAnalysis,
      goals: goalAnalysis,
      transactions: items,
    );
  }

  static void _assertSingleCurrencyVnd(
    List<TransactionModel> transactions,
    Map<String, String> walletCurrencies,
    String reportCurrency,
  ) {
    if (transactions.isEmpty) return;
    if (walletCurrencies.isEmpty) {
      final firstTx = transactions.first;
      throw ReportCurrencyValidationException(
        transactionId: firstTx.id,
        walletId: firstTx.walletId,
        message:
            'Không thể xác minh tiền tệ cho giao dịch "${firstTx.id}": '
            'thiếu danh sách tiền tệ của ví (walletCurrencies rỗng).',
      );
    }
    for (final tx in transactions) {
      final wid = tx.walletId.trim();
      if (wid.isEmpty) {
        throw ReportCurrencyValidationException(
          transactionId: tx.id,
          walletId: tx.walletId,
          message:
              'Không thể xác minh tiền tệ cho giao dịch "${tx.id}": '
              'giao dịch không gắn ví (walletId rỗng) và không có nguồn tiền tệ thay thế đáng tin cậy.',
        );
      }
      final walletCurrency = walletCurrencies[wid]?.trim().toUpperCase();
      if (walletCurrency == null || walletCurrency.isEmpty) {
        throw ReportCurrencyValidationException(
          transactionId: tx.id,
          walletId: wid,
          message:
              'Không thể xác minh tiền tệ cho giao dịch "${tx.id}": '
              'không tìm thấy tiền tệ của ví "$wid" trong danh mục ví.',
        );
      }
      if (walletCurrency != reportCurrency) {
        throw UnsupportedError(
          'Không thể gộp giao dịch ví tiền tệ $walletCurrency vào báo cáo $reportCurrency (MVP chỉ hỗ trợ VND)',
        );
      }
    }
  }

  static TransactionReportItem _toItem(TransactionModel tx) {
    final kind = tx.isTransfer
        ? 'transfer'
        : (tx.isSavingsGoal ? 'savings_goal' : 'operating');
    return TransactionReportItem(
      id: tx.id,
      date: tx.date,
      time: tx.time,
      type: tx.isIncome ? 'income' : 'expense',
      kind: kind,
      category: tx.category,
      amount: tx.amount,
      description: tx.description,
      walletId: tx.walletId,
    );
  }

  static SpendingBehavior _buildBehavior(
    List<TransactionModel> operating,
    List<TransactionReportItem> allItems,
    DateTime start,
    DateTime end,
    DateTime now,
    String currency,
  ) {
    final metrics = FinancialCalculationService.calculateSpendingBehavior(
      operating,
      start: start,
      end: end,
      now: now,
      currency: currency,
    );

    final largest = allItems.where((i) => i.isOperating && i.type == 'expense')
        .toList()
      ..sort((a, b) => b.amount.compareTo(a.amount));

    return SpendingBehavior(
      elapsedDays: metrics.elapsedDays,
      dailyAverageExpense: metrics.dailyAverageExpense,
      peakExpenseDay: metrics.peakExpenseDay,
      peakExpenseAmount: metrics.peakExpenseAmount,
      noSpendDays: metrics.noSpendDays,
      averageExpenseTransaction: metrics.averageExpenseTransaction,
      expenseByWeekday: metrics.expenseByWeekday,
      weekendExpenseSharePct: metrics.weekendExpenseSharePct,
      expenseByTimeOfDay: metrics.expenseByTimeOfDay,
      largestExpenses: List.unmodifiable(largest.take(5)),
      dailyTotals: metrics.dailyTotals,
    );
  }

  /// Cách tính `spent` giữ đúng `BudgetRepository.getBudgetsWithSpent`
  /// (chi, không transfer/savings; KHÔNG cộng phí chuyển khoản).
  static BudgetAnalysis _buildBudgets(
    List<BudgetModel> budgets,
    List<TransactionModel> inRange,
    DateTime start,
    DateTime end,
    String currency,
  ) {
    final sameMonth = start.year == end.year && start.month == end.month;
    if (!sameMonth) return BudgetAnalysis.empty;
    final expenses = FinancialCalculationService.operationalOnly(
      inRange,
    ).where((t) => !t.isIncome).toList();

    final items = <BudgetAnalysisItem>[];
    for (final b in budgets) {
      if (b.isDeleted || b.month != start.month || b.year != start.year) {
        continue;
      }
      final isAll = b.category == allBudgetCategory || b.category.isEmpty;
      final key = b.category.toLowerCase().trim();
      final spent = expenses
          .where((t) => isAll || t.category.toLowerCase().trim() == key)
          .fold<double>(
            0.0,
            (s, t) => FinancePrecision.add(s, t.amount, currency: currency),
          );
      final limit = b.limitAmount;
      final over = spent > limit;
      final near = !over && limit > 0 && spent >= limit * 0.8;
      items.add(
        BudgetAnalysisItem(
          category: b.category,
          limit: limit,
          spent: spent,
          remaining: FinancePrecision.subtract(
            limit,
            spent,
            currency: currency,
          ),
          usagePct: limit > 0 ? spent / limit * 100 : 0.0,
          status: over ? 'over' : (near ? 'near' : 'ok'),
        ),
      );
    }
    return BudgetAnalysis(
      items: List.unmodifiable(items),
      overBudgetCount: items.where((i) => i.status == 'over').length,
      nearLimitCount: items.where((i) => i.status == 'near').length,
    );
  }

  static GoalAnalysis _buildGoals(
    List<GoalModel> goals,
    List<TransactionModel> inRange,
    DateTime now,
    String currency,
  ) {
    final today = DateTime(now.year, now.month, now.day);
    final items = <GoalAnalysisItem>[];
    double totalNet = 0.0;
    for (final g in goals.where((g) => !g.isDeleted)) {
      // Nạp = expense có goalId, rút = income có goalId.
      double net = 0.0;
      for (final t in inRange) {
        if (t.goalId != g.id) continue;
        net = t.isIncome
            ? FinancePrecision.subtract(net, t.amount, currency: currency)
            : FinancePrecision.add(net, t.amount, currency: currency);
      }
      totalNet = FinancePrecision.add(totalNet, net, currency: currency);

      final days = DateTime(g.deadline.year, g.deadline.month, g.deadline.day)
          .difference(today)
          .inDays;
      final remaining = g.targetAmount > g.currentAmount
          ? g.targetAmount - g.currentAmount
          : 0.0;
      final completed = g.currentAmount >= g.targetAmount;
      double requiredMonthly = 0.0;
      if (!completed && days > 0) {
        final months = days / 30.0;
        requiredMonthly = months <= 1 ? remaining : remaining / months;
      }
      final status = completed
          ? 'completed'
          : (days <= 0
                ? 'overdue'
                : (net >= requiredMonthly ? 'on_track' : 'behind'));
      items.add(
        GoalAnalysisItem(
          title: g.title,
          target: g.targetAmount,
          current: g.currentAmount,
          progressPct: g.targetAmount > 0
              ? (g.currentAmount / g.targetAmount * 100).clamp(0.0, 100.0)
              : 0.0,
          deadline: g.deadline,
          daysRemaining: days,
          netContributionInPeriod: net,
          requiredMonthly: requiredMonthly,
          status: status,
        ),
      );
    }
    return GoalAnalysis(
      items: List.unmodifiable(items),
      totalNetContribution: totalNet,
    );
  }
}
