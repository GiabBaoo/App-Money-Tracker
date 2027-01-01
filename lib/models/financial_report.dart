import '../services/financial_calculation_service.dart'
    show CategoryTotal, DailyTotal;

/// Phiên bản schema của [FinancialReport] (tăng khi đổi cấu trúc JSON).
const int kFinancialReportSchemaVersion = 1;

double _r(double v) => v.roundToDouble();
double _pct(double v) => (v * 100).roundToDouble() / 100;
String _d(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

Map<String, dynamic> _asMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : const <String, dynamic>{};

List<dynamic> _asList(dynamic v) => v is List ? v : const <dynamic>[];

int _asInt(dynamic v, {int fallback = 0}) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

double _asDouble(dynamic v, {double fallback = 0.0}) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v) ?? fallback;
  return fallback;
}

double? _asNullableDouble(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

String _asString(dynamic v, {String fallback = ''}) =>
    v == null ? fallback : v.toString();

DateTime _parseDateOnly(dynamic v, {DateTime? fallback}) {
  final parsed = DateTime.tryParse(_asString(v));
  if (parsed != null) return DateTime(parsed.year, parsed.month, parsed.day);
  return fallback ?? DateTime(1970, 1, 1);
}

DateTime? _parseNullableDateOnly(dynamic v) {
  if (v == null) return null;
  final parsed = DateTime.tryParse(v.toString());
  if (parsed == null) return null;
  return DateTime(parsed.year, parsed.month, parsed.day);
}

DateTime _parseDateTime(dynamic v, {DateTime? fallback}) =>
    DateTime.tryParse(_asString(v)) ?? fallback ?? DateTime(1970, 1, 1);

/// Siêu dữ liệu báo cáo.
class ReportMetadata {
  final int schemaVersion;
  final DateTime generatedAt;
  final DateTime periodStart;
  final DateTime periodEnd;
  final String currency;

  /// Hash SHA-1 của nội dung số liệu (không gồm [generatedAt]) — dùng làm khóa cache AI.
  final String dataVersion;
  final int totalTransactionsInPeriod;
  final int excludedTransfers;
  final int excludedSavingsGoal;
  final int excludedDeleted;

  const ReportMetadata({
    required this.schemaVersion,
    required this.generatedAt,
    required this.periodStart,
    required this.periodEnd,
    required this.currency,
    required this.dataVersion,
    required this.totalTransactionsInPeriod,
    required this.excludedTransfers,
    required this.excludedSavingsGoal,
    required this.excludedDeleted,
  });

  ReportMetadata copyWith({String? dataVersion}) => ReportMetadata(
    schemaVersion: schemaVersion,
    generatedAt: generatedAt,
    periodStart: periodStart,
    periodEnd: periodEnd,
    currency: currency,
    dataVersion: dataVersion ?? this.dataVersion,
    totalTransactionsInPeriod: totalTransactionsInPeriod,
    excludedTransfers: excludedTransfers,
    excludedSavingsGoal: excludedSavingsGoal,
    excludedDeleted: excludedDeleted,
  );

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'generatedAt': generatedAt.toIso8601String(),
    'periodStart': _d(periodStart),
    'periodEnd': _d(periodEnd),
    'currency': currency,
    'dataVersion': dataVersion,
    'totalTransactionsInPeriod': totalTransactionsInPeriod,
    'excludedTransfers': excludedTransfers,
    'excludedSavingsGoal': excludedSavingsGoal,
    'excludedDeleted': excludedDeleted,
  };

  factory ReportMetadata.fromJson(Map<String, dynamic> json) {
    final start = _parseDateOnly(json['periodStart']);
    final end = _parseDateOnly(json['periodEnd'], fallback: start);
    return ReportMetadata(
      schemaVersion: _asInt(
        json['schemaVersion'],
        fallback: kFinancialReportSchemaVersion,
      ),
      generatedAt: _parseDateTime(json['generatedAt']),
      periodStart: start,
      periodEnd: DateTime(end.year, end.month, end.day, 23, 59, 59, 999),
      currency: _asString(json['currency'], fallback: 'VND').toUpperCase(),
      dataVersion: _asString(json['dataVersion']),
      totalTransactionsInPeriod: _asInt(json['totalTransactionsInPeriod']),
      excludedTransfers: _asInt(json['excludedTransfers']),
      excludedSavingsGoal: _asInt(json['excludedSavingsGoal']),
      excludedDeleted: _asInt(json['excludedDeleted']),
    );
  }
}

