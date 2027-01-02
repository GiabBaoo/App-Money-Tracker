import 'financial_insight_context.dart';

/// Phiên bản schema JSON cho phản hồi structured Financial Insights.
const int kFinancialInsightSchemaVersion = 1;

/// Số lượng insight tối thiểu mục tiêu trong prompt.
const int kTargetMinInsightsPerResponse = 3;

/// Số lượng insight tối đa được chấp nhận trong một phản hồi.
const int kMaxInsightsPerResponse = 6;

/// Giới hạn độ dài các trường văn bản của một insight (tránh nội dung quá dài).
const int kMaxInsightIdLength = 64;
const int kMaxInsightTitleLength = 90;
const int kMaxInsightBodyLength = 320;
const int kMaxInsightRecommendationLength = 220;
const int kMaxFactRefsPerInsight = 6;

/// Loại nhận định tài chính (enum strict theo mục 3.3).
enum FinancialInsightType {
  spendingPattern('spending_pattern'),
  positiveHabit('positive_habit'),
  risk('risk'),
  savingOpportunity('saving_opportunity'),
  trend('trend');

  const FinancialInsightType(this.wireValue);

  final String wireValue;

  static FinancialInsightType? fromWire(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim();
    for (final value in FinancialInsightType.values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }
}

/// Mức độ nghiêm trọng/sắc thái của nhận định (enum strict theo mục 3.3).
enum FinancialInsightSeverity {
  info('info'),
  warning('warning'),
  positive('positive');

  const FinancialInsightSeverity(this.wireValue);

  final String wireValue;

  static FinancialInsightSeverity? fromWire(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim();
    for (final value in FinancialInsightSeverity.values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }
}

/// Mức độ tự tin định tính của nhận định (enum strict theo mục 3.3).
enum FinancialInsightConfidence {
  low('low'),
  medium('medium'),
  high('high');

  const FinancialInsightConfidence(this.wireValue);

  final String wireValue;

  static FinancialInsightConfidence? fromWire(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim();
    for (final value in FinancialInsightConfidence.values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }
}

/// Nguồn gốc tạo nhận định — phân biệt rõ cloud Gemini và quy tắc tất định trên thiết bị.
enum FinancialInsightSource {
  cloudGemini,
  localDeterministic;

  String displayLabel({required String locale}) {
    final isVi = locale.trim().toLowerCase().startsWith('vi');
    switch (this) {
      case FinancialInsightSource.cloudGemini:
        return isVi ? 'Nhận định từ Gemini' : 'Gemini AI Insights';
      case FinancialInsightSource.localDeterministic:
        return isVi
            ? 'Phân tích tự động trên thiết bị'
            : 'On-device deterministic analysis';
    }
  }
}

/// Trạng thái trả về rõ ràng của [FinancialInsightService].
enum FinancialInsightStatus {
  /// Cloud Gemini trả phản hồi hợp lệ (có thể lấy từ RAM cache).
  cloudSuccess,

  /// Đang ở chế độ Local — sử dụng quy tắc tất định trên thiết bị, 0 request HTTP.
  localInsights,

  /// Chưa cấp hoặc đã thu hồi consent `financial_insights` — fallback local, 0 request HTTP.
  consentRequired,

  /// Chưa cấu hình BYOK API key cho UID hiện tại — fallback local, 0 request HTTP.
  apiKeyRequired,

  /// Chưa đăng nhập hoặc UID phiên không khớp — fail-closed, 0 request HTTP.
  unauthenticated,

  /// Tiền tệ context không phải VND — fail-closed, 0 request HTTP.
  unsupportedCurrency,

  /// Thiết bị offline hoặc lỗi mạng — fallback local.
  offline,

  /// Chạm giới hạn quota (HTTP 429) — fallback local.
  rateLimited,

  /// Quá thời gian chờ — fallback local.
  timeout,

  /// Dịch vụ cloud tạm gián đoạn / key bị từ chối / lỗi transport — fallback local.
  unavailable,

