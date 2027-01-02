import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_theme.dart';
import '../../../services/language_service.dart';
import '../../../widgets/animated_scale_button.dart';

/// Thẻ lối vào AI Financial Insights hiển thị trong [StatisticsScreen].
///
/// Chỉ điều hướng sang màn hình chi tiết, không tự gọi mạng hay Cloud AI.
class FinancialInsightsEntryCard extends StatelessWidget {
  const FinancialInsightsEntryCard({
    super.key,
    required this.onTap,
  });

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isVi = LanguageScope.of(context).isVietnamese;
    final isDark = context.isDark;
    final accent = context.brandColor;

    final title = isVi ? 'Phân tích tài chính AI' : 'AI Financial Insights';
    final subtitle = isVi
        ? 'Xem số liệu tổng hợp theo tháng và tạo nhận định khi bạn bấm phân tích.'
        : 'Review monthly facts and generate insights only when you tap Analyze.';
    final ctaLabel = isVi ? 'Mở phân tích' : 'Open insights';

    return Semantics(
      button: true,
      label: '$title. $subtitle',
      child: AnimatedScaleButton(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          key: const Key('statistics_financial_insights_entry_card'),
          margin: const EdgeInsets.only(bottom: 16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.cardBg,
            borderRadius: AppRadius.card,
            border: Border.all(
              color: accent.withValues(alpha: isDark ? 0.42 : 0.28),
              width: 1.2,
            ),
            boxShadow: AppShadows.card(isDark),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: isDark ? 0.2 : 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  Icons.auto_awesome_rounded,
                  color: accent,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: context.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: context.textPrimaryColor,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: accent,
                          size: 20,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: context.textTheme.bodySmall?.copyWith(
                        color: context.textSecondaryColor,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: isDark ? 0.2 : 0.1),
                        borderRadius: AppRadius.chip,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.insights_rounded,
                            size: 14,
                            color: accent,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              ctaLabel,
                              style: context.textTheme.labelSmall?.copyWith(
                                color: accent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
