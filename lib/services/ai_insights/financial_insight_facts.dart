import '../../utils/currency_format_utils.dart';
import 'financial_insight_context.dart';
import 'financial_insight_models.dart';

/// Danh mục facts allowlist trích xuất trực tiếp từ [FinancialInsightContext].
///
/// Mọi placeholder `{{factRef}}` và `factRefs` đều phải nằm trong danh mục này.
/// Số liệu hiển thị luôn được định dạng cục bộ từ [FinancialInsightContext],
/// không bao giờ lấy số do model AI trả về.
class FinancialInsightFactCatalog {
  final FinancialInsightContext context;
  final String locale;
  final Map<String, InsightFactValue> _facts;

  FinancialInsightFactCatalog._({
    required this.context,
    required this.locale,
    required Map<String, InsightFactValue> facts,
  }) : _facts = Map<String, InsightFactValue>.unmodifiable(facts);

  factory FinancialInsightFactCatalog.fromContext(
    FinancialInsightContext context, {
    required String locale,
  }) {
    final normalizedLocale = locale.trim().toLowerCase().startsWith('en')
        ? 'en'
        : 'vi';
    final facts = <String, InsightFactValue>{};

    void addCurrency(String ref, double value) {
      facts[ref] = InsightFactValue(
        ref: ref,
        type: InsightFactType.currencyVnd,
        rawValue: value,
        formattedValue: formatVnd(value, locale: normalizedLocale),
      );
    }

    void addPercent(String ref, double value) {
      facts[ref] = InsightFactValue(
        ref: ref,
        type: InsightFactType.percentage,
        rawValue: value,
        formattedValue: formatPercent(value),
      );
    }

    void addInt(String ref, int value) {
      facts[ref] = InsightFactValue(
        ref: ref,
        type: InsightFactType.integer,
        rawValue: value,
        formattedValue: '$value',
      );
    }

    void addDate(String ref, DateTime value) {
      facts[ref] = InsightFactValue(
        ref: ref,
        type: InsightFactType.date,
        rawValue: value,
        formattedValue: formatDate(value, locale: normalizedLocale),
      );
    }

    void addLabel(String ref, String value) {
      facts[ref] = InsightFactValue(
        ref: ref,
        type: InsightFactType.label,
        rawValue: value,
        formattedValue: value,
      );
    }

    void addStatus(String ref, String value) {
      facts[ref] = InsightFactValue(
        ref: ref,
        type: InsightFactType.status,
        rawValue: value,
        formattedValue: formatStatus(value, locale: normalizedLocale),
      );
    }

    // Period
    addDate('period.start', context.period.start);
    addDate('period.end', context.period.end);
    addInt('period.elapsedDays', context.period.elapsedDays);

    // Summary
    addCurrency('summary.totalIncome', context.summary.totalIncome);
    addCurrency('summary.totalExpense', context.summary.totalExpense);
    addCurrency('summary.netCashFlow', context.summary.netCashFlow);
    addCurrency('summary.transferFeeTotal', context.summary.transferFeeTotal);
    if (context.summary.savingsRate != null) {
      addPercent('summary.savingsRate', context.summary.savingsRate!);
    }
    addInt(
      'summary.operatingTransactionCount',
      context.summary.operatingTransactionCount,
    );
    addInt('summary.incomeCount', context.summary.incomeCount);
    addInt('summary.expenseCount', context.summary.expenseCount);
    if (context.summary.expenseChangePct != null) {
      addPercent('summary.expenseChangePct', context.summary.expenseChangePct!);
    }
    if (context.summary.incomeChangePct != null) {
      addPercent('summary.incomeChangePct', context.summary.incomeChangePct!);
    }

    // Categories (capped theo allowlist của context)
    for (
      var i = 0;
      i < context.categories.expense.length && i < kMaxInsightCategoriesPerType;
      i++
    ) {
      final item = context.categories.expense[i];
      addLabel('categories.expense[$i].name', item.name);
      addCurrency('categories.expense[$i].amount', item.amount);
      addPercent('categories.expense[$i].sharePct', item.sharePct);
      addInt('categories.expense[$i].count', item.count);
    }
    for (
      var i = 0;
      i < context.categories.income.length && i < kMaxInsightCategoriesPerType;
      i++
    ) {
      final item = context.categories.income[i];
      addLabel('categories.income[$i].name', item.name);
      addCurrency('categories.income[$i].amount', item.amount);
      addPercent('categories.income[$i].sharePct', item.sharePct);
      addInt('categories.income[$i].count', item.count);
    }

    // Behavior
    addCurrency(
      'behavior.dailyAverageExpense',
      context.behavior.dailyAverageExpense,
    );
    if (context.behavior.peakExpenseDay != null) {
      addDate('behavior.peakExpenseDay', context.behavior.peakExpenseDay!);
    }
    addCurrency(
      'behavior.peakExpenseAmount',
      context.behavior.peakExpenseAmount,
    );
    addInt('behavior.noSpendDays', context.behavior.noSpendDays);
    addCurrency(
      'behavior.averageExpenseTransaction',
      context.behavior.averageExpenseTransaction,
    );
    addPercent(
      'behavior.weekendExpenseSharePct',
      context.behavior.weekendExpenseSharePct,
    );
    for (var day = 1; day <= 7; day++) {
      final value = context.behavior.expenseByWeekday[day];
      if (value != null) {
        addCurrency('behavior.expenseByWeekday.$day', value);
      }
    }
    for (final bucket in kInsightTimeOfDayBuckets) {
      final value = context.behavior.expenseByTimeOfDay[bucket];
      if (value != null) {
        addCurrency('behavior.expenseByTimeOfDay.$bucket', value);
      }
    }

    // Budgets
    addInt('budgets.overBudgetCount', context.budgets.overBudgetCount);
    addInt('budgets.nearLimitCount', context.budgets.nearLimitCount);
    for (var i = 0; i < context.budgets.items.length; i++) {
      final item = context.budgets.items[i];
      addLabel('budgets.items[$i].category', item.category);
      addCurrency('budgets.items[$i].limit', item.limit);
      addCurrency('budgets.items[$i].spent', item.spent);
      addPercent('budgets.items[$i].usagePct', item.usagePct);
      addStatus('budgets.items[$i].status', item.status);
    }

    // Goals
    addCurrency('goals.totalNetContribution', context.goals.totalNetContribution);
    for (var i = 0; i < context.goals.items.length; i++) {
      final item = context.goals.items[i];
      addLabel('goals.items[$i].label', item.label);
      addPercent('goals.items[$i].progressPct', item.progressPct);
      addStatus('goals.items[$i].status', item.status);
      addInt('goals.items[$i].daysRemaining', item.daysRemaining);
      addCurrency('goals.items[$i].requiredMonthly', item.requiredMonthly);
      addCurrency(
        'goals.items[$i].netContributionInPeriod',
        item.netContributionInPeriod,
      );
    }

    return FinancialInsightFactCatalog._(
      context: context,
      locale: normalizedLocale,
      facts: facts,
    );
  }

