import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/errors/business_exception.dart';
import '../../core/session/session_manager.dart';
import '../../core/theme/app_theme.dart';
import '../../models/financial_report.dart';
import '../../services/ai_config_service.dart';
import '../../services/ai_insights/deterministic_local_insight_provider.dart';
import '../../services/ai_insights/financial_insight_context.dart';
import '../../services/ai_insights/financial_insight_facts.dart';
import '../../services/ai_insights/financial_insight_models.dart';
import '../../services/ai_insights/financial_insight_service.dart';
import '../../services/ai_log_sanitizer.dart';
import '../../services/cloud_ai_consent_service.dart';
import '../../services/financial_report_builder.dart';
import '../../services/financial_report_loader.dart';
import '../../services/gemini_transport.dart';
import '../../services/language_service.dart';
import '../../utils/page_transitions.dart';
import '../../widgets/mono_bottom_sheet.dart';
import '../../widgets/top_toast.dart';
import '../settings/ai_settings_screen.dart';
import '../settings/privacy_policy_screen.dart';
import 'widgets/financial_insights_facts_section.dart';
import 'widgets/financial_insights_result_section.dart';

/// Các kỳ báo cáo MVP hỗ trợ chọn trực tiếp trên màn hình Financial Insights.
enum FinancialInsightPeriodOption {
  thisMonth,
  lastMonth,
}

/// Màn hình chi tiết AI Financial Insights (Phase 4.6).
///
/// Hợp đồng bảo mật & trải nghiệm:
/// - Chỉ nạp báo cáo local khi mở màn / đổi kỳ; KHÔNG tự gọi cloud AI.
/// - Chỉ gọi [FinancialInsightService.generateInsights] khi người dùng bấm nút phân tích.
/// - Tách rõ lớp Facts deterministic ([FinancialInsightsFactsSection]) và lớp nhận định AI ([FinancialInsightsResultSection]).
/// - Thu hồi consent, đổi kỳ, hoặc logout/đổi tài khoản lập tức hủy request đang chạy và bỏ qua kết quả cũ.
class FinancialInsightsScreen extends StatefulWidget {
  const FinancialInsightsScreen({
    super.key,
    this.reportLoader,
    this.insightService,
    this.configService,
    this.consentService,
    this.sessionManager,
    this.nowProvider,
    this.initialCustomRange,
    this.onOpenAiSettings,
    this.onOpenPrivacyPolicy,
  });

  final FinancialReportLoader? reportLoader;
  final FinancialInsightService? insightService;
  final AiConfigService? configService;
  final CloudAiConsentService? consentService;
  final SessionManager? sessionManager;
  final DateTime Function()? nowProvider;

  /// Hỗ trợ truyền khoảng ngày tùy chỉnh (kể cả kỳ nhiều tháng) để hiển thị
  /// đúng thông báo giới hạn ngân sách nhiều tháng theo mục 4.1.
  final DateTimeRange? initialCustomRange;

  final VoidCallback? onOpenAiSettings;
  final VoidCallback? onOpenPrivacyPolicy;

  @override
  State<FinancialInsightsScreen> createState() =>
      _FinancialInsightsScreenState();
}

class _FinancialInsightsScreenState extends State<FinancialInsightsScreen> {
  late final FinancialReportLoader _reportLoader =
      widget.reportLoader ?? FinancialReportLoader();
  late final AiConfigService _configService =
      widget.configService ?? AiConfigService();
  late final CloudAiConsentService _consentService =
      widget.consentService ?? CloudAiConsentService();
  late final SessionManager _sessionManager =
      widget.sessionManager ?? SessionManager.instance;
  late final FinancialInsightService _insightService;
  late final bool _ownsInsightService;

  final DeterministicLocalInsightProvider _localFallbackProvider =
      const DeterministicLocalInsightProvider();

  StreamSubscription<SessionSnapshot?>? _sessionSub;
  GeminiCancellationToken? _activeToken;

  FinancialInsightPeriodOption _selectedPeriod =
      FinancialInsightPeriodOption.thisMonth;
  DateTimeRange? _activeCustomRange;

