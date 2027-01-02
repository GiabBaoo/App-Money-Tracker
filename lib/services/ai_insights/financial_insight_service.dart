import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../core/session/session_manager.dart';
import '../ai_config_service.dart';
import '../ai_log_sanitizer.dart';
import '../cloud_ai_consent_service.dart';
import '../gemini_transport.dart';
import 'deterministic_local_insight_provider.dart';
import 'financial_insight_context.dart';
import 'financial_insight_models.dart';
import 'financial_insight_prompt_builder.dart';
import 'financial_insight_validator.dart';

class _CloudInsightCacheEntry {
  final FinancialInsightResult result;
  final DateTime expiresAt;
  final String ownerUid;
  final int sessionEpoch;

  const _CloudInsightCacheEntry({
    required this.result,
    required this.expiresAt,
    required this.ownerUid,
    required this.sessionEpoch,
  });
}

class _InFlightInsightJob {
  final GeminiCancellationToken sharedToken;
  final Future<FinancialInsightResult> future;
  final int sessionEpoch;
  int activeWaiters = 0;

  _InFlightInsightJob({
    required this.sharedToken,
    required this.future,
    required this.sessionEpoch,
  });
}

/// Lớp nghiệp vụ AI Financial Insights (Phase 4.5).
///
/// Hợp đồng bắt buộc:
/// - Đầu vào dữ liệu duy nhất là [FinancialInsightContext] (không load report/repo/transactions).
/// - KHÔNG dùng LocalQwen; fallback là [DeterministicLocalInsightProvider] thuần Dart.
/// - Chế độ Local hoặc consent `financial_insights` OFF -> 0 request HTTP.
/// - Gọi cloud duy nhất qua [GeminiTransport] với [GeminiRetryPolicy.standard]
///   và [GeminiCancellationToken].
/// - Cache chỉ nằm trong RAM, TTL mặc định 30 phút, tách biệt theo mọi chiều
///   của [FinancialInsightCacheKey].
/// - Đổi phiên/logout hoặc thu hồi consent xóa ngay cloud cache và ngăn ghi cache.
/// - Không bao giờ log raw cache key, UID, API key, prompt hay payload tài chính.
class FinancialInsightService {
  FinancialInsightService({
    GeminiTransport? transport,
    AiConfigService? configService,
    CloudAiConsentService? consentService,
    SessionManager? sessionManager,
    DeterministicLocalInsightProvider? localProvider,
    DateTime Function()? clockProvider,
    Duration cacheTtl = defaultCacheTtl,
    String promptVersion = FinancialInsightPromptBuilder.promptVersion,
  }) : _transport = transport ?? GeminiTransport(),
       _configService = configService ?? AiConfigService(),
       _consentService = consentService ?? CloudAiConsentService(),
       _sessionManager = sessionManager ?? SessionManager.instance,
       _localProvider =
           localProvider ?? const DeterministicLocalInsightProvider(),
       _clockProvider = clockProvider ?? DateTime.now,
       _cacheTtl = cacheTtl,
       _promptVersion = promptVersion {
    _sessionSub = _sessionManager.changes.listen(_onSessionChanged);
    _consentService.addListener(_onConsentChanged);
    _configService.addListener(_onConfigChanged);
  }

  static const Duration defaultCacheTtl = Duration(minutes: 30);
  static const Duration defaultRequestTimeout = Duration(seconds: 15);

  final GeminiTransport _transport;
  final AiConfigService _configService;
  final CloudAiConsentService _consentService;
  final SessionManager _sessionManager;
  final DeterministicLocalInsightProvider _localProvider;
  final DateTime Function() _clockProvider;
  final Duration _cacheTtl;
  final String _promptVersion;

  final Map<String, _CloudInsightCacheEntry> _cloudCache =
      <String, _CloudInsightCacheEntry>{};
  final Map<String, _InFlightInsightJob> _inFlightJobs =
      <String, _InFlightInsightJob>{};

  StreamSubscription<SessionSnapshot?>? _sessionSub;
  bool _disposed = false;

  DateTime get _now => _clockProvider();

