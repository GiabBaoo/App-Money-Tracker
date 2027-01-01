import '../models/transaction_model.dart';
import '../models/wallet_model.dart';
import '../models/goal_model.dart';
import '../utils/finance_precision.dart';

/// Dữ liệu tổng hợp các chỉ số tài chính chuẩn mực
class FinancialPeriodMetrics {
  final double totalIncome; // Thu nhập hoạt động (Operating Income)
  final double totalExpense; // Chi tiêu hoạt động (Operating Expense, bao gồm phí chuyển tiền)
  final double netCashFlow; // Dòng tiền thuần: totalIncome - totalExpense
  final double transferFeeTotal; // Tổng phí chuyển tiền phát sinh
  final double savingsRate; // Tỷ lệ tiết kiệm (%)
  final int transactionCount; // Số lượng giao dịch hoạt động thực tế

  const FinancialPeriodMetrics({
    required this.totalIncome,
    required this.totalExpense,
    required this.netCashFlow,
    required this.transferFeeTotal,
    required this.savingsRate,
    required this.transactionCount,
  });

  static const empty = FinancialPeriodMetrics(
    totalIncome: 0.0,
    totalExpense: 0.0,
    netCashFlow: 0.0,
    transferFeeTotal: 0.0,
    savingsRate: 0.0,
    transactionCount: 0,
  );
}

/// Tổng theo danh mục (giao dịch hoạt động).
class CategoryTotal {
  final String category;
  final double total;
  final int count;
  final double max;
  final double sharePct;
  const CategoryTotal({
    required this.category,
    required this.total,
    required this.count,
    required this.max,
    this.sharePct = 0.0,
  });
}

/// Thu/chi hoạt động của một ngày.
class DailyTotal {
  final DateTime date;
  final double income;
  final double expense;
  const DailyTotal({
    required this.date,
    required this.income,
    required this.expense,
  });

