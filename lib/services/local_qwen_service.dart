import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../core/session/session_manager.dart';
import 'ai_config_service.dart';
import 'ai_log_sanitizer.dart';
import 'gemini_ai_service.dart';
import 'ai_financial_context_service.dart';
import '../utils/category_utils.dart';
import 'ai_nlu/ai_prompt_context.dart';
import 'ai_nlu/ai_prompt_context_loader.dart';
import 'ai_nlu/ai_structured_response.dart';
import 'ai_nlu/ai_system_prompt_builder.dart';

/// Dịch vụ Trí tuệ Nhân tạo Local chuyên biệt cho Mô hình Qwen 2.5 1.5B-Instruct
/// - Hỗ trợ suy luận cục bộ (Local On-Device / Local Host Bridge)
/// - Bảo mật dữ liệu tài chính 100%, không gửi dữ liệu ra máy chủ bên ngoài
/// - Fallback mượt mà sang Bộ máy Quy tắc Ngữ nghĩa Ngoại tuyến (Instant Heuristics) khi không có mạng
class LocalQwenService {
  static final LocalQwenService _instance = LocalQwenService._internal();
  factory LocalQwenService() => _instance;
  LocalQwenService._internal() {
    _sessionSub = SessionManager.instance.changes.listen(_onSessionChanged);
  }

  final AiConfigService _configService = AiConfigService();
  // Giữ subscription duy nhất của singleton.
  // ignore: unused_field
  StreamSubscription<SessionSnapshot?>? _sessionSub;
  http.Client? _customClient;
  http.Client get _client => _customClient ??= http.Client();
  Future<String> Function()? _financialContextProviderForTesting;
  Future<AiPromptContext> Function(DateTime now)?
  _promptContextProviderForTesting;

  @visibleForTesting
  void setHttpClientForTesting(http.Client? client) {
    _customClient = client;
  }

  @visibleForTesting
  void setContextProvidersForTesting({
    Future<String> Function()? financialContextProvider,
    Future<AiPromptContext> Function(DateTime now)? promptContextProvider,
  }) {
    _financialContextProviderForTesting = financialContextProvider;
    _promptContextProviderForTesting = promptContextProvider;
  }

  final List<Map<String, String>> _conversationHistory = [];
  AiPromptContext? _lastPromptContext;
  String? _historyOwnerUid;
  int _historySessionEpoch = 0;

  void _clearSessionScopedState() {
    _conversationHistory.clear();
    _lastPromptContext = null;
  }

  void _onSessionChanged(SessionSnapshot? snapshot) {
    if (snapshot == null ||
        snapshot.uid != _historyOwnerUid ||
        snapshot.epoch != _historySessionEpoch) {
      _clearSessionScopedState();
      _historyOwnerUid = snapshot?.uid;
      _historySessionEpoch = snapshot?.epoch ?? SessionManager.instance.epoch;
    }
  }