  String get promptVersion => _promptVersion;
  Duration get cacheTtl => _cacheTtl;

  @visibleForTesting
  int get cloudCacheEntryCount => _cloudCache.length;

  @visibleForTesting
  int get inFlightCount => _inFlightJobs.length;

  /// Tạo khóa cache theo đủ các chiều version & isolation từ [FinancialInsightCacheKey].
  String buildCacheKey({
    required String uid,
    required FinancialInsightContext context,
    required String locale,
    String? dataVersion,
    String? modelFamily,
  }) {
    final normalizedLocale = FinancialInsightPromptBuilder.normalizeLocale(
      locale,
    );
    final effectiveDataVersion = _resolveDataVersion(
      context: context,
      explicitDataVersion: dataVersion,
    );
    final effectiveModelFamily = _resolveModelFamily(
      explicitModelFamily: modelFamily,
      candidateModels: null,
    );
    return FinancialInsightCacheKey.build(
      uid: uid,
      dataVersion: effectiveDataVersion,
      locale: normalizedLocale,
      promptVersion: _promptVersion,
      contextVersion: context.contextVersion,
      modelFamily: effectiveModelFamily,
    );
  }

  /// Tạo nhận định tài chính từ [context] (VND-only) cho [uid] và [locale].
  Future<FinancialInsightResult> generateInsights({
    required FinancialInsightContext context,
    required String uid,
    required String locale,
    String? dataVersion,
    GeminiCancellationToken? cancellationToken,
    List<String>? candidateModels,
    Duration timeout = defaultRequestTimeout,
    bool bypassCache = false,
  }) async {
    final normalizedLocale = FinancialInsightPromptBuilder.normalizeLocale(
      locale,
    );

    // 1. Fail-closed nếu tiền tệ không phải VND (0 HTTP).
    if (context.currency.trim().toUpperCase() != 'VND') {
      return FinancialInsightResult(
        status: FinancialInsightStatus.unsupportedCurrency,
        source: null,
        context: context,
        insights: const <FinancialInsightItem>[],
        locale: normalizedLocale,
        generatedAt: _now,
        userSafeMessage: _unsupportedCurrencyMessage(normalizedLocale),
      );
    }

    // 2. Nếu đã hủy ngay từ đầu -> trả cancelled (0 HTTP).
    if (cancellationToken?.isCancelled == true) {
      return _cancelledResult(context: context, locale: normalizedLocale);
    }

    // 3. Fail-closed nếu chưa đăng nhập hoặc UID truyền vào không khớp phiên hiện tại (0 HTTP).
    final currentUid = _sessionManager.uidOrNull;
    final currentEpoch = _sessionManager.epoch;
    if (currentUid == null ||
        !SessionManager.isValidUid(uid) ||
        uid.trim() != currentUid) {
      return FinancialInsightResult(
        status: FinancialInsightStatus.unauthenticated,
        source: null,
        context: context,
        insights: const <FinancialInsightItem>[],
        locale: normalizedLocale,
        generatedAt: _now,
        userSafeMessage: _unauthenticatedMessage(normalizedLocale),
      );
    }

    // 4. Kiểm tra chế độ Local và consent trước mọi tương tác cache/HTTP.
    await _configService.init();

    if (cancellationToken?.isCancelled == true) {
      return _cancelledResult(context: context, locale: normalizedLocale);
    }
    if (!_sessionManager.isStillValid(currentEpoch, currentUid)) {
      return _cancelledResult(context: context, locale: normalizedLocale);
    }

    if (_configService.isLocalAi) {
      return _buildFallbackResult(
        status: FinancialInsightStatus.localInsights,
        context: context,
        locale: normalizedLocale,
      );
    }

    final hasConsent = await _consentService.isGranted(
      CloudAiFeature.financialInsights,
    );

    if (cancellationToken?.isCancelled == true) {
      return _cancelledResult(context: context, locale: normalizedLocale);
    }
    if (!_sessionManager.isStillValid(currentEpoch, currentUid)) {
      return _cancelledResult(context: context, locale: normalizedLocale);
    }
    if (_configService.isLocalAi) {
      return _buildFallbackResult(
        status: FinancialInsightStatus.localInsights,
        context: context,
        locale: normalizedLocale,
      );
    }

    if (!hasConsent) {
      clearCloudCache();
      return _buildFallbackResult(
        status: FinancialInsightStatus.consentRequired,
        context: context,
        locale: normalizedLocale,
      );
    }

    // 5. Tính cache key và tra cứu RAM cache (TTL 30 phút).
    final effectiveModels =
        (candidateModels != null && candidateModels.isNotEmpty)
        ? candidateModels
        : GeminiTransport.buildDefaultCandidateModels(
            initialModel: _configService.modelName,
          );
    final effectiveModelFamily = _resolveModelFamily(
      explicitModelFamily: null,
      candidateModels: effectiveModels,
    );
    final effectiveDataVersion = _resolveDataVersion(
      context: context,
      explicitDataVersion: dataVersion,
    );
    final cacheKey = FinancialInsightCacheKey.build(
      uid: currentUid,
      dataVersion: effectiveDataVersion,
      locale: normalizedLocale,
      promptVersion: _promptVersion,
      contextVersion: context.contextVersion,
      modelFamily: effectiveModelFamily,
    );

    if (!bypassCache) {
      final cached = _readValidCloudCache(
        cacheKey: cacheKey,
        uid: currentUid,
        sessionEpoch: currentEpoch,
      );
      if (cached != null) {
        return cached;
      }
    }

    // 6. Kiểm tra cổng truy cập (online + BYOK key) trước khi tạo request.
    final denial = await _transport.checkCloudAccess(
      feature: CloudAiFeature.financialInsights,
      requireOnline: true,
      expectedUid: currentUid,
      expectedEpoch: currentEpoch,
    );
    if (cancellationToken?.isCancelled == true) {
      return _cancelledResult(context: context, locale: normalizedLocale);
    }
    if (denial != null) {
      return _mapDenialToResult(
        reason: denial,
        context: context,
        locale: normalizedLocale,
      );
    }

    // 7. In-flight deduplication theo `(sessionEpoch, cacheKey)`.
    final dedupeKey = '$currentEpoch::$cacheKey';
    final existingJob = !bypassCache ? _inFlightJobs[dedupeKey] : null;
    if (existingJob != null && existingJob.sessionEpoch == currentEpoch) {
      return _awaitJobWithCallerCancellation(
        job: existingJob,
        callerToken: cancellationToken,
        context: context,
        locale: normalizedLocale,
      );
    }

    final sharedToken = GeminiCancellationToken();
    final future = _executeCloudInsightRequest(
      context: context,
      uid: currentUid,
      sessionEpoch: currentEpoch,
      locale: normalizedLocale,
      cacheKey: cacheKey,
      candidateModels: effectiveModels,
      timeout: timeout,
      sharedToken: sharedToken,
    );

    final job = _InFlightInsightJob(
      sharedToken: sharedToken,
      future: future,
      sessionEpoch: currentEpoch,
    );

    if (!bypassCache) {
      _inFlightJobs[dedupeKey] = job;
      unawaited(
        future.whenComplete(() {
          if (identical(_inFlightJobs[dedupeKey], job)) {
            _inFlightJobs.remove(dedupeKey);
          }
        }),
      );
    }

    return _awaitJobWithCallerCancellation(
      job: job,
      callerToken: cancellationToken,
      context: context,
      locale: normalizedLocale,
    );
  }

