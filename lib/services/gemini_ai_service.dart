import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'ai_config_service.dart';
import 'ai_action_handler.dart';
import 'ai_financial_context_service.dart';
import 'ai_log_sanitizer.dart';
import 'cloud_ai_consent_service.dart';
import 'connectivity_service.dart';
import '../core/session/session_manager.dart';
import 'bank_sms_parser_service.dart';
import 'group_bill_split_service.dart';
import 'financial_advisor_service.dart';
import 'smart_category_service.dart';
import '../utils/category_utils.dart';
import '../utils/currency_format_utils.dart';
import 'voice_service.dart';
import 'local_qwen_service.dart';
import '../data/repositories/wallet_repository.dart';
import 'ai_nlu/ai_prompt_context.dart';
import 'ai_nlu/ai_prompt_context_loader.dart';
import 'ai_nlu/ai_structured_response.dart';
import 'ai_nlu/ai_system_prompt_builder.dart';
import 'ai_nlu/report_period_parser.dart';
import 'ai_nlu/vn_normalizer.dart';
import 'financial_report_loader.dart';

enum AiActionType {
  recordTransaction,
  transferMoney,
  changeTheme,
  changeLanguage,
  spendingReport,
  navigateScreen,
  securityRestricted,
  generalChat,
  financialAdvice,
  savingTips,
  bankSmsImport,
  splitBill,
  safeToSpend,
  monthEndForecast,
  latteFactor,
  savingsRoadmap,
  spendingQuery,
  spendingTrends,
  financialHealthScore,
  recurringTransactions,
}

class TransferMoneyData {
  final double amount;
  final String sourceWalletName;
  final String targetWalletName;
  final double fee;
  final String note;
  final String? sourceWalletId;
  final String? targetWalletId;

  TransferMoneyData({
    required this.amount,
    required this.sourceWalletName,
    required this.targetWalletName,
    this.fee = 0.0,
    this.note = '',
    this.sourceWalletId,
    this.targetWalletId,
  });

  TransferMoneyData copyWith({
    double? amount,
    String? sourceWalletName,
    String? targetWalletName,
    double? fee,
    String? note,
    String? sourceWalletId,
    String? targetWalletId,
  }) {
    return TransferMoneyData(
      amount: amount ?? this.amount,
      sourceWalletName: sourceWalletName ?? this.sourceWalletName,
      targetWalletName: targetWalletName ?? this.targetWalletName,
      fee: fee ?? this.fee,
      note: note ?? this.note,
      sourceWalletId: sourceWalletId ?? this.sourceWalletId,
      targetWalletId: targetWalletId ?? this.targetWalletId,
    );
  }

  Map<String, dynamic> toJson() => {
    'amount': amount,
    'source_wallet': sourceWalletName,
    'target_wallet': targetWalletName,
    'fee': fee,
    'note': note,
    if (sourceWalletId != null) 'sourceWalletId': sourceWalletId,
    if (targetWalletId != null) 'targetWalletId': targetWalletId,
  };
}

class AiTransactionItem {
  final String type; // 'expense' hoặc 'income'
  final String category;
  final int categoryIconCode;
  final double amount;
  final String description;
  final DateTime date;
  final String walletName;
  final String? photoPath;
  final String? categoryId;
  final String? walletId;
  final double confidence;

  AiTransactionItem({
    required this.type,
    required this.category,
    required this.categoryIconCode,
    required this.amount,
    required this.description,
    required this.date,
    this.walletName = '',
    this.photoPath,
    this.categoryId,
    this.walletId,
    this.confidence = 1.0,
  });

  AiTransactionItem copyWith({
    String? type,
    String? category,
    int? categoryIconCode,
    double? amount,
    String? description,
    DateTime? date,
    String? walletName,
    String? photoPath,
    String? categoryId,
    String? walletId,
    double? confidence,
  }) {
    return AiTransactionItem(
      type: type ?? this.type,
      category: category ?? this.category,
      categoryIconCode: categoryIconCode ?? this.categoryIconCode,
      amount: amount ?? this.amount,
      description: description ?? this.description,
      date: date ?? this.date,
      walletName: walletName ?? this.walletName,
      photoPath: photoPath ?? this.photoPath,
      categoryId: categoryId ?? this.categoryId,
      walletId: walletId ?? this.walletId,
      confidence: confidence ?? this.confidence,
    );
  }

  Map<String, dynamic> toJson() => {
    'type': type,
    'category': category,
    'amount': amount,
    'description': description,
    'date': date.toIso8601String(),
    'walletName': walletName,
    if (photoPath != null) 'photoPath': photoPath,
    if (categoryId != null) 'categoryId': categoryId,
    if (walletId != null) 'walletId': walletId,
    'confidence': confidence,
  };
}

class AiParsedResult {
  final String aiReply;
  final List<AiTransactionItem> transactions;
  final AiActionType actionType;
  final String? themeMode; // 'dark', 'light', 'system'
  final String? language; // 'vi', 'en'
  final String? reportPeriod; // 'today', 'week', 'month', 'year'
  final String? navigationTarget; // Target screen ID
  final bool needsAmount;
  final String? securityMessage;
  final SpendingReportResult? spendingReport;
  final FinancialAdviceResult? financialAdvice;
  final BankSmsParseResult? bankSmsResult;
  final GroupBillSplitResult? splitBillResult;
  final SafeDailySpendResult? safeDailyResult;
  final MonthEndForecastResult? forecastResult;
  final LatteFactorResult? latteFactorResult;
  final SavingsRoadmapResult? savingsRoadmapResult;
  final PersonalSpendingQueryResult? spendingQueryResult;
  final SpendingTrendResult? spendingTrendResult;
  final FinancialHealthScoreResult? financialHealthScoreResult;
  final RecurringDetectionResult? recurringDetectionResult;
  final TransferMoneyData? transferData;
  final bool isSuccess;
  final String? errorMessage;
  final CloudAiAccessDenialReason? cloudDenialReason;
  final CloudAiFeature? consentRequiredFeature;

  /// Kết quả NLU theo schema mới (null nếu đến từ engine cũ/offline)
  final AiIntent? nluIntent;
  final List<String> missingFields;
  final String? clarifyQuestion;
  final AiStatsQuery? statsQuery;

  AiParsedResult({
    required this.aiReply,
    required this.transactions,
    this.actionType = AiActionType.recordTransaction,
    this.themeMode,
    this.language,
    this.reportPeriod,
    this.navigationTarget,
    this.needsAmount = false,
    this.securityMessage,
    this.spendingReport,
    this.financialAdvice,
    this.bankSmsResult,
    this.splitBillResult,
    this.safeDailyResult,
    this.forecastResult,
    this.latteFactorResult,
    this.savingsRoadmapResult,
    this.spendingQueryResult,
    this.spendingTrendResult,
    this.financialHealthScoreResult,
    this.recurringDetectionResult,
    this.transferData,
    this.isSuccess = true,
    this.errorMessage,
    this.cloudDenialReason,
    this.consentRequiredFeature,
    this.nluIntent,
    this.missingFields = const [],
    this.clarifyQuestion,
    this.statsQuery,
  });

  factory AiParsedResult.error(String message) {
    return AiParsedResult(
      aiReply: message,
      transactions: [],
      isSuccess: false,
      errorMessage: message,
    );
  }

  factory AiParsedResult.cloudAccessDenied({
    required CloudAiAccessDenialReason reason,
    required CloudAiFeature feature,
    required String message,
  }) {
    return AiParsedResult(
      aiReply: message,
      transactions: [],
      isSuccess: false,
      errorMessage: message,
      cloudDenialReason: reason,
      consentRequiredFeature: feature,
    );
  }
}

/// Kết quả có kiểu cho phiên âm giọng nói Cloud Gemini (giữ tương thích `transcribeAudio`).
class CloudTranscriptionResult {
  final String? text;
  final CloudAiAccessDenialReason? denialReason;

  const CloudTranscriptionResult({this.text, this.denialReason});

  bool get isDenied => denialReason != null;
}

class GeminiAiService {
  static final GeminiAiService _instance = GeminiAiService._internal();
  factory GeminiAiService() => _instance;
  GeminiAiService._internal() {
    _sessionSub = SessionManager.instance.changes.listen(_onSessionChanged);
    _configService.addListener(_onConfigChanged);
  }

  final AiConfigService _configService = AiConfigService();
  final CloudAiConsentService _consentService = CloudAiConsentService();
  // Giữ subscription duy nhất của singleton.
  // ignore: unused_field
  StreamSubscription<SessionSnapshot?>? _sessionSub;
  http.Client? _customClient;
  http.Client get _client => _customClient ??= http.Client();
  bool Function()? _isOnlineProviderForTesting;
  Future<String> Function()? _financialContextProviderForTesting;
  Future<AiPromptContext> Function(DateTime now)?
  _promptContextProviderForTesting;
  DateTime Function()? _nowProviderForTesting;
  FinancialReportLoader? _reportLoaderForTesting;

  bool get _isOnline =>
      _isOnlineProviderForTesting?.call() ?? ConnectivityService().isOnline;

  DateTime get _now => _nowProviderForTesting?.call() ?? DateTime.now();

  @visibleForTesting
  void setHttpClientForTesting(http.Client? client) {
    _customClient = client;
  }

  @visibleForTesting
  void setOnlineProviderForTesting(bool Function()? provider) {
    _isOnlineProviderForTesting = provider;
  }

  @visibleForTesting
  void setContextProvidersForTesting({
    Future<String> Function()? financialContextProvider,
    Future<AiPromptContext> Function(DateTime now)? promptContextProvider,
  }) {
    _financialContextProviderForTesting = financialContextProvider;
    _promptContextProviderForTesting = promptContextProvider;
  }

  @visibleForTesting
  void setReportEnvironmentForTesting({
    DateTime Function()? nowProvider,
    FinancialReportLoader? reportLoader,
  }) {
    _nowProviderForTesting = nowProvider;
    _reportLoaderForTesting = reportLoader;
  }

  /// Tạo URI chuẩn cho Gemini `generateContent` — TUYỆT ĐỐI không chứa API key ở query string.
  @visibleForTesting
  static Uri buildGeminiGenerateContentUri(String model) {
    return Uri.https(
      'generativelanguage.googleapis.com',
      '/v1beta/models/${model.trim()}:generateContent',
    );
  }

  /// Header chuẩn theo tài liệu chính thức Gemini REST API (`x-goog-api-key`).
  @visibleForTesting
  static Map<String, String> buildGeminiHeaders(String apiKey) {
    return <String, String>{
      'Content-Type': 'application/json',
      'x-goog-api-key': apiKey.trim(),
    };
  }

  static const String _primaryModel = 'gemini-3.6-flash';
  static const String _fallbackModel = 'gemini-flash-lite-latest';
  static String get primaryModel => _primaryModel;
  static String get fallbackModel => _fallbackModel;

  static bool _isGemini3OrNewer(String model) {
    final normalized = model.trim().toLowerCase();
    final match = RegExp(r'^gemini-(\d+)').firstMatch(normalized);
    if (match == null) return false;
    final major = int.tryParse(match.group(1)!) ?? 0;
    return major >= 3;
  }

  static bool _isGemini25(String model) =>
      model.trim().toLowerCase().startsWith('gemini-2.5');

  static bool _isFloatingLatestAlias(String model) =>
      model.trim().toLowerCase().endsWith('-latest');

  /// Chuẩn hóa lịch sử hội thoại cho Gemini `contents`:
  /// - Không chèn lượt `model` giả (prefill);
  /// - Luôn bắt đầu bằng `user`, luân phiên `user` / `model`, và kết thúc bằng câu hiện tại của `user`.
  @visibleForTesting
  static List<Map<String, dynamic>> buildConversationContents({
    required String userPrompt,
    List<Map<String, String>>? conversationHistory,
  }) {
    final promptText = userPrompt.trim();
    final normalizedTurns = <({String role, String text})>[];

    if (conversationHistory != null && conversationHistory.isNotEmpty) {
      final recentTurns = conversationHistory.length > 10
          ? conversationHistory.sublist(conversationHistory.length - 10)
          : conversationHistory;
      for (final turn in recentTurns) {
        final role = turn['role'] == 'user' ? 'user' : 'model';
        final text = (turn['text'] ?? '').trim();
        if (text.isEmpty) continue;
        normalizedTurns.add((role: role, text: text));
      }
    }

    // Bỏ các lượt mở đầu của model (ví dụ lời chào UI hoặc đầu cửa sổ cắt lẻ).
    while (normalizedTurns.isNotEmpty && normalizedTurns.first.role != 'user') {
      normalizedTurns.removeAt(0);
    }

    // Nếu caller (như AiAssistantScreen) đã đẩy sẵn câu nói hiện tại vào cuối history thì khử trùng lặp.
    if (normalizedTurns.isNotEmpty &&
        normalizedTurns.last.role == 'user' &&
        normalizedTurns.last.text == promptText) {
      normalizedTurns.removeLast();
    }

    normalizedTurns.add((role: 'user', text: promptText));

    // Đảm bảo luân phiên chặt chẽ user <-> model bằng cách gộp các lượt liên tiếp cùng role.
    final contents = <Map<String, dynamic>>[];
    for (final turn in normalizedTurns) {
      if (contents.isNotEmpty && contents.last['role'] == turn.role) {
        final parts = contents.last['parts'] as List<Map<String, dynamic>>;
        final prevText = parts.first['text'] as String;
        parts.first['text'] = '$prevText\n${turn.text}';
      } else {
        contents.add({
          'role': turn.role,
          'parts': <Map<String, dynamic>>[
            {'text': turn.text},
          ],
        });
      }
    }
    return contents;
  }

  /// Dựng payload chuẩn dùng `system_instruction` + `contents` sạch (không dùng prefilled model turn).
  @visibleForTesting
  static Map<String, dynamic> buildNluRequestPayload({
    required String systemInstruction,
    required String userPrompt,
    List<Map<String, String>>? conversationHistory,
  }) {
    return {
      'system_instruction': {
        'parts': [
          {'text': systemInstruction},
        ],
      },
      'contents': buildConversationContents(
        userPrompt: userPrompt,
        conversationHistory: conversationHistory,
      ),
      'generationConfig': {
        'temperature': 0.2,
        'maxOutputTokens': 2048,
        'responseMimeType': 'application/json',
        'responseSchema': AiSystemPromptBuilder.geminiResponseSchema,
        'thinkingConfig': {'thinkingLevel': 'LOW'},
      },
    };
  }