  void _syncSessionBoundary() {
    final currentUid = SessionManager.instance.uidOrNull;
    final currentEpoch = SessionManager.instance.epoch;
    if (_historyOwnerUid != currentUid ||
        (currentUid != null && _historySessionEpoch != currentEpoch) ||
        (currentUid == null && _historyOwnerUid != null)) {
      _clearSessionScopedState();
      _historyOwnerUid = currentUid;
      _historySessionEpoch = currentEpoch;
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

  /// Kiểm tra trạng thái kết nối tới Mô hình Local Qwen 2.5
  Future<Map<String, dynamic>> testConnection({
    String? customEndpoint,
    String? customModel,
  }) async {
    await _configService.init();
    final endpoint = customEndpoint?.trim().isNotEmpty == true
        ? customEndpoint!.trim()
        : _configService.localEndpoint;
    final model = customModel?.trim().isNotEmpty == true
        ? customModel!.trim()
        : _configService.localModelName;

    final stopwatch = Stopwatch()..start();
    try {
      final uri = Uri.parse('$endpoint/api/generate');
      final response = await _client
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'model': model,
              'prompt': 'ping',
              'stream': false,
              'options': {'num_predict': 5, 'temperature': 0.1},
            }),
          )
          .timeout(const Duration(seconds: 4));

      stopwatch.stop();

      if (response.statusCode == 200) {
        return {
          'success': true,
          'latencyMs': stopwatch.elapsedMilliseconds,
          'model': model,
          'message':
              'Đã kết nối thành công với Qwen 2.5 ($model)!\nThời gian phản hồi: ${stopwatch.elapsedMilliseconds}ms ⚡',
        };
      } else {
        return {
          'success': false,
          'latencyMs': stopwatch.elapsedMilliseconds,
          'model': model,
          'message':
              'Máy chủ phản hồi mã lỗi HTTP ${response.statusCode}. Vui lòng kiểm tra lại endpoint.',
        };
      }
    } catch (e) {
      stopwatch.stop();
      return {
        'success': false,
        'latencyMs': stopwatch.elapsedMilliseconds,
        'model': model,
        'message':
            'Không thể kết nối tới $endpoint. Trợ lý Mono sẽ kích hoạt Chế độ Tự động Ngoại tuyến (Offline Rule Engine) với 0ms độ trễ.',
      };
    }
  }

  /// Gửi trực tiếp tới Local Qwen Endpoint qua ChatML
  Future<AiParsedResult?> queryLocalQwen(
    String prompt, {
    List<Map<String, String>>? conversationHistory,
  }) async {
    _syncSessionBoundary();
    final startUid = SessionManager.instance.uidOrNull;
    final startEpoch = SessionManager.instance.epoch;

    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return null;

    await _configService.init();
    if (!_isSameSession(startUid, startEpoch)) return null;
    final model = _configService.localModelName;
    final endpoint = _configService.localEndpoint;

    try {
      final now = DateTime.now();
      final financialContext = _financialContextProviderForTesting != null
          ? await _financialContextProviderForTesting!()
          : await AiFinancialContextService().buildFinancialContextPrompt();
      // Context Injection dùng chung builder với Gemini
      final promptCtx = _promptContextProviderForTesting != null
          ? await _promptContextProviderForTesting!(now)
          : await AiPromptContextLoader.load(now: now);
      if (!_isSameSession(startUid, startEpoch)) return null;
      _lastPromptContext = promptCtx;
      final systemPrompt = AiSystemPromptBuilder.build(
        promptCtx,
        financialContext: financialContext,
      );

      final List<Map<String, String>> messages = [];
      messages.add({'role': 'system', 'content': systemPrompt});

      // Thêm ngữ cảnh lịch sử trò chuyện đa vòng (Sliding Window 8-10 turns)
      final hist = conversationHistory ?? _conversationHistory;
      final recentTurns = hist.length > 8
          ? hist.sublist(hist.length - 8)
          : hist;
      for (final m in recentTurns) {
        final r = m['role'] == 'user' ? 'user' : 'assistant';
        messages.add({'role': r, 'content': m['text'] ?? ''});
      }

      messages.add({'role': 'user', 'content': trimmed});

      final chatUri = Uri.parse('$endpoint/api/chat');
      final res = await _client
          .post(
            chatUri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'model': model,
              'messages': messages,
              'stream': false,
              'format': 'json',
              'options': {'temperature': 0.2, 'top_p': 0.8, 'num_predict': 512},
            }),
          )
          .timeout(const Duration(milliseconds: 1800));

      if (!_isSameSession(startUid, startEpoch)) return null;

      if (res.statusCode == 200) {
        final jsonRes =
            jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final messageContent = jsonRes['message']?['content'] as String? ?? '';

        if (messageContent.isNotEmpty) {
          final parsed = _parseQwenJsonResponse(messageContent, trimmed);
          if (parsed != null &&
              parsed.isSuccess &&
              _isSameSession(startUid, startEpoch)) {
            addToHistory('user', trimmed);
            addToHistory('assistant', parsed.aiReply);
            return parsed;
          }
        }
      }
    } catch (e) {
      AiLogSanitizer.logRedacted(
        operation: 'local_qwen_query',
        errorKind: AiLogSanitizer.classifyError(error: e),
      );
    }
    return null;
  }

  /// Phân tích câu nói / câu lệnh tự nhiên bằng Qwen 2.5 1.5B (với Fallback Ngoại tuyến 0ms)
  Future<AiParsedResult> parseNaturalLanguage(
    String prompt, {
    List<Map<String, String>>? conversationHistory,
    AiTransactionItem? pendingTransaction,
  }) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) {
      return AiParsedResult.error('Vui lòng nhập nội dung.');
    }

    // 0. Báo cáo tài chính / xuất báo cáo / hỏi chi tiêu theo kỳ xử lý tất định từ FinancialReportLoader
    final deterministicRes = await GeminiAiService()
        .tryHandleDeterministicReportOrQuery(trimmed);
    if (deterministicRes != null) {
      return deterministicRes;
    }

    // 1. Thử gửi tới Local Qwen Endpoint nếu có thể kết nối
    final qwenRes = await queryLocalQwen(
      trimmed,
      conversationHistory: conversationHistory,
    );
    if (qwenRes != null && qwenRes.isSuccess) {
      return qwenRes;
    }

    // 2. Chế độ Ngoại tuyến tức thì (Offline Instant Engine - 0ms):
    // Sử dụng bộ parser tiếng Việt chuyên sâu đã được kiểm chứng tuyệt đối
    return GeminiAiService().handleLocalOfflineFallback(
      trimmed,
      pendingTransaction: pendingTransaction,
    );
  }

  /// Trích xuất và chuẩn hóa JSON từ output của Qwen 2.5
  AiParsedResult? _parseQwenJsonResponse(String rawOutput, String userPrompt) {
    try {
      String jsonStr = rawOutput.trim();
      // Bóc tách JSON nếu model bọc trong ```json
      if (jsonStr.contains('```json')) {
        jsonStr = jsonStr.split('```json')[1].split('```')[0].trim();
      } else if (jsonStr.contains('```')) {
        jsonStr = jsonStr.split('```')[1].split('```')[0].trim();
      }

      final data = jsonDecode(jsonStr) as Map<String, dynamic>;
      if (AiStructuredResponse.looksStructured(data)) {
        return GeminiAiService().parseModelOutput(
          jsonStr,
          context:
              _lastPromptContext ?? AiPromptContext.empty(DateTime.now()),
          userText: userPrompt,
        );
      }
      final aiReply = (data['aiReply'] as String? ?? '').trim();
      final actionTypeStr =
          data['actionType'] as String? ?? 'recordTransaction';
      final themeMode = data['themeMode'] as String?;
      final language = data['language'] as String?;
      final reportPeriod = data['reportPeriod'] as String?;
      final needsAmount = data['needsAmount'] as bool? ?? false;

      TransferMoneyData? transferData;
      if (data['transfer'] is Map<String, dynamic>) {
        final tMap = data['transfer'] as Map<String, dynamic>;
        final amount = (tMap['amount'] as num?)?.toDouble() ?? 0.0;
        final fee = (tMap['fee'] as num?)?.toDouble() ?? 0.0;
        transferData = TransferMoneyData(
          amount: amount,
          sourceWalletName: (tMap['source_wallet'] ?? tMap['from_wallet'] ?? '')
              .toString(),
          targetWalletName: (tMap['target_wallet'] ?? tMap['to_wallet'] ?? '')
              .toString(),
          fee: fee,
          note: (tMap['note'] ?? '').toString(),
        );
      }

      AiActionType actionType = AiActionType.recordTransaction;
      if (actionTypeStr == 'transferMoney' ||
          data['intent'] == 'TRANSFER_MONEY' ||
          transferData != null) {
        actionType = AiActionType.transferMoney;
      } else if (actionTypeStr == 'changeTheme') {
        actionType = AiActionType.changeTheme;
      } else if (actionTypeStr == 'changeLanguage') {
        actionType = AiActionType.changeLanguage;
      } else if (actionTypeStr == 'spendingReport') {
        actionType = AiActionType.spendingReport;
      } else if (actionTypeStr == 'spendingQuery') {
        actionType = AiActionType.spendingQuery;
      } else if (actionTypeStr == 'financialAdvice') {
        actionType = AiActionType.financialAdvice;
      } else if (actionTypeStr == 'generalChat') {
        actionType = AiActionType.generalChat;
      }

      final rawTxs = data['transactions'] as List<dynamic>? ?? [];
      final List<AiTransactionItem> txList = [];

      for (final txMap in rawTxs) {
        if (txMap is Map<String, dynamic>) {
          final type = (txMap['type'] as String? ?? 'expense').toLowerCase();
          final category = txMap['category'] as String? ?? 'Chi khác';
          final amount = (txMap['amount'] as num?)?.toDouble() ?? 0.0;
          final description = txMap['description'] as String? ?? userPrompt;
          final walletName = txMap['walletName'] as String? ?? 'Tiền mặt';

          // Chuẩn hóa thời gian bằng bộ phân tích tiếng Việt
          DateTime finalDt = DateTime.now();
          if (txMap['date'] != null) {
            final parsedDt = DateTime.tryParse(txMap['date'].toString());
            if (parsedDt != null) {
              finalDt = parsedDt;
            }
          }

          // Áp dụng bảo vệ thời gian nếu thiếu giờ
          if (finalDt.hour == 0 && finalDt.minute == 0) {
            final now = DateTime.now();
            finalDt = DateTime(
              finalDt.year,
              finalDt.month,
              finalDt.day,
              now.hour,
              now.minute,
            );
          }

          final iconCode = CategoryUtils.getCategoryIcon(category).codePoint;

          txList.add(
            AiTransactionItem(
              type: type == 'income' ? 'income' : 'expense',
              category: category,
              categoryIconCode: iconCode,
              amount: amount,
              description: description,
              date: finalDt,
              walletName: walletName,
            ),
          );
        }
      }

      return AiParsedResult(
        aiReply: aiReply.isNotEmpty
            ? aiReply
            : 'Trợ lý Mono đã ghi nhận giao dịch của bạn! ✨',
        transactions: txList,
        actionType: actionType,
        themeMode: themeMode,
        language: language,
        reportPeriod: reportPeriod,
        needsAmount: needsAmount,
        transferData: transferData,
      );
    } catch (_) {
      AiLogSanitizer.logRedacted(
        operation: 'local_qwen_parse',
        errorKind: AiErrorKind.parse,
      );
      return null;
    }
  }
}