  Future<FinancialInsightResult> _awaitJobWithCallerCancellation({
    required _InFlightInsightJob job,
    required GeminiCancellationToken? callerToken,
    required FinancialInsightContext context,
    required String locale,
  }) async {
    if (callerToken?.isCancelled == true) {
      return _cancelledResult(context: context, locale: locale);
    }

    job.activeWaiters++;
    var decremented = false;
    void releaseWaiter({required bool cancelIfLast}) {
      if (decremented) return;
      decremented = true;
      job.activeWaiters--;
      if (cancelIfLast && job.activeWaiters <= 0) {
        job.sharedToken.cancel();
      }
    }

    if (callerToken == null) {
      try {
        return await job.future;
      } finally {
        releaseWaiter(cancelIfLast: false);
      }
    }

    final completer = Completer<FinancialInsightResult>();
    void onCallerCancel() {
      releaseWaiter(cancelIfLast: true);
      if (!completer.isCompleted) {
        completer.complete(_cancelledResult(context: context, locale: locale));
      }
    }

    callerToken.addListener(onCallerCancel);
    unawaited(
      job.future.then(
        (result) {
          if (!completer.isCompleted) {
            completer.complete(result);
          }
        },
        onError: (Object _, StackTrace _) {
          if (!completer.isCompleted) {
            completer.complete(
              _buildFallbackResult(
                status: FinancialInsightStatus.unavailable,
                context: context,
                locale: locale,
                userSafeMessage: AiLogSanitizer.userSafeErrorMessage(
                  AiErrorKind.unknown,
                ),
              ),
            );
          }
        },
      ),
    );

    try {
      return await completer.future;
    } finally {
      callerToken.removeListener(onCallerCancel);
      releaseWaiter(cancelIfLast: false);
    }
  }

