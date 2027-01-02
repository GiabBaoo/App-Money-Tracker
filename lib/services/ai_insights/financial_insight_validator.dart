import 'dart:convert';

import 'financial_insight_context.dart';
import 'financial_insight_facts.dart';
import 'financial_insight_models.dart';

/// Lý do từ chối một insight hoặc toàn bộ phản hồi AI.
enum InsightRejectionReason {
  invalidJson,
  invalidRootStructure,
  unknownRootField,
  unsupportedSchemaVersion,
  emptyInsightsList,
  invalidItemStructure,
  unknownItemField,
  missingRequiredField,
  invalidId,
  duplicateId,
  unknownEnum,
  textTooLongOrEmpty,
  invalidFactRefs,
  unallowlistedFactRef,
  malformedPlaceholder,
  undeclaredPlaceholderRef,
  hallucinatedNumericClaim,
  sensitiveTokenDetected,
  noValidInsightsRemaining,
}

/// Kết quả kiểm định phản hồi JSON từ Gemini.
class FinancialInsightValidationResult {
  final bool isValid;
  final List<FinancialInsightItem> insights;
  final int droppedCount;
  final List<InsightRejectionReason> rejectionReasons;

  FinancialInsightValidationResult.valid({
    required List<FinancialInsightItem> insights,
    this.droppedCount = 0,
    List<InsightRejectionReason> rejectionReasons =
        const <InsightRejectionReason>[],
  }) : isValid = true,
       insights = List<FinancialInsightItem>.unmodifiable(insights),
       rejectionReasons = List<InsightRejectionReason>.unmodifiable(
         rejectionReasons,
       );

  FinancialInsightValidationResult.invalid({
    required List<InsightRejectionReason> rejectionReasons,
    this.droppedCount = 0,
  }) : isValid = false,
       insights = const <FinancialInsightItem>[],
       rejectionReasons = List<InsightRejectionReason>.unmodifiable(
         rejectionReasons,
       );
}

/// Bộ parser strict + kiểm định chống bịa số cho phản hồi AI Financial Insights.
///
/// Chính sách kiểm định:
/// - Root JSON phải chỉ chứa `schemaVersion` (== 1) và `insights` (List không rỗng).
///   Bất kỳ trường thừa nào ở root đều bị từ chối toàn bộ phản hồi.
/// - Mỗi phần tử insight phải chỉ chứa đúng tập key cho phép, enum strict,
///   `factRefs` nằm trong allowlist của [FinancialInsightContext] hiện tại.
/// - `title`, `bodyTemplate`, `recommendation` TUYỆT ĐỐI không được chứa số do
///   model viết (chữ số, ký hiệu tiền/% hoặc số viết bằng chữ/đơn vị tiền);
///   mọi số liệu chỉ được phép đi qua placeholder `{{factRef}}` đã khai báo
///   trong `factRefs`.
/// - Insight vi phạm bị loại bỏ; nếu không còn insight hợp lệ nào thì trả về
///   [FinancialInsightValidationResult.invalid] để service chuyển sang fallback.
class FinancialInsightValidator {
  const FinancialInsightValidator._();

  static const Set<String> _allowedRootKeys = <String>{
    'schemaVersion',
    'insights',
  };

  static const Set<String> _allowedItemKeys = <String>{
    'id',
    'type',
    'severity',
    'title',
    'bodyTemplate',
    'factRefs',
    'recommendation',
    'confidence',
  };

  static final RegExp _validIdPattern = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
  static final RegExp _placeholderPattern = RegExp(r'\{\{([^{}]+)\}\}');

  // Bắt mọi chữ số ASCII, chữ số Unicode, chỉ số trên/dưới, phân số Unicode.
  static final RegExp _digitPattern = RegExp(
    r'[0-9\u0660-\u0669\u06F0-\u06F9\uFF10-\uFF19'
    r'\u00B2\u00B3\u00B9\u2070-\u2079\u2080-\u2089'
    r'\u00BC-\u00BE\u2150-\u215E\u2460-\u2473]',
  );

  // Biên từ hỗ trợ đầy đủ ký tự Unicode tiếng Việt (khắc phục giới hạn ASCII của \b).
  static const String _lb = r'(?<![\p{L}\p{N}_])';
  static const String _rb = r'(?![\p{L}\p{N}_])';