/// Tổng quan thu/chi — lấy trực tiếp từ `FinancialCalculationService.calculatePeriodMetrics`
/// nên khớp `StatisticsScreen`.
class FinancialSummary {
  final double totalIncome;

  /// Đã gồm phí chuyển khoản ([transferFeeTotal]).
  final double totalExpense;
  final double netCashFlow;
  final double transferFeeTotal;

  /// Tỷ lệ tiết kiệm (%); `null` khi không có thu nhập (không xác định).
  final double? savingsRate;
  final int operatingTransactionCount;
  final int incomeCount;
  final int expenseCount;

  /// % thay đổi so với kỳ trước; `null` nếu không có dữ liệu kỳ trước.
  final double? expenseChangePct;
  final double? incomeChangePct;

  const FinancialSummary({
    required this.totalIncome,
    required this.totalExpense,
    required this.netCashFlow,
    required this.transferFeeTotal,
    required this.savingsRate,
    required this.operatingTransactionCount,
    required this.incomeCount,
    required this.expenseCount,
    this.expenseChangePct,
    this.incomeChangePct,
  });

  Map<String, dynamic> toJson() => {
    'totalIncome': _r(totalIncome),
    'totalExpense': _r(totalExpense),
    'netCashFlow': _r(netCashFlow),
    'transferFeeTotal': _r(transferFeeTotal),
    'savingsRate': savingsRate == null ? null : _pct(savingsRate!),
    'operatingTransactionCount': operatingTransactionCount,
    'incomeCount': incomeCount,
    'expenseCount': expenseCount,
    'expenseChangePct': expenseChangePct == null ? null : _pct(expenseChangePct!),
    'incomeChangePct': incomeChangePct == null ? null : _pct(incomeChangePct!),
  };

  factory FinancialSummary.fromJson(Map<String, dynamic> json) =>
      FinancialSummary(
        totalIncome: _asDouble(json['totalIncome']),
        totalExpense: _asDouble(json['totalExpense']),
        netCashFlow: _asDouble(json['netCashFlow']),
        transferFeeTotal: _asDouble(json['transferFeeTotal']),
        savingsRate: _asNullableDouble(json['savingsRate']),
        operatingTransactionCount: _asInt(json['operatingTransactionCount']),
        incomeCount: _asInt(json['incomeCount']),
        expenseCount: _asInt(json['expenseCount']),
        expenseChangePct: _asNullableDouble(json['expenseChangePct']),
        incomeChangePct: _asNullableDouble(json['incomeChangePct']),
      );
}

class CategoryBreakdownItem {
  final String category;
  final double amount;

  /// % trên tổng chi/thu theo danh mục ([CategoryAnalysis.expenseCategorizedTotal]).
  final double sharePct;
  final int count;
  final double averageAmount;
  final double maxAmount;

  const CategoryBreakdownItem({
    required this.category,
    required this.amount,
    required this.sharePct,
    required this.count,
    required this.averageAmount,
    required this.maxAmount,
  });

  factory CategoryBreakdownItem.from(CategoryTotal t, double grandTotal) =>
      CategoryBreakdownItem(
        category: t.category,
        amount: t.total,
        sharePct: t.sharePct > 0
            ? t.sharePct
            : (grandTotal > 0 ? t.total / grandTotal * 100 : 0.0),
        count: t.count,
        averageAmount: t.count > 0 ? t.total / t.count : 0.0,
        maxAmount: t.max,
      );

  Map<String, dynamic> toJson() => {
    'category': category,
    'amount': _r(amount),
    'sharePct': _pct(sharePct),
    'count': count,
    'averageAmount': _r(averageAmount),
    'maxAmount': _r(maxAmount),
  };

  factory CategoryBreakdownItem.fromJson(Map<String, dynamic> json) =>
      CategoryBreakdownItem(
        category: _asString(json['category']),
        amount: _asDouble(json['amount']),
        sharePct: _asDouble(json['sharePct']),
        count: _asInt(json['count']),
        averageAmount: _asDouble(json['averageAmount']),
        maxAmount: _asDouble(json['maxAmount']),
      );
}

class CategoryAnalysis {
  /// Giảm dần theo số tiền.
  final List<CategoryBreakdownItem> expenseCategories;
  final List<CategoryBreakdownItem> incomeCategories;

