import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../services/ai_insights/financial_insight_context.dart';
import '../../../services/ai_insights/financial_insight_facts.dart';
import '../../../services/language_service.dart';

/// Lớp A — Hiển thị số liệu xác thực (deterministic facts) trực tiếp từ [FinancialInsightContext].
///
/// - Không bao giờ hiển thị số do AI sinh ra.
/// - Giữ nguyên nhãn danh mục ẩn danh và nhãn mục tiêu `Mục tiêu #n`.
/// - Hiển thị thông báo giới hạn ngân sách nếu kỳ báo cáo trải qua nhiều tháng.
class FinancialInsightsFactsSection extends StatelessWidget {
  const FinancialInsightsFactsSection({
    super.key,
    required this.insightContext,
    required this.locale,
  });

  final FinancialInsightContext insightContext;
  final String locale;

  bool get _isMultiMonth =>
      insightContext.period.start.year != insightContext.period.end.year ||
      insightContext.period.start.month != insightContext.period.end.month;

  @override
  Widget build(BuildContext context) {
    final isVi = LanguageScope.of(context).isVietnamese;
    final effectiveLocale = isVi ? 'vi' : 'en';
    final isDark = context.isDark;
    final summary = insightContext.summary;
    final behavior = insightContext.behavior;
    final categories = insightContext.categories;
    final budgets = insightContext.budgets;
    final goals = insightContext.goals;

    final periodLabel =
        '${FinancialInsightFactCatalog.formatDate(insightContext.period.start, locale: effectiveLocale)}'
        ' – '
        '${FinancialInsightFactCatalog.formatDate(insightContext.period.end, locale: effectiveLocale)}';

    return Container(
      key: const Key('insights_facts_section'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.cardBg,
        borderRadius: AppRadius.card,
        border: Border.all(color: context.borderColor),
        boxShadow: AppShadows.card(isDark),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header tách biệt rõ lớp Facts
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: context.brandColor.withValues(
                    alpha: isDark ? 0.2 : 0.12,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.fact_check_outlined,
                  size: 18,
                  color: context.brandColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isVi
                          ? 'Số liệu xác thực (tính trên thiết bị)'
                          : 'Verified facts (computed on device)',
                      style: context.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: context.textPrimaryColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isVi
                          ? 'Kỳ báo cáo: $periodLabel • ${insightContext.period.elapsedDays} ngày'
                          : 'Period: $periodLabel • ${insightContext.period.elapsedDays} days',
                      style: context.textTheme.bodySmall?.copyWith(
                        color: context.textSecondaryColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 14),

          // A1. Tổng quan thu / chi / dòng tiền ròng / tỷ lệ tiết kiệm
          _buildSummaryGrid(context, summary, effectiveLocale, isVi, isDark),

          if (summary.expenseChangePct != null ||
              summary.incomeChangePct != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (summary.expenseChangePct != null)
                  _buildDeltaChip(
                    context,
                    label: isVi ? 'Chi so với kỳ trước' : 'Expense vs prior',
                    pct: summary.expenseChangePct!,
                    isExpense: true,
                  ),
                if (summary.incomeChangePct != null)
                  _buildDeltaChip(
                    context,
                    label: isVi ? 'Thu so với kỳ trước' : 'Income vs prior',
                    pct: summary.incomeChangePct!,
                    isExpense: false,
                  ),
              ],
            ),
          ],

          Divider(height: 24, color: context.dividerColor),

          // A2. Top danh mục ẩn danh
          _buildSubHeading(
            context,
            icon: Icons.pie_chart_outline_rounded,
            title: isVi
                ? 'Top danh mục chi tiêu (đã ẩn danh)'
                : 'Top expense categories (anonymized)',
          ),
          const SizedBox(height: 4),
          Text(
            isVi
                ? 'Tên danh mục được ẩn danh nhất quán để bảo vệ quyền riêng tư khi tạo ngữ cảnh phân tích.'
                : 'Category names are anonymized consistently to protect your privacy in the insight context.',
            style: context.textTheme.bodySmall?.copyWith(
              color: context.textMutedColor,
              fontSize: 11.5,
            ),
          ),
          const SizedBox(height: 8),
          if (categories.expense.isEmpty)
            Text(
              isVi
                  ? 'Chưa có chi tiêu theo danh mục trong kỳ này.'
                  : 'No categorized expenses in this period.',
              style: context.textTheme.bodySmall?.copyWith(
                color: context.textSecondaryColor,
              ),
            )
          else
            Column(
              children: categories.expense.take(5).map((item) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.name,
                              style: context.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: context.textPrimaryColor,
                              ),
                            ),
                            Text(
                              isVi
                                  ? '${item.count} giao dịch • ${FinancialInsightFactCatalog.formatPercent(item.sharePct)}'
                                  : '${item.count} tx • ${FinancialInsightFactCatalog.formatPercent(item.sharePct)}',
                              style: context.textTheme.bodySmall?.copyWith(
                                color: context.textSecondaryColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          FinancialInsightFactCatalog.formatVnd(
                            item.amount,
                            locale: effectiveLocale,
                          ),
                          textAlign: TextAlign.end,
                          style: context.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: context.expense,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),

          Divider(height: 24, color: context.dividerColor),

          // A3. Hành vi chi tiêu
          _buildSubHeading(
            context,
            icon: Icons.schedule_rounded,
            title: isVi ? 'Hành vi chi tiêu tổng hợp' : 'Spending behavior',
          ),
          const SizedBox(height: 8),
          _buildKeyValueRow(
            context,
            label: isVi ? 'Chi trung bình mỗi ngày' : 'Daily average expense',
            value: FinancialInsightFactCatalog.formatVnd(
              behavior.dailyAverageExpense,
              locale: effectiveLocale,
            ),
          ),
          _buildKeyValueRow(
            context,
            label: isVi ? 'Ngày không chi tiêu' : 'No-spend days',
            value: isVi
                ? '${behavior.noSpendDays}/${insightContext.period.elapsedDays} ngày'
                : '${behavior.noSpendDays}/${insightContext.period.elapsedDays} days',
          ),
          _buildKeyValueRow(
            context,
            label: isVi ? 'Tỷ trọng chi cuối tuần' : 'Weekend expense share',
            value: FinancialInsightFactCatalog.formatPercent(
              behavior.weekendExpenseSharePct,
            ),
          ),
          if (behavior.expenseByTimeOfDay.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              isVi ? 'Phân bổ theo khung giờ:' : 'By time of day:',
              style: context.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: context.textSecondaryColor,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: behavior.expenseByTimeOfDay.entries
                  .where((e) => e.value > 0)
                  .map((e) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: context.inputBgColor,
                        borderRadius: AppRadius.chip,
                        border: Border.all(color: context.borderColor),
                      ),
                      child: Text(
                        '${_timeBucketLabel(e.key, isVi)}: ${FinancialInsightFactCatalog.formatVnd(e.value, locale: effectiveLocale)}',
                        style: context.textTheme.labelSmall?.copyWith(
                          color: context.textPrimaryColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    );
                  })
                  .toList(),
            ),
          ],

          Divider(height: 24, color: context.dividerColor),

          // A4. Ngân sách (hoặc thông báo giới hạn kỳ nhiều tháng)
          _buildSubHeading(
            context,
            icon: Icons.account_balance_wallet_outlined,
            title: isVi ? 'Tổng quan ngân sách' : 'Budget overview',
          ),
          const SizedBox(height: 8),
          if (_isMultiMonth)
            Container(
              key: const Key('multi_month_budget_notice'),
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: context.infoBg,
                borderRadius: AppRadius.chip,
                border: Border.all(
                  color: context.info.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 18,
                    color: context.info,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isVi
                          ? 'Phần tổng quan ngân sách hiện chỉ hỗ trợ báo cáo trong cùng một tháng. Báo cáo kỳ nhiều tháng sẽ không bao gồm dữ liệu ngân sách.'
                          : 'Budget overview currently supports single-month reports only. Multi-month reports do not include budget data.',
                      style: context.textTheme.bodySmall?.copyWith(
                        color: context.textPrimaryColor,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else if (budgets.items.isEmpty)
            Text(
              isVi
                  ? 'Chưa có ngân sách tháng nào được thiết lập trong kỳ này.'
                  : 'No monthly budgets configured for this period.',
              style: context.textTheme.bodySmall?.copyWith(
                color: context.textSecondaryColor,
              ),
            )
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _buildCountPill(
                  context,
                  label: isVi
                      ? 'Vượt hạn mức: ${budgets.overBudgetCount}'
                      : 'Over budget: ${budgets.overBudgetCount}',
                  color: budgets.overBudgetCount > 0
                      ? context.expense
                      : context.textSecondaryColor,
                  bgColor: budgets.overBudgetCount > 0
                      ? context.expenseBg
                      : context.inputBgColor,
                ),
                _buildCountPill(
                  context,
                  label: isVi
                      ? 'Gần chạm hạn mức: ${budgets.nearLimitCount}'
                      : 'Near limit: ${budgets.nearLimitCount}',
                  color: budgets.nearLimitCount > 0
                      ? context.warning
                      : context.textSecondaryColor,
                  bgColor: budgets.nearLimitCount > 0
                      ? context.warningBg
                      : context.inputBgColor,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Column(
              children: budgets.items.map((b) {
                final statusColor = _statusColor(context, b.status);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              b.category,
                              style: context.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: context.textPrimaryColor,
                              ),
                            ),
                            Text(
                              '${FinancialInsightFactCatalog.formatVnd(b.spent, locale: effectiveLocale)} / ${FinancialInsightFactCatalog.formatVnd(b.limit, locale: effectiveLocale)} (${FinancialInsightFactCatalog.formatPercent(b.usagePct)})',
                              style: context.textTheme.bodySmall?.copyWith(
                                color: context.textSecondaryColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.14),
                            borderRadius: AppRadius.chip,
                          ),
                          child: Text(
                            FinancialInsightFactCatalog.formatStatus(
                              b.status,
                              locale: effectiveLocale,
                            ),
                            textAlign: TextAlign.end,
                            style: context.textTheme.labelSmall?.copyWith(
                              color: statusColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ],

          // A5. Mục tiêu tài chính (nhãn ẩn danh Mục tiêu #n)
          if (goals.items.isNotEmpty) ...[
            Divider(height: 24, color: context.dividerColor),
            _buildSubHeading(
              context,
              icon: Icons.flag_outlined,
              title: isVi
                  ? 'Mục tiêu tài chính (đã ẩn danh)'
                  : 'Financial goals (anonymized)',
            ),
            const SizedBox(height: 6),
            _buildKeyValueRow(
              context,
              label: isVi
                  ? 'Tổng đóng góp ròng trong kỳ'
                  : 'Total net contribution',
              value: FinancialInsightFactCatalog.formatVnd(
                goals.totalNetContribution,
                locale: effectiveLocale,
              ),
            ),
            const SizedBox(height: 6),
            Column(
              children: goals.items.map((g) {
                final statusColor = _statusColor(context, g.status);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              g.label,
                              style: context.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: context.textPrimaryColor,
                              ),
                            ),
                            Text(
                              isVi
                                  ? 'Tiến độ ${FinancialInsightFactCatalog.formatPercent(g.progressPct)} • Còn ${g.daysRemaining} ngày'
                                  : 'Progress ${FinancialInsightFactCatalog.formatPercent(g.progressPct)} • ${g.daysRemaining} days left',
                              style: context.textTheme.bodySmall?.copyWith(
                                color: context.textSecondaryColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.14),
                            borderRadius: AppRadius.chip,
                          ),
                          child: Text(
                            FinancialInsightFactCatalog.formatStatus(
                              g.status,
                              locale: effectiveLocale,
                            ),
                            textAlign: TextAlign.end,
                            style: context.textTheme.labelSmall?.copyWith(
                              color: statusColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSummaryGrid(
    BuildContext context,
    InsightSummary summary,
    String effectiveLocale,
    bool isVi,
    bool isDark,
  ) {
    final savingsText = summary.savingsRate == null
        ? (isVi ? 'Chưa xác định' : 'N/A')
        : FinancialInsightFactCatalog.formatPercent(summary.savingsRate!);

    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _buildMetricTile(
                context,
                label: isVi ? 'Tổng thu' : 'Total income',
                value: FinancialInsightFactCatalog.formatVnd(
                  summary.totalIncome,
                  locale: effectiveLocale,
                ),
                valueColor: context.income,
                isDark: isDark,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildMetricTile(
                context,
                label: isVi ? 'Tổng chi' : 'Total expense',
                value: FinancialInsightFactCatalog.formatVnd(
                  summary.totalExpense,
                  locale: effectiveLocale,
                ),
                valueColor: context.expense,
                isDark: isDark,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _buildMetricTile(
                context,
                label: isVi ? 'Dòng tiền ròng' : 'Net cash flow',
                value: FinancialInsightFactCatalog.formatVnd(
                  summary.netCashFlow,
                  locale: effectiveLocale,
                ),
                valueColor: summary.netCashFlow >= 0
                    ? context.income
                    : context.expense,
                isDark: isDark,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildMetricTile(
                context,
                label: isVi ? 'Tỷ lệ tiết kiệm' : 'Savings rate',
                value: savingsText,
                valueColor: (summary.savingsRate ?? 0) >= 0
                    ? context.brandColor
                    : context.expense,
                isDark: isDark,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMetricTile(
    BuildContext context, {
    required String label,
    required String value,
    required Color valueColor,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceElevatedDark : AppColors.inputBgLight,
        borderRadius: AppRadius.chip,
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: context.textTheme.labelSmall?.copyWith(
              color: context.textSecondaryColor,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: context.textTheme.titleSmall?.copyWith(
              color: valueColor,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeltaChip(
    BuildContext context, {
    required String label,
    required double pct,
    required bool isExpense,
  }) {
    final isPositiveTrend = isExpense ? pct <= 0 : pct >= 0;
    final color = isPositiveTrend ? context.income : context.warning;
    final sign = pct > 0 ? '+' : '';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: AppRadius.chip,
      ),
      child: Text(
        '$label: $sign${FinancialInsightFactCatalog.formatPercent(pct)}',
        style: context.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildSubHeading(
    BuildContext context, {
    required IconData icon,
    required String title,
  }) {
    return Row(
      children: [
        Icon(icon, size: 17, color: context.brandColor),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            title,
            style: context.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: context.textPrimaryColor,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildKeyValueRow(
    BuildContext context, {
    required String label,
    required String value,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: context.textTheme.bodySmall?.copyWith(
                color: context.textSecondaryColor,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: context.textTheme.bodySmall?.copyWith(
                color: context.textPrimaryColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCountPill(
    BuildContext context, {
    required String label,
    required Color color,
    required Color bgColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: AppRadius.chip,
      ),
      child: Text(
        label,
        style: context.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  static String _timeBucketLabel(String bucket, bool isVi) {
    switch (bucket) {
      case 'morning':
        return isVi ? 'Sáng' : 'Morning';
      case 'afternoon':
        return isVi ? 'Chiều' : 'Afternoon';
      case 'evening':
        return isVi ? 'Tối' : 'Evening';
      case 'night':
        return isVi ? 'Khuya' : 'Night';
      default:
        return isVi ? 'Khác' : 'Other';
    }
  }

  static Color _statusColor(BuildContext context, String rawStatus) {
    switch (rawStatus.trim().toLowerCase()) {
      case 'over_budget':
      case 'exceeded':
      case 'overdue':
        return context.expense;
      case 'near_limit':
      case 'warning':
      case 'behind':
      case 'at_risk':
        return context.warning;
      default:
        return context.income;
    }
  }
}