  bool _isLoadingReport = true;
  bool _isAnalyzing = false;
  bool _isUpdatingConsent = false;
  bool _isPrivacySheetOpen = false;

  bool _consentGranted = false;
  bool _isLocalMode = true;
  bool _hasStoredApiKey = false;
  String _maskedApiKey = 'Chưa cấu hình API Key';

  FinancialReport? _report;
  FinancialInsightContext? _insightContext;
  FinancialInsightResult? _result;
  FinancialInsightsUiPhase _uiPhase = FinancialInsightsUiPhase.idle;
  String? _errorMessage;

  int _reportLoadSeq = 0;
  int _insightRequestSeq = 0;
  bool _lastKnownIsVi = true;

  @override
  void initState() {
    super.initState();
    _ownsInsightService = widget.insightService == null;
    _insightService =
        widget.insightService ??
        FinancialInsightService(
          configService: _configService,
          consentService: _consentService,
          sessionManager: _sessionManager,
        );
    _activeCustomRange = widget.initialCustomRange;

    _sessionSub = _sessionManager.changes.listen(_onSessionChanged);
    _consentService.addListener(_onConsentChanged);
    _configService.addListener(_onConfigChanged);

    unawaited(_initializeScreen());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _lastKnownIsVi = LanguageScope.of(context).isVietnamese;
  }

  @override
  void dispose() {
    _cancelActiveAnalysis();
    _sessionSub?.cancel();
    _sessionSub = null;
    _consentService.removeListener(_onConsentChanged);
    _configService.removeListener(_onConfigChanged);
    if (_ownsInsightService) {
      _insightService.dispose();
    }
    super.dispose();
  }

  DateTime _now() => widget.nowProvider?.call() ?? DateTime.now();

  String _currentLocale(BuildContext context) =>
      LanguageScope.of(context).isVietnamese ? 'vi' : 'en';

  String _currentLocaleWithoutContext() => _lastKnownIsVi ? 'vi' : 'en';

  Future<void> _initializeScreen() async {
    await _refreshGovernanceState();
    await _loadReportForCurrentPeriod();
  }

  Future<void> _refreshGovernanceState() async {
    await _configService.init();
    final granted = await _consentService.isGranted(
      CloudAiFeature.financialInsights,
    );
    if (!mounted) return;
    setState(() {
      _isLocalMode = _configService.isLocalAi;
      _hasStoredApiKey = _configService.hasStoredKeyForCurrentUser;
      _maskedApiKey = _configService.getMaskedApiKey();
      _consentGranted = granted;
    });
  }

  void _onSessionChanged(SessionSnapshot? _) {
    _cancelActiveAnalysis();
    _reportLoadSeq++;
    _insightRequestSeq++;

    if (!mounted) return;
    setState(() {
      _report = null;
      _insightContext = null;
      _result = null;
      _isAnalyzing = false;
      _errorMessage = null;
      _consentGranted = false;
      _hasStoredApiKey = false;
      _maskedApiKey = _configService.getMaskedApiKey();
      _uiPhase = _sessionManager.uidOrNull == null
          ? FinancialInsightsUiPhase.unauthenticated
          : FinancialInsightsUiPhase.idle;
      _isLoadingReport = _sessionManager.uidOrNull != null;
    });

    unawaited(_initializeScreen());
  }

  void _onConsentChanged() {
    final snapshotGranted = _consentService.isGrantedInSnapshot(
      CloudAiFeature.financialInsights,
    );
    if (!mounted) return;

    if (!snapshotGranted) {
      final wasCloudOrAnalyzing =
          _isAnalyzing || (_result?.isCloudSuccess ?? false);
      _cancelActiveAnalysis();
      _insightRequestSeq++;

      setState(() {
        _consentGranted = false;
        _isAnalyzing = false;
        if (wasCloudOrAnalyzing && _insightContext != null) {
          final locale = _currentLocaleWithoutContext();
          final localItems = _localFallbackProvider.generate(
            context: _insightContext!,
            locale: locale,
          );
          _result = FinancialInsightResult(
            status: FinancialInsightStatus.consentRequired,
            source: FinancialInsightSource.localDeterministic,
            context: _insightContext!,
            insights: localItems,
            locale: locale,
            generatedAt: _now(),
            isFromCache: false,
            usedFallback: true,
          );
          _uiPhase = FinancialInsightsUiPhase.result;
        } else if (_result?.isCloudSuccess ?? false) {
          _result = null;
          _uiPhase = FinancialInsightsUiPhase.idle;
        }
      });
    } else {
      setState(() {
        _consentGranted = true;
      });
    }
  }