  Future<FinancialInsightResult> _executeCloudInsightRequest({
    required FinancialInsightContext context,
    required String uid,
    required int sessionEpoch,
    required String locale,
    required String cacheKey,
    required List<String> candidateModels,
    required Duration timeout,
    required GeminiCancellationToken sharedToken,
  }) async {
    final builtPrompt = FinancialInsightPromptBuilder.build(
      context: context,
      locale: locale,
      promptVersionOverride: _promptVersion,
    );

    final response = await _transport.generateContent(
      bodyPayload: builtPrompt.toGeminiRequestPayload(),
      feature: CloudAiFeature.financialInsights,
      operation: 'financial_insights',
      candidateModels: candidateModels,
      payloadAdapter: FinancialInsightPromptBuilder.adaptPayloadForModel,
      timeout: timeout,
      retryPolicy: const GeminiRetryPolicy.standard(),
      cancellationToken: sharedToken,
      expectedUid: uid,
      expectedEpoch: sessionEpoch,
    );

    // Kiểm tra lại phiên trước tiên (chống stale/session switch).
    if (!_sessionManager.isStillValid(sessionEpoch, uid)) {
      clearCloudCache();
      return _cancelledResult(context: context, locale: locale);
    }

    // Kiểm tra lại mode & consent trước khi xử lý/lưu cache.
    if (_configService.isLocalAi) {
      return _buildFallbackResult(
        status: FinancialInsightStatus.localInsights,
        context: context,
        locale: locale,
      );
    }

    final stillConsented = await _consentService.isGranted(
      CloudAiFeature.financialInsights,
    );
    if (!_sessionManager.isStillValid(sessionEpoch, uid)) {
      clearCloudCache();
      return _cancelledResult(context: context, locale: locale);
    }
    if (!stillConsented) {
      clearCloudCache();
      return _buildFallbackResult(
        status: FinancialInsightStatus.consentRequired,
        context: context,
        locale: locale,
      );
    }

    if (sharedToken.isCancelled || response.isCancelled) {
      return _cancelledResult(context: context, locale: locale);
    }

    if (response.isDenied) {
      return _mapDenialToResult(
        reason: response.denialReason!,
        context: context,
        locale: locale,
      );
    }

    if (!response.isSuccess) {
      return _mapTransportFailureToResult(
        error: response.error,
        context: context,
        locale: locale,
      );
    }

    final validation = FinancialInsightValidator.parseAndValidate(
      rawText: response.text ?? '',
      context: context,
      locale: locale,
    );

    if (!validation.isValid) {
      AiLogSanitizer.logRedacted(
        operation: 'financial_insights_validate',
        model: response.modelUsed,
        errorKind: AiErrorKind.parse,
      );
      return _buildFallbackResult(
        status: FinancialInsightStatus.malformedResponse,
        context: context,
        locale: locale,
        userSafeMessage: AiLogSanitizer.userSafeErrorMessage(AiErrorKind.parse),
        droppedInsightCount: validation.droppedCount,
      );
    }

    // Chốt an toàn lần cuối trước khi ghi RAM cache (session + consent + mode).
    if (!_sessionManager.isStillValid(sessionEpoch, uid) ||
        sharedToken.isCancelled) {
      clearCloudCache();
      return _cancelledResult(context: context, locale: locale);
    }
    if (_configService.isLocalAi ||
        !(await _consentService.isGranted(CloudAiFeature.financialInsights))) {
      clearCloudCache();
      return _buildFallbackResult(
        status: _configService.isLocalAi
            ? FinancialInsightStatus.localInsights
            : FinancialInsightStatus.consentRequired,
        context: context,
        locale: locale,
      );
    }

    final now = _now;
    final cloudResult = FinancialInsightResult(
      status: FinancialInsightStatus.cloudSuccess,
      source: FinancialInsightSource.cloudGemini,
      context: context,
      insights: validation.insights,
      locale: locale,
      generatedAt: now,
      isFromCache: false,
      usedFallback: false,
      modelUsed: response.modelUsed,
      droppedInsightCount: validation.droppedCount,
    );

    if (_cacheTtl > Duration.zero) {
      _cloudCache[cacheKey] = _CloudInsightCacheEntry(
        result: cloudResult,
        expiresAt: now.add(_cacheTtl),
        ownerUid: uid,
        sessionEpoch: sessionEpoch,
      );
    }

    return cloudResult;
  }

