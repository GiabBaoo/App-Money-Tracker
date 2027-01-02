import 'dart:convert';

import 'financial_insight_context.dart';
import 'financial_insight_facts.dart';
import 'financial_insight_models.dart';

/// Gói prompt đã chuẩn bị cho [GeminiTransport] — tách biệt system instruction và user payload.
class BuiltFinancialInsightPrompt {
  final String promptVersion;
  final String locale;
  final String systemInstruction;
  final String userPayloadJson;
  final List<String> availableFactRefs;

  BuiltFinancialInsightPrompt({
    required this.promptVersion,
    required this.locale,
    required this.systemInstruction,
    required this.userPayloadJson,
    required List<String> availableFactRefs,
  }) : availableFactRefs = List<String>.unmodifiable(availableFactRefs);

  /// Dựng payload chuẩn cho Gemini `generateContent` (tương thích `GeminiAiService.buildPayloadForModel`).
  Map<String, dynamic> toGeminiRequestPayload() => <String, dynamic>{
    'system_instruction': <String, dynamic>{
      'parts': <Map<String, dynamic>>[
        <String, dynamic>{'text': systemInstruction},
      ],
    },
    'contents': <Map<String, dynamic>>[
      <String, dynamic>{
        'role': 'user',
        'parts': <Map<String, dynamic>>[
          <String, dynamic>{'text': userPayloadJson},
        ],
      },
    ],
    'generationConfig': <String, dynamic>{
      'temperature': 0.2,
      'maxOutputTokens': 2048,
      'responseMimeType': 'application/json',
      'responseSchema': FinancialInsightPromptBuilder.geminiResponseSchema,
      'thinkingConfig': <String, dynamic>{'thinkingLevel': 'LOW'},
    },
  };
}

/// Prompt builder độc lập cho Financial Insights.
///
/// Hợp đồng bảo mật & chống bịa số:
/// - CHỈ nhận [FinancialInsightContext] đã allowlist và `locale` tường minh.
/// - KHÔNG nhận [FinancialReport], `uid`, API key, danh sách giao dịch hay NLU context.
/// - Tách riêng `system_instruction` và `user` payload JSON.
/// - Bắt buộc model chỉ trả JSON đúng schema và KHÔNG tự viết bất kỳ con số nào
///   trong `title`, `bodyTemplate`, `recommendation` — mọi số liệu chỉ đi qua
///   placeholder `{{factRef}}` nằm trong `availableFactRefs`.
class FinancialInsightPromptBuilder {
  const FinancialInsightPromptBuilder._();

  /// Tăng phiên bản này mỗi khi thay đổi ngữ nghĩa prompt hoặc response schema.
  static const String promptVersion = 'financial_insight_v1';

  static const Set<String> supportedLocales = <String>{'vi', 'en'};