  void _onConfigChanged() {
    if (!mounted) return;
    final nextIsLocal = _configService.isLocalAi;
    if (nextIsLocal && _isAnalyzing) {
      _cancelActiveAnalysis();
      _insightRequestSeq++;
    }
    setState(() {
      _isLocalMode = nextIsLocal;
      _hasStoredApiKey = _configService.hasStoredKeyForCurrentUser;
      _maskedApiKey = _configService.getMaskedApiKey();
      if (nextIsLocal && _isAnalyzing) {
        _isAnalyzing = false;
        _uiPhase = FinancialInsightsUiPhase.idle;
      }
    });
  }

  void _cancelActiveAnalysis() {
    final token = _activeToken;
    _activeToken = null;
    token?.cancel();
  }

  ({int year, int month}) _resolveSelectedYearMonth() {
    final now = _now();
    if (_selectedPeriod == FinancialInsightPeriodOption.thisMonth) {
      return (year: now.year, month: now.month);
    }
    final prev = DateTime(now.year, now.month - 1, 1);
    return (year: prev.year, month: prev.month);
  }

  String _periodDisplayLabel(bool isVi) {
    final custom = _activeCustomRange;
    final locale = isVi ? 'vi' : 'en';
    if (custom != null) {
      return '${FinancialInsightFactCatalog.formatDate(custom.start, locale: locale)}'
          ' – '
          '${FinancialInsightFactCatalog.formatDate(custom.end, locale: locale)}';
    }
    final ym = _resolveSelectedYearMonth();
    final monthStr = '${ym.month.toString().padLeft(2, '0')}/${ym.year}';
    if (_selectedPeriod == FinancialInsightPeriodOption.thisMonth) {
      return isVi ? 'Tháng này ($monthStr)' : 'This month ($monthStr)';
    }
    return isVi ? 'Tháng trước ($monthStr)' : 'Last month ($monthStr)';
  }

  Future<void> _loadReportForCurrentPeriod() async {
    final seq = ++_reportLoadSeq;
    final uid = _sessionManager.uidOrNull;
    final epoch = _sessionManager.epoch;

    if (uid == null) {
      if (!mounted) return;
      setState(() {
        _isLoadingReport = false;
        _report = null;
        _insightContext = null;
        _result = null;
        _uiPhase = FinancialInsightsUiPhase.unauthenticated;
        _errorMessage = null;
      });
      return;
    }

    if (mounted) {
      setState(() {
        _isLoadingReport = true;
        _errorMessage = null;
      });
    }

    try {
      final FinancialReport loaded;
      final custom = _activeCustomRange;
      if (custom != null) {
        loaded = await _reportLoader.loadRange(
          start: custom.start,
          end: custom.end,
          now: _now(),
        );
      } else {
        final ym = _resolveSelectedYearMonth();
        loaded = await _reportLoader.loadMonth(year: ym.year, month: ym.month);
      }

      if (!mounted ||
          seq != _reportLoadSeq ||
          !_sessionManager.isStillValid(epoch, uid)) {
        return;
      }

      final ctx = FinancialInsightContext.fromReport(loaded);
      setState(() {
        _isLoadingReport = false;
        _report = loaded;
        _insightContext = ctx;
        _errorMessage = null;
        if (_uiPhase != FinancialInsightsUiPhase.result) {
          _uiPhase = FinancialInsightsUiPhase.idle;
        }
      });
    } on BusinessException catch (e) {
      if (!mounted ||
          seq != _reportLoadSeq ||
          !_sessionManager.isStillValid(epoch, uid)) {
        return;
      }
      setState(() {
        _isLoadingReport = false;
        _report = null;
        _insightContext = null;
        _result = null;
        _uiPhase = e.code == BusinessErrorCode.unauthenticated
            ? FinancialInsightsUiPhase.unauthenticated
            : FinancialInsightsUiPhase.reportError;
        _errorMessage = null;
      });
    } on UnsupportedInsightCurrencyException {
      if (!mounted ||
          seq != _reportLoadSeq ||
          !_sessionManager.isStillValid(epoch, uid)) {
        return;
      }
      setState(() {
        _isLoadingReport = false;
        _report = null;
        _insightContext = null;
        _result = null;
        _uiPhase = FinancialInsightsUiPhase.unsupportedCurrency;
        _errorMessage = null;
      });
    } on ReportCurrencyValidationException {
      if (!mounted ||
          seq != _reportLoadSeq ||
          !_sessionManager.isStillValid(epoch, uid)) {
        return;
      }
      setState(() {
        _isLoadingReport = false;
        _report = null;
        _insightContext = null;
        _result = null;
        _uiPhase = FinancialInsightsUiPhase.unsupportedCurrency;
        _errorMessage = null;
      });
    } on UnsupportedError {
      if (!mounted ||
          seq != _reportLoadSeq ||
          !_sessionManager.isStillValid(epoch, uid)) {
        return;
      }
      setState(() {
        _isLoadingReport = false;
        _report = null;
        _insightContext = null;
        _result = null;
        _uiPhase = FinancialInsightsUiPhase.unsupportedCurrency;
        _errorMessage = null;
      });
    } catch (_) {
      AiLogSanitizer.logRedacted(
        operation: 'financial_insights_load_report',
        errorKind: AiErrorKind.unknown,
      );
      if (!mounted ||
          seq != _reportLoadSeq ||
          !_sessionManager.isStillValid(epoch, uid)) {
        return;
      }
      setState(() {
        _isLoadingReport = false;
        _report = null;
        _insightContext = null;
        _result = null;
        _uiPhase = FinancialInsightsUiPhase.reportError;
        _errorMessage = null;
      });
    }
  }