  // Ký hiệu tiền tệ, phần trăm, đơn vị tiền tệ.
  static final RegExp _currencyOrPercentSymbolPattern = RegExp(
    '[%‰₫\$€£¥]|$_lb(?:vnd|vnđ|usd|eur)$_rb',
    caseSensitive: false,
    unicode: true,
  );

  // Số viết bằng chữ tiếng Việt (độ lớn tài chính / số đếm kèm đơn vị / phần trăm / hệ số).
  // Không chặn từ đồng âm tự nhiên như "tỷ lệ", "tỷ trọng", "một số", "một cách",
  // "so với năm trước", "cuối năm", "ba mẹ".
  static final RegExp _vietnameseWrittenNumericPattern = RegExp(
    '(?:$_lb(?:triệu|nghìn|ngàn|trăm|chục)$_rb)'
    '|(?:$_lb(?:một|hai|ba|bốn|tư|năm|lăm|sáu|bảy|tám|chín|mười|mươi|nửa|vài|hàng)\\s+(?:tỷ|tỉ)$_rb)'
    '|(?:$_lb(?:tỷ|tỉ)\\s+(?:đồng|vnd|vnđ)$_rb)'
    '|(?:${_lb}phần\\s+trăm$_rb)'
    '|(?:${_lb}gấp\\s+(?:đôi|ba|bốn|năm|sáu|bảy|tám|chín|mười)$_rb)'
    '|(?:${_lb}mười\\s+(?:một|hai|ba|bốn|tư|lăm|sáu|bảy|tám|chín)$_rb)'
    '|(?:$_lb(?:hai|ba|bốn|tư|năm|sáu|bảy|tám|chín|mười|mươi)\\s+'
    '(?:mươi|đồng|k|tr|củ|ngày|tuần|tháng|năm|lần|giao\\s+dịch|danh\\s+mục|mục\\s+tiêu|ngân\\s+sách|phần\\s+trăm)$_rb)'
    '|(?:${_lb}một\\s+(?:nửa|phần\\s+(?:hai|ba|tư|năm|mười)|đồng|tuần|tháng|năm|ngày)$_rb)',
    caseSensitive: false,
    unicode: true,
  );

  // Số viết bằng chữ tiếng Anh (độ lớn, bội số, số đếm kèm đơn vị).
  static final RegExp _englishWrittenNumericPattern = RegExp(
    '(?:$_lb(?:hundred|thousand|million|billion|trillion|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|percent)$_rb)'
    '|(?:$_lb(?:zero|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|half|quarter|third|double|triple)\\s+'
    '(?:percent|dollars?|vnd|dong|days?|weeks?|months?|years?|times?|transactions?|categories?|budgets?|goals?)$_rb)',
    caseSensitive: false,
    unicode: true,
  );

  // Phát hiện dấu hiệu rò rỉ secret/ID kỹ thuật không được phép xuất hiện trong narrative.
  static final RegExp _sensitiveTokenPattern = RegExp(
    r'AIza[0-9A-Za-z\-_]{10,}|x-goog-api-key|walletId|transactionId',
    caseSensitive: false,
  );