  static String _formatDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
    'date': _formatDate(date),
    'income': income.roundToDouble(),
    'expense': expense.roundToDouble(),
  };

  factory DailyTotal.fromJson(Map<String, dynamic> json) {
    final raw = json['date']?.toString() ?? '';
    final parsed = DateTime.tryParse(raw) ?? DateTime(1970, 1, 1);
    return DailyTotal(
      date: DateTime(parsed.year, parsed.month, parsed.day),
      income: (json['income'] as num?)?.toDouble() ?? 0.0,
      expense: (json['expense'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

/// Các chỉ số hành vi chi tiêu theo kỳ (dùng chung cho FinancialReport).
class SpendingBehaviorMetrics {
  final int elapsedDays;
  final double dailyAverageExpense;
  final DateTime? peakExpenseDay;
  final double peakExpenseAmount;
  final int noSpendDays;
  final double averageExpenseTransaction;
  final Map<int, double> expenseByWeekday;
  final double weekendExpenseSharePct;
  final Map<String, double> expenseByTimeOfDay;
  final List<DailyTotal> dailyTotals;

  const SpendingBehaviorMetrics({
    required this.elapsedDays,
    required this.dailyAverageExpense,
    required this.peakExpenseDay,
    required this.peakExpenseAmount,
    required this.noSpendDays,
    required this.averageExpenseTransaction,
    required this.expenseByWeekday,
    required this.weekendExpenseSharePct,
    required this.expenseByTimeOfDay,
    required this.dailyTotals,
  });
}

/// Dữ liệu phân loại tài sản ròng (Net Worth Breakdown)
class NetWorthMetrics {
  final double netWorth; // Tổng tài sản ròng
  final double liquidAssets; // Tài sản thanh khoản (Tiền mặt, Ngân hàng, Ví điện tử)
  final double savingsAssets; // Tài sản tích lũy (Sổ tiết kiệm, Heo đất, Mục tiêu)
  final double liabilities; // Nợ phải trả (Dư nợ thẻ tín dụng âm)

  const NetWorthMetrics({
    required this.netWorth,
    required this.liquidAssets,
    required this.savingsAssets,
    required this.liabilities,
  });

  static const empty = NetWorthMetrics(
    netWorth: 0.0,
    liquidAssets: 0.0,
    savingsAssets: 0.0,
    liabilities: 0.0,
  );
}

/// Service tính toán tài chính chuẩn mực (Financial Calculation Engine)
/// Tuân thủ nguyên tắc SSOT và triệt tiêu sai số làm tròn số học.
class FinancialCalculationService {
  const FinancialCalculationService._();

  /// Kiểm tra giao dịch có phải là tái phân bổ tài sản nội bộ (Chuyển tiền hoặc Nạp/Rút quỹ mục tiêu)
  static bool isAssetReallocation(TransactionModel tx) {
    return tx.isTransfer || tx.isSavingsGoal;
  }

  /// Tính toán các chỉ số Thu, Chi, Phí chuyển tiền, Dòng tiền và Tỷ lệ tiết kiệm trong một tập giao dịch.
  /// Tự động loại trừ chuyển tiền nội bộ và nạp/rút mục tiêu tiết kiệm để không bị tính trùng (Double-Counting).
  static FinancialPeriodMetrics calculatePeriodMetrics(
    List<TransactionModel> transactions, {
    String currency = 'VND',
    int? filterMonth,
    int? filterYear,
  }) {
    double incomeSum = 0.0;
    double expenseSum = 0.0;
    final transferExpenseById = <String, double>{};
    final transferIncomeById = <String, double>{};
    double unkeyedTransferExpenseSum = 0.0;
    double unkeyedTransferIncomeSum = 0.0;
    int count = 0;

    for (final tx in transactions) {
      if (tx.isDeleted) continue;

      if (filterMonth != null || filterYear != null) {
        final localDate = tx.date.toLocal();
        if (filterMonth != null && localDate.month != filterMonth) continue;
        if (filterYear != null && localDate.year != filterYear) continue;
      }

      // 1. Nếu là giao dịch chuyển tiền nội bộ
      if (tx.isTransfer) {
        final key = tx.transferId;
        if (key != null && key.isNotEmpty) {
          if (tx.isIncome) {
            transferIncomeById[key] = FinancePrecision.add(
              transferIncomeById[key] ?? 0.0,
              tx.amount,
              currency: currency,
            );
          } else {
            transferExpenseById[key] = FinancePrecision.add(
              transferExpenseById[key] ?? 0.0,
              tx.amount,
              currency: currency,
            );
          }
        } else {
          if (tx.isIncome) {
            unkeyedTransferIncomeSum = FinancePrecision.add(
              unkeyedTransferIncomeSum,
              tx.amount,
              currency: currency,
            );
          } else {
            unkeyedTransferExpenseSum = FinancePrecision.add(
              unkeyedTransferExpenseSum,
              tx.amount,
              currency: currency,
            );
          }
        }
        continue;
      }

      // 2. Nếu là giao dịch nạp/rút mục tiêu tiết kiệm (Asset Reallocation)
      if (tx.isSavingsGoal) {
        continue;
      }

      // 3. Giao dịch thu chi hoạt động thực tế
      count++;
      if (tx.isIncome) {
        incomeSum = FinancePrecision.add(
          incomeSum,
          tx.amount,
          currency: currency,
        );
      } else {
        expenseSum = FinancePrecision.add(
          expenseSum,
          tx.amount,
          currency: currency,
        );
      }
    }

    // Bóc tách phí chuyển tiền thực tế chỉ khi có đủ cả 2 vế (đi và đến)
    // để tránh tính nhầm tiền gốc thành phí khi xem đơn lẻ 1 ví hoặc vế chưa ghép cặp.
    double transferFeeTotal = 0.0;
    for (final entry in transferExpenseById.entries) {
      final matchingIncome = transferIncomeById[entry.key];
      if (matchingIncome != null) {
        final fee = FinancePrecision.subtract(
          entry.value,
          matchingIncome,
          currency: currency,
        );
        if (fee > 0) {
          transferFeeTotal = FinancePrecision.add(
            transferFeeTotal,
            fee,
            currency: currency,
          );
        }
      }
    }
    if (unkeyedTransferExpenseSum > 0 && unkeyedTransferIncomeSum > 0) {
      final unkeyedFee = FinancePrecision.subtract(
        unkeyedTransferExpenseSum,
        unkeyedTransferIncomeSum,
        currency: currency,
      );
      if (unkeyedFee > 0) {
        transferFeeTotal = FinancePrecision.add(
          transferFeeTotal,
          unkeyedFee,
          currency: currency,
        );
      }
    }

    // Chi tiêu hoạt động bao gồm cả phí chuyển khoản thực tế phát sinh
    final totalExpense = FinancePrecision.add(
      expenseSum,
      transferFeeTotal,
      currency: currency,
    );
    final totalIncome = incomeSum;
    final netCashFlow = FinancePrecision.subtract(
      totalIncome,
      totalExpense,
      currency: currency,
    );

    final savingsRate = totalIncome > 0
        ? ((totalIncome - totalExpense) / totalIncome * 100).clamp(-100.0, 100.0)
        : 0.0;

    return FinancialPeriodMetrics(
      totalIncome: totalIncome,
      totalExpense: totalExpense,
      netCashFlow: netCashFlow,
      transferFeeTotal: transferFeeTotal,
      savingsRate: savingsRate,
      transactionCount: count,
    );
  }

  /// Giao dịch chưa xóa, nằm trong [start, end] (bao gồm 2 đầu, cùng cách lọc của StatisticsScreen).
  static List<TransactionModel> filterByRange(
    Iterable<TransactionModel> transactions,
    DateTime start,
    DateTime end,
  ) {
    return transactions
        .where(
          (tx) =>
              !tx.isDeleted && !tx.date.isBefore(start) && !tx.date.isAfter(end),
        )
        .toList();
  }

  /// Loại chuyển tiền nội bộ, nạp/rút mục tiêu và giao dịch đã xóa.
  static List<TransactionModel> operationalOnly(
    Iterable<TransactionModel> transactions,
  ) {
    return transactions
        .where((tx) => !tx.isDeleted && !isAssetReallocation(tx))
        .toList();
  }

  /// Tổng theo danh mục của giao dịch hoạt động (thu hoặc chi). Giảm dần theo số tiền.
  /// Không gồm phí chuyển khoản.
  static List<CategoryTotal> calculateCategoryTotals(
    Iterable<TransactionModel> transactions, {
    required bool income,
    String currency = 'VND',
  }) {
    final totals = <String, double>{};
    final counts = <String, int>{};
    final maxes = <String, double>{};
    for (final tx in operationalOnly(transactions)) {
      if (tx.isIncome != income) continue;
      final c = tx.category;
      totals[c] = FinancePrecision.add(
        totals[c] ?? 0.0,
        tx.amount,
        currency: currency,
      );
      counts[c] = (counts[c] ?? 0) + 1;
      if (tx.amount > (maxes[c] ?? 0.0)) maxes[c] = tx.amount;
    }
    double grandTotal = 0.0;
    for (final v in totals.values) {
      grandTotal = FinancePrecision.add(grandTotal, v, currency: currency);
    }
    final list = totals.entries
        .map(
          (e) => CategoryTotal(
            category: e.key,
            total: e.value,
            count: counts[e.key]!,
            max: maxes[e.key] ?? 0.0,
            sharePct: grandTotal > 0 ? e.value / grandTotal * 100 : 0.0,
          ),
        )
        .toList()
      ..sort((a, b) {
        final c = b.total.compareTo(a.total);
        return c != 0 ? c : a.category.compareTo(b.category);
      });
    return list;
  }

  /// Thu/chi hoạt động theo từng ngày (chỉ ngày có phát sinh), tăng dần theo ngày.
  static List<DailyTotal> calculateDailyTotals(
    Iterable<TransactionModel> transactions, {
    String currency = 'VND',
  }) {
    final inc = <DateTime, double>{};
    final exp = <DateTime, double>{};
    for (final tx in operationalOnly(transactions)) {
      final localDate = tx.date.toLocal();
      final day = DateTime(localDate.year, localDate.month, localDate.day);
      final m = tx.isIncome ? inc : exp;
      m[day] = FinancePrecision.add(m[day] ?? 0.0, tx.amount, currency: currency);
    }
    final days = {...inc.keys, ...exp.keys}.toList()..sort();
    return days
        .map(
          (d) => DailyTotal(date: d, income: inc[d] ?? 0.0, expense: exp[d] ?? 0.0),
        )
        .toList();
  }

  /// Chỉ số hành vi chi tiêu trong kỳ [start, end].
  /// Giữ nguyên định nghĩa [dailyAverageExpense] = tổng chi hoạt động / số ngày lịch [elapsedDays].
  static SpendingBehaviorMetrics calculateSpendingBehavior(
    Iterable<TransactionModel> transactions, {
    required DateTime start,
    required DateTime end,
    DateTime? now,
    String currency = 'VND',
  }) {
    final current = (now ?? DateTime.now()).toLocal();
    final localStart = start.toLocal();
    final localEnd = end.toLocal();
    final operating = operationalOnly(transactions);
    final expenses = operating.where((t) => !t.isIncome).toList();

    final startDay = DateTime(localStart.year, localStart.month, localStart.day);
    final endDay = DateTime(localEnd.year, localEnd.month, localEnd.day);
    final totalDays = endDay.difference(startDay).inDays + 1;
    int elapsed = totalDays < 0 ? 0 : totalDays;
    if (!current.isBefore(localStart) && !current.isAfter(localEnd)) {
      final currentDay = DateTime(current.year, current.month, current.day);
      elapsed = currentDay.difference(startDay).inDays + 1;
    } else if (current.isBefore(localStart)) {
      elapsed = 0;
    }

    final daily = calculateDailyTotals(operating, currency: currency);
    final expenseDays = daily.where((d) => d.expense > 0).toList();
    DailyTotal? peak;
    for (final d in expenseDays) {
      if (peak == null || d.expense > peak.expense) peak = d;
    }

    final sum = expenses.fold<double>(
      0.0,
      (s, t) => FinancePrecision.add(s, t.amount, currency: currency),
    );

    final byWeekday = <int, double>{for (var i = 1; i <= 7; i++) i: 0.0};
    final byTod = <String, double>{
      'morning': 0.0,
      'afternoon': 0.0,
      'evening': 0.0,
      'night': 0.0,
      'unknown': 0.0,
    };
    for (final t in expenses) {
      final wd = t.date.toLocal().weekday;
      byWeekday[wd] = FinancePrecision.add(
        byWeekday[wd]!,
        t.amount,
        currency: currency,
      );
      final k = _timeOfDayBucket(t.time);
      byTod[k] = FinancePrecision.add(byTod[k]!, t.amount, currency: currency);
    }
    final weekend = FinancePrecision.add(
      byWeekday[6] ?? 0.0,
      byWeekday[7] ?? 0.0,
      currency: currency,
    );

    return SpendingBehaviorMetrics(
      elapsedDays: elapsed,
      dailyAverageExpense: elapsed > 0 ? sum / elapsed : 0.0,
      peakExpenseDay: peak?.date,
      peakExpenseAmount: peak?.expense ?? 0.0,
      noSpendDays: elapsed > expenseDays.length
          ? elapsed - expenseDays.length
          : 0,
      averageExpenseTransaction: expenses.isEmpty ? 0.0 : sum / expenses.length,
      expenseByWeekday: Map.unmodifiable(byWeekday),
      weekendExpenseSharePct: sum > 0 ? weekend / sum * 100 : 0.0,
      expenseByTimeOfDay: Map.unmodifiable(byTod),
      dailyTotals: List.unmodifiable(daily),
    );
  }

  static String _timeOfDayBucket(String time) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(time.trim());
    if (m == null) return 'unknown';
    final h = int.parse(m.group(1)!);
    if (h < 0 || h > 23) return 'unknown';
    if (h >= 5 && h < 11) return 'morning';
    if (h >= 11 && h < 17) return 'afternoon';
    if (h >= 17 && h < 22) return 'evening';
    return 'night';
  }

  /// Tính toán Tổng tài sản ròng (Net Worth) và phân loại cơ cấu tài sản
  static NetWorthMetrics calculateNetWorth({
    required List<WalletModel> wallets,
    List<GoalModel> goals = const [],
    String currency = 'VND',
  }) {
    double liquid = 0.0;
    double savings = 0.0;
    double liabilities = 0.0;

    for (final w in wallets) {
      if (w.isDeleted) continue;

      if (w.type == WalletType.credit && w.balance < 0) {
        liabilities = FinancePrecision.add(
          liabilities,
          w.balance.abs(),
          currency: currency,
        );
      } else if (w.type == WalletType.savings) {
        savings = FinancePrecision.add(
          savings,
          w.balance,
          currency: currency,
        );
      } else {
        liquid = FinancePrecision.add(
          liquid,
          w.balance,
          currency: currency,
        );
      }
    }

    for (final g in goals) {
      if (g.isDeleted) continue;
      savings = FinancePrecision.add(
        savings,
        g.currentAmount,
        currency: currency,
      );
    }

    // Net Worth = (Liquid + Savings) - Liabilities
    final totalAssets = FinancePrecision.add(
      liquid,
      savings,
      currency: currency,
    );
    final netWorth = FinancePrecision.subtract(
      totalAssets,
      liabilities,
      currency: currency,
    );

    return NetWorthMetrics(
      netWorth: netWorth,
      liquidAssets: liquid,
      savingsAssets: savings,
      liabilities: liabilities,
    );
  }

  /// Tính toán số dư chuẩn mực của ví từ Sổ nhật ký giao dịch (Ledger Re-calculation)
  static double calculateWalletTrueBalance({
    required double initialBalance,
    required List<TransactionModel> walletTransactions,
    String currency = 'VND',
  }) {
    double balance = initialBalance;
    for (final tx in walletTransactions) {
      if (tx.isDeleted) continue;
      if (tx.isIncome) {
        balance = FinancePrecision.add(balance, tx.amount, currency: currency);
      } else {
        balance = FinancePrecision.subtract(balance, tx.amount, currency: currency);
      }
    }
    return balance;
  }
}