  void _selectPeriod(FinancialInsightPeriodOption option) {
    if (_activeCustomRange == null && _selectedPeriod == option) return;
    HapticFeedback.selectionClick();
    _cancelActiveAnalysis();
    _insightRequestSeq++;
    setState(() {
      _selectedPeriod = option;
      _activeCustomRange = null;
      _isAnalyzing = false;
      _result = null;
      _uiPhase = FinancialInsightsUiPhase.idle;
      _errorMessage = null;
    });
    unawaited(_loadReportForCurrentPeriod());
  }

  Future<void> _runAnalysis({bool bypassCache = false}) async {
    if (_isAnalyzing || _isLoadingReport) return;

    final ctx = _insightContext;
    final report = _report;
    final uid = _sessionManager.uidOrNull;
    final epoch = _sessionManager.epoch;
    if (ctx == null || report == null || uid == null) return;

    final locale = _currentLocale(context);
    final reqSeq = ++_insightRequestSeq;
    _cancelActiveAnalysis();
    final token = GeminiCancellationToken();
    _activeToken = token;

    setState(() {
      _isAnalyzing = true;
      _uiPhase = FinancialInsightsUiPhase.loading;
      _errorMessage = null;
    });

    try {
      final result = await _insightService.generateInsights(
        context: ctx,
        uid: uid,
        locale: locale,
        dataVersion: report.metadata.dataVersion,
        cancellationToken: token,
        bypassCache: bypassCache,
      );

      if (!mounted ||
          reqSeq != _insightRequestSeq ||
          !_sessionManager.isStillValid(epoch, uid)) {
        return;
      }

      if (identical(_activeToken, token)) {
        _activeToken = null;
      }

      setState(() {
        _isAnalyzing = false;
        _result = result;
        _uiPhase = FinancialInsightsUiPhase.result;
      });
    } catch (_) {
      AiLogSanitizer.logRedacted(
        operation: 'financial_insights_ui_run',
        errorKind: AiErrorKind.unknown,
      );
      if (!mounted ||
          reqSeq != _insightRequestSeq ||
          !_sessionManager.isStillValid(epoch, uid)) {
        return;
      }
      if (identical(_activeToken, token)) {
        _activeToken = null;
      }
      setState(() {
        _isAnalyzing = false;
        _uiPhase = FinancialInsightsUiPhase.reportError;
        _errorMessage = AiLogSanitizer.userSafeErrorMessage(
          AiErrorKind.unknown,
        );
      });
    }
  }

