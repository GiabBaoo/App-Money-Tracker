import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../services/ai_insights/financial_insight_facts.dart';
import '../../../services/ai_insights/financial_insight_models.dart';
import '../../../services/language_service.dart';

/// Trạng thái hiển thị cho lớp B (AI Interpretation / Financial Insights).
enum FinancialInsightsUiPhase {
  idle,
  loading,
  result,
  reportError,
  unsupportedCurrency,
  unauthenticated,
}

/// Lớp B — Hiển thị phần nhận định tách biệt khỏi số liệu Facts.
///
/// Bao phủ đủ 12 trạng thái mục 4.4:
/// 1. Initial/Idle
/// 2. Loading
/// 3. Consent required
/// 4. API key required
/// 5. Local-only
/// 6. Cloud success
/// 7. Empty
/// 8. Offline
/// 9. Rate limited
/// 10. Error (timeout / unavailable / malformedResponse / reportError)
/// 11. Cancelled
/// 12. Unsupported currency / invalid report
class FinancialInsightsResultSection extends StatelessWidget {
  const FinancialInsightsResultSection({
    super.key,
    required this.phase,
    required this.periodDisplayLabel,
    required this.isLocalMode,
    required this.consentGranted,
    required this.hasStoredApiKey,
    required this.maskedApiKey,
    this.result,
    this.errorMessage,
    this.onCancelLoading,
    this.onOpenAiSettings,
    this.onGrantConsent,
    this.onRetry,
  });

  final FinancialInsightsUiPhase phase;
  final String periodDisplayLabel;
  final bool isLocalMode;
  final bool consentGranted;
  final bool hasStoredApiKey;
  final String maskedApiKey;
  final FinancialInsightResult? result;
  final String? errorMessage;
  final VoidCallback? onCancelLoading;
  final VoidCallback? onOpenAiSettings;
  final VoidCallback? onGrantConsent;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final isVi = LanguageScope.of(context).isVietnamese;
    final isDark = context.isDark;

    return Container(
      key: const Key('insights_result_section'),
      width: double.infinity,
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
          Row(
            children: [
              Icon(
                Icons.auto_awesome_rounded,
                size: 18,
                color: context.brandColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isVi
                      ? 'Nhận định & diễn giải tài chính'
                      : 'Financial insights & interpretation',
                  style: context.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: context.textPrimaryColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildPhaseBody(context, isVi, isDark),
          const SizedBox(height: 14),
          _buildAdvisoryDisclaimer(context, isVi),
        ],
      ),
    );
  }

  Widget _buildPhaseBody(BuildContext context, bool isVi, bool isDark) {
    switch (phase) {
      case FinancialInsightsUiPhase.unauthenticated:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_unauthenticated'),
          icon: Icons.lock_outline_rounded,
          color: context.warning,
          bgColor: context.warningBg,
          title: isVi ? 'Cần đăng nhập tài khoản' : 'Sign-in required',
          body: errorMessage ??
              (isVi
                  ? 'Vui lòng đăng nhập tài khoản hợp lệ để xem và phân tích dữ liệu tài chính của bạn.'
                  : 'Please sign in with a valid account to view and analyze your financial data.'),
        );

      case FinancialInsightsUiPhase.unsupportedCurrency:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_unsupported_currency'),
          icon: Icons.currency_exchange_rounded,
          color: context.expense,
          bgColor: context.expenseBg,
          title: isVi
              ? 'Tiền tệ hoặc báo cáo không được hỗ trợ'
              : 'Unsupported currency or invalid report',
          body: errorMessage ??
              (isVi
                  ? 'Tính năng phân tích tài chính hiện chỉ hỗ trợ tiền tệ VND và không tự động quy đổi ngoại tệ.'
                  : 'Financial Insights currently supports VND only and does not auto-convert other currencies.'),
        );

