import 'financial_insight_context.dart';
import 'financial_insight_facts.dart';
import 'financial_insight_models.dart';
import 'financial_insight_prompt_builder.dart';

/// Bộ sinh Financial Insights tất định bằng quy tắc cố định thuần Dart.
///
/// - KHÔNG dùng LocalQwen hay bất kỳ mô hình AI/mạng nào.
/// - Mọi số liệu hiển thị đều lấy từ [FinancialInsightFactCatalog] dựa trên
///   [FinancialInsightContext] gốc qua placeholder `{{factRef}}`.
/// - Luôn gắn nguồn [FinancialInsightSource.localDeterministic] để phân biệt
///   rõ với nhận định từ Google Gemini.
class DeterministicLocalInsightProvider {
  const DeterministicLocalInsightProvider();

  List<FinancialInsightItem> generate({
    required FinancialInsightContext context,
    required String locale,
  }) {
    final normalizedCurrency = context.currency.trim().toUpperCase();
    if (normalizedCurrency != 'VND') {
      throw UnsupportedInsightCurrencyException(context.currency);
    }

    final normalizedLocale = FinancialInsightPromptBuilder.normalizeLocale(
      locale,
    );
    final isVi = normalizedLocale == 'vi';
    final catalog = FinancialInsightFactCatalog.fromContext(
      context,
      locale: normalizedLocale,
    );

    final hasAnyActivity =
        context.summary.totalIncome > 0 ||
        context.summary.totalExpense > 0 ||
        context.summary.operatingTransactionCount > 0 ||
        context.budgets.items.isNotEmpty ||
        context.goals.items.isNotEmpty;

    if (!hasAnyActivity) {
      return const <FinancialInsightItem>[];
    }

    final items = <FinancialInsightItem>[];

    FinancialInsightItem buildItem({
      required String id,
      required FinancialInsightType type,
      required FinancialInsightSeverity severity,
      required String title,
      required String bodyTemplate,
      required String recommendation,
      required List<String> factRefs,
      required FinancialInsightConfidence confidence,
    }) {
      final resolvedFacts = <String, InsightFactValue>{
        for (final ref in factRefs)
          if (catalog[ref] != null) ref: catalog[ref]!,
      };
      return FinancialInsightItem(
        id: id,
        type: type,
        severity: severity,
        title: title,
        bodyTemplate: bodyTemplate,
        recommendation: recommendation,
        renderedTitle: catalog.renderTemplate(title),
        renderedBody: catalog.renderTemplate(bodyTemplate),
        renderedRecommendation: catalog.renderTemplate(recommendation),
        factRefs: factRefs,
        resolvedFacts: resolvedFacts,
        confidence: confidence,
        source: FinancialInsightSource.localDeterministic,
      );
    }

    // 1. Ngân sách vượt hạn mức / gần chạm hạn mức
    if (context.budgets.overBudgetCount > 0) {
      final overIdx = context.budgets.items.indexWhere(
        (b) =>
            b.status.toLowerCase() == 'over_budget' ||
            b.status.toLowerCase() == 'exceeded' ||
            b.usagePct >= 100,
      );
      if (overIdx >= 0) {
        final catRef = 'budgets.items[$overIdx].category';
        final spentRef = 'budgets.items[$overIdx].spent';
        final limitRef = 'budgets.items[$overIdx].limit';
        final usageRef = 'budgets.items[$overIdx].usagePct';
        items.add(
          buildItem(
            id: 'local_over_budget',
            type: FinancialInsightType.risk,
            severity: FinancialInsightSeverity.warning,
            title: isVi
                ? 'Có ngân sách vượt hạn mức'
                : 'Budget limit exceeded',
            bodyTemplate: isVi
                ? 'Hiện có {{budgets.overBudgetCount}} ngân sách vượt hạn mức; đáng chú ý {{$catRef}} đã chi {{$spentRef}} trên hạn mức {{$limitRef}} ({{$usageRef}}).'
                : 'There are {{budgets.overBudgetCount}} over-budget items; {{$catRef}} reached {{$spentRef}} against limit {{$limitRef}} ({{$usageRef}}).',
            recommendation: isVi
                ? 'Tạm hoãn các khoản chi chưa thiết yếu trong {{$catRef}} cho tới hết kỳ.'
                : 'Pause non-essential spending in {{$catRef}} until the period ends.',
            factRefs: <String>[
              'budgets.overBudgetCount',
              catRef,
              spentRef,
              limitRef,
              usageRef,
            ],
            confidence: FinancialInsightConfidence.high,
          ),
        );
      } else {
        items.add(
          buildItem(
            id: 'local_over_budget',
            type: FinancialInsightType.risk,
            severity: FinancialInsightSeverity.warning,
            title: isVi
                ? 'Có ngân sách vượt hạn mức'
                : 'Budget limit exceeded',
            bodyTemplate: isVi
                ? 'Kỳ này ghi nhận {{budgets.overBudgetCount}} ngân sách đang vượt hạn mức đã đặt.'
                : 'This period shows {{budgets.overBudgetCount}} budgets exceeding their set limits.',
            recommendation: isVi
                ? 'Rà soát lại các nhóm ngân sách đã vượt để cân bằng chi tiêu phần còn lại của kỳ.'
                : 'Review exceeded budgets and tighten discretionary spending for the rest of the period.',
            factRefs: const <String>['budgets.overBudgetCount'],
            confidence: FinancialInsightConfidence.high,
          ),
        );
      }
    } else if (context.budgets.nearLimitCount > 0) {
      items.add(
        buildItem(
          id: 'local_near_budget',
          type: FinancialInsightType.risk,
          severity: FinancialInsightSeverity.warning,
          title: isVi
              ? 'Ngân sách sắp chạm hạn mức'
              : 'Budgets nearing limit',
          bodyTemplate: isVi
              ? 'Hiện có {{budgets.nearLimitCount}} ngân sách đang tiến gần ngưỡng giới hạn trong kỳ.'
              : 'There are {{budgets.nearLimitCount}} budgets approaching their limits in this period.',
          recommendation: isVi
              ? 'Theo dõi sát các khoản chi sắp tới để tránh vượt hạn mức trước khi kết thúc kỳ.'
              : 'Monitor upcoming expenses closely to stay within budget before the period ends.',
          factRefs: const <String>['budgets.nearLimitCount'],
          confidence: FinancialInsightConfidence.high,
        ),
      );
    }

    // 2. Dòng tiền ròng & tỷ lệ tiết kiệm
    if (context.summary.netCashFlow < 0) {
      items.add(
        buildItem(
          id: 'local_negative_cashflow',
          type: FinancialInsightType.risk,
          severity: FinancialInsightSeverity.warning,
          title: isVi
              ? 'Chi tiêu vượt thu nhập trong kỳ'
              : 'Spending exceeds income',
          bodyTemplate: isVi
              ? 'Tổng chi {{summary.totalExpense}} đang cao hơn tổng thu {{summary.totalIncome}}, khiến dòng tiền ròng ở mức {{summary.netCashFlow}}.'
              : 'Total expense {{summary.totalExpense}} exceeds total income {{summary.totalIncome}}, resulting in net cash flow of {{summary.netCashFlow}}.',
          recommendation: isVi
              ? 'Ưu tiên các khoản chi thiết yếu và rà soát nhóm chi lớn nhất để đưa dòng tiền về mức cân bằng.'
              : 'Prioritize essential expenses and review the largest spending category to restore positive cash flow.',
          factRefs: const <String>[
            'summary.totalExpense',
            'summary.totalIncome',
            'summary.netCashFlow',
          ],
          confidence: FinancialInsightConfidence.high,
        ),
      );
    } else if (context.summary.savingsRate != null) {
      final rate = context.summary.savingsRate!;
      if (rate >= 20) {
        items.add(
          buildItem(
            id: 'local_healthy_savings',
            type: FinancialInsightType.positiveHabit,
            severity: FinancialInsightSeverity.positive,
            title: isVi
                ? 'Tỷ lệ tiết kiệm tích cực'
                : 'Positive savings rate',
            bodyTemplate: isVi
                ? 'Tỷ lệ tiết kiệm đạt {{summary.savingsRate}} với dòng tiền ròng {{summary.netCashFlow}} trên tổng thu {{summary.totalIncome}}.'
                : 'Savings rate reached {{summary.savingsRate}} with net cash flow of {{summary.netCashFlow}} on total income {{summary.totalIncome}}.',
            recommendation: isVi
                ? 'Duy trì nhịp độ hiện tại và phân bổ phần thặng dư vào các mục tiêu tài chính dài hạn.'
                : 'Maintain this pace and allocate surplus funds toward your financial goals.',
            factRefs: const <String>[
              'summary.savingsRate',
              'summary.netCashFlow',
              'summary.totalIncome',
            ],
            confidence: FinancialInsightConfidence.high,
          ),
        );
      } else {
        items.add(
          buildItem(
            id: 'local_savings_opportunity',
            type: FinancialInsightType.savingOpportunity,
            severity: FinancialInsightSeverity.info,
            title: isVi
                ? 'Còn dư địa cải thiện tiết kiệm'
                : 'Room to improve savings',
            bodyTemplate: isVi
                ? 'Tỷ lệ tiết kiệm hiện ở mức {{summary.savingsRate}} với dòng tiền ròng {{summary.netCashFlow}}.'
                : 'Current savings rate stands at {{summary.savingsRate}} with net cash flow of {{summary.netCashFlow}}.',
            recommendation: isVi
                ? 'Cân nhắc rà soát các khoản chi không cố định để nâng dần phần tích lũy mỗi kỳ.'
                : 'Review variable spending categories to gradually strengthen your savings cushion.',
            factRefs: const <String>[
              'summary.savingsRate',
              'summary.netCashFlow',
            ],
            confidence: FinancialInsightConfidence.high,
          ),
        );
      }
    }

    // 3. Nhóm chi tiêu dẫn đầu (tên danh mục đã ẩn danh)
    if (context.categories.expense.isNotEmpty &&
        context.categories.expense.first.amount > 0) {
      final top = context.categories.expense.first;
      final isConcentrated = top.sharePct >= 50;
      items.add(
        buildItem(
          id: 'local_top_expense_category',
          type: FinancialInsightType.spendingPattern,
          severity: isConcentrated
              ? FinancialInsightSeverity.warning
              : FinancialInsightSeverity.info,
          title: isVi
              ? 'Nhóm chi dẫn đầu trong kỳ'
              : 'Leading expense category',
          bodyTemplate: isVi
              ? '{{categories.expense[0].name}} chiếm {{categories.expense[0].sharePct}} tỷ trọng chi theo danh mục với tổng {{categories.expense[0].amount}}.'
              : '{{categories.expense[0].name}} accounts for {{categories.expense[0].sharePct}} of categorized spending at {{categories.expense[0].amount}}.',
          recommendation: isVi
              ? 'Theo dõi mức chi của {{categories.expense[0].name}} và thiết lập hạn mức phù hợp nếu cần kiểm soát tỷ trọng.'
              : 'Keep an eye on {{categories.expense[0].name}} and consider setting a budget cap to keep spending balanced.',
          factRefs: const <String>[
            'categories.expense[0].name',
            'categories.expense[0].sharePct',
            'categories.expense[0].amount',
          ],
          confidence: FinancialInsightConfidence.high,
        ),
      );
    }

    // 4. Xu hướng chi tiêu so với kỳ trước
    if (context.summary.expenseChangePct != null &&
        context.summary.totalExpense > 0) {
      final change = context.summary.expenseChangePct!;
      if (change >= 15) {
        items.add(
          buildItem(
            id: 'local_expense_trend_up',
            type: FinancialInsightType.trend,
            severity: FinancialInsightSeverity.warning,
            title: isVi
                ? 'Chi tiêu tăng so với kỳ trước'
                : 'Spending increased vs prior period',
            bodyTemplate: isVi
                ? 'Tổng chi {{summary.totalExpense}} thay đổi {{summary.expenseChangePct}} so với kỳ trước.'
                : 'Total spending of {{summary.totalExpense}} changed by {{summary.expenseChangePct}} compared with the previous period.',
            recommendation: isVi
                ? 'Kiểm tra lại các nhóm chi biến động mạnh để điều chỉnh sớm nhịp chi tiêu.'
                : 'Check which spending groups rose most so you can adjust your spending pace early.',
            factRefs: const <String>[
              'summary.totalExpense',
              'summary.expenseChangePct',
            ],
            confidence: FinancialInsightConfidence.high,
          ),
        );
      } else if (change <= -10) {
        items.add(
          buildItem(
            id: 'local_expense_trend_down',
            type: FinancialInsightType.trend,
            severity: FinancialInsightSeverity.positive,
            title: isVi
                ? 'Chi tiêu giảm so với kỳ trước'
                : 'Spending decreased vs prior period',
            bodyTemplate: isVi
                ? 'Tổng chi {{summary.totalExpense}} thay đổi {{summary.expenseChangePct}} so với kỳ trước.'
                : 'Total spending of {{summary.totalExpense}} changed by {{summary.expenseChangePct}} compared with the previous period.',
            recommendation: isVi
                ? 'Tiếp tục duy trì kỷ luật chi tiêu hiện tại trong các kỳ tiếp theo.'
                : 'Keep up this disciplined spending pace in upcoming periods.',
            factRefs: const <String>[
              'summary.totalExpense',
              'summary.expenseChangePct',
            ],
            confidence: FinancialInsightConfidence.high,
          ),
        );
      }
    }

    // 5. Tỷ trọng chi tiêu cuối tuần
    if (context.summary.totalExpense > 0 &&
        context.behavior.weekendExpenseSharePct >= 40) {
      items.add(
        buildItem(
          id: 'local_weekend_share',
          type: FinancialInsightType.spendingPattern,
          severity: FinancialInsightSeverity.info,
          title: isVi
              ? 'Chi tiêu tập trung vào cuối tuần'
              : 'Weekend spending concentration',
          bodyTemplate: isVi
              ? 'Tỷ trọng chi cuối tuần đạt {{behavior.weekendExpenseSharePct}} trong khi mức chi trung bình ngày là {{behavior.dailyAverageExpense}}.'
              : 'Weekend spending makes up {{behavior.weekendExpenseSharePct}} while daily average spending is {{behavior.dailyAverageExpense}}.',
          recommendation: isVi
              ? 'Lập kế hoạch chi tiêu trước cuối tuần để tránh phát sinh ngoài dự kiến.'
              : 'Plan weekend activities ahead of time to avoid unplanned outlays.',
          factRefs: const <String>[
            'behavior.weekendExpenseSharePct',
            'behavior.dailyAverageExpense',
          ],
          confidence: FinancialInsightConfidence.medium,
        ),
      );
    }

    // 6. Ngày không chi tiêu & chi tiêu trung bình ngày
    if (context.period.elapsedDays > 0 && context.summary.totalExpense > 0) {
      if (context.behavior.noSpendDays > 0) {
        items.add(
          buildItem(
            id: 'local_no_spend_days',
            type: FinancialInsightType.positiveHabit,
            severity: FinancialInsightSeverity.positive,
            title: isVi
                ? 'Thói quen ngày không chi tiêu'
                : 'No-spend days habit',
            bodyTemplate: isVi
                ? 'Bạn có {{behavior.noSpendDays}} ngày không phát sinh chi tiêu trong {{period.elapsedDays}} ngày đã qua, với mức chi bình quân {{behavior.dailyAverageExpense}} mỗi ngày.'
                : 'You recorded {{behavior.noSpendDays}} no-spend days across {{period.elapsedDays}} elapsed days, with a daily average of {{behavior.dailyAverageExpense}}.',
            recommendation: isVi
                ? 'Duy trì đều đặn các ngày không chi tiêu để kiểm soát chi tiêu phát sinh.'
                : 'Keep incorporating regular no-spend days to control discretionary outlays.',
            factRefs: const <String>[
              'behavior.noSpendDays',
              'period.elapsedDays',
              'behavior.dailyAverageExpense',
            ],
            confidence: FinancialInsightConfidence.high,
          ),
        );
      } else {
        items.add(
          buildItem(
            id: 'local_daily_average',
            type: FinancialInsightType.spendingPattern,
            severity: FinancialInsightSeverity.info,
            title: isVi
                ? 'Nhịp chi tiêu hàng ngày'
                : 'Daily spending pace',
            bodyTemplate: isVi
                ? 'Mức chi trung bình mỗi ngày là {{behavior.dailyAverageExpense}} với giá trị trung bình mỗi giao dịch chi {{behavior.averageExpenseTransaction}}.'
                : 'Daily average spending is {{behavior.dailyAverageExpense}} with an average expense transaction of {{behavior.averageExpenseTransaction}}.',
            recommendation: isVi
                ? 'Thử đặt mục tiêu xen kẽ các ngày không chi tiêu để giảm nhịp chi bình quân.'
                : 'Try adding occasional no-spend days to ease your daily spending pace.',
            factRefs: const <String>[
              'behavior.dailyAverageExpense',
              'behavior.averageExpenseTransaction',
            ],
            confidence: FinancialInsightConfidence.medium,
          ),
        );
      }
    }

    // 7. Tiến độ mục tiêu tài chính (nếu còn chỗ trong giới hạn tối đa)
    if (items.length < kMaxInsightsPerResponse &&
        context.goals.items.isNotEmpty) {
      items.add(
        buildItem(
          id: 'local_goal_progress',
          type: FinancialInsightType.savingOpportunity,
          severity: FinancialInsightSeverity.info,
          title: isVi
              ? 'Tiến độ mục tiêu tài chính'
              : 'Financial goal progress',
          bodyTemplate: isVi
              ? '{{goals.items[0].label}} hiện đạt {{goals.items[0].progressPct}} và tổng đóng góp ròng trong kỳ cho các mục tiêu là {{goals.totalNetContribution}}.'
              : '{{goals.items[0].label}} is at {{goals.items[0].progressPct}} progress with total net goal contributions of {{goals.totalNetContribution}} this period.',
          recommendation: isVi
              ? 'Duy trì đóng góp định kỳ cho {{goals.items[0].label}} theo khả năng dòng tiền ròng hiện có.'
              : 'Keep contributing regularly to {{goals.items[0].label}} in line with your net cash flow.',
          factRefs: const <String>[
            'goals.items[0].label',
            'goals.items[0].progressPct',
            'goals.totalNetContribution',
          ],
          confidence: FinancialInsightConfidence.high,
        ),
      );
    }

    return List<FinancialInsightItem>.unmodifiable(
      items.take(kMaxInsightsPerResponse),
    );
  }
}