  void _handleManualCancel() {
    if (!_isAnalyzing) return;
    _cancelActiveAnalysis();
    _insightRequestSeq++;
    final ctx = _insightContext;
    final locale = _currentLocale(context);
    setState(() {
      _isAnalyzing = false;
      if (ctx != null) {
        _result = FinancialInsightResult(
          status: FinancialInsightStatus.cancelled,
          source: null,
          context: ctx,
          insights: const <FinancialInsightItem>[],
          locale: locale,
          generatedAt: _now(),
        );
        _uiPhase = FinancialInsightsUiPhase.result;
      } else {
        _uiPhase = FinancialInsightsUiPhase.idle;
      }
    });
  }

  Future<void> _toggleConsent(bool enable) async {
    if (_isUpdatingConsent) return;
    final isVi = LanguageScope.of(context).isVietnamese;
    setState(() => _isUpdatingConsent = true);
    try {
      if (enable) {
        await _consentService.grant(CloudAiFeature.financialInsights);
      } else {
        await _consentService.revoke(CloudAiFeature.financialInsights);
      }
      final updated = await _consentService.isGranted(
        CloudAiFeature.financialInsights,
      );
      if (!mounted) return;
      setState(() {
        _consentGranted = updated;
      });
    } on BusinessException {
      if (!mounted) return;
      TopToast.show(
        context,
        isVi
            ? 'Vui lòng đăng nhập tài khoản để thay đổi quyền phân tích AI.'
            : 'Please sign in to update AI consent settings.',
      );
    } catch (_) {
      if (!mounted) return;
      TopToast.show(
        context,
        isVi
            ? 'Không thể cập nhật quyền gửi dữ liệu lúc này.'
            : 'Could not update consent right now.',
      );
    } finally {
      if (mounted) {
        setState(() => _isUpdatingConsent = false);
      }
    }
  }

  Future<void> _openAiSettings() async {
    if (widget.onOpenAiSettings != null) {
      widget.onOpenAiSettings!();
      return;
    }
    await Navigator.push(
      context,
      PageTransitions.slideRight(const AiSettingsScreen()),
    );
    if (!mounted) return;
    await _refreshGovernanceState();
  }

  void _openPrivacyPolicy() {
    if (widget.onOpenPrivacyPolicy != null) {
      widget.onOpenPrivacyPolicy!();
      return;
    }
    Navigator.push(
      context,
      PageTransitions.slideRight(const PrivacyPolicyScreen()),
    );
  }