  /// Parse và kiểm định chuỗi JSON thô từ Gemini dựa trên [context] và [locale].
  static FinancialInsightValidationResult parseAndValidate({
    required String rawText,
    required FinancialInsightContext context,
    required String locale,
  }) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      return FinancialInsightValidationResult.invalid(
        rejectionReasons: const <InsightRejectionReason>[
          InsightRejectionReason.invalidJson,
        ],
      );
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return FinancialInsightValidationResult.invalid(
        rejectionReasons: const <InsightRejectionReason>[
          InsightRejectionReason.invalidJson,
        ],
      );
    }

    if (decoded is! Map) {
      return FinancialInsightValidationResult.invalid(
        rejectionReasons: const <InsightRejectionReason>[
          InsightRejectionReason.invalidRootStructure,
        ],
      );
    }

    final root = Map<String, dynamic>.from(decoded);
    for (final key in root.keys) {
      if (!_allowedRootKeys.contains(key)) {
        return FinancialInsightValidationResult.invalid(
          rejectionReasons: const <InsightRejectionReason>[
            InsightRejectionReason.unknownRootField,
          ],
        );
      }
    }

    final schemaVersion = root['schemaVersion'];
    if (schemaVersion is! int ||
        schemaVersion != kFinancialInsightSchemaVersion) {
      return FinancialInsightValidationResult.invalid(
        rejectionReasons: const <InsightRejectionReason>[
          InsightRejectionReason.unsupportedSchemaVersion,
        ],
      );
    }

    final rawInsights = root['insights'];
    if (rawInsights is! List || rawInsights.isEmpty) {
      return FinancialInsightValidationResult.invalid(
        rejectionReasons: const <InsightRejectionReason>[
          InsightRejectionReason.emptyInsightsList,
        ],
      );
    }

    final catalog = FinancialInsightFactCatalog.fromContext(
      context,
      locale: locale,
    );

    final accepted = <FinancialInsightItem>[];
    final seenIds = <String>{};
    final reasons = <InsightRejectionReason>[];
    var droppedCount = 0;

    for (final rawItem in rawInsights) {
      if (accepted.length >= kMaxInsightsPerResponse) {
        break;
      }

      final outcome = _validateSingleItem(
        rawItem: rawItem,
        catalog: catalog,
        seenIds: seenIds,
      );
      if (outcome.item != null) {
        seenIds.add(outcome.item!.id);
        accepted.add(outcome.item!);
      } else {
        droppedCount++;
        if (outcome.reason != null) {
          reasons.add(outcome.reason!);
        }
      }
    }

    if (accepted.isEmpty) {
      return FinancialInsightValidationResult.invalid(
        droppedCount: droppedCount,
        rejectionReasons: <InsightRejectionReason>[
          ...reasons,
          InsightRejectionReason.noValidInsightsRemaining,
        ],
      );
    }

    return FinancialInsightValidationResult.valid(
      insights: accepted,
      droppedCount: droppedCount,
      rejectionReasons: reasons,
    );
  }

  /// Kiểm tra một template đã bỏ qua placeholder hợp lệ có chứa số do model viết không.
  static bool containsModelWrittenNumber(String templateWithoutPlaceholders) {
    if (_digitPattern.hasMatch(templateWithoutPlaceholders)) {
      return true;
    }
    if (_currencyOrPercentSymbolPattern.hasMatch(templateWithoutPlaceholders)) {
      return true;
    }
    if (_vietnameseWrittenNumericPattern.hasMatch(
      templateWithoutPlaceholders,
    )) {
      return true;
    }
    if (_englishWrittenNumericPattern.hasMatch(templateWithoutPlaceholders)) {
      return true;
    }
    return false;
  }

  static _ItemValidationOutcome _validateSingleItem({
    required dynamic rawItem,
    required FinancialInsightFactCatalog catalog,
    required Set<String> seenIds,
  }) {
    if (rawItem is! Map) {
      return const _ItemValidationOutcome.rejected(
        InsightRejectionReason.invalidItemStructure,
      );
    }

    final map = Map<String, dynamic>.from(rawItem);

    // Reject unknown fields (strict policy).
    for (final key in map.keys) {
      if (!_allowedItemKeys.contains(key)) {
        return const _ItemValidationOutcome.rejected(
          InsightRejectionReason.unknownItemField,
        );
      }
    }
    for (final requiredKey in _allowedItemKeys) {
      if (!map.containsKey(requiredKey)) {
        return const _ItemValidationOutcome.rejected(
          InsightRejectionReason.missingRequiredField,
        );
      }
    }

    final rawId = map['id'];
    if (rawId is! String) {
      return const _ItemValidationOutcome.rejected(
        InsightRejectionReason.invalidId,
      );
    }
    final id = rawId.trim();
    if (id.isEmpty ||
        id.length > kMaxInsightIdLength ||
        !_validIdPattern.hasMatch(id)) {
      return const _ItemValidationOutcome.rejected(
        InsightRejectionReason.invalidId,
      );
    }
    if (seenIds.contains(id)) {
      return const _ItemValidationOutcome.rejected(
        InsightRejectionReason.duplicateId,
      );
    }

    final type = FinancialInsightType.fromWire(map['type']);
    final severity = FinancialInsightSeverity.fromWire(map['severity']);
    final confidence = FinancialInsightConfidence.fromWire(map['confidence']);
    if (type == null || severity == null || confidence == null) {
      return const _ItemValidationOutcome.rejected(
        InsightRejectionReason.unknownEnum,
      );
    }

    final rawTitle = map['title'];
    final rawBody = map['bodyTemplate'];
    final rawRecommendation = map['recommendation'];
    if (rawTitle is! String ||
        rawBody is! String ||
        rawRecommendation is! String) {
      return const _ItemValidationOutcome.rejected(
        InsightRejectionReason.textTooLongOrEmpty,
      );
    }

    final title = rawTitle.trim();
    final bodyTemplate = rawBody.trim();
    final recommendation = rawRecommendation.trim();
    if (title.isEmpty ||
        title.length > kMaxInsightTitleLength ||
        bodyTemplate.isEmpty ||
        bodyTemplate.length > kMaxInsightBodyLength ||
        recommendation.isEmpty ||
        recommendation.length > kMaxInsightRecommendationLength) {
      return const _ItemValidationOutcome.rejected(
        InsightRejectionReason.textTooLongOrEmpty,
      );
    }

    final rawFactRefs = map['factRefs'];
    if (rawFactRefs is! List ||
        rawFactRefs.isEmpty ||
        rawFactRefs.length > kMaxFactRefsPerInsight) {
      return const _ItemValidationOutcome.rejected(
        InsightRejectionReason.invalidFactRefs,
      );
    }

    final factRefs = <String>[];
    final declaredRefs = <String>{};
    final resolvedFacts = <String, InsightFactValue>{};
    for (final rawRef in rawFactRefs) {
      if (rawRef is! String) {
        return const _ItemValidationOutcome.rejected(
          InsightRejectionReason.invalidFactRefs,
        );
      }
      final ref = rawRef.trim();
      if (ref.isEmpty || !declaredRefs.add(ref)) {
        return const _ItemValidationOutcome.rejected(
          InsightRejectionReason.invalidFactRefs,
        );
      }
      final fact = catalog[ref];
      if (fact == null) {
        return const _ItemValidationOutcome.rejected(
          InsightRejectionReason.unallowlistedFactRef,
        );
      }
      factRefs.add(ref);
      resolvedFacts[ref] = fact;
    }

    for (final fieldText in <String>[title, bodyTemplate, recommendation]) {
      final fieldRejection = _validateNarrativeField(
        text: fieldText,
        declaredRefs: declaredRefs,
        catalog: catalog,
      );
      if (fieldRejection != null) {
        return _ItemValidationOutcome.rejected(fieldRejection);
      }
    }

    final renderedTitle = catalog.renderTemplate(title);
    final renderedBody = catalog.renderTemplate(bodyTemplate);
    final renderedRecommendation = catalog.renderTemplate(recommendation);

    return _ItemValidationOutcome.accepted(
      FinancialInsightItem(
        id: id,
        type: type,
        severity: severity,
        title: title,
        bodyTemplate: bodyTemplate,
        recommendation: recommendation,
        renderedTitle: renderedTitle,
        renderedBody: renderedBody,
        renderedRecommendation: renderedRecommendation,
        factRefs: factRefs,
        resolvedFacts: resolvedFacts,
        confidence: confidence,
        source: FinancialInsightSource.cloudGemini,
      ),
    );
  }

  static InsightRejectionReason? _validateNarrativeField({
    required String text,
    required Set<String> declaredRefs,
    required FinancialInsightFactCatalog catalog,
  }) {
    if (_sensitiveTokenPattern.hasMatch(text)) {
      return InsightRejectionReason.sensitiveTokenDetected;
    }

    for (final match in _placeholderPattern.allMatches(text)) {
      final ref = match.group(1)!.trim();
      if (ref.isEmpty || !catalog.contains(ref)) {
        return InsightRejectionReason.unallowlistedFactRef;
      }
      if (!declaredRefs.contains(ref)) {
        return InsightRejectionReason.undeclaredPlaceholderRef;
      }
    }

    final stripped = text.replaceAll(_placeholderPattern, ' ');

    // Không cho phép dấu ngoặc nhọn dư/lệch cú pháp placeholder.
    if (stripped.contains('{') || stripped.contains('}')) {
      return InsightRejectionReason.malformedPlaceholder;
    }

    if (containsModelWrittenNumber(stripped)) {
      return InsightRejectionReason.hallucinatedNumericClaim;
    }

    return null;
  }
}

class _ItemValidationOutcome {
  final FinancialInsightItem? item;
  final InsightRejectionReason? reason;

  const _ItemValidationOutcome.accepted(FinancialInsightItem this.item)
    : reason = null;

  const _ItemValidationOutcome.rejected(InsightRejectionReason this.reason)
    : item = null;
}