  static dynamic _deepCopyJsonValue(dynamic value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _deepCopyJsonValue(entry.value),
      };
    }
    if (value is List) {
      return value.map(_deepCopyJsonValue).toList();
    }
    return value;
  }

  /// Điều chỉnh payload tương thích riêng cho từng model ứng viên trong chuỗi fallback:
  /// - Loại bỏ mọi lượt `model` mở đầu hoặc prefill ở cuối `contents`;
  /// - Với Gemini 3.x+ (gồm `gemini-3.6-flash`, `gemini-3.8-flash`): bỏ `temperature`/`top_p`/`topP`/`top_k`/`topK`,
  ///   chuyển `thinkingConfig` sang `thinkingLevel` (không gửi `thinkingBudget`, không gửi `MINIMAL` cho 3.8);
  /// - Với alias động `*-latest` (như `gemini-flash-lite-latest`): bỏ `temperature`/`top_p` và `thinkingConfig`
  ///   để tương thích an toàn dù alias trỏ tới dòng nào;
  /// - Với `gemini-2.5*` cấu hình cũ: giữ `temperature` và dùng `thinkingBudget: 0`;
  /// - Luôn giữ nguyên `responseMimeType` và `responseSchema`.
  @visibleForTesting
  static Map<String, dynamic> buildPayloadForModel(
    Map<String, dynamic> basePayload, {
    required String model,
  }) {
    final payload =
        _deepCopyJsonValue(basePayload) as Map<String, dynamic>;
    final lowerModel = model.trim().toLowerCase();

    final rawContents = payload['contents'];
    if (rawContents is List) {
      final sanitized = rawContents
          .whereType<Map<String, dynamic>>()
          .toList();
      final hasExplicitRoles = sanitized.any((c) => c.containsKey('role'));
      if (hasExplicitRoles) {
        while (sanitized.length > 1 && sanitized.first['role'] == 'model') {
          sanitized.removeAt(0);
        }
        while (sanitized.length > 1 && sanitized.last['role'] == 'model') {
          sanitized.removeLast();
        }
      }
      payload['contents'] = sanitized;
    }

    final rawGenConfig = payload['generationConfig'];
    if (rawGenConfig is Map<String, dynamic>) {
      final genConfig = Map<String, dynamic>.from(rawGenConfig);
      final rawThinking = genConfig['thinkingConfig'];
      final hadThinking = rawThinking is Map;

      if (_isGemini3OrNewer(lowerModel)) {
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
          genConfig['thinkingConfig'] = {'thinkingLevel': effectiveLevel};
        }
      } else if (_isFloatingLatestAlias(lowerModel)) {
        genConfig
          ..remove('temperature')
          ..remove('topP')
          ..remove('top_p')
          ..remove('topK')
          ..remove('top_k')
          ..remove('thinkingConfig');
      } else if (_isGemini25(lowerModel)) {
        if (hadThinking) {
          final rawBudget =
              rawThinking['thinkingBudget'] ?? rawThinking['thinking_budget'];
          genConfig['thinkingConfig'] = {
            'thinkingBudget': rawBudget is int ? rawBudget : 0,
          };
        }
      } else {
        genConfig.remove('thinkingConfig');
      }

      if (genConfig.isEmpty) {
        payload.remove('generationConfig');
      } else {
        payload['generationConfig'] = genConfig;
      }
    }

    return payload;
  }

  final List<Map<String, String>> _conversationHistory = [];
  String? _historyOwnerUid;
  int _historySessionEpoch = 0;
  String _historyEngineMode = AiConfigService.engineModeLocal;

  /// Ngữ cảnh đã tiêm ở lượt gọi gần nhất — dùng để hậu kiểm categoryId/walletId
  AiPromptContext? _lastPromptContext;
  String? _lastUserText;

  void _clearSessionScopedState() {
    _conversationHistory.clear();
    _lastPromptContext = null;
    _lastUserText = null;
  }

  void _onConfigChanged() {
    final mode = _configService.engineMode;
    if (mode != _historyEngineMode) {
      // Đổi chế độ Local <-> Cloud: xóa sạch lịch sử cũ để tuyệt đối không gửi
      // nội dung đã trò chuyện ở Local lên Google Gemini.
      _clearSessionScopedState();
      _historyEngineMode = mode;
    }
  }

  void _onSessionChanged(SessionSnapshot? snapshot) {
    if (snapshot == null ||
        snapshot.uid != _historyOwnerUid ||
        snapshot.epoch != _historySessionEpoch) {
      _clearSessionScopedState();
      _historyOwnerUid = snapshot?.uid;
      _historySessionEpoch = snapshot?.epoch ?? SessionManager.instance.epoch;
      _historyEngineMode = _configService.engineMode;
    }
  }

  void _syncSessionBoundary() {
    final currentUid = SessionManager.instance.uidOrNull;
    final currentEpoch = SessionManager.instance.epoch;
    final currentMode = _configService.engineMode;
    if (_historyOwnerUid != currentUid ||
        (currentUid != null && _historySessionEpoch != currentEpoch) ||
        (currentUid == null && _historyOwnerUid != null) ||
        _historyEngineMode != currentMode) {
      _clearSessionScopedState();
      _historyOwnerUid = currentUid;
      _historySessionEpoch = currentEpoch;
      _historyEngineMode = currentMode;
    }
  }

  bool _isSameSession(String? expectedUid, int expectedEpoch) {
    return SessionManager.instance.uidOrNull == expectedUid &&
        SessionManager.instance.epoch == expectedEpoch;
  }

  List<Map<String, String>> get conversationHistory {
    _syncSessionBoundary();
    return List.unmodifiable(_conversationHistory);
  }

  void addToHistory(String role, String text) {
    _syncSessionBoundary();
    _conversationHistory.add({'role': role, 'text': text});
    if (_conversationHistory.length > 20) {
      _conversationHistory.removeRange(0, _conversationHistory.length - 20);
    }
  }

  void clearHistory() {
    _clearSessionScopedState();
  }

  /// Kiểm tra cổng bảo mật Cloud AI (fail-closed):
  /// UID hợp lệ -> không ở Local mode -> consent tính năng ON -> mạng -> BYOK key.
  Future<CloudAiAccessDenialReason?> _checkCloudAccess({
    required CloudAiFeature feature,
    bool requireOnline = true,
    String? apiKeyOverride,
    String? expectedUid,
    int? expectedEpoch,
  }) async {
    final currentUid = SessionManager.instance.uidOrNull;
    if (currentUid == null) {
      return CloudAiAccessDenialReason.unauthenticated;
    }
    if (expectedUid != null &&
        expectedEpoch != null &&
        !SessionManager.instance.isStillValid(expectedEpoch, expectedUid)) {
      return CloudAiAccessDenialReason.unauthenticated;
    }

    await _configService.init();
    if (_configService.isLocalAi) {
      return CloudAiAccessDenialReason.localModeActive;
    }

    final granted = await _consentService.isGranted(feature);
    if (!granted) {
      return CloudAiAccessDenialReason.consentNotGranted;
    }

    if (expectedUid != null &&
        expectedEpoch != null &&
        !SessionManager.instance.isStillValid(expectedEpoch, expectedUid)) {
      return CloudAiAccessDenialReason.unauthenticated;
    }

    if (requireOnline && !_isOnline) {
      return CloudAiAccessDenialReason.offline;
    }

    final key = (apiKeyOverride != null && apiKeyOverride.trim().isNotEmpty)
        ? apiKeyOverride.trim()
        : _configService.apiKey;
    if (key.isEmpty) {
      return CloudAiAccessDenialReason.missingApiKey;
    }

    return null;
  }

  static String cloudAccessDenialMessage(
    CloudAiAccessDenialReason reason,
    CloudAiFeature feature,
  ) {
    switch (reason) {
      case CloudAiAccessDenialReason.unauthenticated:
        return 'Vui lòng đăng nhập tài khoản để sử dụng tính năng Cloud AI.';
      case CloudAiAccessDenialReason.localModeActive:
        return 'Ứng dụng đang chạy chế độ Local AI (Qwen 2.5) nên không gửi dữ liệu lên Google Gemini. Hãy chuyển sang Cloud Gemini và cấp quyền trong Cài đặt AI nếu bạn muốn dùng tính năng này.';
      case CloudAiAccessDenialReason.consentNotGranted:
        switch (feature) {
          case CloudAiFeature.receiptOcr:
            return 'Bạn chưa cấp quyền gửi ảnh hóa đơn lên Google Gemini (OCR). Hãy bật quyền Quét hóa đơn Cloud trong Cài đặt AI nếu muốn sử dụng.';
          case CloudAiFeature.voice:
            return 'Bạn chưa cấp quyền gửi âm thanh lên Google Gemini (Voice). Hãy bật quyền Giọng nói Cloud trong Cài đặt AI hoặc dùng nhận diện giọng nói của thiết bị.';
          case CloudAiFeature.chat:
            return 'Bạn chưa cấp quyền gửi nội dung trò chuyện lên Google Gemini. Hãy bật quyền Mono AI Chat Cloud trong Cài đặt AI hoặc tiếp tục dùng Local AI.';
          case CloudAiFeature.financialInsights:
            return 'Bạn chưa cấp quyền gửi dữ liệu tổng hợp ẩn danh lên Google Gemini cho Phân tích tài chính.';
        }
      case CloudAiAccessDenialReason.missingApiKey:
        return 'Tài khoản hiện tại chưa cấu hình Google Gemini API Key cá nhân (BYOK). Vui lòng nhập Key trong Cài đặt AI.';
      case CloudAiAccessDenialReason.offline:
        return 'Thiết bị đang ngoại tuyến. Vui lòng kiểm tra kết nối Internet để sử dụng Cloud AI.';
    }
  }

  /// Kiểm tra kết nối tới Gemini API bằng HTTP header `x-goog-api-key` (không đặt key trên URL).
  Future<bool> testConnection({String? customApiKey}) async {
    final key = (customApiKey != null && customApiKey.trim().isNotEmpty)
        ? customApiKey.trim()
        : _configService.apiKey;
    if (key.isEmpty) return false;

    final modelsToTry = [_primaryModel, _fallbackModel, 'gemini-3.8-flash'];

    for (final model in modelsToTry) {
      try {
        final url = buildGeminiGenerateContentUri(model);
        final response = await _client
            .post(
              url,
              headers: buildGeminiHeaders(key),
              body: jsonEncode({
                'contents': [
                  {
                    'parts': [
                      {'text': 'Ping'},
                    ],
                  },
                ],
              }),
            )
            .timeout(const Duration(seconds: 8));

        if (response.statusCode == 200) {
          return true;
        }

        AiLogSanitizer.logRedacted(
          operation: 'test_connection',
          model: model,
          statusCode: response.statusCode,
          errorKind: AiLogSanitizer.classifyError(
            statusCode: response.statusCode,
          ),
        );
      } catch (e) {
        AiLogSanitizer.logRedacted(
          operation: 'test_connection',
          model: model,
          errorKind: AiLogSanitizer.classifyError(error: e),
        );
      }
    }
    return false;
  }

  /// Phân tích câu nói / văn bản tự nhiên thành tác vụ thông minh của Trợ lý Mono
  Future<AiParsedResult> parseNaturalLanguage(
    String prompt, {
    List<Map<String, String>>? conversationHistory,
    AiTransactionItem? pendingTransaction,
  }) async {
    _syncSessionBoundary();
    final startUid = SessionManager.instance.uidOrNull;
    final startEpoch = SessionManager.instance.epoch;

    final trimmed = prompt.trim();
    if (trimmed.isEmpty) {
      return AiParsedResult.error('Vui lòng nhập nội dung.');
    }

    // 1. KIỂM TRA RANH GIỚI BẢO MẬT & QUYỀN RIÊNG TƯ
    final securityMsg = AiActionHandler().checkSecurityRestriction(trimmed);
    if (securityMsg != null) {
      return AiParsedResult(
        aiReply: securityMsg,
        transactions: [],
        actionType: AiActionType.securityRestricted,
        securityMessage: securityMsg,
      );
    }

    final lowerTrimmed = trimmed.toLowerCase();

    // 2. NHẬN DIỆN TIN NHẮN BIẾN ĐỘNG SỐ DƯ NGÂN HÀNG / VÍ ĐIỆN TỬ (SMS Parser)
    if (BankSmsParserService().isBankSmsOrNotification(trimmed)) {
      final parseRes = BankSmsParserService().parse(trimmed);
      if (parseRes != null) {
        return AiParsedResult(
          aiReply:
              'Mono đã phát hiện tin nhắn biến động số dư từ **${parseRes.bankName}**. Bạn có muốn ghi nhận khoản này vào sổ không?',
          transactions: [],
          actionType: AiActionType.bankSmsImport,
          bankSmsResult: parseRes,
        );
      }
    }

    // 3. TÍNH TOÁN & CHIA TIỀN HÓA ĐƠN NHÓM THÔNG MINH (Group Bill Split)
    final isSalaryOrPersonalBudgetQuery =
        lowerTrimmed.contains('lương') ||
        lowerTrimmed.contains('nhận lương') ||
        lowerTrimmed.contains('tiền lương') ||
        lowerTrimmed.contains('thu nhập') ||
        lowerTrimmed.contains('hợp lý') ||
        lowerTrimmed.contains('phân bổ') ||
        lowerTrimmed.contains('quản lý') ||
        lowerTrimmed.contains('50/30/20') ||
        lowerTrimmed.contains('tiền còn lại');

    final isSplitQuery =
        !isSalaryOrPersonalBudgetQuery &&
        (lowerTrimmed.contains('chia bill') ||
            lowerTrimmed.contains('chia tiền ăn') ||
            lowerTrimmed.contains('chia campuchia') ||
            ((lowerTrimmed.contains('chia') ||
                    lowerTrimmed.contains('share')) &&
                (lowerTrimmed.contains('người') ||
                    lowerTrimmed.contains('đều') ||
                    lowerTrimmed.contains('bill'))));
    if (isSplitQuery &&
        lowerTrimmed != 'chi tiêu nhóm' &&
        lowerTrimmed != 'chia tiền') {
      final splitRes = GroupBillSplitService().parseAndSplit(trimmed);
      return AiParsedResult(
        aiReply: splitRes.shareSummaryText,
        transactions: [],
        actionType: AiActionType.splitBill,
        splitBillResult: splitRes,
      );
    }

    // 3b. BÁO CÁO TÀI CHÍNH, XUẤT BÁO CÁO & TRA CỨU CHI TIÊU THEO KỲ (TẤT ĐỊNH, KHÔNG ĐỂ LLM ĐOÁN)
    final deterministicReportRes = await tryHandleDeterministicReportOrQuery(
      trimmed,
      nowOverride: _now,
      reportLoaderOverride: _reportLoaderForTesting,
    );
    if (deterministicReportRes != null) {
      if (_isSameSession(startUid, startEpoch)) {
        addToHistory('user', trimmed);
        addToHistory('model', deterministicReportRes.aiReply);
      }
      return deterministicReportRes;
    }

    // 4. TÍNH TOÁN NGỮ CẢNH TÀI CHÍNH & THẺ THỐNG KÊ CHUYÊN SÂU
    SafeDailySpendResult? attachedSafeDaily;
    MonthEndForecastResult? attachedForecast;
    LatteFactorResult? attachedLatteFactor;
    SavingsRoadmapResult? attachedRoadmap;
    PersonalSpendingQueryResult? attachedSpendingQuery;
    SpendingTrendResult? attachedSpendingTrend;
    FinancialHealthScoreResult? attachedHealthScore;
    RecurringDetectionResult? attachedRecurring;

    final sbExtraContext = StringBuffer();

    try {
      if (lowerTrimmed.contains('được tiêu bao nhiêu') ||
          lowerTrimmed.contains('mỗi ngày được tiêu') ||
          lowerTrimmed.contains('hạn mức ngày') ||
          lowerTrimmed.contains('tiêu an toàn')) {
        attachedSafeDaily = await FinancialAdvisorService()
            .calculateSafeDailyBudget();
        sbExtraContext.writeln(
          '• Phân tích hạn mức chi an toàn hôm nay: ${attachedSafeDaily.advice}',
        );
      } else if (lowerTrimmed.contains('dự báo') ||
          lowerTrimmed.contains('dự đoán') ||
          lowerTrimmed.contains('cuối tháng') ||
          lowerTrimmed.contains('thâm hụt') ||
          lowerTrimmed.contains('cháy túi')) {
        attachedForecast = await FinancialAdvisorService()
            .forecastMonthEndBalance();
        sbExtraContext.writeln(
          '• Phân tích dự báo tài chính cuối tháng: ${attachedForecast.summary}',
        );
      } else if (lowerTrimmed.contains('thủng ví') ||
          lowerTrimmed.contains('tiêu vặt') ||
          lowerTrimmed.contains('lặt vặt') ||
          lowerTrimmed.contains('latte factor')) {
        attachedLatteFactor = await FinancialAdvisorService()
            .analyzeLatteFactor();
        sbExtraContext.writeln(
          '• Phân tích thói quen tiêu vặt thủng ví: ${attachedLatteFactor.advice}',
        );
      } else if (lowerTrimmed.contains('lộ trình tiết kiệm') ||
          lowerTrimmed.contains('tiết kiệm để mua') ||
          lowerTrimmed.contains('để dành mua')) {
        final amount = GroupBillSplitService()
            .parseAndSplit(trimmed)
            .totalAmount;
        String goalTitle = 'Mục tiêu tiết kiệm';
        final goalMatch = RegExp(
          r'(?:mua|tiết kiệm cho|để)\s+([^0-9.,]+)',
          caseSensitive: false,
        ).firstMatch(trimmed);
        if (goalMatch != null) {
          final raw = goalMatch.group(1)!.trim();
          if (raw.isNotEmpty && raw.length <= 30) {
            goalTitle = 'Mua ${raw[0].toUpperCase()}${raw.substring(1)}';
          }
        }
        attachedRoadmap = await FinancialAdvisorService()
            .generateSavingsRoadmap(
              goalTitle: goalTitle,
              targetAmount: amount > 0 ? amount : 15000000,
            );
        sbExtraContext.writeln(
          '• Phân tích lộ trình tiết kiệm: ${attachedRoadmap.planExplanation}',
        );
      } else if (lowerTrimmed.contains('xu hướng chi tiêu') ||
          lowerTrimmed.contains('xu hướng tiêu') ||
          lowerTrimmed.contains('chi tiêu bất thường') ||
          lowerTrimmed.contains('so sánh chi tiêu')) {
        attachedSpendingTrend = await FinancialAdvisorService()
            .analyzeSpendingTrends(
              period: lowerTrimmed.contains('tháng') ? 'month' : 'week',
            );
        sbExtraContext.writeln(
          '• Phân tích xu hướng chi tiêu: ${attachedSpendingTrend.advice}',
        );
      } else if (lowerTrimmed.contains('điểm tài chính') ||
          lowerTrimmed.contains('sức khỏe tài chính') ||
          lowerTrimmed.contains('điểm sức khỏe')) {
        attachedHealthScore = await FinancialAdvisorService()
            .calculateFinancialHealthScore();
        sbExtraContext.writeln(
          '• Phân tích điểm sức khỏe tài chính: ${attachedHealthScore.summaryAdvice}',
        );
      } else if (lowerTrimmed.contains('khoản định kỳ') ||
          lowerTrimmed.contains('chi phí cố định') ||
          lowerTrimmed.contains('chi tiêu định kỳ')) {
        attachedRecurring = await FinancialAdvisorService()
            .detectRecurringTransactions();
        sbExtraContext.writeln(
          '• Phân tích các khoản chi phí cố định: ${attachedRecurring.summary}',
        );
      } else if (lowerTrimmed.contains('mức chi tiêu') ||
          lowerTrimmed.contains('đã tiêu') ||
          lowerTrimmed.contains('tiêu hết') ||
          lowerTrimmed.contains('chi hết') ||
          lowerTrimmed.contains('tiêu những gì') ||
          lowerTrimmed.contains('đã chi') ||
          (lowerTrimmed.contains('chi tiêu') &&
              (lowerTrimmed.contains('nhiều nhất') ||
                  lowerTrimmed.contains('như thế nào') ||
                  lowerTrimmed.contains('bao nhiêu') ||
                  lowerTrimmed.contains('việc nào'))) ||
          lowerTrimmed.contains('việc nào nhiều nhất') ||
          lowerTrimmed.contains('cho cái gì nhiều nhất') ||
          lowerTrimmed.contains('chi nhiều nhất') ||
          lowerTrimmed.contains('khoản chi lớn nhất')) {
        attachedSpendingQuery = await FinancialAdvisorService()
            .queryPersonalSpending(trimmed);
        sbExtraContext.writeln(
          '• Tra cứu dữ liệu chi tiêu thực tế từ sổ: ${attachedSpendingQuery.answerText}',
        );
      }
      if (isSalaryOrPersonalBudgetQuery) {
        final salaryAdvice = await AiActionHandler().generateFinancialAdvice(
          specificQuery: trimmed,
        );
        sbExtraContext.writeln(
          '• Kế hoạch phân bổ tài chính & tiền lương (50/30/20): ${salaryAdvice.summaryText}',
        );
      }
    } catch (_) {
      AiLogSanitizer.logRedacted(
        operation: 'extra_context_extract',
        errorKind: AiErrorKind.unknown,
      );
    }

    if (!_isSameSession(startUid, startEpoch)) {
      return AiParsedResult.error('Phiên đăng nhập đã thay đổi.');
    }

    // 5. KIỂM TRA CHẾ ĐỘ ENGINE: ƯU TIÊN MÔ HÌNH LOCAL QWEN 2.5 1.5B (ON-DEVICE)
    await _configService.init();
    if (!_isSameSession(startUid, startEpoch)) {
      return AiParsedResult.error('Phiên đăng nhập đã thay đổi.');
    }
    if (_configService.isLocalAi) {
      final qwenRes = await LocalQwenService().queryLocalQwen(
        trimmed,
        conversationHistory: conversationHistory,
      );
      if (!_isSameSession(startUid, startEpoch)) {
        return AiParsedResult.error('Phiên đăng nhập đã thay đổi.');
      }

      if (qwenRes != null && qwenRes.isSuccess) {
        final enrichedRes = AiParsedResult(
          aiReply: qwenRes.aiReply,
          transactions: qwenRes.transactions,
          actionType: qwenRes.actionType,
          themeMode: qwenRes.themeMode,
          language: qwenRes.language,
          reportPeriod: qwenRes.reportPeriod,
          navigationTarget: qwenRes.navigationTarget,
          needsAmount: qwenRes.needsAmount,
          securityMessage: qwenRes.securityMessage,
          financialAdvice: qwenRes.financialAdvice,
          bankSmsResult: qwenRes.bankSmsResult,
          splitBillResult: qwenRes.splitBillResult,
          safeDailyResult: attachedSafeDaily ?? qwenRes.safeDailyResult,
          forecastResult: attachedForecast ?? qwenRes.forecastResult,
          latteFactorResult: attachedLatteFactor ?? qwenRes.latteFactorResult,
          savingsRoadmapResult: attachedRoadmap ?? qwenRes.savingsRoadmapResult,
          spendingQueryResult:
              attachedSpendingQuery ?? qwenRes.spendingQueryResult,
          spendingTrendResult:
              attachedSpendingTrend ?? qwenRes.spendingTrendResult,
          financialHealthScoreResult:
              attachedHealthScore ?? qwenRes.financialHealthScoreResult,
          recurringDetectionResult:
              attachedRecurring ?? qwenRes.recurringDetectionResult,
        );

        final dateRes = _applySmartDateTimeGuardrail(enrichedRes, trimmed);
        final finalOutput = _applySmartSemanticGuardrail(dateRes, trimmed);
        if (_isSameSession(startUid, startEpoch)) {
          addToHistory('user', trimmed);
          addToHistory('model', finalOutput.aiReply);
        }
        return finalOutput;
      }
      // Khi không có kết nối tới server Qwen, tiếp tục xuống bên dưới để chạy Instant Offline Engine
    }

    // ══════════════════════════════════════════════════════════════════════
    // A. KHI CHỌN CHẾ ĐỘ CLOUD GEMINI: PHẢI VƯỢT QUA CỔNG CONSENT + BYOK + UID
    // ══════════════════════════════════════════════════════════════════════
    final cloudDenial = await _checkCloudAccess(
      feature: CloudAiFeature.chat,
      expectedUid: startUid,
      expectedEpoch: startEpoch,
    );

    if (cloudDenial == null && _isSameSession(startUid, startEpoch)) {
      // 2. Bơm bức tranh tài chính thời gian thực của người dùng vào Prompt
      final financialContext = _financialContextProviderForTesting != null
          ? await _financialContextProviderForTesting!()
          : await AiFinancialContextService().buildFinancialContextPrompt();
      final nowDt = DateTime.now();
      // Context Injection: danh mục + ví thực tế của user + thời điểm hiện tại
      final promptCtx = _promptContextProviderForTesting != null
          ? await _promptContextProviderForTesting!(nowDt)
          : await AiPromptContextLoader.load(now: nowDt);
      if (!_isSameSession(startUid, startEpoch)) {
        return AiParsedResult.error('Phiên đăng nhập đã thay đổi.');
      }
      _lastPromptContext = promptCtx;
      _lastUserText = trimmed;
      final systemInstruction = AiSystemPromptBuilder.build(
        promptCtx,
        financialContext: financialContext,
        extraContext: sbExtraContext.toString(),
      );

      final historyToUse = conversationHistory ?? _conversationHistory;
      final bodyPayload = buildNluRequestPayload(
        systemInstruction: systemInstruction,
        userPrompt: trimmed,
        conversationHistory: historyToUse,
      );

      // Nâng timeout lên 10.000ms (10 giây) để Gemini 3.6/3.8 Flash xử lý trọn vẹn và thông minh
      final result = await _sendRequest(
        bodyPayload,
        timeout: const Duration(seconds: 10),
        requiredFeature: CloudAiFeature.chat,
        expectedUid: startUid,
        expectedEpoch: startEpoch,
      );

      if (!_isSameSession(startUid, startEpoch)) {
        return AiParsedResult.error('Phiên đăng nhập đã thay đổi.');
      }

      // Nếu consent bị thu hồi hoặc đã tắt Cloud trong lúc request đang chạy:
      // hủy bỏ hoàn toàn phản hồi, KHÔNG hiển thị, KHÔNG lưu history và KHÔNG fallback.
      if (result.cloudDenialReason != null) {
        return result;
      }

      if (result.isSuccess) {
        // Kiểm tra lần cuối trước khi trả kết quả và ghi history Cloud.
        final stillAllowed =
            !_configService.isLocalAi &&
            await _consentService.isGranted(CloudAiFeature.chat);
        if (!stillAllowed) {
          final reason = _configService.isLocalAi
              ? CloudAiAccessDenialReason.localModeActive
              : CloudAiAccessDenialReason.consentNotGranted;
          return AiParsedResult.cloudAccessDenied(
            reason: reason,
            feature: CloudAiFeature.chat,
            message: cloudAccessDenialMessage(reason, CloudAiFeature.chat),
          );
        }

        // Đính kèm các thẻ dữ liệu chuyên sâu vào kết quả trả về cho UI
        final finalRes = AiParsedResult(
          aiReply: result.aiReply,
          transactions: result.transactions,
          actionType: result.actionType,
          themeMode: result.themeMode,
          language: result.language,
          reportPeriod: result.reportPeriod,
          navigationTarget: result.navigationTarget,
          needsAmount: result.needsAmount,
          securityMessage: result.securityMessage,
          financialAdvice: result.financialAdvice,
          bankSmsResult: result.bankSmsResult,
          splitBillResult: result.splitBillResult,
          safeDailyResult: attachedSafeDaily,
          forecastResult: attachedForecast,
          latteFactorResult: attachedLatteFactor,
          savingsRoadmapResult: attachedRoadmap,
          spendingQueryResult: attachedSpendingQuery,
          spendingTrendResult: attachedSpendingTrend,
          financialHealthScoreResult: attachedHealthScore,
          recurringDetectionResult: attachedRecurring,
          transferData: result.transferData,
          nluIntent: result.nluIntent,
          missingFields: result.missingFields,
          clarifyQuestion: result.clarifyQuestion,
          statsQuery: result.statsQuery,
        );
        final dateRes = _applySmartDateTimeGuardrail(finalRes, trimmed);
        final finalOutput = _applySmartSemanticGuardrail(dateRes, trimmed);
        if (_isSameSession(startUid, startEpoch) && !_configService.isLocalAi) {
          addToHistory('user', trimmed);
          addToHistory('model', finalOutput.aiReply);
        }
        return finalOutput;
      }
    }

    if (!_isSameSession(startUid, startEpoch)) {
      return AiParsedResult.error('Phiên đăng nhập đã thay đổi.');
    }

    // ══════════════════════════════════════════════════════════════════════
    // B. KHI NGOẠI TUYẾN HOẶC KHI GEMINI BỊ CHẶN / GẶP SỰ CỐ (OFFLINE FALLBACK)
    // ══════════════════════════════════════════════════════════════════════
    final offlineRes = await _handleOfflineFallback(
      trimmed,
      lowerTrimmed,
      pendingTransaction: pendingTransaction,
    );
    if (!_isSameSession(startUid, startEpoch)) {
      return AiParsedResult.error('Phiên đăng nhập đã thay đổi.');
    }
    final offlineDateRes = _applySmartDateTimeGuardrail(offlineRes, trimmed);
    final offlineOutput = _applySmartSemanticGuardrail(offlineDateRes, trimmed);
    if (_isSameSession(startUid, startEpoch)) {
      addToHistory('user', trimmed);
      addToHistory('model', offlineOutput.aiReply);
    }
    return offlineOutput;
  }

  /// Xử lý tất định bằng code cục bộ (không gọi LLM) cho các yêu cầu:
  /// - Xuất báo cáo tài chính theo kỳ (VD: "xuất báo cáo tài chính tháng 12 năm 2026")
  /// - Xem báo cáo tài chính/chi tiêu theo kỳ (VD: "báo cáo tháng 12", "báo cáo năm 2026")
  /// - Hỏi chi tiêu theo kỳ (VD: "tháng 12 tôi chi bao nhiêu", "tháng trước tiêu bao nhiêu")
  ///
  /// Số liệu luôn lấy trực tiếp từ [FinancialReportLoader] / [FinancialReportBuilder].
  Future<AiParsedResult?> tryHandleDeterministicReportOrQuery(
    String trimmed, {
    DateTime? nowOverride,
    FinancialReportLoader? reportLoaderOverride,
  }) async {
    final folded = VnText.fold(trimmed).replaceAll(RegExp(r'\s+'), ' ').trim();
    if (folded.isEmpty) return null;

    final current = nowOverride ?? _now;
    final loader = reportLoaderOverride ?? _reportLoaderForTesting;

    final isExportPhrase =
        folded.contains('xuat bao cao') ||
        folded.contains('xuat file') ||
        folded.contains('xuat excel') ||
        folded.contains('xuat pdf') ||
        folded.contains('xuat csv') ||
        folded.contains('xuat json') ||
        folded.contains('tai bao cao') ||
        folded.contains('export report');

    final isReportPhrase =
        folded.contains('bao cao tai chinh') ||
        folded.contains('bao cao chi tieu') ||
        folded.contains('bao cao thu chi') ||
        folded.contains('bao cao thang') ||
        folded.contains('bao cao nam') ||
        folded.contains('bao cao tuan') ||
        folded.contains('bao cao hom') ||
        folded.contains('bao cao quy') ||
        RegExp(r'\bbao cao q[0-9]').hasMatch(folded) ||
        folded.startsWith('bao cao') ||
        folded.contains('xem bao cao');

    final isSpendingQuestion =
        folded.contains('chi bao nhieu') ||
        folded.contains('tieu bao nhieu') ||
        RegExp(r'\bda (?:chi|tieu)\b').hasMatch(folded) ||
        RegExp(r'\b(?:chi|tieu) het\b').hasMatch(folded) ||
        folded.contains('muc chi tieu') ||
        folded.contains('tieu nhung gi') ||
        folded.contains('viec nao nhieu nhat') ||
        folded.contains('cho cai gi nhieu nhat') ||
        folded.contains('khoan chi lon nhat') ||
        folded.contains('chi nhieu nhat') ||
        (folded.contains('chi tieu') &&
            (folded.contains('nhieu nhat') ||
                folded.contains('nhu the nao') ||
                folded.contains('bao nhieu') ||
                folded.contains('viec nao')));

    if (!isExportPhrase && !isReportPhrase && !isSpendingQuestion) {
      return null;
    }

    // Câu ghi giao dịch có số tiền (VD: "đóng học phí quý 4 5 triệu", "đã chi học phí quý 4 5 triệu")
    // không được hiểu nhầm thành câu hỏi tra cứu chi tiêu.
    final hasExplicitAmount = VnAmountParser.extractAll(trimmed).isNotEmpty;
    final hasQuestionCue =
        folded.contains('bao nhieu') ||
        folded.contains('nhieu nhat') ||
        folded.contains('lon nhat') ||
        folded.contains('nhung gi') ||
        folded.contains('nhu the nao') ||
        folded.contains('viec nao') ||
        folded.contains('cai gi') ||
        folded.contains('muc chi tieu') ||
        folded.contains('tong chi') ||
        trimmed.contains('?');
    if (!isExportPhrase &&
        !isReportPhrase &&
        hasExplicitAmount &&
        !hasQuestionCue) {
      return null;
    }

    final parsedPeriod = ReportPeriodParser.parse(trimmed, now: current);

    // 1. Yêu cầu xuất báo cáo (VD: "xuất báo cáo tài chính tháng 12 năm 2026")
    if (isExportPhrase) {
      if (parsedPeriod.isNotSpecified) {
        // Giữ tương thích lệnh điều hướng ngắn không nêu kỳ (VD: "xuất excel", "xuất báo cáo").
        return AiParsedResult(
          aiReply:
              'Đang mở màn hình Xuất báo cáo (PDF/Excel/CSV/JSON) cho bạn nhé! 📄',
          transactions: [],
          actionType: AiActionType.navigateScreen,
          navigationTarget: 'exportReport',
        );
      }
      if (parsedPeriod.isUnsupported) {
        return AiParsedResult(
          aiReply: parsedPeriod.clarifyMessage!,
          transactions: [],
          actionType: AiActionType.generalChat,
        );
      }
      final requestedFormat = ReportPeriodParser.parseRequestedExportFormat(
        trimmed,
      );
      final report = await AiActionHandler().generateSpendingReport(
        parsedPeriod.canonicalPeriodKey,
        rawQuery: trimmed,
        now: current,
        reportLoader: loader,
        requestedExportFormat: requestedFormat,
        isExportRequest: true,
      );
      return AiParsedResult(
        aiReply: report.summaryText,
        transactions: [],
        actionType: AiActionType.spendingReport,
        reportPeriod: parsedPeriod.canonicalPeriodKey,
        navigationTarget: 'exportReport',
        spendingReport: report,
      );
    }

    // 2. Yêu cầu xem báo cáo tài chính/chi tiêu theo kỳ
    if (isReportPhrase) {
      if (parsedPeriod.isUnsupported) {
        return AiParsedResult(
          aiReply: parsedPeriod.clarifyMessage!,
          transactions: [],
          actionType: AiActionType.generalChat,
        );
      }
      final effectivePeriod = parsedPeriod.isResolved
          ? parsedPeriod
          : ReportPeriodParser.parse('tháng này', now: current);
      final report = await AiActionHandler().generateSpendingReport(
        effectivePeriod.canonicalPeriodKey,
        rawQuery: parsedPeriod.isResolved ? trimmed : 'tháng này',
        now: current,
        reportLoader: loader,
      );
      return AiParsedResult(
        aiReply: report.summaryText,
        transactions: [],
        actionType: AiActionType.spendingReport,
        reportPeriod: effectivePeriod.canonicalPeriodKey,
        spendingReport: report,
      );
    }

    // 3. Câu hỏi chi tiêu theo kỳ (VD: "tháng 12 tôi chi bao nhiêu")
    if (isSpendingQuestion) {
      if (parsedPeriod.isUnsupported) {
        return AiParsedResult(
          aiReply: parsedPeriod.clarifyMessage!,
          transactions: [],
          actionType: AiActionType.generalChat,
        );
      }
      final queryRes = await FinancialAdvisorService().queryPersonalSpending(
        trimmed,
        now: current,
        reportLoader: loader,
      );
      return AiParsedResult(
        aiReply: queryRes.answerText,
        transactions: [],
        actionType: AiActionType.spendingQuery,
        spendingQueryResult: queryRes,
      );
    }

    return null;
  }

  /// Hỗ trợ xử lý ngoại tuyến toàn diện cho Local AI Engine
  Future<AiParsedResult> handleLocalOfflineFallback(
    String trimmed, {
    AiTransactionItem? pendingTransaction,
  }) async {
    final offlineRes = await _handleOfflineFallback(
      trimmed,
      trimmed.toLowerCase(),
      pendingTransaction: pendingTransaction,
    );
    final offlineDateRes = _applySmartDateTimeGuardrail(offlineRes, trimmed);
    return _applySmartSemanticGuardrail(offlineDateRes, trimmed);
  }

  /// Xử lý chế độ Ngoại tuyến thông minh & Graceful Degradation (0ms Lag)
  Future<AiParsedResult> _handleOfflineFallback(
    String trimmed,
    String lowerTrimmed, {
    AiTransactionItem? pendingTransaction,
  }) async {
    // 1. Nhận diện lệnh nhanh cục bộ (Theme, Language, Điều khiển màn hình, Lời chào cơ bản)
    final localAction = _matchLocalIntent(trimmed);
    if (localAction != null) {
      return localAction;
    }

    // 2. Tra cứu chi tiêu cá nhân từ SQLite (Phân tích khoảng thời gian linh hoạt, top danh mục, khoản chi lớn nhất)
    final isSpendingQuery =
        lowerTrimmed.contains('mức chi tiêu') ||
        lowerTrimmed.contains('đã tiêu') ||
        lowerTrimmed.contains('tiêu hết') ||
        lowerTrimmed.contains('chi hết') ||
        lowerTrimmed.contains('tiêu những gì') ||
        lowerTrimmed.contains('đã chi') ||
        (lowerTrimmed.contains('chi tiêu') &&
            (lowerTrimmed.contains('nhiều nhất') ||
                lowerTrimmed.contains('như thế nào') ||
                lowerTrimmed.contains('bao nhiêu') ||
                lowerTrimmed.contains('việc nào'))) ||
        lowerTrimmed.contains('việc nào nhiều nhất') ||
        lowerTrimmed.contains('cho cái gì nhiều nhất') ||
        lowerTrimmed.contains('khoản chi lớn nhất') ||
        lowerTrimmed.contains('chi nhiều nhất');

    final hasTimeOrQueryContext =
        lowerTrimmed.contains('ngày') ||
        lowerTrimmed.contains('tuần') ||
        lowerTrimmed.contains('tháng') ||
        lowerTrimmed.contains('năm') ||
        lowerTrimmed.contains('hôm nay') ||
        lowerTrimmed.contains('hôm qua') ||
        lowerTrimmed.contains('gần đây') ||
        lowerTrimmed.contains('vừa qua') ||
        lowerTrimmed.contains('việc nào') ||
        lowerTrimmed.contains('cái gì');

    if (isSpendingQuery && hasTimeOrQueryContext) {
      final queryRes = await FinancialAdvisorService().queryPersonalSpending(
        trimmed,
      );
      return AiParsedResult(
        aiReply: queryRes.answerText,
        transactions: [],
        actionType: AiActionType.spendingQuery,
        spendingQueryResult: queryRes,
      );
    }

    final bool hasExplicitTxAction =
        trimmed.startsWith('+') ||
        trimmed.startsWith('-') ||
        RegExp(r'(?:^|\s)[\+\-]\s*\d+').hasMatch(trimmed) ||
        lowerTrimmed.contains('vào ví') ||
        lowerTrimmed.contains('từ ví') ||
        lowerTrimmed.contains('sang ví');

    // 3. Tư vấn tài chính / Phân bổ tiền lương theo 50/30/20 & Gợi ý mục tiêu
    final isSalaryOrPersonalBudgetQuery =
        !hasExplicitTxAction &&
        (lowerTrimmed.contains('lương') ||
            lowerTrimmed.contains('nhận lương') ||
            lowerTrimmed.contains('tiền lương') ||
            lowerTrimmed.contains('thu nhập') ||
            lowerTrimmed.contains('chia tiền') ||
            lowerTrimmed.contains('chia lương') ||
            lowerTrimmed.contains('phân bổ') ||
            lowerTrimmed.contains('quản lý') ||
            lowerTrimmed.contains('50/30/20') ||
            lowerTrimmed.contains('50 30 20') ||
            lowerTrimmed.contains('tiền còn lại'));

    final isAdviceQuery =
        isSalaryOrPersonalBudgetQuery ||
        lowerTrimmed.contains('làm gì với số tiền') ||
        lowerTrimmed.contains('cách tiết kiệm') ||
        lowerTrimmed.contains('hướng dẫn tiết kiệm') ||
        lowerTrimmed.contains('tư vấn tài chính') ||
        lowerTrimmed.contains('quy tắc 50');

    if (isAdviceQuery) {
      final advice = await AiActionHandler().generateFinancialAdvice(
        specificQuery: trimmed,
      );
      return AiParsedResult(
        aiReply: advice.summaryText,
        transactions: [],
        actionType: AiActionType.financialAdvice,
        financialAdvice: advice,
        navigationTarget: advice.targetNavigation,
      );
    }

    // 4. Hạn mức chi an toàn mỗi ngày
    final isSafeSpendQuery =
        lowerTrimmed.contains('được tiêu bao nhiêu') ||
        lowerTrimmed.contains('mỗi ngày được tiêu') ||
        lowerTrimmed.contains('hạn mức ngày') ||
        lowerTrimmed.contains('tiêu an toàn') ||
        lowerTrimmed.contains('an toàn hôm nay');
    if (isSafeSpendQuery) {
      final safeRes = await FinancialAdvisorService()
          .calculateSafeDailyBudget();
      return AiParsedResult(
        aiReply: safeRes.advice,
        transactions: [],
        actionType: AiActionType.safeToSpend,
        safeDailyResult: safeRes,
      );
    }

    // 5. Dự báo tài chính cuối tháng
    final isForecastQuery =
        lowerTrimmed.contains('dự báo') ||
        lowerTrimmed.contains('dự đoán') ||
        lowerTrimmed.contains('cuối tháng') ||
        lowerTrimmed.contains('thâm hụt') ||
        lowerTrimmed.contains('cháy túi');
    if (isForecastQuery) {
      final forecastRes = await FinancialAdvisorService()
          .forecastMonthEndBalance();
      return AiParsedResult(
        aiReply: forecastRes.summary,
        transactions: [],
        actionType: AiActionType.monthEndForecast,
        forecastResult: forecastRes,
      );
    }

    // 6. Tiêu vặt gây thủng ví (Latte Factor)
    final isLatteFactorQuery =
        lowerTrimmed.contains('thủng ví') ||
        lowerTrimmed.contains('tiêu vặt') ||
        lowerTrimmed.contains('lặt vặt') ||
        lowerTrimmed.contains('latte factor');
    if (isLatteFactorQuery) {
      final latteRes = await FinancialAdvisorService().analyzeLatteFactor();
      return AiParsedResult(
        aiReply: latteRes.advice,
        transactions: [],
        actionType: AiActionType.latteFactor,
        latteFactorResult: latteRes,
      );
    }

    // 7. Lộ trình tiết kiệm theo mục tiêu
    final isRoadmapQuery =
        lowerTrimmed.contains('lộ trình tiết kiệm') ||
        lowerTrimmed.contains('tiết kiệm để mua') ||
        lowerTrimmed.contains('để dành mua');
    if (isRoadmapQuery) {
      final amount = GroupBillSplitService().parseAndSplit(trimmed).totalAmount;
      String goalTitle = 'Mục tiêu tiết kiệm';
      final goalMatch = RegExp(
        r'(?:mua|tiết kiệm cho|để)\s+([^0-9.,]+)',
        caseSensitive: false,
      ).firstMatch(trimmed);
      if (goalMatch != null) {
        final raw = goalMatch.group(1)!.trim();
        if (raw.isNotEmpty && raw.length <= 30) {
          goalTitle = 'Mua ${raw[0].toUpperCase()}${raw.substring(1)}';
        }
      }
      final roadmapRes = await FinancialAdvisorService().generateSavingsRoadmap(
        goalTitle: goalTitle,
        targetAmount: amount > 0 ? amount : 15000000,
      );
      return AiParsedResult(
        aiReply: roadmapRes.planExplanation,
        transactions: [],
        actionType: AiActionType.savingsRoadmap,
        savingsRoadmapResult: roadmapRes,
      );
    }

    // 8. Xu hướng chi tiêu & Biến động
    final isTrendQuery =
        lowerTrimmed.contains('xu hướng chi tiêu') ||
        lowerTrimmed.contains('xu hướng tiêu') ||
        lowerTrimmed.contains('chi tiêu bất thường') ||
        lowerTrimmed.contains('so sánh chi tiêu');
    if (isTrendQuery) {
      final trendRes = await FinancialAdvisorService().analyzeSpendingTrends(
        period: lowerTrimmed.contains('tháng') ? 'month' : 'week',
      );
      return AiParsedResult(
        aiReply: trendRes.advice,
        transactions: [],
        actionType: AiActionType.spendingTrends,
        spendingTrendResult: trendRes,
      );
    }

    // 9. Điểm sức khỏe tài chính
    final isHealthQuery =
        lowerTrimmed.contains('điểm tài chính') ||
        lowerTrimmed.contains('sức khỏe tài chính') ||
        lowerTrimmed.contains('điểm sức khỏe');
    if (isHealthQuery) {
      final healthRes = await FinancialAdvisorService()
          .calculateFinancialHealthScore();
      return AiParsedResult(
        aiReply: healthRes.summaryAdvice,
        transactions: [],
        actionType: AiActionType.financialHealthScore,
        financialHealthScoreResult: healthRes,
      );
    }

    // 10. Khoản chi phí cố định định kỳ
    final isRecurringQuery =
        lowerTrimmed.contains('khoản định kỳ') ||
        lowerTrimmed.contains('chi phí cố định') ||
        lowerTrimmed.contains('chi tiêu định kỳ');
    if (isRecurringQuery) {
      final recRes = await FinancialAdvisorService()
          .detectRecurringTransactions();
      return AiParsedResult(
        aiReply: recRes.summary,
        transactions: [],
        actionType: AiActionType.recurringTransactions,
        recurringDetectionResult: recRes,
      );
    }

    // 11. Báo cáo chi tiêu cục bộ
    if (lowerTrimmed.contains('báo cáo') ||
        lowerTrimmed.contains('tiêu bao nhiêu') ||
        lowerTrimmed.contains('hôm nay tiêu') ||
        lowerTrimmed.contains('tháng này tiêu') ||
        lowerTrimmed.contains('số dư') ||
        lowerTrimmed.contains('tổng chi')) {
      String period = 'today';
      if (lowerTrimmed.contains('tháng')) {
        period = 'month';
      } else if (lowerTrimmed.contains('tuần')) {
        period = 'week';
      } else if (lowerTrimmed.contains('năm')) {
        period = 'year';
      }
      final report = await AiActionHandler().generateSpendingReport(period);
      return AiParsedResult(
        aiReply: report.summaryText,
        transactions: [],
        actionType: AiActionType.spendingReport,
        reportPeriod: period,
      );
    }

    // 12. Trích xuất giao dịch rõ ràng bằng Regex cục bộ (Fallback transaction extraction)
    final fastTx = _fallbackExtractTransaction(
      trimmed,
      pendingTransaction: pendingTransaction,
    );
    if (fastTx != null &&
        (fastTx.needsAmount ||
            (fastTx.transactions.isNotEmpty &&
                fastTx.transactions.first.amount > 0))) {
      return fastTx;
    }

    // 13. Phản hồi hướng dẫn chung khi ngoại tuyến
    return AiParsedResult(
      aiReply:
          '⚡ **Trợ lý Mono đang hoạt động Ngoại tuyến**:\n\n'
          'Bạn vẫn có thể sử dụng các tính năng thiết yếu:\n'
          '• **Ghi chép thu chi**: Nhập hoặc nói (VD: *"Ăn bún bò 35k ví MoMo"*, *"Lương 15 triệu"*)\n'
          '• **Xem báo cáo**: Tra cứu tức thì (VD: *"Báo cáo hôm nay"*, *"Tháng này tiêu bao nhiêu"*)\n'
          '• **Cài đặt & Điều khiển**: Mở màn hình (VD: *"Bật chế độ tối"*, *"Mở thống kê"*)\n'
          '• **Lời khuyên tài chính**: Tư vấn số dư (VD: *"Tip tiết kiệm"*, *"Số tiền còn lại nên làm gì"*)\n\n'
          '💡 **Gợi ý:** Hãy kết nối WiFi hoặc dữ liệu di động để kích hoạt đầy đủ trí tuệ của Mono nhé! 😊',
      transactions: [],
      actionType: AiActionType.generalChat,
      isSuccess: true,
    );
  }

  /// Nhận diện lệnh nhanh cục bộ (Theme, Language, Spending Report, Navigation, Chit-Chat)
  AiParsedResult? _matchLocalIntent(String text) {
    final lower = text.toLowerCase().trim();

    // 1. Chế độ tối / sáng
    if (lower.contains('chế độ tối') ||
        lower.contains('giao diện tối') ||
        lower.contains('dark mode') ||
        lower.contains('bật nền đen') ||
        lower == 'tối') {
      return AiParsedResult(
        aiReply: 'Đã chuyển sang giao diện tối cho bạn rồi nhé! 🌙',
        transactions: [],
        actionType: AiActionType.changeTheme,
        themeMode: 'dark',
      );
    }
    if (lower.contains('chế độ sáng') ||
        lower.contains('giao diện sáng') ||
        lower.contains('light mode') ||
        lower.contains('bật nền sáng') ||
        lower == 'sáng') {
      return AiParsedResult(
        aiReply: 'Đã chuyển sang giao diện sáng cho bạn rồi nhé! ☀️',
        transactions: [],
        actionType: AiActionType.changeTheme,
        themeMode: 'light',
      );
    }

    // 2. Ngôn ngữ
    if (lower.contains('tiếng anh') ||
        lower.contains('english') ||
        lower.contains('chuyển sang tiếng anh')) {
      return AiParsedResult(
        aiReply: 'App language has been switched to English! 🇺🇸',
        transactions: [],
        actionType: AiActionType.changeLanguage,
        language: 'en',
      );
    }
    if (lower.contains('tiếng việt') ||
        lower.contains('vietnamese') ||
        lower.contains('chuyển sang tiếng việt')) {
      return AiParsedResult(
        aiReply: 'Đã đổi ngôn ngữ ứng dụng sang Tiếng Việt! 🇻🇳',
        transactions: [],
        actionType: AiActionType.changeLanguage,
        language: 'vi',
      );
    }

    // 3. Báo cáo chi tiêu
    if (lower.contains('báo cáo') ||
        lower.contains('tiêu bao nhiêu') ||
        lower.contains('chi bao nhiêu') ||
        lower.contains('hôm nay tiêu') ||
        lower.contains('tháng này tiêu')) {
      final parsed = ReportPeriodParser.parse(text, now: _now);
      if (parsed.isUnsupported) {
        return AiParsedResult(
          aiReply: parsed.clarifyMessage!,
          transactions: [],
          actionType: AiActionType.generalChat,
        );
      }
      final periodKey = parsed.isResolved ? parsed.canonicalPeriodKey : 'month';
      return AiParsedResult(
        aiReply: 'Đang tổng hợp báo cáo chi tiêu cho bạn...',
        transactions: [],
        actionType: AiActionType.spendingReport,
        reportPeriod: periodKey,
      );
    }

    // 3b. Nhận diện hành động Chuyển tiền / Rút tiền giữa các ví (Fast Local Intent)
    final transferMatch = RegExp(
      r'(?:chuyển|rút|nạp)\s+(?:khoản\s+)?(\d+(?:[\.,]\d+)?\s*(?:k|nghìn|ngàn|tr|triệu|củ|đ|đồng|vnd)?)\s+(?:từ\s+(?:ví\s+)?([a-zA-Z0-9\sà-ỹÀ-Ỹ]+?)\s+)?(?:sang|về|qua|vào)\s+(?:ví\s+)?([a-zA-Z0-9\sà-ỹÀ-Ỹ]+)',
      caseSensitive: false,
    ).firstMatch(text);

    if (transferMatch != null) {
      final rawAmount = transferMatch.group(1) ?? '0';
      final source =
          transferMatch.group(2)?.trim() ??
          (lower.contains('rút') ? 'Ngân hàng' : 'Tiền mặt');
      final target =
          transferMatch.group(3)?.trim() ??
          (lower.contains('rút') ? 'Tiền mặt' : 'Ngân hàng');
      final amount = CurrencyUtils.parseNaturalAmount(rawAmount);

      if (amount > 0) {
        final replyText =
            '✨ Mono đã ghi nhận yêu cầu chuyển **${CurrencyUtils.formatCurrency(amount)}** từ **$source** sang **$target**.\n\n'
            '🎯 Bạn vui lòng nhấn nút bên dưới để xác nhận chuyển tiền nhé!';
        return AiParsedResult(
          aiReply: replyText,
          transactions: [],
          actionType: AiActionType.transferMoney,
          transferData: TransferMoneyData(
            amount: amount,
            sourceWalletName: source,
            targetWalletName: target,
            note: 'Chuyển tiền qua Trợ lý Mono',
          ),
          isSuccess: true,
        );
      }
    }

    // 4. ĐIỀU KHIỂN TẤT CẢ MÀN HÌNH & TÍNH NĂNG ỨNG DỤNG (0ms Fast Intent)
    // Thống kê & Biểu đồ
    if (lower.contains('mở thống kê') ||
        lower.contains('xem thống kê') ||
        lower.contains('biểu đồ') ||
        lower == 'thống kê' ||
        lower.contains('phân tích chi tiêu')) {
      return AiParsedResult(
        aiReply: 'Đang mở màn hình Thống kê chi tiêu cho bạn nhé! 📊',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'statistics',
      );
    }
    // Lịch theo dõi thu chi
    if (lower.contains('mở lịch') ||
        lower.contains('xem lịch') ||
        lower == 'lịch' ||
        lower.contains('lịch thu chi') ||
        lower.contains('chi tiêu theo ngày')) {
      return AiParsedResult(
        aiReply: 'Đang mở Lịch theo dõi thu chi cho bạn nhé! 📅',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'calendar',
      );
    }
    // Quản lý ví tiền
    if (lower.contains('mở ví') ||
        lower.contains('quản lý ví') ||
        lower.contains('danh sách ví') ||
        lower.contains('xem ví') ||
        lower == 'ví tiền') {
      return AiParsedResult(
        aiReply: 'Đang mở màn hình Quản lý ví tiền cho bạn! 👛',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'wallets',
      );
    }
    // Chi tiêu nhóm (chỉ khi người dùng muốn mở tính năng hoặc quản lý nhóm, không phải câu hỏi chia tiền lương hay phân bổ tài chính)
    final isSalaryOrPersonalBudget =
        lower.contains('lương') ||
        lower.contains('nhận lương') ||
        lower.contains('tiền lương') ||
        lower.contains('thu nhập') ||
        lower.contains('chia lương') ||
        lower.contains('hợp lý') ||
        lower.contains('phân bổ') ||
        lower.contains('50/30/20') ||
        lower.contains('50 30 20') ||
        lower.contains('như thế nào');

    if (!isSalaryOrPersonalBudget &&
        (lower.contains('chi tiêu nhóm') ||
            lower == 'chia tiền' ||
            lower.contains('mở chia tiền') ||
            lower.contains('quỹ nhóm') ||
            lower.contains('mở nhóm') ||
            lower == 'nhóm')) {
      return AiParsedResult(
        aiReply: 'Đang mở tính năng Chi tiêu nhóm cho bạn nhé! 👥',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'groupExpense',
      );
    }

    // Mẹo tiết kiệm chi tiêu (Saving Tips) (0ms Fast Intent)
    if (lower.contains('tip tiết kiệm') ||
        lower.contains('mẹo tiết kiệm') ||
        lower.contains('mẹo cắt giảm') ||
        lower.contains('cách tiết kiệm') ||
        lower.contains('tiết kiệm hơn') ||
        lower.contains('bớt tiêu xài') ||
        lower.contains('làm sao để tiết kiệm') ||
        lower.contains('làm sao tiết kiệm') ||
        lower.contains('tiết kiệm hiệu quả') ||
        (lower.contains('tiết kiệm') &&
            (lower.contains('hiệu quả') ||
                lower.contains('làm sao') ||
                lower.contains('mẹo') ||
                lower.contains('tip')))) {
      return AiParsedResult(
        aiReply:
            'Dưới đây là một số mẹo tiết kiệm chi tiêu thông minh dành riêng cho bạn: 💡\n'
            '• **Quy tắc 48 giờ**: Hãy chờ 48 tiếng trước các khoản mua sắm ngoài dự tính để tránh chi tiêu bốc đồng.\n'
            '• **Nấu ăn tại nhà**: Tự chuẩn bị bữa ăn 4-5 ngày/tuần có thể giúp bạn tiết kiệm tới 30-40% chi phí ăn uống.\n'
            '• **Hạn mức ngân sách**: Hãy đặt hạn mức chi tiêu cho danh mục bạn hay tiêu nhất ngay trong app.',
        transactions: [],
        actionType: AiActionType.savingTips,
        navigationTarget: 'budget',
      );
    }

    // Ngân sách & Hạn mức
    if (lower.contains('mở ngân sách') ||
        lower.contains('xem ngân sách') ||
        lower == 'ngân sách' ||
        lower == 'hạn mức' ||
        lower.contains('mục tiêu tiết kiệm') ||
        lower.contains('cài đặt ngân sách')) {
      return AiParsedResult(
        aiReply: 'Đang mở màn hình Ngân sách & Mục tiêu tài chính cho bạn! 🎯',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'budget',
      );
    }
    // Danh mục thu chi
    if (lower.contains('danh mục') ||
        lower.contains('quản lý danh mục') ||
        lower.contains('loại chi tiêu')) {
      return AiParsedResult(
        aiReply: 'Đang mở Danh mục thu chi cho bạn nhé! 🏷️',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'category',
      );
    }
    // Xuất báo cáo
    if (lower.contains('xuất báo cáo') ||
        lower.contains('xuất excel') ||
        lower.contains('tải excel') ||
        lower.contains('xuất pdf') ||
        lower.contains('tải báo cáo')) {
      return AiParsedResult(
        aiReply: 'Đang mở màn hình Xuất báo cáo (Excel/PDF) cho bạn! 📄',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'exportReport',
      );
    }
    // Thư viện hóa đơn
    if (lower.contains('hóa đơn') ||
        lower.contains('biên lai') ||
        lower.contains('kho ảnh hóa đơn') ||
        lower.contains('thư viện hóa đơn')) {
      return AiParsedResult(
        aiReply: 'Đang mở Thư viện hóa đơn & biên lai cho bạn! 🧾',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'receiptGallery',
      );
    }
    // Thông báo
    if (lower.contains('thông báo') ||
        lower.contains('tin nhắn thông báo') ||
        lower.contains('hộp thư')) {
      return AiParsedResult(
        aiReply: 'Đang mở Thông báo của ứng dụng cho bạn! 🔔',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'notifications',
      );
    }
    // Cài đặt AI
    if (lower.contains('cài đặt ai') ||
        lower.contains('cài đặt trợ lý') ||
        lower.contains('tốc độ phản hồi') ||
        lower.contains('cấu hình mono')) {
      return AiParsedResult(
        aiReply: 'Đang mở Cài đặt Trợ lý Mono cho bạn! 🤖',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'aiSettings',
      );
    }
    // Cài đặt giao diện
    if (lower.contains('cài đặt giao diện') ||
        lower.contains('chủ đề ứng dụng') ||
        lower.contains('màu sắc app')) {
      return AiParsedResult(
        aiReply: 'Đang mở Cài đặt Giao diện cho bạn! 🎨',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'appearance',
      );
    }
    // Cài đặt ngôn ngữ
    if (lower.contains('cài đặt ngôn ngữ') || lower.contains('chọn ngôn ngữ')) {
      return AiParsedResult(
        aiReply: 'Đang mở Cài đặt Ngôn ngữ cho bạn! 🌐',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'language',
      );
    }
    // Thông tin tài khoản
    if (lower.contains('thông tin tài khoản') ||
        lower.contains('hồ sơ cá nhân') ||
        lower.contains('trang cá nhân') ||
        lower.contains('tài khoản của tôi')) {
      return AiParsedResult(
        aiReply: 'Đang mở Thông tin tài khoản cho bạn nhé! 👤',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'accountInfo',
      );
    }
    // Giới thiệu app
    if (lower.contains('về ứng dụng') ||
        lower.contains('giới thiệu app') ||
        lower.contains('thông tin ứng dụng') ||
        lower.contains('phiên bản')) {
      return AiParsedResult(
        aiReply: 'Đang mở Giới thiệu ứng dụng Mono! ℹ️',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'aboutApp',
      );
    }
    // Hỗ trợ
    if (lower.contains('trung tâm hỗ trợ') ||
        lower.contains('gửi hỗ trợ') ||
        lower.contains('liên hệ hỗ trợ') ||
        lower.contains('chăm sóc khách hàng') ||
        lower.contains('hỗ trợ khách hàng') ||
        lower == 'support' ||
        lower == 'hỗ trợ' ||
        lower == 'trợ giúp') {
      return AiParsedResult(
        aiReply: 'Đang mở Trung tâm Hỗ trợ & Trợ giúp cho bạn! 💬',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'support',
      );
    }
    // Tất cả giao dịch / Sổ thu chi
    if (lower.contains('tất cả giao dịch') ||
        lower.contains('lịch sử giao dịch') ||
        lower.contains('sổ giao dịch') ||
        lower.contains('danh sách giao dịch') ||
        lower.contains('lịch sử chi tiêu')) {
      return AiParsedResult(
        aiReply: 'Đang mở Lịch sử giao dịch cho bạn nhé! 📝',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'allTransactions',
      );
    }
    // Thêm giao dịch
    if (lower.contains('thêm giao dịch') ||
        lower.contains('tạo giao dịch') ||
        lower.contains('nhập giao dịch') ||
        lower == 'nhập chi tiêu') {
      return AiParsedResult(
        aiReply: 'Đang mở màn hình Thêm giao dịch cho bạn! ➕',
        transactions: [],
        actionType: AiActionType.navigateScreen,
        navigationTarget: 'addTransaction',
      );
    }

    // 5. TRÒ CHUYỆN ĐƠN GIẢN & CHIT-CHAT (0ms Fast Response - Chuẩn 3 Khối)
    // Bạn là ai / Giới thiệu / Giúp được gì (Ưu tiên kiểm tra trước lời chào để bắt trọn câu hỏi tính năng)
    if (lower.contains('bạn là ai') ||
        lower.contains('bạn tên gì') ||
        lower.contains('mono là ai') ||
        lower.contains('giới thiệu') ||
        lower.contains('giúp gì') ||
        lower.contains('giúp được gì') ||
        lower.contains('làm được gì') ||
        lower.contains('chức năng gì')) {
      return AiParsedResult(
        aiReply:
            '🤖 **Mình là Mono – Trợ lý tài chính cá nhân thông minh của bạn!**\n\n'
            'Mình luôn sẵn sàng đồng hành và hỗ trợ bạn quản lý chi tiêu thuận tiện nhất:\n'
            '• **🎙️ Ghi nhận giọng nói:** Nhập thu chi chỉ trong 1 giây mà không cần bấm phím.\n'
            '• **📊 Báo cáo & Phân tích:** Xem ngay tình hình thu chi hôm nay, tuần này hoặc tháng này.\n'
            '• **👛 Quản lý đa ví:** Theo dõi số dư MoMo, Tiền mặt, Ngân hàng tức thì.\n'
            '• **📷 Quét hóa đơn:** Tự động đọc biên lai và trích xuất số tiền chuẩn xác.\n'
            '• **💡 Tư vấn ngân sách:** Nhắc nhở hạn mức và gợi ý tiết kiệm thông minh.\n\n'
            '🎯 **Gợi ý tiếp theo:** Bạn hãy thử nói một khoản chi, ví dụ: *"Ăn bún bò 35k"* hoặc *"Mở báo cáo tháng"* nhé!',
        transactions: [],
        actionType: AiActionType.generalChat,
      );
    }

    // Lời chào thông thường
    final isGreeting =
        lower == 'chào' ||
        lower == 'alo' ||
        lower == 'hello' ||
        lower == 'hi' ||
        lower == 'hi mono' ||
        lower == 'chào mono' ||
        lower == 'chào bạn' ||
        lower == 'xin chào' ||
        lower.startsWith('xin chào') ||
        lower.startsWith('chào buổi');
    if (isGreeting) {
      return AiParsedResult(
        aiReply:
            '👋 **Chào bạn! Mình là Trợ lý Mono.**\n\n'
            'Rất vui được gặp bạn! Hôm nay tình hình tài chính của bạn thế nào rồi?\n'
            '• Mình luôn sẵn sàng hỗ trợ bạn ghi chép thu chi siêu tốc.\n'
            '• Phân tích báo cáo và tối ưu hóa ngân sách cá nhân.\n\n'
            '🎯 **Gợi ý tiếp theo:** Bạn có thể nói một khoản chi tiêu vừa phát sinh hôm nay để mình ghi vào sổ nhé!',
        transactions: [],
        actionType: AiActionType.generalChat,
      );
    }

    // Hỏi thăm
    if (lower.contains('bạn khỏe không') ||
        lower.contains('khỏe không') ||
        lower == 'thế nào rồi' ||
        lower.contains('hôm nay thế nào')) {
      return AiParsedResult(
        aiReply:
            '✨ **Mono luôn khỏe mạnh và tràn đầy năng lượng** để phục vụ tài chính cho bạn!\n\n'
            '• Hệ thống ghi nhận thu chi và các tính năng trợ lý đang hoạt động rất tốt.\n'
            '• Sẵn sàng lắng nghe và tính toán mọi khoản tiền giúp bạn mọi lúc.\n\n'
            '💡 **Mẹo tiết kiệm:** Ghi chép ngay khi vừa phát sinh chi tiêu sẽ giúp bạn nắm bắt dòng tiền chính xác hơn 30% đấy!',
        transactions: [],
        actionType: AiActionType.generalChat,
      );
    }

    // Cảm ơn
    if (lower.contains('cảm ơn') ||
        lower.contains('thank you') ||
        lower.contains('thanks') ||
        lower.contains('mono giỏi quá')) {
      return AiParsedResult(
        aiReply:
            '💖 **Không có chi nè! Được hỗ trợ bạn là niềm vui lớn của Mono.**\n\n'
            '• Chúc bạn luôn quản lý chi tiêu hiệu quả và ngày càng tích lũy được nhiều hơn.\n\n'
            '🎯 **Gợi ý tiếp theo:** Nếu cần kiểm tra ngân sách hay số dư các ví, bạn cứ nhắn mình bất cứ lúc nào nhé!',
        transactions: [],
        actionType: AiActionType.generalChat,
      );
    }

    // Lời khen
    if (lower.contains('bạn thông minh') ||
        lower.contains('tuyệt vời') ||
        lower.contains('dễ thương') ||
        lower.contains('mono xịn')) {
      return AiParsedResult(
        aiReply:
            '🥰 **Cảm ơn lời khen của bạn rất nhiều nha!**\n\n'
            '• Mono sẽ luôn nỗ lực học hỏi và nâng cao độ chính xác để phục vụ bạn ngày càng chu đáo hơn.\n\n'
            '💡 **Mẹo:** Bạn có thể dùng tính năng quét hóa đơn ảnh hoặc giữ phím mic để nhập nhanh hơn nữa đấy!',
        transactions: [],
        actionType: AiActionType.generalChat,
      );
    }

    // Tạm biệt
    if (lower == 'tạm biệt' ||
        lower == 'bye' ||
        lower == 'bye bye' ||
        lower.contains('hẹn gặp lại') ||
        lower.contains('tạm biệt mono')) {
      return AiParsedResult(
        aiReply:
            '👋 **Tạm biệt bạn nhé! Chúc bạn một ngày thật vui vẻ và bình an.**\n\n'
            '• Sổ thu chi của bạn đã được cập nhật an toàn và đồng bộ đầy đủ.\n\n'
            '🎯 **Gợi ý:** Bất cứ khi nào có khoản thu chi mới, hãy ghé lại để mình ghi vào sổ giúp bạn nhé!',
        transactions: [],
        actionType: AiActionType.generalChat,
      );
    }

    return null;
  }

  /// Giải mã số tiền đọc bằng chữ hoặc hỗn hợp số + chữ tiếng Việt (VD: "9 nghìn 8 trắm 8 mưới", "9 nghìn 8 trăm 80")
  static double parseVietnameseWordNumber(String text) {
    String normalized = text
        .toLowerCase()
        .replaceAll('trắm', 'trăm')
        .replaceAll('mưới', 'mươi')
        .replaceAll('ngàn', 'nghìn')
        .replaceAll('chục', 'mươi')
        .replaceAll('đồng', ' ')
        .replaceAll('vnd', ' ')
        .replaceAll('đ', ' ');

    final Map<String, int> wordDigits = {
      'không': 0,
      'một': 1,
      'mốt': 1,
      'hai': 2,
      'ba': 3,
      'bốn': 4,
      'năm': 5,
      'lăm': 5,
      'nhăm': 5,
      'sáu': 6,
      'bảy': 7,
      'tám': 8,
      'chín': 9,
    };

    final tokens = normalized.split(RegExp(r'\s+'));

    double grandTotal = 0;
    double currentHundreds = 0;
    double currentTens = 0;
    double currentUnit = 0;
    bool hasAnyNumber = false;

    for (int i = 0; i < tokens.length; i++) {
      String t = tokens[i];
      if (t.isEmpty) continue;

      if (RegExp(r'^\d+(k|tr)$').hasMatch(t)) {
        hasAnyNumber = true;
        if (t.endsWith('k')) {
          final v = double.tryParse(t.replaceAll('k', '')) ?? 0;
          grandTotal += v * 1000;
        } else if (t.endsWith('tr')) {
          final v = double.tryParse(t.replaceAll('tr', '')) ?? 0;
          grandTotal += v * 1000000;
        }
        continue;
      }

      final numVal = int.tryParse(t);
      if (numVal != null) {
        hasAnyNumber = true;
        if (numVal >= 1000) {
          grandTotal += numVal;
        } else if (numVal >= 100) {
          currentHundreds += numVal;
        } else if (numVal >= 10) {
          currentTens += numVal;
        } else {
          currentUnit = numVal.toDouble();
        }
        continue;
      }

      if (wordDigits.containsKey(t)) {
        currentUnit = wordDigits[t]!.toDouble();
        hasAnyNumber = true;
      } else if (t == 'tư' &&
          i > 0 &&
          (tokens[i - 1] == 'mươi' || tokens[i - 1] == 'mười')) {
        currentUnit = 4;
        hasAnyNumber = true;
      } else if (t == 'mười') {
        hasAnyNumber = true;
        currentTens = 10;
        currentUnit = 0;
      } else if (t == 'mươi') {
        hasAnyNumber = true;
        currentTens = (currentUnit == 0 ? 1 : currentUnit) * 10;
        currentUnit = 0;
      } else if (t == 'trăm') {
        hasAnyNumber = true;
        currentHundreds = (currentUnit == 0 ? 1 : currentUnit) * 100;
        currentUnit = 0;
      } else if (t == 'nghìn') {
        hasAnyNumber = true;
        final groupVal = currentHundreds + currentTens + currentUnit;
        grandTotal += (groupVal == 0 ? 1 : groupVal) * 1000;
        currentHundreds = 0;
        currentTens = 0;
        currentUnit = 0;
      } else if (t == 'triệu' || t == 'tr' || t == 'củ') {
        hasAnyNumber = true;
        final groupVal = currentHundreds + currentTens + currentUnit;
        grandTotal += (groupVal == 0 ? 1 : groupVal) * 1000000;
        currentHundreds = 0;
        currentTens = 0;
        currentUnit = 0;
      } else if (t == 'tỷ' || t == 'ti') {
        hasAnyNumber = true;
        final groupVal = currentHundreds + currentTens + currentUnit;
        grandTotal += (groupVal == 0 ? 1 : groupVal) * 1000000000;
        currentHundreds = 0;
        currentTens = 0;
        currentUnit = 0;
      } else if (t == 'rưỡi') {
        if (i > 0) {
          final prev = tokens[i - 1];
          if (prev == 'triệu' || prev == 'tr' || prev == 'củ') {
            grandTotal += 500000;
          } else if (prev == 'nghìn') {
            grandTotal += 500;
          } else if (prev == 'trăm') {
            currentTens += 50;
          }
        }
      }
    }

    grandTotal += (currentHundreds + currentTens + currentUnit);
    return (hasAnyNumber && grandTotal > 0) ? grandTotal : 0.0;
  }

  /// Trích xuất giao dịch dự phòng cục bộ khi offline hoặc khi câu nói có định dạng quen thuộc
  AiParsedResult? _fallbackExtractTransaction(
    String text, {
    AiTransactionItem? pendingTransaction,
  }) {
    // Chuẩn hóa ký hiệu tiền tệ & biến thể STT
    final normalizedText = text
        .replaceAll('₫', 'đ')
        .replaceAll('và ví', 'vào ví')
        .replaceAll('và Ví', 'vào ví');
    final lower = normalizedText.toLowerCase();

    // Nếu là câu hỏi tra cứu chi tiêu, tư vấn phân bổ tài chính -> Tuyệt đối không bóc tách thành giao dịch
    final isQueryOrAdviceQuestion =
        lower.contains('mức chi tiêu') ||
        lower.contains('nhiều nhất') ||
        lower.contains('ít nhất') ||
        lower.contains('việc nào') ||
        lower.contains('như thế nào') ||
        lower.contains('thế nào') ||
        lower.contains('hợp lý') ||
        lower.contains('phân bổ') ||
        lower.contains('chia tiền') ||
        lower.contains('50/30/20') ||
        lower.contains('50 30 20') ||
        lower.contains('tiêu những gì') ||
        lower.contains('khoản chi lớn nhất');
    if (isQueryOrAdviceQuestion &&
        !lower.contains('mua') &&
        !lower.contains('uống') &&
        !lower.contains('được cho')) {
      return null;
    }
    // Chú ý: Dấu cộng '+' đi kèm số (ví dụ Google STT tự format: "+9880₫ và Ví MoMo", "+50k") là THU NHẬP
    final bool hasPlusSign = RegExp(
      r'(?:^|\s)\+\s*\d+',
    ).hasMatch(normalizedText);
    final bool hasMinusSign = RegExp(
      r'(?:^|\s)-\s*\d+',
    ).hasMatch(normalizedText);

    // Kiểm tra cấu trúc ai đó cho tiền: "[Chủ thể] cho [số tiền]" (VD: "phụng cho 15k", "mẹ cho 50k", "bạn cho 100k")
    final bool isGiveOutExpense =
        lower.contains('cho vay') ||
        lower.contains('cho mượn') ||
        lower.contains('cho bạn mượn') ||
        lower.contains('cho tiền ăn xin') ||
        lower.contains('cho người nghèo') ||
        lower.contains('chi cho') ||
        lower.contains('mua quà cho') ||
        lower.contains('mua cho') ||
        lower.contains('trả tiền cho') ||
        lower.contains('gửi cho') ||
        lower.contains('chuyển cho');

    final bool hasGivenBySomeone =
        !isGiveOutExpense &&
        (RegExp(
              r'(?:^|\s)(?:[a-zà-ỹA-ZÀ-Ỹ0-9_]+)\s+cho\s+(?:\d|[\.,\d]+|tiền|vào ví|vào)',
              caseSensitive: false,
            ).hasMatch(normalizedText) ||
            RegExp(
              r'(?:^|\s)cho\s+(?:\d|[\.,\d]+)\s*(?:k|nghìn|ngàn|tr|triệu|củ|đ|đồng|vnd)?\s+vào\s+ví',
              caseSensitive: false,
            ).hasMatch(normalizedText) ||
            lower.contains('được cho') ||
            lower.contains('cho tiền') ||
            lower.contains('ai cho') ||
            lower.contains('người ta cho') ||
            lower.contains('mẹ cho') ||
            lower.contains('bố cho') ||
            lower.contains('ba cho') ||
            lower.contains('bạn cho') ||
            lower.contains('anh cho') ||
            lower.contains('chị cho') ||
            lower.contains('em cho') ||
            lower.contains('sếp cho') ||
            lower.contains('khách cho') ||
            lower.contains('ông cho') ||
            lower.contains('bà cho') ||
            lower.contains('cô cho') ||
            lower.contains('chú cho') ||
            lower.contains('bác cho') ||
            lower.contains('người yêu cho') ||
            lower.contains('crush cho'));

    final bool hasCreditOrIncomeAction =
        RegExp(
          r'(?:^|\s)(?:cộng|nạp|thu|nhận)\s+(?:\d|[\.,\d]+)',
          caseSensitive: false,
        ).hasMatch(normalizedText) ||
        RegExp(
          r'(?:^|\s)cộng\s+.*?(?:vào|sang)\s+(?:ví)?',
          caseSensitive: false,
        ).hasMatch(normalizedText) ||
        lower.contains('tiền lãi') ||
        lower.contains('lãi suất') ||
        lower.contains('lãi tiết kiệm') ||
        lower.contains('tiền lời') ||
        lower.contains('sinh lời') ||
        lower.contains('khoản thu') ||
        lower.contains('khoảng thu');

    bool isIncome =
        hasPlusSign ||
        hasGivenBySomeone ||
        hasCreditOrIncomeAction ||
        lower.contains('được nhận') ||
        lower.contains('mới được nhận') ||
        lower.contains('vừa được nhận') ||
        lower.contains('nhận được') ||
        lower.contains('mới nhận') ||
        lower.contains('vừa nhận') ||
        lower.contains('nhận tiền') ||
        lower.contains('được cộng') ||
        lower.contains('mới được cộng') ||
        lower.contains('vừa được cộng') ||
        lower.contains('cộng thêm') ||
        lower.contains('cộng vào') ||
        lower.contains('cộng tiền') ||
        lower.contains('tiền về') ||
        lower.contains('lương') ||
        lower.contains('thưởng') ||
        lower.contains('hoàn tiền') ||
        lower.contains('được cho') ||
        lower.contains('mẹ cho') ||
        lower.contains('bố cho') ||
        lower.contains('nạp vào ví') ||
        lower.contains('cộng vào ví') ||
        lower.contains('chuyển vào ví') ||
        lower.contains('nhận vào ví') ||
        lower.contains('tiền vào ví');

    if (hasMinusSign && !hasPlusSign) {
      isIncome = false;
    }

    final bool isExplicitExpense =
        lower.contains('mua') ||
        lower.contains('chi') ||
        lower.contains('tiêu') ||
        lower.contains('ăn') ||
        lower.contains('uống') ||
        lower.contains('đổ xăng') ||
        lower.contains('đi grab') ||
        lower.contains('đi chợ');

    if (isExplicitExpense && !hasGivenBySomeone && !hasPlusSign) {
      isIncome = false;
    }

    // Tìm ví
    String wallet = '';
    if (lower.contains('momo') ||
        RegExp(r'\b(?:ví|qua|bằng)\s+mono\b').hasMatch(lower)) {
      wallet = 'MoMo';
    } else if (lower.contains('tiền mặt')) {
      wallet = 'Tiền mặt';
    } else if (lower.contains('zalopay')) {
      wallet = 'ZaloPay';
    } else if (lower.contains('ngân hàng') ||
        lower.contains('techcombank') ||
        lower.contains('vietcombank') ||
        lower.contains('mbbank') ||
        lower.contains('bidv') ||
        lower.contains('agribank') ||
        lower.contains('vpbank') ||
        lower.contains('tpbank') ||
        lower.contains('acb')) {
      wallet = 'Ngân hàng';
    } else if (lower.contains('thanh toán bằng ví') ||
        lower.contains('bằng ví') ||
        lower.contains('qua ví') ||
        lower.contains('từ ví')) {
      final wallets = WalletRepository().latestWallets;
      if (wallets.isNotEmpty) {
        final def = wallets.firstWhere(
          (w) => w.isDefault,
          orElse: () => wallets.first,
        );
        wallet = def.name;
      } else {
        wallet = 'Tiền mặt';
      }
    }

    double amount = 0;
    bool hasAmount = false;

    // 1. Phân cách hàng nghìn kiểu Việt Nam (VD: 15.000đ, 20.000, 100.000)
    final thousandsSepRegex = RegExp(
      r'(?:\+|-)?\s*(\d{1,3}(?:\.\d{3})+)\s*(?:đ|đồng|vnd|₫)?(?:\s|$|\b)',
      caseSensitive: false,
    );
    final thousandsMatch = thousandsSepRegex.firstMatch(normalizedText);
    if (thousandsMatch != null) {
      final cleanStr = thousandsMatch.group(1)!.replaceAll('.', '');
      final val = double.tryParse(cleanStr);
      if (val != null && val > 0) {
        amount = val;
        hasAmount = true;
      }
    }

    // 2. Số thập phân đi kèm đơn vị scale (VD: 1.5tr, 2,5 triệu, 3.5k)
    if (!hasAmount) {
      final scaleDecimalRegex = RegExp(
        r'(?:\+|-)?\s*(\d+[,\.]\d+)\s*(k|nghìn|ngàn|tr|triệu|củ)\b',
        caseSensitive: false,
      );
      final scaleDecMatch = scaleDecimalRegex.firstMatch(normalizedText);
      if (scaleDecMatch != null) {
        final numStr = scaleDecMatch.group(1)!.replaceAll(',', '.');
        final unit = scaleDecMatch.group(2)!.toLowerCase();
        final val = double.tryParse(numStr);
        if (val != null && val > 0) {
          double scale = 1;
          if (unit == 'k' || unit == 'nghìn' || unit == 'ngàn') {
            scale = 1000;
          } else if (unit == 'tr' || unit == 'triệu' || unit == 'củ') {
            scale = 1000000;
          }
          amount = val * scale;
          hasAmount = true;
        }
      }
    }

    // 3. Số hỗn hợp / chữ: "hai mươi nghìn", "năm trăm ngàn", "1 triệu rưỡi"
    if (!hasAmount) {
      final compoundVal = parseVietnameseWordNumber(normalizedText);
      if (compoundVal > 0) {
        amount = compoundVal;
        hasAmount = true;
      }
    }

    // 4. Số kèm đơn vị quy đổi (VD: 35k, 50 nghìn, 2 triệu, 1 củ rưỡi)
    if (!hasAmount) {
      final scaleRegex = RegExp(
        r'(?:\+|-)?\s*(\d+(?:[\.,]\d+)?)\s*(k|nghìn|ngàn|tr|triệu|củ)\b',
        caseSensitive: false,
      );
      final scaleMatch = scaleRegex.firstMatch(normalizedText);
      if (scaleMatch != null) {
        final numStr = scaleMatch.group(1)!.replaceAll(',', '.');
        final unit = scaleMatch.group(2)!.toLowerCase();
        final val = double.tryParse(numStr);
        if (val != null && val > 0) {
          double scale = 1;
          if (unit == 'k' || unit == 'nghìn' || unit == 'ngàn') {
            scale = 1000;
          } else if (unit == 'tr' || unit == 'triệu' || unit == 'củ') {
            scale = 1000000;
          }
          amount = val * scale;
          if (lower.contains('rưỡi')) {
            if (unit == 'tr' || unit == 'triệu' || unit == 'củ') {
              amount += 500000;
            } else if (unit == 'k' || unit == 'nghìn' || unit == 'ngàn') {
              amount += 500;
            }
          }
          hasAmount = true;
        }
      }
    }

    // 5. Số nguyên / số thông thường với đơn vị tiền tệ đ/đồng/vnd hoặc không có đơn vị (+9880đ, +9880)
    if (!hasAmount) {
      final plainNumRegex = RegExp(
        r'(?:\+|-)?\s*(\d+)\s*(?:đ|đồng|vnd)?(?:\s|$|\b)',
        caseSensitive: false,
      );
      final plainMatches = plainNumRegex.allMatches(normalizedText);
      for (final plainMatch in plainMatches) {
        final val = double.tryParse(plainMatch.group(1)!);
        if (val != null && val > 0) {
          final afterMatch = normalizedText
              .substring(plainMatch.end)
              .trim()
              .toLowerCase();
          final isUnitOrTime =
              afterMatch.startsWith('ngày') ||
              afterMatch.startsWith('ngay') ||
              afterMatch.startsWith('tháng') ||
              afterMatch.startsWith('thang') ||
              afterMatch.startsWith('năm') ||
              afterMatch.startsWith('nam') ||
              afterMatch.startsWith('tuần') ||
              afterMatch.startsWith('tuan') ||
              afterMatch.startsWith('giờ') ||
              afterMatch.startsWith('gio') ||
              afterMatch.startsWith('h') ||
              afterMatch.startsWith('phút') ||
              afterMatch.startsWith('phut') ||
              afterMatch.startsWith('người') ||
              afterMatch.startsWith('nguoi') ||
              afterMatch.startsWith('lần') ||
              afterMatch.startsWith('lan');
          if (!isUnitOrTime) {
            amount = val;
            hasAmount = true;
            break;
          }
        }
      }
    }

    // 1. Phân loại danh mục thông minh qua SmartCategoryService (từ điển thương hiệu & thói quen người dùng)
    final smartCatRes = SmartCategoryService().predictCategoryFast(
      text,
      isIncome: isIncome,
    );
    String category = hasGivenBySomeone
        ? 'Được cho/Tặng'
        : smartCatRes.category;

    // 2. Làm sạch mô tả để trích xuất chính xác nội dung thực tế người dùng đọc
    String cleaned = text
        .replaceAll('₫', ' ')
        .replaceAll(
          RegExp(
            r'(?:\+|-)?\s*\d{1,3}(?:\.\d{3})+\s*(?:đ|đồng|vnd|₫)?(?:\s|$|\b)',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'(?:\+|-)?\s*\d+(?:[\.,\d]+)?\s*(?:k|nghìn|ngàn|tr|triệu|củ|đ|vnd|đồng|₫)?(?:\s|$|\b)',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(?:thanh toán\s+(?:bằng|qua|từ)?\s*(?:ví)?)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\b(?:thanh toán)\b', caseSensitive: false), ' ')
        .replaceAll(
          RegExp(
            r'\b(?:trả\s+(?:tiền\s+)?(?:bằng|qua|từ)?\s*(?:ví)?)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(?:bằng|qua|từ|vào|và)?\s*(?:ví\s+)?(?:momo|tiền mặt|zalopay|ngân hàng|techcombank|vietcombank|mbbank|bidv|agribank|vpbank|tpbank|acb)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(?:vào ví|từ ví|qua ví|bằng ví|và ví|bằng tiền mặt|bằng thẻ|chuyển khoản)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(r'\b(?:hết|giá|khoảng|tầm)\b', caseSensitive: false),
          ' ',
        )
        .replaceAll(RegExp(r'^[+\-–—]\s*'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    cleaned = cleaned
        .replaceAll(
          RegExp(
            r'^(?:tôi\s+)?(?:vừa\s+mới|mới|vừa|đã)?\s*(?:mua|ăn|uống|chi|tiêu|trả tiền|trả|cộng|nạp|thu|nhận)\s+',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'^(?:tôi\s+)?(?:vừa\s+mới|mới|vừa|đã)\s+',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'\b(?:hôm nay|hôm qua|sáng nay|chiều nay|tối nay|trưa nay)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(
          RegExp(
            r'\b(?:thanh toán|trả tiền|trả|bằng|qua|từ|vào|ví)\s*$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'[\.,]$'), '')
        .trim();

    String description = '';
    // Nếu có cấu trúc người khác cho tiền (VD: "phụng cho", "mẹ cho")
    final matchGiven = RegExp(
      r'(?:^|\s)([a-zà-ỹA-ZÀ-Ỹ0-9_]+)\s+cho\b',
      caseSensitive: false,
    ).firstMatch(text);
    if (matchGiven != null) {
      final subject = matchGiven.group(1)!.trim();
      final lowerSub = subject.toLowerCase();
      if (lowerSub != 'chi' &&
          lowerSub != 'trả' &&
          lowerSub != 'mua' &&
          lowerSub != 'không' &&
          lowerSub != 'đừng' &&
          lowerSub != 'tiền') {
        description = '${subject[0].toUpperCase()}${subject.substring(1)} cho';
      }
    }

    if (description.isEmpty) {
      if (cleaned.length >= 2) {
        description = '${cleaned[0].toUpperCase()}${cleaned.substring(1)}';
      } else {
        // Fallback khi người dùng không nói tên món (VD: "-35k momo", "+50k momo", "cộng 11đ vào ví momo")
        if (isIncome) {
          description = category.isNotEmpty && category != 'Thu khác'
              ? category
              : (wallet.isNotEmpty ? 'Cộng tiền vào ví $wallet' : 'Thu nhập');
        } else {
          description = wallet.isNotEmpty
              ? 'Chi tiêu từ ví $wallet'
              : 'Chi tiêu';
        }
      }
    }

    // 3. Multi-turn Context: Kế thừa và hợp nhất với giao dịch đang chờ (pendingTransaction)
    if (pendingTransaction != null) {
      if (wallet.isEmpty && pendingTransaction.walletName.isNotEmpty) {
        wallet = pendingTransaction.walletName;
      }
      if (!hasAmount && pendingTransaction.amount > 0) {
        amount = pendingTransaction.amount;
        hasAmount = true;
      }
      if (pendingTransaction.category.isNotEmpty &&
          (smartCatRes.confidence < 0.6 ||
              description.isEmpty ||
              RegExp(r'^\d+$').hasMatch(description))) {
        category = pendingTransaction.category;
      }
      if (pendingTransaction.description.isNotEmpty &&
          (description.length < 3 || RegExp(r'^\d+$').hasMatch(description))) {
        description = pendingTransaction.description;
      }
    }

    if (description.length > 50) {
      description = description.substring(0, 50);
    }

    final iconData = CategoryUtils.getCategoryIcon(category);

    final parsedDtInfo = VoiceService().parseVietnameseDateTime(text);
    final fallbackDate = parsedDtInfo['date'] as DateTime;

    if (!hasAmount) {
      // Trường hợp như: "mới đi ăn bún bò trả bằng ví momo"
      return AiParsedResult(
        aiReply:
            'Mình đã ghi nhận bạn "$description"${wallet.isNotEmpty ? ' qua ví $wallet' : ''}. Bạn vui lòng cho mình biết số tiền để lưu vào sổ nhé! 👇',
        transactions: [
          AiTransactionItem(
            type: isIncome ? 'income' : 'expense',
            category: category,
            categoryIconCode: iconData.codePoint,
            amount: 0,
            description: description,
            date: fallbackDate,
            walletName: wallet,
          ),
        ],
        actionType: AiActionType.recordTransaction,
        needsAmount: true,
      );
    }

    final formattedStr = (amount % 1 == 0)
        ? amount.toInt().toString().replaceAllMapped(
            RegExp(r'(\d{1,3})(?=(\d{3})+(?!\d))'),
            (m) => '${m[1]}.',
          )
        : amount.toString();

    final reply = isIncome
        ? (hasGivenBySomeone
              ? 'Đã ghi nhận khoản thu $formattedStrđ cho "$description"${wallet.isNotEmpty ? ' vào ví $wallet' : ''} rồi nhé! 💰'
              : 'Đã ghi nhận cộng thêm $formattedStrđ${wallet.isNotEmpty ? ' vào ví $wallet' : ''} cho bạn nhé! 💰')
        : 'Đã nhận diện: Chi tiêu $formattedStrđ cho "$description"${wallet.isNotEmpty ? ' qua ví $wallet' : ''}.';

    return AiParsedResult(
      aiReply: reply,
      transactions: [
        AiTransactionItem(
          type: isIncome ? 'income' : 'expense',
          category: category,
          categoryIconCode: iconData.codePoint,
          amount: amount,
          description: description,
          date: fallbackDate,
          walletName: wallet,
        ),
      ],
      actionType: AiActionType.recordTransaction,
      needsAmount: false,
    );
  }

  /// Nhận diện hóa đơn / biên lai từ hình ảnh (Multimodal Vision)
  /// Bắt buộc kiểm tra UID, chế độ Cloud, consent `receipt_ocr` và BYOK API key
  /// TRƯỚC khi encode base64 hoặc tạo HTTP request.
  Future<AiParsedResult> parseReceiptImage(
    Uint8List imageBytes, {
    String mimeType = 'image/jpeg',
  }) async {
    _syncSessionBoundary();
    final startUid = SessionManager.instance.uidOrNull;
    final startEpoch = SessionManager.instance.epoch;

    final denial = await _checkCloudAccess(
      feature: CloudAiFeature.receiptOcr,
      expectedUid: startUid,
      expectedEpoch: startEpoch,
    );
    if (denial != null) {
      return AiParsedResult.cloudAccessDenied(
        reason: denial,
        feature: CloudAiFeature.receiptOcr,
        message: cloudAccessDenialMessage(denial, CloudAiFeature.receiptOcr),
      );
    }

    final base64Image = base64Encode(imageBytes);

    const promptText = '''
Bạn là Trợ lý Mono - chuyên gia quét và trích xuất dữ liệu hóa đơn/biên lai thanh toán bằng tiếng Việt cho ứng dụng Quản lý Thu Chi Mono.
Nhiệm vụ: Hãy phân tích kỹ hình ảnh hóa đơn/biên lai đính kèm và trích xuất chính xác:
1. "description": Tên cửa hàng, siêu thị, nhà hàng hoặc các món chính (Ví dụ: "WinMart - Mua thực phẩm", "Highlands Coffee", "Cây xăng Petrolimex").
2. "amount": Tổng số tiền thanh toán cuối cùng mà khách hàng thực trả (Grand Total sau khi đã trừ giảm giá/voucher/khuyến mãi và cộng thuế VAT nếu có). Bắt buộc là số nguyên hoặc thập phân dương, không có ký tự chữ.
3. "category": Phân loại danh mục chi tiêu chuẩn xác: "Ăn uống", "Mua sắm", "Di chuyển", "Sức khỏe", "Giải trí", "Tiền điện", "Tiền nước", "Chi khác".
4. "date": Ngày trên hóa đơn theo định dạng "YYYY-MM-DD" (hoặc hôm nay nếu không thấy).
5. "reply": Câu thông báo tiếng Việt vui vẻ, thân thiện xác nhận đã đọc thành công hóa đơn từ đơn vị nào với số tiền bao nhiêu.

BẮT BUỘC CHỈ TRẢ VỀ DUY NHẤT 1 KHỐI JSON:
{
  "actionType": "recordTransaction",
  "reply": "Đã quét hóa đơn từ [Tên nơi bán]: [Số tiền]đ",
  "needs_amount": false,
  "transactions": [
    {
      "type": "expense",
      "category": "Ăn uống",
      "amount": 45000,
      "description": "Highlands Coffee",
      "date": "2026-09-28",
      "walletName": ""
    }
  ]
}
''';

    final bodyPayload = {
      'contents': [
        {
          'parts': [
            {'text': promptText},
            {
              'inlineData': {'mimeType': mimeType, 'data': base64Image},
            },
          ],
        },
      ],
      'generationConfig': {
        'temperature': 0.1,
        'responseMimeType': 'application/json',
        'maxOutputTokens': 512,
      },
    };

    return _sendRequest(
      bodyPayload,
      timeout: const Duration(seconds: 15),
      requiredFeature: CloudAiFeature.receiptOcr,
      expectedUid: startUid,
      expectedEpoch: startEpoch,
    );
  }

  /// Gửi câu hỏi tư vấn tài chính thông minh (chỉ chạy Cloud khi có consent Chat + BYOK key)
  Future<String> askFinancialAdvice(
    String userMessage, {
    String contextData = '',
  }) async {
    _syncSessionBoundary();
    final startUid = SessionManager.instance.uidOrNull;
    final startEpoch = SessionManager.instance.epoch;

    final denial = await _checkCloudAccess(
      feature: CloudAiFeature.chat,
      expectedUid: startUid,
      expectedEpoch: startEpoch,
    );
    if (denial != null) {
      return cloudAccessDenialMessage(denial, CloudAiFeature.chat);
    }

    final apiKey = _configService.apiKey;

    final prompt =
        '''
Bạn là Trợ lý tài chính thông minh của ứng dụng Mono.
Hãy đưa ra lời khuyên tài chính cá nhân súc tích, thực tế và tích cực dựa trên câu hỏi của người dùng.
Ngữ cảnh chi tiêu của người dùng:
$contextData

Người dùng hỏi: "$userMessage"
Trả lời ngắn gọn, có gạch đầu dòng rõ ràng:
''';

    final bodyPayload = {
      'contents': [
        {
          'parts': [
            {'text': prompt},
          ],
        },
      ],
      'generationConfig': {'temperature': 0.7},
    };

    try {
      final model = _configService.modelName.isNotEmpty
          ? _configService.modelName
          : _primaryModel;
      final url = buildGeminiGenerateContentUri(model);
      final response = await _client
          .post(
            url,
            headers: buildGeminiHeaders(apiKey),
            body: jsonEncode(buildPayloadForModel(bodyPayload, model: model)),
          )
          .timeout(const Duration(seconds: 25));

      if (response.statusCode == 200) {
        final postDenial = await _checkCloudAccess(
          feature: CloudAiFeature.chat,
          requireOnline: false,
          expectedUid: startUid,
          expectedEpoch: startEpoch,
        );
        if (postDenial != null) {
          return cloudAccessDenialMessage(postDenial, CloudAiFeature.chat);
        }
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        final candidates = data['candidates'] as List?;
        if (candidates != null && candidates.isNotEmpty) {
          final parts = candidates[0]['content']?['parts'] as List?;
          if (parts != null && parts.isNotEmpty) {
            return parts[0]['text'] as String? ??
                'Không có phản hồi từ Trợ lý Mono.';
          }
        }
      } else if (response.statusCode == 404 && model != _fallbackModel) {
        // Kiểm tra lại consent/phiên trước khi failover sang model dự phòng.
        final recheckDenial = await _checkCloudAccess(
          feature: CloudAiFeature.chat,
          expectedUid: startUid,
          expectedEpoch: startEpoch,
        );
        if (recheckDenial != null) {
          return cloudAccessDenialMessage(recheckDenial, CloudAiFeature.chat);
        }
        final fbUrl = buildGeminiGenerateContentUri(_fallbackModel);
        final fbResponse = await _client
            .post(
              fbUrl,
              headers: buildGeminiHeaders(_configService.apiKey),
              body: jsonEncode(
                buildPayloadForModel(bodyPayload, model: _fallbackModel),
              ),
            )
            .timeout(const Duration(seconds: 25));
        if (fbResponse.statusCode == 200) {
          final postFbDenial = await _checkCloudAccess(
            feature: CloudAiFeature.chat,
            requireOnline: false,
            expectedUid: startUid,
            expectedEpoch: startEpoch,
          );
          if (postFbDenial != null) {
            return cloudAccessDenialMessage(postFbDenial, CloudAiFeature.chat);
          }
          final data = jsonDecode(utf8.decode(fbResponse.bodyBytes));
          final candidates = data['candidates'] as List?;
          if (candidates != null && candidates.isNotEmpty) {
            final parts = candidates[0]['content']?['parts'] as List?;
            if (parts != null && parts.isNotEmpty) {
              return parts[0]['text'] as String? ??
                  'Không có phản hồi từ Trợ lý Mono.';
            }
          }
        }
      }
      final kind = AiLogSanitizer.classifyError(
        statusCode: response.statusCode,
      );
      AiLogSanitizer.logRedacted(
        operation: 'ask_financial_advice',
        model: model,
        statusCode: response.statusCode,
        errorKind: kind,
      );
      return AiLogSanitizer.userSafeErrorMessage(kind);
    } catch (e) {
      final kind = AiLogSanitizer.classifyError(error: e);
      AiLogSanitizer.logRedacted(
        operation: 'ask_financial_advice',
        errorKind: kind,
      );
      return AiLogSanitizer.userSafeErrorMessage(kind);
    }
  }

  /// Phiên âm giọng nói từ file âm thanh qua Gemini Multimodal Audio kèm trạng thái bị chặn có kiểu.
  /// Bắt buộc kiểm tra UID, chế độ Cloud, consent `voice` và BYOK API key TRƯỚC khi encode base64.
  Future<CloudTranscriptionResult> transcribeAudioWithResult(
    Uint8List audioBytes, {
    String mimeType = 'audio/mp4',
  }) async {
    _syncSessionBoundary();
    final startUid = SessionManager.instance.uidOrNull;
    final startEpoch = SessionManager.instance.epoch;

    final denial = await _checkCloudAccess(
      feature: CloudAiFeature.voice,
      expectedUid: startUid,
      expectedEpoch: startEpoch,
    );
    if (denial != null) {
      return CloudTranscriptionResult(denialReason: denial);
    }

    final apiKey = _configService.apiKey;
    final base64Audio = base64Encode(audioBytes);

    const promptText = '''
Bạn là chuyên gia chuyển âm thanh thành văn bản tiếng Việt cho ứng dụng quản lý tài chính Mono.
Nhiệm vụ: Hãy lắng nghe thật kỹ đoạn ghi âm giọng nói tiếng Việt và phiên âm chính xác từng từ mà người dùng đã nói.

Ngữ cảnh thường xuất hiện trong câu nói:
- Số tiền & đơn vị: "k", "nghìn", "ngàn", "triệu", "tr", "đồng", "đ", "lít", "củ", "xị", "chục", "lăm", "mười lăm", "hai mươi lăm" (Ví dụ: "Ăn bún bò 35k", "Đổ xăng 50 nghìn", "1 triệu rưỡi", "hai xị", "1 củ").
- Tên món ăn / chi tiêu: bún bò, phở, bánh mì, cà phê, trà sữa, cơm tấm, đổ xăng, gửi xe, tiền nhà, tiền điện, tiền nước, internet, siêu thị, đi chợ, mua sắm,...
- Tên ví / ngân hàng: MoMo, ZaloPay, Tiền mặt, Ngân hàng, MB, Vietcombank, Techcombank,...

Quy tắc bắt buộc:
1. CHỈ TRẢ VỀ DUY NHẤT nội dung văn bản tiếng Việt đã nói, giữ đúng ngữ điệu và dấu tiếng Việt.
2. Tuyệt đối KHÔNG thêm lời chào, không thêm giải thích, không dịch sang tiếng Anh, không thêm dấu ngoặc kép hay định dạng markdown.
3. Nếu âm thanh hoàn toàn im lặng hoặc chỉ có tiếng ồn không có tiếng người nói, hãy trả về chữ: [SILENCE]
''';

    final bodyPayload = {
      'contents': [
        {
          'parts': [
            {'text': promptText},
            {
              'inlineData': {'mimeType': mimeType, 'data': base64Audio},
            },
          ],
        },
      ],
      'generationConfig': {'temperature': 0.1},
    };

    try {
      final model = _configService.modelName.isNotEmpty
          ? _configService.modelName
          : _primaryModel;
      final url = buildGeminiGenerateContentUri(model);
      final response = await _client
          .post(
            url,
            headers: buildGeminiHeaders(apiKey),
            body: jsonEncode(buildPayloadForModel(bodyPayload, model: model)),
          )
          .timeout(const Duration(seconds: 15));

      if (!_isSameSession(startUid, startEpoch)) {
        return const CloudTranscriptionResult(
          denialReason: CloudAiAccessDenialReason.unauthenticated,
        );
      }

      if (response.statusCode == 200) {
        final postDenial = await _checkCloudAccess(
          feature: CloudAiFeature.voice,
          requireOnline: false,
          expectedUid: startUid,
          expectedEpoch: startEpoch,
        );
        if (postDenial != null) {
          return CloudTranscriptionResult(denialReason: postDenial);
        }
        final data = jsonDecode(utf8.decode(response.bodyBytes));
        final candidates = data['candidates'] as List?;
        if (candidates != null && candidates.isNotEmpty) {
          final parts = candidates[0]['content']?['parts'] as List?;
          if (parts != null && parts.isNotEmpty) {
            String text = (parts[0]['text'] as String? ?? '').trim();
            if (text == '[SILENCE]' || text.isEmpty) {
              return const CloudTranscriptionResult();
            }
            if (text.startsWith('"') && text.endsWith('"') && text.length > 2) {
              text = text.substring(1, text.length - 1).trim();
            }
            return CloudTranscriptionResult(text: text);
          }
        }
      } else if (response.statusCode == 404) {
        // Kiểm tra lại consent & phiên trước khi failover sang model dự phòng.
        final recheckDenial = await _checkCloudAccess(
          feature: CloudAiFeature.voice,
          expectedUid: startUid,
          expectedEpoch: startEpoch,
        );
        if (recheckDenial != null) {
          return CloudTranscriptionResult(denialReason: recheckDenial);
        }
        final fallbackUrl = buildGeminiGenerateContentUri(_fallbackModel);
        final fbResponse = await _client
            .post(
              fallbackUrl,
              headers: buildGeminiHeaders(_configService.apiKey),
              body: jsonEncode(
                buildPayloadForModel(bodyPayload, model: _fallbackModel),
              ),
            )
            .timeout(const Duration(seconds: 15));
        if (!_isSameSession(startUid, startEpoch)) {
          return const CloudTranscriptionResult(
            denialReason: CloudAiAccessDenialReason.unauthenticated,
          );
        }
        if (fbResponse.statusCode == 200) {
          final postFbDenial = await _checkCloudAccess(
            feature: CloudAiFeature.voice,
            requireOnline: false,
            expectedUid: startUid,
            expectedEpoch: startEpoch,
          );
          if (postFbDenial != null) {
            return CloudTranscriptionResult(denialReason: postFbDenial);
          }
          final data = jsonDecode(utf8.decode(fbResponse.bodyBytes));
          final candidates = data['candidates'] as List?;
          if (candidates != null && candidates.isNotEmpty) {
            final parts = candidates[0]['content']?['parts'] as List?;
            if (parts != null && parts.isNotEmpty) {
              String text = (parts[0]['text'] as String? ?? '').trim();
              if (text == '[SILENCE]' || text.isEmpty) {
                return const CloudTranscriptionResult();
              }
              if (text.startsWith('"') &&
                  text.endsWith('"') &&
                  text.length > 2) {
                text = text.substring(1, text.length - 1).trim();
              }
              return CloudTranscriptionResult(text: text);
            }
          }
        }
      } else {
        AiLogSanitizer.logRedacted(
          operation: 'transcribe_audio',
          model: model,
          statusCode: response.statusCode,
          errorKind: AiLogSanitizer.classifyError(
            statusCode: response.statusCode,
          ),
        );
      }
    } catch (e) {
      AiLogSanitizer.logRedacted(
        operation: 'transcribe_audio',
        errorKind: AiLogSanitizer.classifyError(error: e),
      );
    }
    return const CloudTranscriptionResult();
  }

  /// Phiên âm giọng nói trực tiếp từ file âm thanh sang văn bản tiếng Việt bằng Gemini Multimodal Audio.
  Future<String?> transcribeAudio(
    Uint8List audioBytes, {
    String mimeType = 'audio/mp4',
  }) async {
    final result = await transcribeAudioWithResult(
      audioBytes,
      mimeType: mimeType,
    );
    return result.text;
  }

  @visibleForTesting
  Future<AiParsedResult> sendRequestForTesting(
    Map<String, dynamic> bodyPayload, {
    Duration timeout = const Duration(seconds: 2),
    String? apiKeyOverride,
    String? initialModelOverride,
    Duration retryDelay = Duration.zero,
    CloudAiFeature? requiredFeature,
    String? expectedUid,
    int? expectedEpoch,
  }) {
    return _sendRequest(
      bodyPayload,
      timeout: timeout,
      apiKeyOverride: apiKeyOverride,
      initialModelOverride: initialModelOverride,
      retryDelay: retryDelay,
      requiredFeature: requiredFeature,
      expectedUid: expectedUid,
      expectedEpoch: expectedEpoch,
    );
  }

  /// Thực thi request và parse kết quả JSON với cơ chế chuyển model dự phòng thông minh (Multi-Model Failover).
  /// - Dùng header `x-goog-api-key` (không đưa key lên URL).
  /// - Nếu [requiredFeature] được truyền (mọi caller production), tái xác minh phiên + consent
  ///   + chế độ Cloud TRƯỚC mỗi lần gọi và mỗi lần retry/failover.
  Future<AiParsedResult> _sendRequest(
    Map<String, dynamic> bodyPayload, {
    Duration timeout = const Duration(seconds: 12),
    String? apiKeyOverride,
    String? initialModelOverride,
    Duration retryDelay = const Duration(milliseconds: 600),
    CloudAiFeature? requiredFeature,
    String? expectedUid,
    int? expectedEpoch,
  }) async {
    final initialKey = (apiKeyOverride ?? _configService.apiKey).trim();
    if (initialKey.isEmpty) {
      return AiParsedResult.error('Chưa cấu hình Google Gemini API Key.');
    }

    final configuredModel = initialModelOverride ?? _configService.modelName;
    final initialModel = configuredModel.isNotEmpty
        ? configuredModel
        : _primaryModel;
    final candidateModels = <String>[
      initialModel,
      if (initialModel != _fallbackModel) _fallbackModel,
      if (initialModel != 'gemini-3.8-flash' &&
          _fallbackModel != 'gemini-3.8-flash')
        'gemini-3.8-flash',
    ];

    String? lastErrorMessage;

    for (final currentModel in candidateModels) {
      final modelPayload = buildPayloadForModel(
        bodyPayload,
        model: currentModel,
      );
      for (int attempt = 0; attempt < 2; attempt++) {
        // Kiểm tra lại consent, phiên và chế độ Cloud ngay trước MỖI attempt/failover.
        if (requiredFeature != null) {
          final denial = await _checkCloudAccess(
            feature: requiredFeature,
            requireOnline: false,
            apiKeyOverride: apiKeyOverride,
            expectedUid: expectedUid,
            expectedEpoch: expectedEpoch,
          );
          if (denial != null) {
            return AiParsedResult.cloudAccessDenied(
              reason: denial,
              feature: requiredFeature,
              message: cloudAccessDenialMessage(denial, requiredFeature),
            );
          }
        }

        final activeKey = (apiKeyOverride ?? _configService.apiKey).trim();
        if (activeKey.isEmpty) {
          return AiParsedResult.error('Chưa cấu hình Google Gemini API Key.');
        }

        try {
          final url = buildGeminiGenerateContentUri(currentModel);
          final response = await _client
              .post(
                url,
                headers: buildGeminiHeaders(activeKey),
                body: jsonEncode(modelPayload),
              )
              .timeout(timeout);

          if (expectedUid != null &&
              expectedEpoch != null &&
              !_isSameSession(expectedUid, expectedEpoch)) {
            return AiParsedResult.error('Phiên đăng nhập đã thay đổi.');
          }

          // Kiểm tra lại consent & chế độ Cloud ngay SAU khi nhận phản hồi:
          // nếu consent bị thu hồi trong lúc request đang bay, hủy bỏ phản hồi hoàn toàn.
          if (requiredFeature != null) {
            final postDenial = await _checkCloudAccess(
              feature: requiredFeature,
              requireOnline: false,
              apiKeyOverride: apiKeyOverride,
              expectedUid: expectedUid,
              expectedEpoch: expectedEpoch,
            );
            if (postDenial != null) {
              return AiParsedResult.cloudAccessDenied(
                reason: postDenial,
                feature: requiredFeature,
                message: cloudAccessDenialMessage(postDenial, requiredFeature),
              );
            }
          }

          if (response.statusCode == 200) {
            final data = jsonDecode(utf8.decode(response.bodyBytes));
            final candidates = data['candidates'] as List?;
            if (candidates == null || candidates.isEmpty) {
              lastErrorMessage = 'Không nhận được câu trả lời từ Trợ lý Mono.';
              break;
            }

            final parts = candidates[0]['content']?['parts'] as List?;
            if (parts == null || parts.isEmpty) {
              lastErrorMessage = 'Nội dung phản hồi trống.';
              break;
            }

            final text = parts[0]['text'] as String? ?? '';
            return _parseJsonFromAiText(text);
          }

          final kind = AiLogSanitizer.classifyError(
            statusCode: response.statusCode,
          );
          AiLogSanitizer.logRedacted(
            operation: 'generate_content',
            model: currentModel,
            statusCode: response.statusCode,
            errorKind: kind,
          );
          lastErrorMessage = AiLogSanitizer.userSafeErrorMessage(kind);
          // Nếu lỗi xác thực (401/403), dừng ngay thay vì thử thêm model khác.
          if (kind == AiErrorKind.auth) {
            return AiParsedResult.error(lastErrorMessage);
          }
          break;
        } catch (e) {
          final kind = AiLogSanitizer.classifyError(error: e);
          AiLogSanitizer.logRedacted(
            operation: 'generate_content',
            model: currentModel,
            errorKind: kind,
          );
          lastErrorMessage = AiLogSanitizer.userSafeErrorMessage(kind);
          if (attempt == 0 && e is SocketException) {
            if (retryDelay > Duration.zero) {
              await Future.delayed(retryDelay);
            }
            continue;
          }
          break;
        }
      }
    }

    return AiParsedResult.error(
      lastErrorMessage ??
          'Trợ lý Mono hiện chưa thể xử lý yêu cầu lúc này. Bạn vui lòng thử lại nhé!',
    );
  }

  /// Tách và trích xuất JSON từ chuỗi text của AI
  AiParsedResult _parseJsonFromAiText(String rawText) {
    try {
      String jsonStr = rawText.trim();
      if (jsonStr.contains('```json')) {
        jsonStr = jsonStr.split('```json')[1].split('```')[0].trim();
      } else if (jsonStr.contains('```')) {
        jsonStr = jsonStr.split('```')[1].split('```')[0].trim();
      }

      // Trích xuất khối JSON nằm giữa cặp ngoặc { ... } nếu AI có thêm văn bản trước/sau
      final firstBrace = jsonStr.indexOf('{');
      final lastBrace = jsonStr.lastIndexOf('}');
      if (firstBrace != -1 && lastBrace != -1 && lastBrace > firstBrace) {
        jsonStr = jsonStr.substring(firstBrace, lastBrace + 1).trim();
      }

      // Tự động làm sạch các lỗi JSON phổ biến do LLM sinh ra (trailing commas)
      jsonStr = jsonStr
          .replaceAll(RegExp(r',\s*}'), '}')
          .replaceAll(RegExp(r',\s*]'), ']');

      final jsonMap = jsonDecode(jsonStr) as Map<String, dynamic>;
      final reply =
          jsonMap['reply'] as String? ?? 'Đã nhận diện yêu cầu của bạn';
      final actionTypeStr = (jsonMap['actionType'] ?? 'recordTransaction')
          .toString();
      final themeMode = jsonMap['themeMode'] as String?;
      final language = jsonMap['language'] as String?;
      final reportPeriod = jsonMap['reportPeriod'] as String?;
      final navigationTarget = jsonMap['navigationTarget'] as String?;
      final needsAmount = jsonMap['needs_amount'] == true;
      final txList = jsonMap['transactions'] as List? ?? [];

      TransferMoneyData? transferData;
      if (jsonMap['transfer'] is Map<String, dynamic>) {
        final tMap = jsonMap['transfer'] as Map<String, dynamic>;
        double tAmount = 0.0;
        final rawTAmount = tMap['amount'];
        if (rawTAmount is num) {
          tAmount = rawTAmount.toDouble();
        } else if (rawTAmount != null) {
          tAmount = CurrencyUtils.parseNaturalAmount(rawTAmount.toString());
        }

        double tFee = 0.0;
        final rawTFee = tMap['fee'];
        if (rawTFee is num) {
          tFee = rawTFee.toDouble();
        } else if (rawTFee != null) {
          tFee = CurrencyUtils.parseNaturalAmount(rawTFee.toString());
        }

        transferData = TransferMoneyData(
          amount: tAmount,
          sourceWalletName: (tMap['source_wallet'] ?? tMap['from_wallet'] ?? '')
              .toString(),
          targetWalletName: (tMap['target_wallet'] ?? tMap['to_wallet'] ?? '')
              .toString(),
          fee: tFee,
          note: (tMap['note'] ?? '').toString(),
        );
      }

      if (AiStructuredResponse.looksStructured(jsonMap)) {
        return _fromStructured(jsonMap, transferData: transferData);
      }

      AiActionType actionType = AiActionType.recordTransaction;
      final intentStr = (jsonMap['intent'] ?? '').toString().toUpperCase();
      if (actionTypeStr == 'transferMoney' ||
          intentStr == 'TRANSFER_MONEY' ||
          transferData != null) {
        actionType = AiActionType.transferMoney;
      } else if (actionTypeStr == 'changeTheme') {
        actionType = AiActionType.changeTheme;
      } else if (actionTypeStr == 'changeLanguage') {
        actionType = AiActionType.changeLanguage;
      } else if (actionTypeStr == 'spendingReport') {
        actionType = AiActionType.spendingReport;
      } else if (actionTypeStr == 'navigateScreen') {
        actionType = AiActionType.navigateScreen;
      } else if (actionTypeStr == 'financialAdvice' ||
          actionTypeStr == 'savingTips') {
        actionType = AiActionType.financialAdvice;
      } else if (actionTypeStr == 'generalChat') {
        actionType = AiActionType.generalChat;
      }

      final List<AiTransactionItem> items = [];
      for (var item in txList) {
        if (item is Map<String, dynamic>) {
          final type = (item['type'] ?? 'expense').toString().toLowerCase();
          final category =
              (item['category'] ?? (type == 'income' ? 'Thu khác' : 'Chi khác'))
                  .toString();

          // Xử lý amount linh hoạt: hỗ trợ cả số thực lẫn chuỗi có dấu chấm/phẩy phân cách hàng nghìn ("125.000", "45,000đ")
          double amount = 0.0;
          final rawAmount = item['amount'];
          if (rawAmount is num) {
            amount = rawAmount.toDouble();
          } else if (rawAmount != null) {
            amount = CurrencyUtils.parseNaturalAmount(rawAmount.toString());
          }

          final description = (item['description'] ?? category).toString();

          // Xử lý date & time linh hoạt: hỗ trợ ISO 8601, dd/MM/yyyy, dd-MM-yyyy và trích xuất giờ phút
          DateTime date = DateTime.now();
          if (item['date'] != null) {
            final rawDate = item['date'].toString().trim();
            final parsedIso = DateTime.tryParse(rawDate);
            if (parsedIso != null) {
              date = parsedIso;
              // Nếu parsedIso chỉ chứa ngày (hour = 0, minute = 0) và chuỗi không có thông tin giờ (không chứa ':' hay 'T')
              if (parsedIso.hour == 0 &&
                  parsedIso.minute == 0 &&
                  !rawDate.contains(':')) {
                if (item['time'] != null) {
                  final tMatch = RegExp(
                    r'(\d{1,2})[:h](\d{1,2})?',
                  ).firstMatch(item['time'].toString());
                  if (tMatch != null) {
                    final h = int.parse(tMatch.group(1)!);
                    final m = tMatch.group(2) != null
                        ? int.parse(tMatch.group(2)!)
                        : 0;
                    date = DateTime(
                      parsedIso.year,
                      parsedIso.month,
                      parsedIso.day,
                      h,
                      m,
                    );
                  } else {
                    date = DateTime(
                      parsedIso.year,
                      parsedIso.month,
                      parsedIso.day,
                      DateTime.now().hour,
                      DateTime.now().minute,
                    );
                  }
                } else {
                  date = DateTime(
                    parsedIso.year,
                    parsedIso.month,
                    parsedIso.day,
                    DateTime.now().hour,
                    DateTime.now().minute,
                  );
                }
              }
            } else {
              final match = RegExp(
                r'^(\d{1,2})[\/\-\.](\d{1,2})[\/\-\.](\d{4})',
              ).firstMatch(rawDate);
              if (match != null) {
                final d = int.tryParse(match.group(1)!) ?? 1;
                final m = int.tryParse(match.group(2)!) ?? 1;
                final y = int.tryParse(match.group(3)!) ?? DateTime.now().year;
                date = DateTime(
                  y,
                  m,
                  d,
                  DateTime.now().hour,
                  DateTime.now().minute,
                );
              }
            }
          }

          final walletName = (item['walletName'] ?? '').toString();
          final iconData = CategoryUtils.getCategoryIcon(category);

          items.add(
            AiTransactionItem(
              type: type == 'income' ? 'income' : 'expense',
              category: category,
              categoryIconCode: iconData.codePoint,
              amount: amount,
              description: description,
              date: date,
              walletName: walletName,
            ),
          );
        }
      }

      return AiParsedResult(
        aiReply: reply,
        transactions: items,
        actionType: actionType,
        themeMode: themeMode,
        language: language,
        reportPeriod: reportPeriod,
        navigationTarget: navigationTarget,
        needsAmount:
            needsAmount ||
            (items.isNotEmpty && items.any((tx) => tx.amount <= 0)),
        transferData: transferData,
        isSuccess: true,
      );
    } catch (_) {
      AiLogSanitizer.logRedacted(
        operation: 'parse_json_response',
        errorKind: AiErrorKind.parse,
      );
      String cleanText = rawText
          .replaceAll('```json', '')
          .replaceAll('```', '')
          .trim();

      // Bóc tách nếu có "reply": "..."
      final replyRegex = RegExp(r'"reply"\s*:\s*"((?:[^"\\]|\\.)*)');
      final match = replyRegex.firstMatch(cleanText);
      if (match != null && match.group(1) != null) {
        cleanText = match
            .group(1)!
            .replaceAll(r'\"', '"')
            .replaceAll(r'\n', '\n')
            .replaceAll(r'\t', ' ')
            .replaceAll(RegExp(r'"\s*,?\s*"?$'), '')
            .trim();
      } else {
        // Nếu chuỗi chứa cú pháp JSON thô bị rò rỉ mà không có nội dung rõ ràng
        if (cleanText.contains('"actionType"') ||
            cleanText.contains('{') ||
            cleanText.contains('"transactions"')) {
          cleanText =
              '👋 **Chào bạn! Mình là Trợ lý Mono.**\n\n'
              '• Mình có thể giúp bạn ghi chép thu chi siêu tốc bằng tin nhắn hoặc giọng nói.\n'
              '• Tra cứu báo cáo tài chính và gợi ý quản lý chi tiêu thông minh.\n\n'
              '🎯 **Gợi ý tiếp theo:** Bạn hãy thử nói hoặc nhập: *"Ăn bún bò 35k"* nhé!';
        }
      }

      final isAdvice =
          cleanText.toLowerCase().contains('tiết kiệm') ||
          cleanText.toLowerCase().contains('phân bổ') ||
          cleanText.toLowerCase().contains('số dư') ||
          cleanText.toLowerCase().contains('50/30/20') ||
          cleanText.toLowerCase().contains('ngân sách');

      return AiParsedResult(
        aiReply: cleanText.isNotEmpty
            ? cleanText
            : 'Mono đã nhận diện yêu cầu của bạn rồi nhé! 😊',
        transactions: [],
        actionType: isAdvice
            ? AiActionType.financialAdvice
            : AiActionType.generalChat,
        isSuccess: true,
      );
    }
  }

  /// Bảo đảm ngày và giờ cho giao dịch luôn khớp chính xác với ngôn ngữ tự nhiên tiếng Việt
  /// (Xử lý dứt điểm các trường hợp: "sáng nay", "hôm qua", "tối qua", "lúc 8h", "hôm kia",
  /// và tránh tuyệt đối việc AI trả về 00:00:00 cho giao dịch thực tế).
  AiParsedResult _applySmartDateTimeGuardrail(
    AiParsedResult result,
    String userText,
  ) {
    if (result.transactions.isEmpty) return result;

    // Đa giao dịch khác ngày (VD: "hôm qua ... , hôm nay ..."): giữ ngày theo từng khoản
    final distinctDays = result.transactions
        .map((t) => '${t.date.year}-${t.date.month}-${t.date.day}')
        .toSet();
    if (distinctDays.length > 1) return result;

    final dtInfo = VoiceService().parseVietnameseDateTime(userText);
    final hasExplicitDate = dtInfo['hasExplicitDate'] == true;
    final hasExplicitTime = dtInfo['hasExplicitTime'] == true;
    final expectedDate = dtInfo['date'] as DateTime;
    final now = DateTime.now();

    bool hasChanged = false;
    final updatedList = <AiTransactionItem>[];

    for (var tx in result.transactions) {
      int y = tx.date.year;
      int m = tx.date.month;
      int d = tx.date.day;
      int h = tx.date.hour;
      int min = tx.date.minute;

      if (hasExplicitDate) {
        if (y != expectedDate.year ||
            m != expectedDate.month ||
            d != expectedDate.day) {
          y = expectedDate.year;
          m = expectedDate.month;
          d = expectedDate.day;
          hasChanged = true;
        }
      }

      if (hasExplicitTime) {
        if (h != expectedDate.hour || min != expectedDate.minute) {
          h = expectedDate.hour;
          min = expectedDate.minute;
          hasChanged = true;
        }
      } else {
        // Người dùng không nói giờ cụ thể, nhưng nếu giờ đang là 00:00 (do parser ISO date tạo ra)
        // và người dùng không hề nói "0h" hay "12h đêm", ta gán giờ hiện tại của hệ thống!
        if (h == 0 &&
            min == 0 &&
            !userText.contains('0h') &&
            !userText.contains('12h đêm')) {
          h = now.hour;
          min = now.minute;
          hasChanged = true;
        }
      }

      if (hasChanged) {
        updatedList.add(tx.copyWith(date: DateTime(y, m, d, h, min)));
      } else {
        updatedList.add(tx);
      }
    }

    if (!hasChanged) return result;

    return AiParsedResult(
      aiReply: result.aiReply,
      transactions: updatedList,
      actionType: result.actionType,
      themeMode: result.themeMode,
      language: result.language,
      reportPeriod: result.reportPeriod,
      navigationTarget: result.navigationTarget,
      needsAmount: result.needsAmount,
      securityMessage: result.securityMessage,
      financialAdvice: result.financialAdvice,
      bankSmsResult: result.bankSmsResult,
      splitBillResult: result.splitBillResult,
      safeDailyResult: result.safeDailyResult,
      forecastResult: result.forecastResult,
      latteFactorResult: result.latteFactorResult,
      savingsRoadmapResult: result.savingsRoadmapResult,
      spendingQueryResult: result.spendingQueryResult,
      spendingTrendResult: result.spendingTrendResult,
      financialHealthScoreResult: result.financialHealthScoreResult,
      recurringDetectionResult: result.recurringDetectionResult,
      transferData: result.transferData,
      isSuccess: result.isSuccess,
      nluIntent: result.nluIntent,
      missingFields: result.missingFields,
      clarifyQuestion: result.clarifyQuestion,
      statsQuery: result.statsQuery,
    );
  }

  /// Hiệu chỉnh và bảo vệ ngữ nghĩa thông minh (Semantic Intent Guardrail)
  /// Đảm bảo không bao giờ nhận diện sai giữa Thu nhập (income) và Chi phí (expense),
  /// đặc biệt là câu có cấu trúc người khác cho tiền (VD: "phụng cho 15.000đ vào ví tiền mặt")
  AiParsedResult _applySmartSemanticGuardrail(
    AiParsedResult result,
    String originalText,
  ) {
    if (result.transactions.isEmpty) return result;

    final lower = originalText.toLowerCase().trim();

    final bool isGiveOutExpense =
        lower.contains('cho vay') ||
        lower.contains('cho mượn') ||
        lower.contains('cho bạn mượn') ||
        lower.contains('cho tiền ăn xin') ||
        lower.contains('cho người nghèo') ||
        lower.contains('chi cho') ||
        lower.contains('mua quà cho') ||
        lower.contains('mua cho') ||
        lower.contains('trả tiền cho') ||
        lower.contains('gửi cho') ||
        lower.contains('chuyển cho');

    final bool hasGivenBySomeone =
        !isGiveOutExpense &&
        (RegExp(
              r'(?:^|\s)(?:[a-zà-ỹA-ZÀ-Ỹ0-9_]+)\s+cho\s+(?:\d|[\.,\d]+|tiền|vào ví|vào)',
              caseSensitive: false,
            ).hasMatch(originalText) ||
            RegExp(
              r'(?:^|\s)cho\s+(?:\d|[\.,\d]+)\s*(?:k|nghìn|ngàn|tr|triệu|củ|đ|đồng|vnd)?\s+vào\s+ví',
              caseSensitive: false,
            ).hasMatch(originalText) ||
            lower.contains('được cho') ||
            lower.contains('cho tiền') ||
            lower.contains('ai cho') ||
            lower.contains('người ta cho') ||
            lower.contains('mẹ cho') ||
            lower.contains('bố cho') ||
            lower.contains('ba cho') ||
            lower.contains('bạn cho') ||
            lower.contains('anh cho') ||
            lower.contains('chị cho') ||
            lower.contains('em cho') ||
            lower.contains('sếp cho') ||
            lower.contains('khách cho') ||
            lower.contains('ông cho') ||
            lower.contains('bà cho') ||
            lower.contains('cô cho') ||
            lower.contains('chú cho') ||
            lower.contains('bác cho') ||
            lower.contains('người yêu cho') ||
            lower.contains('crush cho'));

    final bool hasCreditOrIncome =
        hasGivenBySomeone ||
        RegExp(
          r'(?:^|\s)(?:cộng|nạp|thu|nhận)\s+(?:\d|[\.,\d]+)',
          caseSensitive: false,
        ).hasMatch(originalText) ||
        RegExp(
          r'(?:^|\s)cộng\s+.*?(?:vào|sang)\s+(?:ví)?',
          caseSensitive: false,
        ).hasMatch(originalText) ||
        lower.contains('tiền lãi') ||
        lower.contains('lãi tiết kiệm') ||
        lower.contains('lãi suất') ||
        lower.contains('tiền lời') ||
        lower.contains('tiền thưởng') ||
        lower.contains('tiền lương') ||
        lower.contains('lãnh lương') ||
        lower.contains('hoàn tiền');

    if (!hasCreditOrIncome) {
      return result;
    }

    final bool isExplicitExpense =
        lower.contains('uống') ||
        lower.contains('ăn') ||
        lower.contains('mua') ||
        lower.contains('chi') ||
        lower.contains('tiêu') ||
        lower.contains('trả tiền') ||
        lower.contains('đổ xăng') ||
        lower.contains('đi grab') ||
        lower.contains('đi chợ') ||
        lower.contains('cafe') ||
        lower.contains('cà phê');

    final bool hasExplicitIncomeSignal =
        hasGivenBySomeone ||
        lower.contains('được cộng') ||
        lower.contains('cộng vào') ||
        lower.contains('cộng thêm') ||
        lower.contains('tiền lương') ||
        lower.contains('lãnh lương') ||
        lower.contains('tiền thưởng') ||
        lower.contains('tiền lãi') ||
        lower.contains('hoàn tiền');

    if (isExplicitExpense && !hasExplicitIncomeSignal) {
      return result;
    }

    String detectedWallet = '';
    if (lower.contains('tiền mặt')) {
      detectedWallet = 'Tiền mặt';
    } else if (lower.contains('momo') || lower.contains('mono')) {
      detectedWallet = 'MoMo';
    } else if (lower.contains('zalopay')) {
      detectedWallet = 'ZaloPay';
    } else if (lower.contains('ngân hàng') ||
        lower.contains('vietcombank') ||
        lower.contains('mbbank') ||
        lower.contains('techcombank') ||
        lower.contains('bidv')) {
      detectedWallet = 'Ngân hàng';
    }

    bool hasChanged = false;
    final updatedList = <AiTransactionItem>[];

    for (var tx in result.transactions) {
      final shouldBeIncome =
          tx.type == 'expense' ||
          tx.category == 'Chi khác' ||
          tx.category == 'Ăn uống';
      String targetCategory;
      if (hasGivenBySomeone) {
        targetCategory = 'Được cho/Tặng';
      } else if (lower.contains('lãi')) {
        targetCategory = 'Tiền lãi';
      } else if (lower.contains('lương')) {
        targetCategory = 'Tiền lương';
      } else if (lower.contains('thưởng')) {
        targetCategory = 'Tiền thưởng';
      } else {
        targetCategory =
            tx.category.isNotEmpty &&
                tx.category != 'Chi khác' &&
                tx.category != 'Ăn uống'
            ? tx.category
            : 'Thu khác';
      }

      final targetWallet = tx.walletName.isNotEmpty
          ? tx.walletName
          : detectedWallet;
      final iconData = CategoryUtils.getCategoryIcon(targetCategory);

      String desc = tx.description;
      if (desc.isEmpty ||
          desc.toLowerCase().startsWith('cộng ') ||
          desc.toLowerCase().contains('không xác định')) {
        desc = targetCategory;
      }

      if (shouldBeIncome ||
          tx.category != targetCategory ||
          (targetWallet.isNotEmpty && tx.walletName.isEmpty)) {
        hasChanged = true;
        updatedList.add(
          tx.copyWith(
            type: 'income',
            category: targetCategory,
            categoryIconCode: iconData.codePoint,
            description: desc,
            walletName: targetWallet,
          ),
        );
      } else {
        updatedList.add(tx);
      }
    }

    if (!hasChanged) return result;

    final firstTx = updatedList.first;
    final formattedStr = CurrencyUtils.formatCurrency(firstTx.amount);
    final walletPart = firstTx.walletName.isNotEmpty
        ? ' vào ví **${firstTx.walletName}**'
        : '';

    final newReply =
        '✨ Mono đã ghi nhận khoản thu **$formattedStr** cho "${firstTx.description}"$walletPart vào sổ của bạn rồi nhé! 💰\n\n'
        '• Số tiền: **$formattedStr**\n'
        '• Danh mục: **${firstTx.category}**\n'
        '${firstTx.walletName.isNotEmpty ? '• Ví nhận: **${firstTx.walletName}**\n' : ''}\n'
        '🎯 Mono luôn sẵn sàng đồng hành quản lý tài chính cùng bạn!';

    return AiParsedResult(
      aiReply: newReply,
      transactions: updatedList,
      actionType: result.actionType,
      themeMode: result.themeMode,
      language: result.language,
      reportPeriod: result.reportPeriod,
      navigationTarget: result.navigationTarget,
      needsAmount: result.needsAmount,
      securityMessage: result.securityMessage,
      financialAdvice: result.financialAdvice,
      bankSmsResult: result.bankSmsResult,
      splitBillResult: result.splitBillResult,
      safeDailyResult: result.safeDailyResult,
      forecastResult: result.forecastResult,
      latteFactorResult: result.latteFactorResult,
      savingsRoadmapResult: result.savingsRoadmapResult,
      spendingQueryResult: result.spendingQueryResult,
      spendingTrendResult: result.spendingTrendResult,
      financialHealthScoreResult: result.financialHealthScoreResult,
      recurringDetectionResult: result.recurringDetectionResult,
      transferData: result.transferData,
      isSuccess: result.isSuccess,
      errorMessage: result.errorMessage,
      nluIntent: result.nluIntent,
      missingFields: result.missingFields,
      clarifyQuestion: result.clarifyQuestion,
      statsQuery: result.statsQuery,
    );
  }

  /// Parse output JSON của bất kỳ model nào (Gemini/Qwen) với ngữ cảnh đã tiêm.
  AiParsedResult parseModelOutput(
    String rawText, {
    required AiPromptContext context,
    required String userText,
  }) {
    _lastPromptContext = context;
    _lastUserText = userText;
    return _parseJsonFromAiText(rawText);
  }

  @visibleForTesting
  AiParsedResult parseJsonFromAiTextForTesting(
    String rawText, {
    AiPromptContext? context,
    String? userText,
  }) {
    if (context != null) _lastPromptContext = context;
    if (userText != null) _lastUserText = userText;
    return _parseJsonFromAiText(rawText);
  }

  /// Chuyển kết quả schema mới → AiParsedResult mà UI hiện tại đang dùng.
  AiParsedResult _fromStructured(
    Map<String, dynamic> jsonMap, {
    TransferMoneyData? transferData,
  }) {
    final ctx = _lastPromptContext ?? AiPromptContext.empty(DateTime.now());
    final s = AiStructuredResponse.fromJson(
      jsonMap,
      context: ctx,
      userText: _lastUserText,
    );

    const actionMap = {
      'changeTheme': AiActionType.changeTheme,
      'changeLanguage': AiActionType.changeLanguage,
      'navigateScreen': AiActionType.navigateScreen,
      'spendingReport': AiActionType.spendingReport,
      'financialAdvice': AiActionType.financialAdvice,
      'savingTips': AiActionType.financialAdvice,
      'generalChat': AiActionType.generalChat,
    };
    AiActionType actionType;
    if ((transferData != null && transferData.amount > 0) ||
        s.action == 'transferMoney') {
      actionType = AiActionType.transferMoney;
    } else if (actionMap.containsKey(s.action)) {
      actionType = actionMap[s.action]!;
    } else {
      switch (s.intent) {
        case AiIntent.queryStats:
          actionType = AiActionType.spendingQuery;
        case AiIntent.addTransactions:
          actionType = AiActionType.recordTransaction;
        case AiIntent.clarify:
          actionType = s.transactions.isEmpty
              ? AiActionType.generalChat
              : AiActionType.recordTransaction;
        case AiIntent.unknown:
          actionType = AiActionType.generalChat;
      }
    }

    final items = <AiTransactionItem>[];
    if (actionType == AiActionType.recordTransaction) {
      for (final t in s.transactions) {
        final categoryName =
            ctx.categoryById(t.categoryId)?.name ??
            (t.type == 'income' ? 'Thu khác' : 'Chi khác');
        items.add(
          AiTransactionItem(
            type: t.type,
            category: categoryName,
            categoryIconCode: CategoryUtils.getCategoryIcon(
              categoryName,
            ).codePoint,
            amount: t.amount ?? 0,
            description: t.note.isNotEmpty ? t.note : categoryName,
            date: t.date,
            walletName: ctx.walletById(t.walletId)?.name ?? '',
            categoryId: t.categoryId,
            walletId: t.walletId,
            confidence: t.confidence,
          ),
        );
      }
    }

    final reply = s.intent == AiIntent.clarify && s.clarifyQuestion != null
        ? s.clarifyQuestion!
        : (s.reply.isNotEmpty ? s.reply : 'Đã nhận diện yêu cầu của bạn');

    return AiParsedResult(
      aiReply: reply,
      transactions: items,
      actionType: actionType,
      themeMode: jsonMap['themeMode'] as String?,
      language: jsonMap['language'] as String?,
      reportPeriod: jsonMap['reportPeriod'] as String?,
      navigationTarget: jsonMap['navigationTarget'] as String?,
      needsAmount: s.needsAmount && items.isNotEmpty,
      transferData: actionType == AiActionType.transferMoney
          ? transferData
          : null,
      nluIntent: s.intent,
      missingFields: s.missingFields,
      clarifyQuestion: s.clarifyQuestion,
      statsQuery: s.query,
    );
  }
}