  Future<void> _showPrivacyDetailsSheet() async {
    if (_isPrivacySheetOpen) return;
    _isPrivacySheetOpen = true;
    final isVi = LanguageScope.of(context).isVietnamese;
    try {
      await MonoBottomSheet.show<void>(
        context: context,
        builder: (sheetCtx) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isVi
                      ? 'Quyền riêng tư & Dữ liệu gửi Google Gemini'
                      : 'Privacy & Data Sent to Google Gemini',
                  style: sheetCtx.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: sheetCtx.textPrimaryColor,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  CloudAiFeature.financialInsights.disclosure(
                    isVietnamese: isVi,
                  ),
                  style: sheetCtx.textTheme.bodyMedium?.copyWith(
                    color: sheetCtx.textSecondaryColor,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 14),
                _buildDisclosureBullet(
                  sheetCtx,
                  icon: Icons.check_circle_outline_rounded,
                  color: sheetCtx.income,
                  text: isVi
                      ? 'Được gửi khi bạn bật quyền và bấm phân tích: tổng thu/chi, dòng tiền ròng, phân bổ danh mục ẩn danh, chỉ số hành vi tổng hợp, ngân sách và mục tiêu ẩn danh (Mục tiêu #n).'
                      : 'Sent when consent is on and you tap Analyze: total income/expense, net cash flow, anonymized categories, aggregated behavior metrics, and anonymized budget/goal labels.',
                ),
                const SizedBox(height: 8),
                _buildDisclosureBullet(
                  sheetCtx,
                  icon: Icons.block_rounded,
                  color: sheetCtx.expense,
                  text: isVi
                      ? 'Không bao giờ gửi: danh sách giao dịch chi tiết, mã ví, mô tả/ghi chú giao dịch, vị trí GPS, hình ảnh hóa đơn hay API Key trong prompt.'
                      : 'Never sent: raw transaction lists, wallet IDs, transaction descriptions, GPS coordinates, receipt images, or API keys in prompts.',
                ),
                const SizedBox(height: 8),
                _buildDisclosureBullet(
                  sheetCtx,
                  icon: Icons.tune_rounded,
                  color: sheetCtx.info,
                  text: isVi
                      ? 'Quyền phân tích tài chính độc lập hoàn toàn với Trò chuyện Mono AI, OCR hóa đơn và Giọng nói.'
                      : 'Financial Insights consent is completely independent of Mono AI Chat, Receipt OCR, and Voice consents.',
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const Key('insights_sheet_privacy_policy_btn'),
                        onPressed: () {
                          Navigator.pop(sheetCtx);
                          _openPrivacyPolicy();
                        },
                        icon: const Icon(Icons.policy_outlined, size: 17),
                        label: Text(
                          isVi ? 'Chính sách bảo mật' : 'Privacy Policy',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    ElevatedButton(
                      onPressed: () => Navigator.pop(sheetCtx),
                      child: Text(isVi ? 'Đóng' : 'Close'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
    } finally {
      _isPrivacySheetOpen = false;
    }
  }

  Widget _buildDisclosureBullet(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String text,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: context.textTheme.bodySmall?.copyWith(
              color: context.textPrimaryColor,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isVi = LanguageScope.of(context).isVietnamese;
    final isDark = context.isDark;
    final locale = isVi ? 'vi' : 'en';
    final periodLabel = _periodDisplayLabel(isVi);
    final displayKeyStatus = _hasStoredApiKey
        ? _maskedApiKey
        : (isVi ? 'Chưa cấu hình API Key' : 'API Key not configured');

    final canAnalyze =
        !_isLoadingReport &&
        !_isAnalyzing &&
        _insightContext != null &&
        _uiPhase != FinancialInsightsUiPhase.unauthenticated &&
        _uiPhase != FinancialInsightsUiPhase.unsupportedCurrency;

    final willUseCloud =
        !_isLocalMode && _consentGranted && _hasStoredApiKey;
    final hasExistingResult = _result != null &&
        _uiPhase == FinancialInsightsUiPhase.result &&
        _result!.status != FinancialInsightStatus.cancelled;

    final String analyzeButtonLabel;
    if (_isAnalyzing) {
      analyzeButtonLabel = isVi ? 'Đang phân tích...' : 'Analyzing...';
    } else if (willUseCloud) {
      analyzeButtonLabel = hasExistingResult
          ? (isVi ? 'Phân tích lại với Gemini' : 'Re-analyze with Gemini')
          : (isVi ? 'Phân tích với Gemini' : 'Analyze with Gemini');
    } else {
      analyzeButtonLabel = hasExistingResult
          ? (isVi ? 'Phân tích lại' : 'Analyze again')
          : (isVi ? 'Phân tích tài chính' : 'Analyze finances');
    }

    return Scaffold(
      backgroundColor: isDark ? AppColors.bgDark : context.brandColor,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // Header chuẩn Mono
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Semantics(
                    button: true,
                    label: isVi ? 'Quay lại' : 'Back',
                    child: IconButton(
                      key: const Key('insights_back_btn'),
                      icon: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      isVi ? 'Phân tích tài chính AI' : 'AI Financial Insights',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: isVi ? 'Chi tiết quyền riêng tư' : 'Privacy details',
                    child: IconButton(
                      key: const Key('insights_privacy_details_btn'),
                      icon: const Icon(
                        Icons.privacy_tip_outlined,
                        color: Colors.white,
                        size: 21,
                      ),
                      onPressed: _showPrivacyDetailsSheet,
                    ),
                  ),
                ],
              ),
            ),

            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(28),
                  ),
                ),
                child: SingleChildScrollView(
                  key: const Key('insights_scroll_view'),
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 36),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 1. Chọn kỳ báo cáo: Tháng này (mặc định) / Tháng trước
                      _buildPeriodSelector(context, isVi, isDark),
                      const SizedBox(height: 14),

                      // 2. Bảng điều khiển Consent & BYOK minh bạch
                      _buildGovernanceCard(
                        context,
                        isVi,
                        isDark,
                        displayKeyStatus,
                      ),
                      const SizedBox(height: 14),

                      // 3. Nút phân tích chủ động (chỉ gọi cloud khi user bấm)
                      SizedBox(
                        width: double.infinity,
                        child: Semantics(
                          button: true,
                          label: analyzeButtonLabel,
                          child: ElevatedButton.icon(
                            key: const Key('insights_analyze_button'),
                            onPressed: canAnalyze
                                ? () => _runAnalysis(
                                    bypassCache: hasExistingResult,
                                  )
                                : null,
                            icon: _isAnalyzing
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : Icon(
                                    willUseCloud
                                        ? Icons.auto_awesome_rounded
                                        : Icons.insights_rounded,
                                    size: 19,
                                  ),
                            label: Text(analyzeButtonLabel),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),

                      // 4. Lớp B — Nhận định AI / trạng thái
                      FinancialInsightsResultSection(
                        phase: _uiPhase,
                        periodDisplayLabel: periodLabel,
                        isLocalMode: _isLocalMode,
                        consentGranted: _consentGranted,
                        hasStoredApiKey: _hasStoredApiKey,
                        maskedApiKey: displayKeyStatus,
                        result: _result,
                        errorMessage: _errorMessage,
                        onCancelLoading: _isAnalyzing
                            ? _handleManualCancel
                            : null,
                        onOpenAiSettings: _openAiSettings,
                        onGrantConsent: () => _toggleConsent(true),
                        onRetry: _uiPhase == FinancialInsightsUiPhase.reportError
                            ? _loadReportForCurrentPeriod
                            : null,
                      ),
                      const SizedBox(height: 16),

                      // 5. Lớp A — Số liệu Facts deterministic
                      if (_isLoadingReport)
                        Container(
                          key: const Key('insights_report_loading'),
                          width: double.infinity,
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            color: context.cardBg,
                            borderRadius: AppRadius.card,
                            border: Border.all(color: context.borderColor),
                          ),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: context.brandColor,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  isVi
                                      ? 'Đang tổng hợp số liệu kỳ $periodLabel trên thiết bị...'
                                      : 'Loading local report metrics for $periodLabel...',
                                  style: context.textTheme.bodyMedium?.copyWith(
                                    color: context.textSecondaryColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else if (_insightContext != null)
                        FinancialInsightsFactsSection(
                          insightContext: _insightContext!,
                          locale: locale,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPeriodSelector(
    BuildContext context,
    bool isVi,
    bool isDark,
  ) {
    final isThisMonthSelected =
        _activeCustomRange == null &&
        _selectedPeriod == FinancialInsightPeriodOption.thisMonth;
    final isLastMonthSelected =
        _activeCustomRange == null &&
        _selectedPeriod == FinancialInsightPeriodOption.lastMonth;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          isVi ? 'Kỳ phân tích' : 'Analysis period',
          style: context.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w700,
            color: context.textPrimaryColor,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _buildPeriodChip(
                context,
                key: const Key('period_this_month'),
                label: isVi ? 'Tháng này' : 'This month',
                selected: isThisMonthSelected,
                isDark: isDark,
                onTap: () =>
                    _selectPeriod(FinancialInsightPeriodOption.thisMonth),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildPeriodChip(
                context,
                key: const Key('period_last_month'),
                label: isVi ? 'Tháng trước' : 'Last month',
                selected: isLastMonthSelected,
                isDark: isDark,
                onTap: () =>
                    _selectPeriod(FinancialInsightPeriodOption.lastMonth),
              ),
            ),
          ],
        ),
        if (_activeCustomRange != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: context.infoBg,
              borderRadius: AppRadius.chip,
            ),
            child: Text(
              isVi
                  ? 'Đang xem kỳ tùy chỉnh: ${_periodDisplayLabel(isVi)}'
                  : 'Viewing custom period: ${_periodDisplayLabel(isVi)}',
              style: context.textTheme.labelSmall?.copyWith(
                color: context.info,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPeriodChip(
    BuildContext context, {
    required Key key,
    required String label,
    required bool selected,
    required bool isDark,
    required VoidCallback onTap,
  }) {
    final accent = context.brandColor;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        key: key,
        onTap: onTap,
        borderRadius: AppRadius.chip,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: isDark ? 0.24 : 0.14)
                : context.cardBg,
            borderRadius: AppRadius.chip,
            border: Border.all(
              color: selected ? accent : context.borderColor,
              width: selected ? 1.5 : 1.0,
            ),
          ),
          child: Center(
            child: Text(
              label,
              style: context.textTheme.labelLarge?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: selected ? accent : context.textPrimaryColor,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGovernanceCard(
    BuildContext context,
    bool isVi,
    bool isDark,
    String displayKeyStatus,
  ) {
    final modeLabel = _isLocalMode
        ? (isVi
              ? 'Chế độ AI: Local (chỉ chạy trên thiết bị)'
              : 'AI Mode: Local (on-device only)')
        : (isVi
              ? 'Chế độ AI: Cloud Gemini (BYOK)'
              : 'AI Mode: Cloud Gemini (BYOK)');

    return Container(
      key: const Key('insights_governance_card'),
      padding: const EdgeInsets.all(14),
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
                Icons.shield_outlined,
                size: 18,
                color: context.brandColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isVi
                      ? 'Quyền gửi dữ liệu & BYOK'
                      : 'Cloud Consent & BYOK Status',
                  style: context.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: context.textPrimaryColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            modeLabel,
            style: context.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: context.textPrimaryColor,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            isVi
                ? 'API Key tài khoản: $displayKeyStatus'
                : 'Account API Key: $displayKeyStatus',
            key: const Key('insights_masked_key_text'),
            style: context.textTheme.bodySmall?.copyWith(
              color: context.textSecondaryColor,
            ),
          ),
          Divider(height: 18, color: context.dividerColor),
          SwitchListTile.adaptive(
            key: const Key('insights_consent_switch'),
            contentPadding: EdgeInsets.zero,
            value: _consentGranted,
            activeTrackColor: context.brandColor,
            title: Text(
              isVi
                  ? 'Cho phép gửi số liệu ẩn danh lên Google Gemini'
                  : 'Allow sending anonymized metrics to Google Gemini',
              style: context.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: context.textPrimaryColor,
              ),
            ),
            subtitle: Text(
              isVi
                  ? 'Mặc định TẮT, tách riêng với Chat/OCR/Voice. Không gửi giao dịch chi tiết, mã ví, mô tả, GPS hay ảnh.'
                  : 'Defaults to OFF, independent from Chat/OCR/Voice. Raw transactions, wallet IDs, descriptions, GPS, and photos are never sent.',
              style: context.textTheme.bodySmall?.copyWith(
                color: context.textSecondaryColor,
                height: 1.35,
              ),
            ),
            onChanged:
                (_isUpdatingConsent ||
                    _uiPhase == FinancialInsightsUiPhase.unauthenticated)
                ? null
                : _toggleConsent,
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              TextButton.icon(
                key: const Key('insights_governance_ai_settings_btn'),
                onPressed: _openAiSettings,
                icon: const Icon(Icons.settings_outlined, size: 16),
                label: Text(isVi ? 'Cài đặt AI' : 'AI Settings'),
              ),
              TextButton.icon(
                key: const Key('insights_governance_disclosure_btn'),
                onPressed: _showPrivacyDetailsSheet,
                icon: const Icon(Icons.info_outline_rounded, size: 16),
                label: Text(
                  isVi ? 'Chi tiết dữ liệu gửi đi' : 'Data disclosure',
                ),
              ),
              TextButton.icon(
                key: const Key('insights_governance_privacy_policy_btn'),
                onPressed: _openPrivacyPolicy,
                icon: const Icon(Icons.policy_outlined, size: 16),
                label: Text(
                  isVi ? 'Chính sách bảo mật' : 'Privacy Policy',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