  FinancialInsightResult? _readValidCloudCache({
    required String cacheKey,
    required String uid,
    required int sessionEpoch,
  }) {
    final entry = _cloudCache[cacheKey];
    if (entry == null) return null;

    if (entry.ownerUid != uid ||
        entry.sessionEpoch != sessionEpoch ||
        !_now.isBefore(entry.expiresAt)) {
      _cloudCache.remove(cacheKey);
      return null;
    }

    return entry.result.copyWithCacheHit();
  }

  FinancialInsightResult _mapDenialToResult({
    required CloudAiAccessDenialReason reason,
    required FinancialInsightContext context,
    required String locale,
  }) {
    switch (reason) {
      case CloudAiAccessDenialReason.unauthenticated:
        return FinancialInsightResult(
          status: FinancialInsightStatus.unauthenticated,
          source: null,
          context: context,
          insights: const <FinancialInsightItem>[],
          locale: locale,
          generatedAt: _now,
          userSafeMessage: _unauthenticatedMessage(locale),
        );
      case CloudAiAccessDenialReason.localModeActive:
        return _buildFallbackResult(
          status: FinancialInsightStatus.localInsights,
          context: context,
          locale: locale,
        );
      case CloudAiAccessDenialReason.consentNotGranted:
        clearCloudCache();
        return _buildFallbackResult(
          status: FinancialInsightStatus.consentRequired,
          context: context,
          locale: locale,
        );
      case CloudAiAccessDenialReason.missingApiKey:
        return _buildFallbackResult(
          status: FinancialInsightStatus.apiKeyRequired,
          context: context,
          locale: locale,
        );
      case CloudAiAccessDenialReason.offline:
        return _buildFallbackResult(
          status: FinancialInsightStatus.offline,
          context: context,
          locale: locale,
          userSafeMessage: AiLogSanitizer.userSafeErrorMessage(
            AiErrorKind.network,
          ),
        );
    }
  }

  FinancialInsightResult _mapTransportFailureToResult({
    required GeminiTransportError? error,
    required FinancialInsightContext context,
    required String locale,
  }) {
    final type = error?.type ?? GeminiTransportErrorType.unknown;
    final status = switch (type) {
      GeminiTransportErrorType.rateLimited => FinancialInsightStatus.rateLimited,
      GeminiTransportErrorType.timeout => FinancialInsightStatus.timeout,
      GeminiTransportErrorType.network => FinancialInsightStatus.offline,
      GeminiTransportErrorType.emptyOrInvalidResponse =>
        FinancialInsightStatus.malformedResponse,
      GeminiTransportErrorType.cancelled => FinancialInsightStatus.cancelled,
      GeminiTransportErrorType.accessDenied =>
        FinancialInsightStatus.unavailable,
      GeminiTransportErrorType.unauthenticated ||
      GeminiTransportErrorType.forbidden ||
      GeminiTransportErrorType.invalidRequest ||
      GeminiTransportErrorType.modelNotFound ||
      GeminiTransportErrorType.serverUnavailable ||
      GeminiTransportErrorType.unknown => FinancialInsightStatus.unavailable,
    };

    if (status == FinancialInsightStatus.cancelled) {
      return _cancelledResult(context: context, locale: locale);
    }

    return _buildFallbackResult(
      status: status,
      context: context,
      locale: locale,
      userSafeMessage:
          error?.userMessage ??
          AiLogSanitizer.userSafeErrorMessage(AiErrorKind.unknown),
    );
  }