  /// Chuẩn hóa và kiểm tra `locale` tường minh (chỉ chấp nhận `vi` hoặc `en`).
  static String normalizeLocale(String locale) {
    final trimmed = locale.trim().toLowerCase();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(locale, 'locale', 'locale không được rỗng.');
    }
    if (trimmed == 'vi' || trimmed.startsWith('vi_') || trimmed.startsWith('vi-')) {
      return 'vi';
    }
    if (trimmed == 'en' || trimmed.startsWith('en_') || trimmed.startsWith('en-')) {
      return 'en';
    }
    throw ArgumentError.value(
      locale,
      'locale',
      'locale không được hỗ trợ cho Financial Insights (chỉ hỗ trợ vi, en).',
    );
  }

  /// OpenAPI responseSchema gửi kèm `generationConfig` cho Google Gemini.
  static const Map<String, dynamic> geminiResponseSchema = <String, dynamic>{
    'type': 'OBJECT',
    'properties': <String, dynamic>{
      'schemaVersion': <String, dynamic>{'type': 'INTEGER'},
      'insights': <String, dynamic>{
        'type': 'ARRAY',
        'items': <String, dynamic>{
          'type': 'OBJECT',
          'properties': <String, dynamic>{
            'id': <String, dynamic>{'type': 'STRING'},
            'type': <String, dynamic>{
              'type': 'STRING',
              'enum': <String>[
                'spending_pattern',
                'positive_habit',
                'risk',
                'saving_opportunity',
                'trend',
              ],
            },
            'severity': <String, dynamic>{
              'type': 'STRING',
              'enum': <String>['info', 'warning', 'positive'],
            },
            'title': <String, dynamic>{'type': 'STRING'},
            'bodyTemplate': <String, dynamic>{'type': 'STRING'},
            'factRefs': <String, dynamic>{
              'type': 'ARRAY',
              'items': <String, dynamic>{'type': 'STRING'},
            },
            'recommendation': <String, dynamic>{'type': 'STRING'},
            'confidence': <String, dynamic>{
              'type': 'STRING',
              'enum': <String>['low', 'medium', 'high'],
            },
          },
          'required': <String>[
            'id',
            'type',
            'severity',
            'title',
            'bodyTemplate',
            'factRefs',
            'recommendation',
            'confidence',
          ],
        },
      },
    },
    'required': <String>['schemaVersion', 'insights'],
  };

  /// Dựng prompt hoàn chỉnh chỉ từ [FinancialInsightContext] và [locale].
  static BuiltFinancialInsightPrompt build({
    required FinancialInsightContext context,
    required String locale,
    String promptVersionOverride = promptVersion,
  }) {
    final normalizedCurrency = context.currency.trim().toUpperCase();
    if (normalizedCurrency != 'VND') {
      throw UnsupportedInsightCurrencyException(context.currency);
    }

    final normalizedLocale = normalizeLocale(locale);
    final effectivePromptVersion = promptVersionOverride.trim().isEmpty
        ? promptVersion
        : promptVersionOverride.trim();

    final catalog = FinancialInsightFactCatalog.fromContext(
      context,
      locale: normalizedLocale,
    );
    final availableRefs = catalog.availableRefs;

    final systemInstruction = _buildSystemInstruction(
      locale: normalizedLocale,
    );

    // Payload chỉ chứa metadata prompt, danh sách factRefs allowlist và context.toJson().
    final userPayload = <String, dynamic>{
      'promptVersion': effectivePromptVersion,
      'locale': normalizedLocale,
      'availableFactRefs': availableRefs,
      'context': context.toJson(),
    };

    return BuiltFinancialInsightPrompt(
      promptVersion: effectivePromptVersion,
      locale: normalizedLocale,
      systemInstruction: systemInstruction,
      userPayloadJson: jsonEncode(userPayload),
      availableFactRefs: availableRefs,
    );
  }

  /// Điều chỉnh `generationConfig` tương thích theo họ model Gemini (3.x, `-latest`, 2.5)
  /// mà vẫn giữ nguyên `responseMimeType` và `responseSchema`.
  static Map<String, dynamic> adaptPayloadForModel(
    Map<String, dynamic> basePayload, {
    required String model,
  }) {
    final payload = Map<String, dynamic>.from(basePayload);
    final rawGenConfig = payload['generationConfig'];
    if (rawGenConfig is! Map<String, dynamic>) {
      return payload;
    }

    final genConfig = Map<String, dynamic>.from(rawGenConfig);
    final lowerModel = model.trim().toLowerCase();
    final rawThinking = genConfig['thinkingConfig'];
    final hadThinking = rawThinking is Map;

    final isGemini3OrNewer =
        RegExp(r'^gemini-([3-9]|[1-9]\d+)(\.|-|$)').hasMatch(lowerModel);
    final isFloatingLatest =
        lowerModel.endsWith('-latest') ||
        lowerModel == 'gemini-flash-latest' ||
        lowerModel == 'gemini-flash-lite-latest' ||
        lowerModel == 'gemini-pro-latest';
    final isGemini25 = lowerModel.startsWith('gemini-2.5');

    if (isGemini3OrNewer) {
      genConfig
        ..remove('temperature')
        ..remove('topP')
        ..remove('top_p')
        ..remove('topK')
        ..remove('top_k');
      if (hadThinking) {
        final requestedLevel =
            (rawThinking['thinkingLevel'] ?? rawThinking['thinking_level'])
                ?.toString()
                .trim()
                .toUpperCase();
        var effectiveLevel =
            (requestedLevel != null && requestedLevel.isNotEmpty)
            ? requestedLevel
            : 'LOW';
        if (lowerModel.startsWith('gemini-3.8') &&
            effectiveLevel == 'MINIMAL') {
          effectiveLevel = 'LOW';
        }
        genConfig['thinkingConfig'] = <String, dynamic>{
          'thinkingLevel': effectiveLevel,
        };
      }
    } else if (isFloatingLatest) {
      genConfig
        ..remove('temperature')
        ..remove('topP')
        ..remove('top_p')
        ..remove('topK')
        ..remove('top_k')
        ..remove('thinkingConfig');
    } else if (isGemini25) {
      if (hadThinking) {
        final rawBudget =
            rawThinking['thinkingBudget'] ?? rawThinking['thinking_budget'];
        genConfig['thinkingConfig'] = <String, dynamic>{
          'thinkingBudget': rawBudget is int ? rawBudget : 0,
        };
      }
    } else {
      genConfig.remove('thinkingConfig');
    }

    payload['generationConfig'] = genConfig;
    return payload;
  }

  static String _buildSystemInstruction({required String locale}) {
    final languageRule = locale == 'en'
        ? 'Write all title, bodyTemplate, and recommendation strings in clear, concise English.'
        : 'Viết toàn bộ title, bodyTemplate và recommendation bằng tiếng Việt ngắn gọn, rõ ràng.';

    return '''
You are a personal finance analysis assistant. You are NOT a licensed financial advisor and must not give guaranteed financial outcomes or binding investment/legal advice.

Analyze ONLY the aggregated, anonymized VND facts provided in the user JSON payload (`context`).

STRICT OUTPUT CONTRACT:
1. Return ONLY valid JSON matching the required schema with `schemaVersion`: $kFinancialInsightSchemaVersion.
2. Return between $kTargetMinInsightsPerResponse and $kMaxInsightsPerResponse insights (or fewer if data is minimal). Never exceed $kMaxInsightsPerResponse insights.
3. Allowed fields at root: ONLY `schemaVersion` and `insights`.
4. Allowed fields per insight: ONLY `id`, `type`, `severity`, `title`, `bodyTemplate`, `factRefs`, `recommendation`, `confidence`.
5. Strict enum values:
   - `type`: `spending_pattern` | `positive_habit` | `risk` | `saving_opportunity` | `trend`
   - `severity`: `info` | `warning` | `positive`
   - `confidence`: `low` | `medium` | `high`
6. ANTI-HALLUCINATION RULE (CRITICAL):
   - NEVER write any digits (0-9), currency symbols (đ, VND, USD, \$), percent signs (%), or spelled-out numbers/amounts/percentages/durations in `title`, `bodyTemplate`, or `recommendation`.
   - Every number, date, percentage, count, or anonymized label MUST be referenced ONLY via `{{factRef}}` placeholders where `factRef` exists verbatim in `availableFactRefs`.
   - Every `{{factRef}}` placeholder used in `title`, `bodyTemplate`, or `recommendation` MUST also be listed in that insight's `factRefs` array.
   - NEVER recalculate totals, ratios, budgets, or future saving plans.
   - NEVER invent facts outside `context`.
7. PRIVACY & ANONYMIZATION:
   - Category names and goal labels are intentionally anonymized. NEVER guess or infer original category names or goal titles.
   - NEVER give transaction-level advice because individual transactions are not present.
8. RECOMMENDATIONS:
   - Keep recommendations concise, practical, and non-numeric (do not invent target amounts, percentages, or deadlines).
9. LENGTH LIMITS:
   - `title` <= $kMaxInsightTitleLength chars, `bodyTemplate` <= $kMaxInsightBodyLength chars, `recommendation` <= $kMaxInsightRecommendationLength chars.
10. LANGUAGE:
   - $languageRule
'''.trim();
  }
}