      case FinancialInsightsUiPhase.reportError:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_error'),
          icon: Icons.error_outline_rounded,
          color: context.expense,
          bgColor: context.expenseBg,
          title: isVi ? 'Không thể tải báo cáo kỳ này' : 'Could not load report',
          body: errorMessage ??
              (isVi
                  ? 'Không thể tổng hợp số liệu báo cáo lúc này. Vui lòng thử lại.'
                  : 'Could not compile report metrics right now. Please try again.'),
          action: onRetry == null
              ? null
              : OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(isVi ? 'Thử lại' : 'Retry'),
                ),
        );

      case FinancialInsightsUiPhase.idle:
        return _buildIdleCard(context, isVi, isDark);

      case FinancialInsightsUiPhase.loading:
        return _buildLoadingCard(context, isVi, isDark);

      case FinancialInsightsUiPhase.result:
        final res = result;
        if (res == null) {
          return _buildIdleCard(context, isVi, isDark);
        }
        return _buildResultContent(context, res, isVi, isDark);
    }
  }

  Widget _buildIdleCard(BuildContext context, bool isVi, bool isDark) {
    final String modeSummary;
    if (isLocalMode) {
      modeSummary = isVi
          ? 'Đang ở chế độ Local: bấm phân tích sẽ chạy quy tắc xác định trên thiết bị (không dùng Local Qwen và không gửi dữ liệu lên Google Gemini).'
          : 'Local mode is active: tapping Analyze runs deterministic rules on device (no Local Qwen and no Google Gemini cloud calls).';
    } else if (!consentGranted) {
      modeSummary = isVi
          ? 'Quyền gửi dữ liệu Cloud Gemini cho phân tích tài chính đang TẮT. Bạn có thể bật quyền phía trên hoặc bấm phân tích để xem phân tích tự động trên thiết bị (0 yêu cầu cloud).'
          : 'Google Gemini consent for Financial Insights is OFF. Enable consent above or tap Analyze to view on-device deterministic analysis (0 cloud requests).';
    } else if (!hasStoredApiKey) {
      modeSummary = isVi
          ? 'Chưa cấu hình Gemini API Key cá nhân ($maskedApiKey). Hãy cấu hình trong Cài đặt AI hoặc bấm phân tích để xem phân tích trên thiết bị.'
          : 'No personal Gemini API Key is configured ($maskedApiKey). Set up BYOK in AI Settings or tap Analyze to use on-device analysis.';
    } else {
      modeSummary = isVi
          ? 'Ứng dụng chỉ gửi số liệu tổng hợp đã ẩn danh lên Google Gemini khi bạn chủ động bấm nút phân tích.'
          : 'Only anonymized aggregated metrics are sent to Google Gemini when you explicitly tap Analyze.';
    }

    return Container(
      key: const Key('insights_state_idle'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceElevatedDark : AppColors.inputBgLight,
        borderRadius: AppRadius.chip,
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isVi
                ? 'Sẵn sàng phân tích cho kỳ $periodDisplayLabel'
                : 'Ready to analyze $periodDisplayLabel',
            style: context.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: context.textPrimaryColor,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            modeSummary,
            style: context.textTheme.bodySmall?.copyWith(
              color: context.textSecondaryColor,
              height: 1.45,
            ),
          ),
          if (!isLocalMode && !consentGranted && onGrantConsent != null) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('insights_idle_grant_consent_btn'),
              onPressed: onGrantConsent,
              icon: const Icon(Icons.verified_user_outlined, size: 16),
              label: Text(
                isVi
                    ? 'Bật quyền phân tích Gemini'
                    : 'Enable Gemini Insights consent',
              ),
            ),
          ],
          if (!isLocalMode && !hasStoredApiKey && onOpenAiSettings != null) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('insights_idle_open_ai_settings_btn'),
              onPressed: onOpenAiSettings,
              icon: const Icon(Icons.key_rounded, size: 16),
              label: Text(
                isVi ? 'Cấu hình API Key trong Cài đặt AI' : 'Open AI Settings',
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLoadingCard(BuildContext context, bool isVi, bool isDark) {
    final barColor = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.06);
    return Container(
      key: const Key('insights_loading_state'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceElevatedDark : AppColors.inputBgLight,
        borderRadius: AppRadius.chip,
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: context.brandColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isVi
                      ? 'Đang phân tích dữ liệu cho kỳ $periodDisplayLabel...'
                      : 'Analyzing data for $periodDisplayLabel...',
                  style: context.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: context.textPrimaryColor,
                  ),
                ),
              ),
              if (onCancelLoading != null)
                TextButton(
                  key: const Key('insights_cancel_loading_btn'),
                  onPressed: onCancelLoading,
                  child: Text(isVi ? 'Hủy' : 'Cancel'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            height: 12,
            width: double.infinity,
            decoration: BoxDecoration(
              color: barColor,
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          const SizedBox(height: 8),
          FractionallySizedBox(
            widthFactor: 0.72,
            child: Container(
              height: 12,
              decoration: BoxDecoration(
                color: barColor,
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResultContent(
    BuildContext context,
    FinancialInsightResult res,
    bool isVi,
    bool isDark,
  ) {
    final effectiveLocale = isVi ? 'vi' : 'en';

    // Trạng thái fail-closed đặc biệt không có insights
    if (res.status == FinancialInsightStatus.unsupportedCurrency) {
      return _buildNoticeCard(
        context,
        key: const Key('insights_state_unsupported_currency'),
        icon: Icons.currency_exchange_rounded,
        color: context.expense,
        bgColor: context.expenseBg,
        title: isVi ? 'Tiền tệ không được hỗ trợ' : 'Unsupported currency',
        body: res.userSafeMessage ??
            (isVi
                ? 'Tính năng phân tích tài chính hiện chỉ hỗ trợ tiền tệ VND.'
                : 'Financial Insights currently supports VND only.'),
      );
    }

    if (res.status == FinancialInsightStatus.unauthenticated) {
      return _buildNoticeCard(
        context,
        key: const Key('insights_state_unauthenticated'),
        icon: Icons.lock_outline_rounded,
        color: context.warning,
        bgColor: context.warningBg,
        title: isVi ? 'Cần đăng nhập tài khoản' : 'Sign-in required',
        body: res.userSafeMessage ??
            (isVi
                ? 'Không có phiên đăng nhập hợp lệ.'
                : 'No valid user session is active.'),
      );
    }

    if (res.status == FinancialInsightStatus.cancelled) {
      return _buildNoticeCard(
        context,
        key: const Key('insights_state_cancelled'),
        icon: Icons.cancel_outlined,
        color: context.textSecondaryColor,
        bgColor: context.inputBgColor,
        title: isVi ? 'Đã hủy yêu cầu phân tích' : 'Analysis cancelled',
        body: isVi
            ? 'Yêu cầu phân tích trước đó đã được hủy. Bạn có thể bấm phân tích lại bất cứ lúc nào.'
            : 'The previous analysis request was cancelled. You can run analysis again anytime.',
      );
    }

    final statusBanner = _buildStatusBanner(context, res, isVi);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Nhãn nguồn + thời điểm & kỳ phân tích
        _buildSourceMetaRow(context, res, effectiveLocale, isVi),
        if (statusBanner != null) ...[
          const SizedBox(height: 10),
          statusBanner,
        ],
        const SizedBox(height: 12),
        if (res.insights.isEmpty)
          _buildNoticeCard(
            context,
            key: const Key('insights_state_empty'),
            icon: Icons.inbox_outlined,
            color: context.info,
            bgColor: context.infoBg,
            title: isVi
                ? 'Chưa đủ dữ liệu để tạo nhận định'
                : 'Not enough data for insights',
            body: isVi
                ? 'Kỳ $periodDisplayLabel chưa có đủ giao dịch, ngân sách hoặc mục tiêu để tạo nhận định đáng tin cậy.'
                : '$periodDisplayLabel does not yet have enough transactions, budgets, or goals to produce reliable insights.',
          )
        else
          Column(
            children: [
              for (var i = 0; i < res.insights.length; i++) ...[
                _buildInsightCard(
                  context,
                  item: res.insights[i],
                  isVi: isVi,
                  isDark: isDark,
                ),
                if (i < res.insights.length - 1) const SizedBox(height: 10),
              ],
            ],
          ),
      ],
    );
  }

  Widget _buildSourceMetaRow(
    BuildContext context,
    FinancialInsightResult res,
    String effectiveLocale,
    bool isVi,
  ) {
    final source = res.source;
    final isCloud = source == FinancialInsightSource.cloudGemini;
    final sourceLabel =
        source?.displayLabel(locale: effectiveLocale) ??
        (isVi ? 'Không xác định nguồn' : 'Unknown source');
    final badgeColor = isCloud ? context.brandColor : context.info;
    final badgeBg = isCloud
        ? context.brandColor.withValues(alpha: context.isDark ? 0.22 : 0.12)
        : context.infoBg;
    final timeStr = _formatTimestamp(res.generatedAt, effectiveLocale);

    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          key: Key(isCloud ? 'insights_source_cloud' : 'insights_source_local'),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: badgeBg,
            borderRadius: AppRadius.chip,
            border: Border.all(color: badgeColor.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isCloud ? Icons.cloud_done_outlined : Icons.memory_rounded,
                size: 14,
                color: badgeColor,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  sourceLabel,
                  style: context.textTheme.labelSmall?.copyWith(
                    color: badgeColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        Text(
          isVi
              ? 'Kỳ: $periodDisplayLabel • $timeStr'
              : 'Period: $periodDisplayLabel • $timeStr',
          style: context.textTheme.labelSmall?.copyWith(
            color: context.textSecondaryColor,
          ),
        ),
        if (res.isFromCache)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: context.inputBgColor,
              borderRadius: AppRadius.chip,
            ),
            child: Text(
              isVi ? 'Từ bộ nhớ tạm' : 'Cached',
              style: context.textTheme.labelSmall?.copyWith(
                color: context.textMutedColor,
                fontSize: 10.5,
              ),
            ),
          ),
      ],
    );
  }

  Widget? _buildStatusBanner(
    BuildContext context,
    FinancialInsightResult res,
    bool isVi,
  ) {
    switch (res.status) {
      case FinancialInsightStatus.cloudSuccess:
        return null;

      case FinancialInsightStatus.localInsights:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_local_only'),
          icon: Icons.devices_other_rounded,
          color: context.info,
          bgColor: context.infoBg,
          title: isVi
              ? 'Chế độ phân tích trên thiết bị'
              : 'On-device analysis mode',
          body: isVi
              ? 'Lý do: Ứng dụng đang ở chế độ Local nên chạy quy tắc tất định trên thiết bị (không dùng Local Qwen và không gọi Google Gemini).'
              : 'Reason: Local mode is active, so deterministic on-device rules were used (no Local Qwen and no Google Gemini requests).',
        );

      case FinancialInsightStatus.consentRequired:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_consent_required'),
          icon: Icons.privacy_tip_outlined,
          color: context.warning,
          bgColor: context.warningBg,
          title: isVi
              ? 'Chưa bật quyền gửi dữ liệu Gemini'
              : 'Gemini consent required',
          body: isVi
              ? 'Lý do dùng phân tích trên thiết bị: Bạn chưa cấp (hoặc đã thu hồi) quyền gửi dữ liệu cho Phân tích tài chính AI. Không có dữ liệu nào được gửi lên cloud.'
              : 'Reason for on-device fallback: Cloud consent for Financial Insights is off or revoked. No data was sent to Google Gemini.',
          action: onGrantConsent == null
              ? null
              : OutlinedButton.icon(
                  key: const Key('insights_grant_consent_btn'),
                  onPressed: onGrantConsent,
                  icon: const Icon(Icons.verified_user_outlined, size: 16),
                  label: Text(
                    isVi
                        ? 'Bật quyền phân tích Gemini'
                        : 'Enable Gemini consent',
                  ),
                ),
        );

      case FinancialInsightStatus.apiKeyRequired:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_api_key_required'),
          icon: Icons.vpn_key_outlined,
          color: context.warning,
          bgColor: context.warningBg,
          title: isVi ? 'Chưa có Gemini API Key cá nhân' : 'API key required',
          body: isVi
              ? 'Lý do dùng phân tích trên thiết bị: Tài khoản hiện tại chưa cấu hình BYOK Gemini API Key ($maskedApiKey).'
              : 'Reason for on-device fallback: No personal BYOK Gemini API key is configured for this account ($maskedApiKey).',
          action: onOpenAiSettings == null
              ? null
              : OutlinedButton.icon(
                  key: const Key('insights_open_ai_settings_btn'),
                  onPressed: onOpenAiSettings,
                  icon: const Icon(Icons.settings_outlined, size: 16),
                  label: Text(
                    isVi ? 'Mở Cài đặt AI' : 'Open AI Settings',
                  ),
                ),
        );

      case FinancialInsightStatus.offline:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_offline'),
          icon: Icons.wifi_off_rounded,
          color: context.warning,
          bgColor: context.warningBg,
          title: isVi
              ? 'Không có kết nối mạng'
              : 'Offline — showing on-device fallback',
          body: isVi
              ? 'Lý do dùng phân tích trên thiết bị: Thiết bị đang ngoại tuyến hoặc không thể kết nối tới Google Gemini.'
              : 'Reason for on-device fallback: Device is offline or cannot reach Google Gemini.',
        );

      case FinancialInsightStatus.rateLimited:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_rate_limited'),
          icon: Icons.speed_rounded,
          color: context.warning,
          bgColor: context.warningBg,
          title: isVi
              ? 'Đã chạm giới hạn truy vấn Gemini'
              : 'Gemini rate limit reached',
          body: isVi
              ? 'Lý do dùng phân tích trên thiết bị: API Key tạm thời vượt hạn mức (429). Ứng dụng không tự lặp lại yêu cầu; bạn có thể thử lại sau ít phút.'
              : 'Reason for on-device fallback: Your API key hit its temporary rate limit (429). Automatic retries are paused; please try again later.',
        );

      case FinancialInsightStatus.timeout:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_error'),
          icon: Icons.hourglass_disabled_rounded,
          color: context.warning,
          bgColor: context.warningBg,
          title: isVi
              ? 'Kết nối Gemini quá thời gian chờ'
              : 'Gemini request timed out',
          body: isVi
              ? 'Lý do dùng phân tích trên thiết bị: Dịch vụ cloud phản hồi quá lâu nên hiển thị phân tích dự phòng trên thiết bị.'
              : 'Reason for on-device fallback: The cloud request timed out, so deterministic on-device insights are shown instead.',
        );

      case FinancialInsightStatus.malformedResponse:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_error'),
          icon: Icons.shield_outlined,
          color: context.warning,
          bgColor: context.warningBg,
          title: isVi
              ? 'Phản hồi Gemini không đạt kiểm định'
              : 'Gemini response failed validation',
          body: isVi
              ? 'Lý do dùng phân tích trên thiết bị: Phản hồi cloud không khớp định dạng hoặc chứa số liệu chưa xác minh nên đã bị chặn để đảm bảo độ chính xác.'
              : 'Reason for on-device fallback: The cloud response failed schema or anti-hallucination checks and was blocked for safety.',
        );

      case FinancialInsightStatus.unavailable:
        return _buildNoticeCard(
          context,
          key: const Key('insights_state_error'),
          icon: Icons.cloud_off_rounded,
          color: context.expense,
          bgColor: context.expenseBg,
          title: isVi
              ? 'Dịch vụ Gemini tạm thời không khả dụng'
              : 'Gemini temporarily unavailable',
          body: isVi
              ? 'Lý do dùng phân tích trên thiết bị: ${res.userSafeMessage ?? 'Không thể kết nối dịch vụ cloud lúc này.'}'
              : 'Reason for on-device fallback: Could not complete the Gemini request right now. Please check your connection or AI Settings.',
        );

      case FinancialInsightStatus.cancelled:
      case FinancialInsightStatus.unauthenticated:
      case FinancialInsightStatus.unsupportedCurrency:
        return null;
    }
  }

  Widget _buildInsightCard(
    BuildContext context, {
    required FinancialInsightItem item,
    required bool isVi,
    required bool isDark,
  }) {
    final accent = _severityColor(context, item.severity);
    final icon = _severityIcon(item.severity);

    return Container(
      key: Key('insight_item_${item.id}'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceElevatedDark : AppColors.surfaceLight,
        borderRadius: AppRadius.chip,
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.45 : 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  item.renderedTitle,
                  style: context.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: context.textPrimaryColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _buildTag(
                context,
                label: _typeLabel(item.type, isVi),
                color: accent,
                bgColor: accent.withValues(alpha: 0.12),
              ),
              _buildTag(
                context,
                label: _confidenceLabel(item.confidence, isVi),
                color: context.textSecondaryColor,
                bgColor: context.inputBgColor,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            item.renderedBody,
            style: context.textTheme.bodyMedium?.copyWith(
              color: context.textPrimaryColor,
              height: 1.45,
            ),
          ),
          if (item.renderedRecommendation.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: isDark ? 0.14 : 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lightbulb_outline_rounded, size: 16, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      item.renderedRecommendation,
                      style: context.textTheme.bodySmall?.copyWith(
                        color: context.textPrimaryColor,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (item.resolvedFacts.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              isVi ? 'Dựa trên các chỉ số:' : 'Based on metrics:',
              style: context.textTheme.labelSmall?.copyWith(
                color: context.textMutedColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 6,
              runSpacing: 5,
              children: item.resolvedFacts.entries.map((entry) {
                final label = _humanFactLabel(entry.key, isVi);
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: context.inputBgColor,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: context.borderColor),
                  ),
                  child: Text(
                    '$label: ${entry.value.formattedValue}',
                    style: context.textTheme.labelSmall?.copyWith(
                      color: context.textSecondaryColor,
                      fontSize: 11,
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNoticeCard(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required Color color,
    required Color bgColor,
    required String title,
    required String body,
    Widget? action,
  }) {
    return Container(
      key: key,
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: AppRadius.chip,
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: context.textTheme.titleSmall?.copyWith(
                    color: context.textPrimaryColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            body,
            style: context.textTheme.bodySmall?.copyWith(
              color: context.textPrimaryColor,
              height: 1.4,
            ),
          ),
          if (action != null) ...[
            const SizedBox(height: 10),
            action,
          ],
        ],
      ),
    );
  }

  Widget _buildTag(
    BuildContext context, {
    required String label,
    required Color color,
    required Color bgColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: context.textTheme.labelSmall?.copyWith(
          color: color,
          fontWeight: FontWeight.w600,
          fontSize: 11,
        ),
      ),
    );
  }

  Widget _buildAdvisoryDisclaimer(BuildContext context, bool isVi) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: context.inputBgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        isVi
            ? 'Lưu ý: Nhận định chỉ mang tính tham khảo dựa trên dữ liệu đã ghi chép, không thay thế tư vấn tài chính chuyên nghiệp và không cam kết kết quả tài chính.'
            : 'Note: Insights are informational only based on recorded figures, do not replace licensed financial advice, and carry no financial guarantees.',
        style: context.textTheme.bodySmall?.copyWith(
          color: context.textMutedColor,
          fontSize: 11.5,
          height: 1.35,
        ),
      ),
    );
  }

  static Color _severityColor(
    BuildContext context,
    FinancialInsightSeverity severity,
  ) {
    switch (severity) {
      case FinancialInsightSeverity.positive:
        return context.income;
      case FinancialInsightSeverity.warning:
        return context.warning;
      case FinancialInsightSeverity.info:
        return context.info;
    }
  }

  static IconData _severityIcon(FinancialInsightSeverity severity) {
    switch (severity) {
      case FinancialInsightSeverity.positive:
        return Icons.check_circle_outline_rounded;
      case FinancialInsightSeverity.warning:
        return Icons.warning_amber_rounded;
      case FinancialInsightSeverity.info:
        return Icons.info_outline_rounded;
    }
  }

  static String _typeLabel(FinancialInsightType type, bool isVi) {
    switch (type) {
      case FinancialInsightType.spendingPattern:
        return isVi ? 'Mẫu chi tiêu' : 'Spending pattern';
      case FinancialInsightType.positiveHabit:
        return isVi ? 'Thói quen tốt' : 'Positive habit';
      case FinancialInsightType.risk:
        return isVi ? 'Cảnh báo rủi ro' : 'Risk';
      case FinancialInsightType.savingOpportunity:
        return isVi ? 'Cơ hội tiết kiệm' : 'Saving opportunity';
      case FinancialInsightType.trend:
        return isVi ? 'Xu hướng' : 'Trend';
    }
  }

  static String _confidenceLabel(
    FinancialInsightConfidence confidence,
    bool isVi,
  ) {
    switch (confidence) {
      case FinancialInsightConfidence.high:
        return isVi ? 'Độ rõ dữ liệu: Cao' : 'Data clarity: High';
      case FinancialInsightConfidence.medium:
        return isVi ? 'Độ rõ dữ liệu: Trung bình' : 'Data clarity: Medium';
      case FinancialInsightConfidence.low:
        return isVi ? 'Độ rõ dữ liệu: Thấp' : 'Data clarity: Low';
    }
  }

  static String _formatTimestamp(DateTime dt, String locale) {
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final datePart = FinancialInsightFactCatalog.formatDate(dt, locale: locale);
    return '$hh:$mm • $datePart';
  }

  static String _humanFactLabel(String ref, bool isVi) {
    switch (ref) {
      case 'summary.totalIncome':
        return isVi ? 'Tổng thu' : 'Total income';
      case 'summary.totalExpense':
        return isVi ? 'Tổng chi' : 'Total expense';
      case 'summary.netCashFlow':
        return isVi ? 'Dòng tiền ròng' : 'Net cash flow';
      case 'summary.savingsRate':
        return isVi ? 'Tỷ lệ tiết kiệm' : 'Savings rate';
      case 'summary.expenseChangePct':
        return isVi ? 'Biến động chi' : 'Expense change';
      case 'summary.incomeChangePct':
        return isVi ? 'Biến động thu' : 'Income change';
      case 'behavior.dailyAverageExpense':
        return isVi ? 'Chi TB/ngày' : 'Daily avg';
      case 'behavior.noSpendDays':
        return isVi ? 'Ngày không chi' : 'No-spend days';
      case 'behavior.weekendExpenseSharePct':
        return isVi ? 'Tỷ trọng cuối tuần' : 'Weekend share';
      case 'behavior.averageExpenseTransaction':
        return isVi ? 'TB mỗi giao dịch chi' : 'Avg expense tx';
      case 'period.elapsedDays':
        return isVi ? 'Số ngày đã qua' : 'Elapsed days';
      case 'budgets.overBudgetCount':
        return isVi ? 'Ngân sách vượt mức' : 'Over-budget count';
      case 'budgets.nearLimitCount':
        return isVi ? 'Ngân sách gần mức' : 'Near-limit count';
      case 'goals.totalNetContribution':
        return isVi ? 'Đóng góp mục tiêu' : 'Goal contribution';
      default:
        if (ref.startsWith('categories.expense[')) {
          if (ref.endsWith('.name')) return isVi ? 'Danh mục' : 'Category';
          if (ref.endsWith('.sharePct')) return isVi ? 'Tỷ trọng' : 'Share';
          if (ref.endsWith('.amount')) return isVi ? 'Số tiền' : 'Amount';
        }
        if (ref.startsWith('budgets.items[')) {
          if (ref.endsWith('.category')) return isVi ? 'Ngân sách' : 'Budget';
          if (ref.endsWith('.spent')) return isVi ? 'Đã chi' : 'Spent';
          if (ref.endsWith('.limit')) return isVi ? 'Hạn mức' : 'Limit';
          if (ref.endsWith('.usagePct')) return isVi ? 'Mức dùng' : 'Usage';
        }
        if (ref.startsWith('goals.items[')) {
          if (ref.endsWith('.label')) return isVi ? 'Mục tiêu' : 'Goal';
          if (ref.endsWith('.progressPct')) return isVi ? 'Tiến độ' : 'Progress';
        }
        return ref;
    }
  }
}