  FinancialInsightResult _buildFallbackResult({
    required FinancialInsightStatus status,
    required FinancialInsightContext context,
    required String locale,
    String? userSafeMessage,
    int droppedInsightCount = 0,
  }) {
    final localItems = _localProvider.generate(
      context: context,
      locale: locale,
    );
    return FinancialInsightResult(
      status: status,
      source: FinancialInsightSource.localDeterministic,
      context: context,
      insights: localItems,
      locale: locale,
      generatedAt: _now,
      isFromCache: false,
      usedFallback: true,
      userSafeMessage: userSafeMessage,
      droppedInsightCount: droppedInsightCount,
    );
  }

  FinancialInsightResult _cancelledResult({
    required FinancialInsightContext context,
    required String locale,
  }) {
    return FinancialInsightResult(
      status: FinancialInsightStatus.cancelled,
      source: null,
      context: context,
      insights: const <FinancialInsightItem>[],
      locale: locale,
      generatedAt: _now,
      userSafeMessage: AiLogSanitizer.userSafeErrorMessage(
        AiErrorKind.cancelled,
      ),
    );
  }

  String _resolveDataVersion({
    required FinancialInsightContext context,
    String? explicitDataVersion,
  }) {
    final trimmed = explicitDataVersion?.trim() ?? '';
    if (trimmed.isNotEmpty) return trimmed;
    final canonical = jsonEncode(context.toJson());
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  String _resolveModelFamily({
    required String? explicitModelFamily,
    required List<String>? candidateModels,
  }) {
    final explicit = explicitModelFamily?.trim() ?? '';
    if (explicit.isNotEmpty) return explicit.toLowerCase();
    if (candidateModels != null && candidateModels.isNotEmpty) {
      return candidateModels.first.trim().toLowerCase();
    }
    return _configService.modelName.trim().toLowerCase();
  }

  void _onSessionChanged(SessionSnapshot? _) {
    clearCloudCache();
    _cancelAllInFlight();
  }

  void _onConsentChanged() {
    if (!_consentService.isGrantedInSnapshot(
      CloudAiFeature.financialInsights,
    )) {
      clearCloudCache();
      _cancelAllInFlight();
    }
  }

  void _onConfigChanged() {
    if (_configService.isLocalAi) {
      _cancelAllInFlight();
    }
  }

  void _cancelAllInFlight() {
    final snapshot = List<_InFlightInsightJob>.from(_inFlightJobs.values);
    _inFlightJobs.clear();
    for (final job in snapshot) {
      job.sharedToken.cancel();
    }
  }

  /// Xóa toàn bộ cloud insight cache trong RAM.
  void clearCloudCache() {
    _cloudCache.clear();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sessionSub?.cancel();
    _sessionSub = null;
    _consentService.removeListener(_onConsentChanged);
    _configService.removeListener(_onConfigChanged);
    _cancelAllInFlight();
    _cloudCache.clear();
  }

  static String _unauthenticatedMessage(String locale) => locale == 'en'
      ? 'No valid user session is active.'
      : 'Không có phiên đăng nhập hợp lệ.';

  static String _unsupportedCurrencyMessage(String locale) => locale == 'en'
      ? 'Financial Insights currently supports VND only.'
      : 'Tính năng phân tích tài chính hiện chỉ hỗ trợ tiền tệ VND.';
}