  /// Tổng chi theo danh mục (chưa gồm phí chuyển khoản).
  /// `expenseCategorizedTotal + transferFeeTotal == FinancialSummary.totalExpense`.
  final double expenseCategorizedTotal;

  const CategoryAnalysis({
    required this.expenseCategories,
    required this.incomeCategories,
    required this.expenseCategorizedTotal,
  });

  Map<String, dynamic> toJson() => {
    'expenseCategorizedTotal': _r(expenseCategorizedTotal),
    'expenseCategories': expenseCategories.map((e) => e.toJson()).toList(),
    'incomeCategories': incomeCategories.map((e) => e.toJson()).toList(),
  };

  factory CategoryAnalysis.fromJson(Map<String, dynamic> json) =>
      CategoryAnalysis(
        expenseCategorizedTotal: _asDouble(json['expenseCategorizedTotal']),
        expenseCategories: List.unmodifiable(
          _asList(
            json['expenseCategories'],
          ).map((e) => CategoryBreakdownItem.fromJson(_asMap(e))),
        ),
        incomeCategories: List.unmodifiable(
          _asList(
            json['incomeCategories'],
          ).map((e) => CategoryBreakdownItem.fromJson(_asMap(e))),
        ),
      );
}

class SpendingBehavior {
  /// Số ngày dùng làm mẫu số trung bình (tới hôm nay nếu kỳ chưa kết thúc).
  final int elapsedDays;
  final double dailyAverageExpense;
  final DateTime? peakExpenseDay;
  final double peakExpenseAmount;
  final int noSpendDays;
  final double averageExpenseTransaction;

  /// 1 = Thứ Hai … 7 = Chủ Nhật.
  final Map<int, double> expenseByWeekday;
  final double weekendExpenseSharePct;

  /// morning(05-11) / afternoon(11-17) / evening(17-22) / night / unknown.
  final Map<String, double> expenseByTimeOfDay;
  final List<TransactionReportItem> largestExpenses;
  final List<DailyTotal> dailyTotals;

  const SpendingBehavior({
    required this.elapsedDays,
    required this.dailyAverageExpense,
    required this.peakExpenseDay,
    required this.peakExpenseAmount,
    required this.noSpendDays,
    required this.averageExpenseTransaction,
    required this.expenseByWeekday,
    required this.weekendExpenseSharePct,
    required this.expenseByTimeOfDay,
    required this.largestExpenses,
    required this.dailyTotals,
  });

  Map<String, dynamic> toJson() => {
    'elapsedDays': elapsedDays,
    'dailyAverageExpense': _r(dailyAverageExpense),
    'peakExpenseDay': peakExpenseDay == null ? null : _d(peakExpenseDay!),
    'peakExpenseAmount': _r(peakExpenseAmount),
    'noSpendDays': noSpendDays,
    'averageExpenseTransaction': _r(averageExpenseTransaction),
    'expenseByWeekday': {
      for (final e in expenseByWeekday.entries) '${e.key}': _r(e.value),
    },
    'weekendExpenseSharePct': _pct(weekendExpenseSharePct),
    'expenseByTimeOfDay': {
      for (final e in expenseByTimeOfDay.entries) e.key: _r(e.value),
    },
    'largestExpenses': largestExpenses.map((e) => e.toJson()).toList(),
    'dailyTotals': dailyTotals.map((e) => e.toJson()).toList(),
  };

  factory SpendingBehavior.fromJson(Map<String, dynamic> json) {
    final weekdayRaw = _asMap(json['expenseByWeekday']);
    final weekday = <int, double>{for (var i = 1; i <= 7; i++) i: 0.0};
    for (final e in weekdayRaw.entries) {
      final key = int.tryParse(e.key);
      if (key != null && key >= 1 && key <= 7) {
        weekday[key] = _asDouble(e.value);
      }
    }

    final todRaw = _asMap(json['expenseByTimeOfDay']);
    final tod = <String, double>{
      'morning': 0.0,
      'afternoon': 0.0,
      'evening': 0.0,
      'night': 0.0,
      'unknown': 0.0,
    };
    for (final e in todRaw.entries) {
      tod[e.key] = _asDouble(e.value);
    }

    return SpendingBehavior(
      elapsedDays: _asInt(json['elapsedDays']),
      dailyAverageExpense: _asDouble(json['dailyAverageExpense']),
      peakExpenseDay: _parseNullableDateOnly(json['peakExpenseDay']),
      peakExpenseAmount: _asDouble(json['peakExpenseAmount']),
      noSpendDays: _asInt(json['noSpendDays']),
      averageExpenseTransaction: _asDouble(json['averageExpenseTransaction']),
      expenseByWeekday: Map.unmodifiable(weekday),
      weekendExpenseSharePct: _asDouble(json['weekendExpenseSharePct']),
      expenseByTimeOfDay: Map.unmodifiable(tod),
      largestExpenses: List.unmodifiable(
        _asList(
          json['largestExpenses'],
        ).map((e) => TransactionReportItem.fromJson(_asMap(e))),
      ),
      dailyTotals: List.unmodifiable(
        _asList(
          json['dailyTotals'],
        ).map((e) => DailyTotal.fromJson(_asMap(e))),
      ),
    );
  }
}

