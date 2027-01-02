import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/financial_report.dart';

/// Phiên bản data contract của [FinancialInsightContext].
///
/// Độc lập với [kFinancialReportSchemaVersion]; tăng khi thay đổi cấu trúc
/// allowlist hoặc ngữ nghĩa trường gửi sang tầng AI Financial Insights.
const int kFinancialInsightContextVersion = 1;

/// Số danh mục tối đa cho mỗi nhóm (chi / thu) được phép đưa vào context.
const int kMaxInsightCategoriesPerType = 8;

/// Danh sách khung giờ chuẩn được phép xuất trong [InsightBehavior.expenseByTimeOfDay].
const List<String> kInsightTimeOfDayBuckets = <String>[
  'morning',
  'afternoon',
  'evening',
  'night',
  'unknown',
];

const String _kSupportedCurrency = 'VND';

String _formatDateOnly(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Ném ra khi [FinancialReport] sử dụng tiền tệ không được hỗ trợ hoặc không
/// xác định rõ (MVP chỉ hỗ trợ `VND`, fail-closed, không tự quy đổi).
class UnsupportedInsightCurrencyException implements Exception {
  final String currency;
  final String message;

  UnsupportedInsightCurrencyException(this.currency)
    : message =
          'FinancialInsightContext chỉ hỗ trợ tiền tệ $_kSupportedCurrency, '
          'nhận được: ${currency.trim().isEmpty ? '<empty>' : currency}';

  @override
  String toString() => 'UnsupportedInsightCurrencyException: $message';
}

/// Bộ ẩn danh tên danh mục tất định trong phạm vi một [FinancialReport].
///
/// [FinancialReport] hiện chỉ lưu tên danh mục dạng chuỗi thuần
/// (`CategoryBreakdownItem.category`, `BudgetAnalysisItem.category`), không có
/// stable category ID hay cờ nguồn gốc hệ thống (`isDefault`/`isCustom`).
/// Theo nguyên tắc fail-closed, mọi tên danh mục đều được ẩn danh thay vì đoán
/// dựa trên trùng chuỗi với tên mặc định.
class _DeterministicCategoryAnonymizer {
  final Map<String, String> _labelsByNormalizedName = <String, String>{};
  int _nextIndex = 1;

  String anonymize(String rawCategory) {
    final key = rawCategory.trim().toLowerCase();
    return _labelsByNormalizedName.putIfAbsent(
      key,
      () => 'Danh mục tùy chỉnh #${_nextIndex++}',
    );
  }
}

/// Thông tin kỳ báo cáo (phản ánh nguyên kỳ của [FinancialReport], không tự đổi kỳ).
class InsightPeriod {
  final DateTime start;
  final DateTime end;
  final int elapsedDays;

  const InsightPeriod({
    required this.start,
    required this.end,
    required this.elapsedDays,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'start': _formatDateOnly(start),
    'end': _formatDateOnly(end),
    'elapsedDays': elapsedDays,
  };
}

/// Số liệu tổng quan lấy trực tiếp từ [FinancialSummary], không tính lại và không làm tròn.
class InsightSummary {
  final double totalIncome;
  final double totalExpense;
  final double netCashFlow;
  final double transferFeeTotal;
  final double? savingsRate;
  final int operatingTransactionCount;
  final int incomeCount;
  final int expenseCount;
  final double? expenseChangePct;
  final double? incomeChangePct;

  const InsightSummary({
    required this.totalIncome,
    required this.totalExpense,
    required this.netCashFlow,
    required this.transferFeeTotal,
    required this.savingsRate,
    required this.operatingTransactionCount,
    required this.incomeCount,
    required this.expenseCount,
    required this.expenseChangePct,
    required this.incomeChangePct,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'totalIncome': totalIncome,
    'totalExpense': totalExpense,
    'netCashFlow': netCashFlow,
    'transferFeeTotal': transferFeeTotal,
    'savingsRate': savingsRate,
    'operatingTransactionCount': operatingTransactionCount,
    'incomeCount': incomeCount,
    'expenseCount': expenseCount,
    'expenseChangePct': expenseChangePct,
    'incomeChangePct': incomeChangePct,
  };
}

/// Một mục phân bổ danh mục đã được ẩn danh tên.
class InsightCategoryItem {
  final String name;
  final double amount;
  final double sharePct;
  final int count;

  const InsightCategoryItem({
    required this.name,
    required this.amount,
    required this.sharePct,
    required this.count,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    'amount': amount,
    'sharePct': sharePct,
    'count': count,
  };
}

/// Danh sách top danh mục chi và thu (tối đa [kMaxInsightCategoriesPerType] mỗi nhóm).
class InsightCategoryBreakdown {
  final List<InsightCategoryItem> expense;
  final List<InsightCategoryItem> income;

  InsightCategoryBreakdown({
    required List<InsightCategoryItem> expense,
    required List<InsightCategoryItem> income,
  }) : expense = List<InsightCategoryItem>.unmodifiable(expense),
       income = List<InsightCategoryItem>.unmodifiable(income);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'expense': expense.map((e) => e.toJson()).toList(growable: false),
    'income': income.map((e) => e.toJson()).toList(growable: false),
  };
}

/// Chỉ số hành vi chi tiêu tổng hợp (không gồm `largestExpenses` và `dailyTotals`).
class InsightBehavior {
  final double dailyAverageExpense;
  final DateTime? peakExpenseDay;
  final double peakExpenseAmount;
  final int noSpendDays;
  final double averageExpenseTransaction;
  final double weekendExpenseSharePct;

  /// Tổng chi theo thứ trong tuần (`1` = Thứ Hai … `7` = Chủ Nhật).
  final Map<int, double> expenseByWeekday;

  /// Tổng chi theo khung giờ chuẩn ([kInsightTimeOfDayBuckets]).
  final Map<String, double> expenseByTimeOfDay;

  InsightBehavior({
    required this.dailyAverageExpense,
    required this.peakExpenseDay,
    required this.peakExpenseAmount,
    required this.noSpendDays,
    required this.averageExpenseTransaction,
    required this.weekendExpenseSharePct,
    required Map<int, double> expenseByWeekday,
    required Map<String, double> expenseByTimeOfDay,
  }) : expenseByWeekday = Map<int, double>.unmodifiable(expenseByWeekday),
       expenseByTimeOfDay = Map<String, double>.unmodifiable(
         expenseByTimeOfDay,
       );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'dailyAverageExpense': dailyAverageExpense,
    'peakExpenseDay': peakExpenseDay == null
        ? null
        : _formatDateOnly(peakExpenseDay!),
    'peakExpenseAmount': peakExpenseAmount,
    'noSpendDays': noSpendDays,
    'averageExpenseTransaction': averageExpenseTransaction,
    'weekendExpenseSharePct': weekendExpenseSharePct,
    'expenseByWeekday': <String, double>{
      for (final entry in expenseByWeekday.entries)
        '${entry.key}': entry.value,
    },
    'expenseByTimeOfDay': <String, double>{
      for (final entry in expenseByTimeOfDay.entries) entry.key: entry.value,
    },
  };
}

/// Một mục ngân sách đã được ẩn danh danh mục.
class InsightBudgetItem {
  final String category;
  final double limit;
  final double spent;
  final double usagePct;
  final String status;

  const InsightBudgetItem({
    required this.category,
    required this.limit,
    required this.spent,
    required this.usagePct,
    required this.status,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'category': category,
    'limit': limit,
    'spent': spent,
    'usagePct': usagePct,
    'status': status,
  };
}

/// Tổng hợp ngân sách theo kỳ báo cáo.
class InsightBudgetSummary {
  final int overBudgetCount;
  final int nearLimitCount;
  final List<InsightBudgetItem> items;

  InsightBudgetSummary({
    required this.overBudgetCount,
    required this.nearLimitCount,
    required List<InsightBudgetItem> items,
  }) : items = List<InsightBudgetItem>.unmodifiable(items);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'overBudgetCount': overBudgetCount,
    'nearLimitCount': nearLimitCount,
    'items': items.map((e) => e.toJson()).toList(growable: false),
  };
}

/// Một mục tiêu tài chính đã được ẩn danh tiêu đề gốc thành nhãn `Mục tiêu #n`.
class InsightGoalItem {
  final String label;
  final double progressPct;
  final String status;
  final int daysRemaining;
  final double requiredMonthly;
  final double netContributionInPeriod;

  const InsightGoalItem({
    required this.label,
    required this.progressPct,
    required this.status,
    required this.daysRemaining,
    required this.requiredMonthly,
    required this.netContributionInPeriod,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'label': label,
    'progressPct': progressPct,
    'status': status,
    'daysRemaining': daysRemaining,
    'requiredMonthly': requiredMonthly,
    'netContributionInPeriod': netContributionInPeriod,
  };
}

/// Tổng hợp mục tiêu tài chính trong kỳ báo cáo.
class InsightGoalSummary {
  final double totalNetContribution;
  final List<InsightGoalItem> items;

  InsightGoalSummary({
    required this.totalNetContribution,
    required List<InsightGoalItem> items,
  }) : items = List<InsightGoalItem>.unmodifiable(items);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'totalNetContribution': totalNetContribution,
    'items': items.map((e) => e.toJson()).toList(growable: false),
  };
}

/// Projection tất định, immutable và privacy-first từ [FinancialReport]
/// phục vụ các phase AI Financial Insights sau này.
///
/// - Chỉ chứa các trường trong allowlist rõ ràng; dựng JSON mới hoàn toàn.
/// - Không thực hiện I/O, truy vấn database/repository hay gọi mạng/AI.
/// - Không tính lại hay làm tròn bất kỳ số liệu tài chính nào từ [FinancialReport].
/// - Fail-closed với tiền tệ khác `VND` và với tên danh mục không xác minh được nguồn gốc.
class FinancialInsightContext {
  final int contextVersion;
  final String currency;
  final InsightPeriod period;
  final InsightSummary summary;
  final InsightCategoryBreakdown categories;
  final InsightBehavior behavior;
  final InsightBudgetSummary budgets;
  final InsightGoalSummary goals;

  const FinancialInsightContext._({
    required this.contextVersion,
    required this.currency,
    required this.period,
    required this.summary,
    required this.categories,
    required this.behavior,
    required this.budgets,
    required this.goals,
  });

  /// Tạo [FinancialInsightContext] thuần và tất định từ [report].
  ///
  /// Ném [UnsupportedInsightCurrencyException] nếu `report.metadata.currency`
  /// không phải `VND`.
  factory FinancialInsightContext.fromReport(FinancialReport report) {
    final normalizedCurrency = report.metadata.currency.trim().toUpperCase();
    if (normalizedCurrency != _kSupportedCurrency) {
      throw UnsupportedInsightCurrencyException(report.metadata.currency);
    }

    final anonymizer = _DeterministicCategoryAnonymizer();

    final expenseCategories = report.categories.expenseCategories
        .take(kMaxInsightCategoriesPerType)
        .map(
          (item) => InsightCategoryItem(
            name: anonymizer.anonymize(item.category),
            amount: item.amount,
            sharePct: item.sharePct,
            count: item.count,
          ),
        )
        .toList(growable: false);

    final incomeCategories = report.categories.incomeCategories
        .take(kMaxInsightCategoriesPerType)
        .map(
          (item) => InsightCategoryItem(
            name: anonymizer.anonymize(item.category),
            amount: item.amount,
            sharePct: item.sharePct,
            count: item.count,
          ),
        )
        .toList(growable: false);

    // Chỉ allowlist thứ 1..7 theo thứ tự tăng dần cố định.
    final weekdayMap = <int, double>{
      for (var day = 1; day <= 7; day++)
        if (report.behavior.expenseByWeekday.containsKey(day))
          day: report.behavior.expenseByWeekday[day]!,
    };

    // Chỉ allowlist 5 khung giờ chuẩn theo thứ tự cố định.
    final timeOfDayMap = <String, double>{
      for (final bucket in kInsightTimeOfDayBuckets)
        if (report.behavior.expenseByTimeOfDay.containsKey(bucket))
          bucket: report.behavior.expenseByTimeOfDay[bucket]!,
    };

    final budgetItems = report.budgets.items
        .map(
          (item) => InsightBudgetItem(
            category: anonymizer.anonymize(item.category),
            limit: item.limit,
            spent: item.spent,
            usagePct: item.usagePct,
            status: item.status,
          ),
        )
        .toList(growable: false);

    final goalItems = <InsightGoalItem>[
      for (var i = 0; i < report.goals.items.length; i++)
        InsightGoalItem(
          label: 'Mục tiêu #${i + 1}',
          progressPct: report.goals.items[i].progressPct,
          status: report.goals.items[i].status,
          daysRemaining: report.goals.items[i].daysRemaining,
          requiredMonthly: report.goals.items[i].requiredMonthly,
          netContributionInPeriod:
              report.goals.items[i].netContributionInPeriod,
        ),
    ];

    return FinancialInsightContext._(
      contextVersion: kFinancialInsightContextVersion,
      currency: _kSupportedCurrency,
      period: InsightPeriod(
        start: report.metadata.periodStart,
        end: report.metadata.periodEnd,
        elapsedDays: report.behavior.elapsedDays,
      ),
      summary: InsightSummary(
        totalIncome: report.summary.totalIncome,
        totalExpense: report.summary.totalExpense,
        netCashFlow: report.summary.netCashFlow,
        transferFeeTotal: report.summary.transferFeeTotal,
        savingsRate: report.summary.savingsRate,
        operatingTransactionCount: report.summary.operatingTransactionCount,
        incomeCount: report.summary.incomeCount,
        expenseCount: report.summary.expenseCount,
        expenseChangePct: report.summary.expenseChangePct,
        incomeChangePct: report.summary.incomeChangePct,
      ),
      categories: InsightCategoryBreakdown(
        expense: expenseCategories,
        income: incomeCategories,
      ),
      behavior: InsightBehavior(
        dailyAverageExpense: report.behavior.dailyAverageExpense,
        peakExpenseDay: report.behavior.peakExpenseDay,
        peakExpenseAmount: report.behavior.peakExpenseAmount,
        noSpendDays: report.behavior.noSpendDays,
        averageExpenseTransaction: report.behavior.averageExpenseTransaction,
        weekendExpenseSharePct: report.behavior.weekendExpenseSharePct,
        expenseByWeekday: weekdayMap,
        expenseByTimeOfDay: timeOfDayMap,
      ),
      budgets: InsightBudgetSummary(
        overBudgetCount: report.budgets.overBudgetCount,
        nearLimitCount: report.budgets.nearLimitCount,
        items: budgetItems,
      ),
      goals: InsightGoalSummary(
        totalNetContribution: report.goals.totalNetContribution,
        items: goalItems,
      ),
    );
  }

  /// Serialize chỉ các trường trong allowlist thành Map JSON mới.
  Map<String, dynamic> toJson() => <String, dynamic>{
    'contextVersion': contextVersion,
    'currency': currency,
    'period': period.toJson(),
    'summary': summary.toJson(),
    'categories': categories.toJson(),
    'behavior': behavior.toJson(),
    'budgets': budgets.toJson(),
    'goals': goals.toJson(),
  };
}

/// Helper thuần (chỉ dùng nội bộ local) tạo khóa cache ổn định cho các phase sau.
///
/// - KHÔNG xuất hiện trong [FinancialInsightContext.toJson].
/// - KHÔNG truy cập storage, clock hay mạng.
/// - Sử dụng `sha256` từ `package:crypto` (đã có trong `pubspec.yaml`) để không
///   lưu `uid` dạng plaintext trong khóa cache.
/// - Trade-off: SHA-256 không dùng secret/salt là digest tất định giúp phân tách
///   namespace local và tránh rò rỉ raw `uid` qua tên khóa/log, KHÔNG phải cơ chế
///   mã hóa chống dò offline nếu kẻ tấn công biết trước tập `uid`.
class FinancialInsightCacheKey {
  const FinancialInsightCacheKey._();

  static const String keyNamespace = 'financial_insight_v1';

  /// Tạo khóa cache ổn định phân biệt tối thiểu:
  /// `uid`, `dataVersion`, `locale`, `promptVersion`, `contextVersion`, `modelFamily`.
  static String build({
    required String uid,
    required String dataVersion,
    required String locale,
    required String promptVersion,
    int contextVersion = kFinancialInsightContextVersion,
    String? modelFamily,
  }) {
    final normalizedUid = uid.trim();
    final normalizedDataVersion = dataVersion.trim();
    final normalizedLocale = locale.trim().toLowerCase();
    final normalizedPromptVersion = promptVersion.trim();
    final normalizedModelFamily = (modelFamily ?? '').trim().toLowerCase();

    if (normalizedUid.isEmpty) {
      throw ArgumentError.value(uid, 'uid', 'uid không được rỗng.');
    }
    if (normalizedDataVersion.isEmpty) {
      throw ArgumentError.value(
        dataVersion,
        'dataVersion',
        'dataVersion không được rỗng.',
      );
    }
    if (normalizedLocale.isEmpty) {
      throw ArgumentError.value(locale, 'locale', 'locale không được rỗng.');
    }
    if (normalizedPromptVersion.isEmpty) {
      throw ArgumentError.value(
        promptVersion,
        'promptVersion',
        'promptVersion không được rỗng.',
      );
    }
    if (contextVersion <= 0) {
      throw ArgumentError.value(
        contextVersion,
        'contextVersion',
        'contextVersion phải lớn hơn 0.',
      );
    }

    // Mã hóa danh sách JSON để tránh va chạm biên ký tự phân cách giữa các trường.
    final canonicalPayload = jsonEncode(<Object>[
      keyNamespace,
      normalizedUid,
      normalizedDataVersion,
      normalizedLocale,
      normalizedPromptVersion,
      contextVersion,
      normalizedModelFamily,
    ]);
    final digest = sha256.convert(utf8.encode(canonicalPayload)).toString();
    return '${keyNamespace}_c${contextVersion}_$digest';
  }

  /// Tạo khóa cache trực tiếp từ [FinancialReport.metadata.dataVersion].
  static String fromReport({
    required String uid,
    required FinancialReport report,
    required String locale,
    required String promptVersion,
    int contextVersion = kFinancialInsightContextVersion,
    String? modelFamily,
  }) => build(
    uid: uid,
    dataVersion: report.metadata.dataVersion,
    locale: locale,
    promptVersion: promptVersion,
    contextVersion: contextVersion,
    modelFamily: modelFamily,
  );
}