  /// Phản hồi model sai schema, JSON lỗi hoặc vi phạm chống bịa số — fallback local.
  malformedResponse,

  /// Yêu cầu bị hủy qua token hoặc phiên thay đổi giữa chừng.
  cancelled,
}

/// Kiểu dữ liệu của một fact trong [FinancialInsightContext].
enum InsightFactType {
  currencyVnd,
  percentage,
  integer,
  date,
  label,
  status,
}

/// Một fact bất biến được trích xuất trực tiếp từ [FinancialInsightContext] local.
class InsightFactValue {
  final String ref;
  final InsightFactType type;
  final Object rawValue;
  final String formattedValue;

  const InsightFactValue({
    required this.ref,
    required this.type,
    required this.rawValue,
    required this.formattedValue,
  });
}

/// Một mục nhận định tài chính đã qua kiểm định chống bịa số và render số từ facts local.
class FinancialInsightItem {
  final String id;
  final FinancialInsightType type;
  final FinancialInsightSeverity severity;

  /// Mẫu tiêu đề gốc (không chứa số tự viết, chỉ có thể chứa `{{factRef}}`).
  final String title;

  /// Mẫu nội dung gốc (không chứa số tự viết, số chỉ đi qua `{{factRef}}`).
  final String bodyTemplate;

  /// Mẫu khuyến nghị gốc (không chứa số tự viết, số chỉ đi qua `{{factRef}}`).
  final String recommendation;

  /// Tiêu đề đã render placeholder từ facts local.
  final String renderedTitle;

  /// Nội dung đã render placeholder từ facts local.
  final String renderedBody;

  /// Khuyến nghị đã render placeholder từ facts local.
  final String renderedRecommendation;

  final List<String> factRefs;
  final Map<String, InsightFactValue> resolvedFacts;
  final FinancialInsightConfidence confidence;
  final FinancialInsightSource source;

  FinancialInsightItem({
    required this.id,
    required this.type,
    required this.severity,
    required this.title,
    required this.bodyTemplate,
    required this.recommendation,
    required this.renderedTitle,
    required this.renderedBody,
    required this.renderedRecommendation,
    required List<String> factRefs,
    required Map<String, InsightFactValue> resolvedFacts,
    required this.confidence,
    required this.source,
  }) : factRefs = List<String>.unmodifiable(factRefs),
       resolvedFacts = Map<String, InsightFactValue>.unmodifiable(
         resolvedFacts,
       );
}

/// Kết quả trả về từ [FinancialInsightService.generateInsights].
///
/// Luôn tách biệt [context] (facts gốc bất biến) với [insights] (phần diễn giải).
class FinancialInsightResult {
  final FinancialInsightStatus status;
  final FinancialInsightSource? source;
  final FinancialInsightContext context;
  final List<FinancialInsightItem> insights;
  final String locale;
  final DateTime generatedAt;
  final bool isFromCache;
  final bool usedFallback;
  final String? modelUsed;
  final String? userSafeMessage;
  final int droppedInsightCount;

  FinancialInsightResult({
    required this.status,
    required this.source,
    required this.context,
    required List<FinancialInsightItem> insights,
    required this.locale,
    required this.generatedAt,
    this.isFromCache = false,
    this.usedFallback = false,
    this.modelUsed,
    this.userSafeMessage,
    this.droppedInsightCount = 0,
  }) : insights = List<FinancialInsightItem>.unmodifiable(insights);

  bool get isCloudSuccess => status == FinancialInsightStatus.cloudSuccess;
  bool get hasInsights => insights.isNotEmpty;

  String? get sourceLabel => source?.displayLabel(locale: locale);

  FinancialInsightResult copyWithCacheHit() {
    return FinancialInsightResult(
      status: status,
      source: source,
      context: context,
      insights: insights,
      locale: locale,
      generatedAt: generatedAt,
      isFromCache: true,
      usedFallback: usedFallback,
      modelUsed: modelUsed,
      userSafeMessage: userSafeMessage,
      droppedInsightCount: droppedInsightCount,
    );
  }
}