class BudgetAnalysisItem {
  final String category; // 'Tất cả' = ngân sách tổng
  final double limit;
  final double spent;
  final double remaining;
  final double usagePct;

  /// 'ok' | 'near' (>=80%) | 'over' (>100%) — cùng ngưỡng `BudgetModel`.
  final String status;

  const BudgetAnalysisItem({
    required this.category,
    required this.limit,
    required this.spent,
    required this.remaining,
    required this.usagePct,
    required this.status,
  });

  Map<String, dynamic> toJson() => {
    'category': category,
    'limit': _r(limit),
    'spent': _r(spent),
    'remaining': _r(remaining),
    'usagePct': _pct(usagePct),
    'status': status,
  };

  factory BudgetAnalysisItem.fromJson(Map<String, dynamic> json) =>
      BudgetAnalysisItem(
        category: _asString(json['category']),
        limit: _asDouble(json['limit']),
        spent: _asDouble(json['spent']),
        remaining: _asDouble(json['remaining']),
        usagePct: _asDouble(json['usagePct']),
        status: _asString(json['status'], fallback: 'ok'),
      );
}

class BudgetAnalysis {
  final List<BudgetAnalysisItem> items;
  final int overBudgetCount;
  final int nearLimitCount;

  const BudgetAnalysis({
    required this.items,
    required this.overBudgetCount,
    required this.nearLimitCount,
  });

  static const empty = BudgetAnalysis(
    items: [],
    overBudgetCount: 0,
    nearLimitCount: 0,
  );

  Map<String, dynamic> toJson() => {
    'overBudgetCount': overBudgetCount,
    'nearLimitCount': nearLimitCount,
    'items': items.map((e) => e.toJson()).toList(),
  };

  factory BudgetAnalysis.fromJson(Map<String, dynamic> json) => BudgetAnalysis(
    items: List.unmodifiable(
      _asList(
        json['items'],
      ).map((e) => BudgetAnalysisItem.fromJson(_asMap(e))),
    ),
    overBudgetCount: _asInt(json['overBudgetCount']),
    nearLimitCount: _asInt(json['nearLimitCount']),
  );
}

class GoalAnalysisItem {
  final String title;
  final double target;
  final double current;
  final double progressPct;
  final DateTime deadline;
  final int daysRemaining;

  /// Nạp ròng vào mục tiêu trong kỳ (nạp − rút).
  final double netContributionInPeriod;
  final double requiredMonthly;

  /// 'completed' | 'overdue' | 'on_track' | 'behind'
  final String status;

  const GoalAnalysisItem({
    required this.title,
    required this.target,
    required this.current,
    required this.progressPct,
    required this.deadline,
    required this.daysRemaining,
    required this.netContributionInPeriod,
    required this.requiredMonthly,
    required this.status,
  });

  Map<String, dynamic> toJson() => {
    'title': title,
    'target': _r(target),
    'current': _r(current),
    'progressPct': _pct(progressPct),
    'deadline': _d(deadline),
    'daysRemaining': daysRemaining,
    'netContributionInPeriod': _r(netContributionInPeriod),
    'requiredMonthly': _r(requiredMonthly),
    'status': status,
  };

  factory GoalAnalysisItem.fromJson(Map<String, dynamic> json) =>
      GoalAnalysisItem(
        title: _asString(json['title']),
        target: _asDouble(json['target']),
        current: _asDouble(json['current']),
        progressPct: _asDouble(json['progressPct']),
        deadline: _parseDateOnly(json['deadline']),
        daysRemaining: _asInt(json['daysRemaining']),
        netContributionInPeriod: _asDouble(json['netContributionInPeriod']),
        requiredMonthly: _asDouble(json['requiredMonthly']),
        status: _asString(json['status'], fallback: 'behind'),
      );
}