  Map<String, InsightFactValue> get allFacts => _facts;

  List<String> get availableRefs => List<String>.unmodifiable(_facts.keys);

  bool contains(String ref) => _facts.containsKey(ref);

  InsightFactValue? operator [](String ref) => _facts[ref];

  static final RegExp _placeholderPattern = RegExp(r'\{\{([^{}]+)\}\}');

  /// Render mọi `{{factRef}}` trong [template] bằng giá trị đã định dạng từ facts local.
  ///
  /// Ném [ArgumentError] nếu gặp placeholder không thuộc allowlist hiện tại.
  String renderTemplate(String template) {
    return template.replaceAllMapped(_placeholderPattern, (match) {
      final ref = match.group(1)!.trim();
      final fact = _facts[ref];
      if (fact == null) {
        throw ArgumentError.value(
          ref,
          'factRef',
          'Placeholder không thuộc allowlist của FinancialInsightContext.',
        );
      }
      return fact.formattedValue;
    });
  }

  static String formatVnd(double amount, {required String locale}) {
    if (locale == 'en') {
      final isNegative = amount < 0;
      final absStr = amount.abs().toStringAsFixed(0);
      final buffer = StringBuffer();
      var count = 0;
      for (var i = absStr.length - 1; i >= 0; i--) {
        if (count > 0 && count % 3 == 0) {
          buffer.write(',');
        }
        buffer.write(absStr[i]);
        count++;
      }
      final grouped = buffer.toString().split('').reversed.join('');
      return isNegative ? '-$grouped VND' : '$grouped VND';
    }
    return CurrencyUtils.formatCurrency(amount);
  }

  static String formatPercent(double value) {
    final rounded = (value * 10).roundToDouble() / 10;
    final formatted = rounded == rounded.truncateToDouble()
        ? rounded.toStringAsFixed(0)
        : rounded.toStringAsFixed(1);
    return '$formatted%';
  }

  static String formatDate(DateTime date, {required String locale}) {
    if (locale == 'en') {
      return '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}';
    }
    return CurrencyUtils.formatDate(date);
  }

  static String formatStatus(String rawStatus, {required String locale}) {
    final normalized = rawStatus.trim().toLowerCase();
    final isVi = locale != 'en';
    switch (normalized) {
      case 'over_budget':
      case 'exceeded':
        return isVi ? 'vượt hạn mức' : 'over budget';
      case 'near_limit':
      case 'warning':
        return isVi ? 'gần chạm hạn mức' : 'near limit';
      case 'safe':
      case 'on_track':
      case 'healthy':
        return isVi ? 'trong hạn mức' : 'on track';
      case 'completed':
      case 'achieved':
        return isVi ? 'đã hoàn thành' : 'completed';
      case 'behind':
      case 'at_risk':
        return isVi ? 'chậm tiến độ' : 'behind schedule';
      case 'overdue':
        return isVi ? 'quá hạn' : 'overdue';
      default:
        return rawStatus.trim();
    }
  }
}