class GoalAnalysis {
  final List<GoalAnalysisItem> items;

  /// Tổng nạp ròng mọi mục tiêu trong kỳ (không tính vào chi tiêu).
  final double totalNetContribution;

  const GoalAnalysis({required this.items, required this.totalNetContribution});

  static const empty = GoalAnalysis(items: [], totalNetContribution: 0);

  Map<String, dynamic> toJson() => {
    'totalNetContribution': _r(totalNetContribution),
    'items': items.map((e) => e.toJson()).toList(),
  };

  factory GoalAnalysis.fromJson(Map<String, dynamic> json) => GoalAnalysis(
    items: List.unmodifiable(
      _asList(json['items']).map((e) => GoalAnalysisItem.fromJson(_asMap(e))),
    ),
    totalNetContribution: _asDouble(json['totalNetContribution']),
  );
}

class TransactionReportItem {
  final String id;
  final DateTime date;
  final String time;

  /// 'income' | 'expense'
  final String type;

  /// 'operating' | 'transfer' | 'savings_goal'
  final String kind;
  final String category;
  final double amount;
  final String description;
  final String walletId;

  const TransactionReportItem({
    required this.id,
    required this.date,
    required this.time,
    required this.type,
    required this.kind,
    required this.category,
    required this.amount,
    required this.description,
    required this.walletId,
  });

  /// Có được tính vào thu/chi hoạt động hay không.
  bool get isOperating => kind == 'operating';

  Map<String, dynamic> toJson() => {
    'id': id,
    'date': _d(date),
    'time': time,
    'type': type,
    'kind': kind,
    'category': category,
    'amount': _r(amount),
    'description': description,
    'walletId': walletId,
  };

  factory TransactionReportItem.fromJson(Map<String, dynamic> json) =>
      TransactionReportItem(
        id: _asString(json['id']),
        date: _parseDateOnly(json['date']),
        time: _asString(json['time']),
        type: _asString(json['type'], fallback: 'expense'),
        kind: _asString(json['kind'], fallback: 'operating'),
        category: _asString(json['category']),
        amount: _asDouble(json['amount']),
        description: _asString(json['description']),
        walletId: _asString(json['walletId']),
      );
}

/// Mô hình dữ liệu chuẩn (canonical) cho mọi định dạng xuất và AI.
class FinancialReport {
  final ReportMetadata metadata;
  final FinancialSummary summary;
  final CategoryAnalysis categories;
  final SpendingBehavior behavior;
  final BudgetAnalysis budgets;
  final GoalAnalysis goals;

  /// Mọi giao dịch chưa xóa trong kỳ (gồm transfer/savings_goal, gắn `kind`).
  final List<TransactionReportItem> transactions;

  const FinancialReport({
    required this.metadata,
    required this.summary,
    required this.categories,
    required this.behavior,
    required this.budgets,
    required this.goals,
    required this.transactions,
  });

  /// Phần số liệu (không gồm metadata) — đầu vào tính [ReportMetadata.dataVersion].
  Map<String, dynamic> bodyJson() => {
    'summary': summary.toJson(),
    'categories': categories.toJson(),
    'behavior': behavior.toJson(),
    'budgets': budgets.toJson(),
    'goals': goals.toJson(),
    'transactions': transactions.map((e) => e.toJson()).toList(),
  };

  Map<String, dynamic> toJson() => {
    'metadata': metadata.toJson(),
    ...bodyJson(),
  };

  factory FinancialReport.fromJson(Map<String, dynamic> json) =>
      FinancialReport(
        metadata: ReportMetadata.fromJson(_asMap(json['metadata'])),
        summary: FinancialSummary.fromJson(_asMap(json['summary'])),
        categories: CategoryAnalysis.fromJson(_asMap(json['categories'])),
        behavior: SpendingBehavior.fromJson(_asMap(json['behavior'])),
        budgets: BudgetAnalysis.fromJson(_asMap(json['budgets'])),
        goals: GoalAnalysis.fromJson(_asMap(json['goals'])),
        transactions: List.unmodifiable(
          _asList(
            json['transactions'],
          ).map((e) => TransactionReportItem.fromJson(_asMap(e))),
        ),
      );
}
