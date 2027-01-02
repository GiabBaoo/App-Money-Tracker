import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/session/session_manager.dart';
import 'ai_config_service.dart';
import 'ai_log_sanitizer.dart';
import 'cloud_ai_consent_service.dart';
import 'connectivity_service.dart';

typedef GeminiPayloadAdapter =
    Map<String, dynamic> Function(
      Map<String, dynamic> basePayload, {
      required String model,
    });

typedef GeminiDelayProvider = Future<void> Function(Duration duration);

/// Token hủy yêu cầu cho [GeminiTransport].
///
/// Khi [cancel] được gọi, transport ngừng retry/failover kế tiếp, đánh thức
/// ngay mọi khoảng chờ backoff/`Retry-After`, và hủy bỏ phản hồi in-flight.
class GeminiCancellationToken {
  bool _isCancelled = false;
  final List<VoidCallback> _listeners = <VoidCallback>[];

  bool get isCancelled => _isCancelled;

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final snapshot = List<VoidCallback>.from(_listeners);
    _listeners.clear();
    for (final listener in snapshot) {
      listener();
    }
  }

  void addListener(VoidCallback listener) {
    if (_isCancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }
}

/// Phân loại lỗi có kiểu ở tầng transport theo mục 2.3 (không mang raw secret).
enum GeminiTransportErrorType {
  /// HTTP 401 — API key không hợp lệ hoặc chưa xác thực.
  unauthenticated,

  /// HTTP 403 — không đủ quyền / API bị vô hiệu hóa / bị từ chối.
  forbidden,

  /// HTTP 400 — payload, schema hoặc cấu hình request không hợp lệ.
  invalidRequest,

  /// HTTP 404 — model hoặc endpoint không tồn tại.
  modelNotFound,

  /// HTTP 429 — vượt quota / giới hạn tốc độ (có thể kèm `Retry-After`).
  rateLimited,

  /// HTTP 5xx — máy chủ Gemini tạm gián đoạn.
  serverUnavailable,

  /// Quá thời gian chờ hữu hạn ([TimeoutException]).
  timeout,

  /// Lỗi kết nối mạng/socket/client ([SocketException], [http.ClientException]).
  network,

  /// Bị hủy bởi [GeminiCancellationToken].
  cancelled,

  /// Phản hồi rỗng (không có candidates/parts) hoặc JSON không hợp lệ.
  emptyOrInvalidResponse,

  /// Bị chặn bởi cổng bảo mật (thiếu/thu hồi consent, đổi phiên, Local mode, thiếu key, offline).
  accessDenied,

  /// Lỗi chưa phân loại đã được sanitize.
  unknown,
}

/// Lỗi có kiểu đã sanitize trả về từ [GeminiTransport].
class GeminiTransportError {
  final GeminiTransportErrorType type;
  final AiErrorKind errorKind;
  final String userMessage;
  final int? statusCode;
  final Duration? retryAfter;
  final CloudAiAccessDenialReason? denialReason;
  final String? model;
  final String? correlationId;

  const GeminiTransportError({
    required this.type,
    required this.errorKind,
    required this.userMessage,
    this.statusCode,
    this.retryAfter,
    this.denialReason,
    this.model,
    this.correlationId,
  });

  static String defaultUserMessage(GeminiTransportErrorType type) {
    switch (type) {
      case GeminiTransportErrorType.unauthenticated:
        return 'API Key Google Gemini không hợp lệ hoặc đã hết hạn. Vui lòng kiểm tra lại trong Cài đặt AI.';
      case GeminiTransportErrorType.forbidden:
        return 'API Key Google Gemini không có quyền truy cập dịch vụ hoặc API đang bị tắt. Vui lòng kiểm tra lại trong Cài đặt AI.';
      case GeminiTransportErrorType.invalidRequest:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.badRequest);
      case GeminiTransportErrorType.modelNotFound:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.notFound);
      case GeminiTransportErrorType.rateLimited:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.quota);
      case GeminiTransportErrorType.serverUnavailable:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.server);
      case GeminiTransportErrorType.timeout:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.timeout);
      case GeminiTransportErrorType.network:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.network);
      case GeminiTransportErrorType.cancelled:
      case GeminiTransportErrorType.accessDenied:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.cancelled);
      case GeminiTransportErrorType.emptyOrInvalidResponse:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.parse);
      case GeminiTransportErrorType.unknown:
        return AiLogSanitizer.userSafeErrorMessage(AiErrorKind.unknown);
    }
  }
}

/// Chính sách retry, backoff hữu hạn và failover theo model của [GeminiTransport].
///
/// Mọi giới hạn attempt và backoff đều hữu hạn để tránh vòng lặp vô hạn.
/// Riêng HTTP 401/403 luôn dừng ngay ở tầng transport bất kể policy.
class GeminiRetryPolicy {
  static const int hardCapAttemptsPerModel = 5;
  static const int hardCapTotalAttempts = 12;

  final int maxAttemptsPerModel;
  final int maxTotalAttempts;
  final Duration initialBackoff;
  final Duration maxBackoff;
  final Duration maxRetryAfter;
  final bool retryOnSocketException;
  final bool retryOnRateLimit;
  final bool retryOnServerError;
  final bool failoverOnRateLimit;
  final bool failoverOnServerError;
  final bool failoverOnNotFound;
  final bool failoverOnBadRequest;
  final bool failoverOnException;
  final bool failoverOnEmptyResponse;

  const GeminiRetryPolicy({
    this.maxAttemptsPerModel = 2,
    this.maxTotalAttempts = 4,
    this.initialBackoff = const Duration(milliseconds: 600),
    this.maxBackoff = const Duration(seconds: 8),
    this.maxRetryAfter = const Duration(seconds: 30),
    this.retryOnSocketException = true,
    this.retryOnRateLimit = false,
    this.retryOnServerError = false,
    this.failoverOnRateLimit = false,
    this.failoverOnServerError = true,
    this.failoverOnNotFound = true,
    this.failoverOnBadRequest = false,
    this.failoverOnException = true,
    this.failoverOnEmptyResponse = false,
  });

  /// Policy chuẩn cho các caller mới (VD: Insights Phase 4.5):
  /// không tự failover ngay sang nhiều model khi gặp 429 cùng key/quota,
  /// có backoff hữu hạn và tôn trọng `Retry-After`.
  const GeminiRetryPolicy.standard({
    this.maxAttemptsPerModel = 2,
    this.maxTotalAttempts = 4,
    this.initialBackoff = const Duration(milliseconds: 600),
    this.maxBackoff = const Duration(seconds: 8),
    this.maxRetryAfter = const Duration(seconds: 30),
    this.retryOnSocketException = true,
    this.retryOnRateLimit = true,
    this.retryOnServerError = true,
    this.failoverOnRateLimit = false,
    this.failoverOnServerError = true,
    this.failoverOnNotFound = true,
    this.failoverOnBadRequest = false,
    this.failoverOnException = true,
    this.failoverOnEmptyResponse = false,
  });

  /// Policy giữ tương thích hành vi NLU/OCR hiện có của `GeminiAiService._sendRequest`.
  const GeminiRetryPolicy.nluCompatibility({
    Duration retryDelay = const Duration(milliseconds: 600),
    this.maxBackoff = const Duration(seconds: 8),
    this.maxRetryAfter = const Duration(seconds: 30),
  }) : maxAttemptsPerModel = 2,
       maxTotalAttempts = 6,
       initialBackoff = retryDelay,
       retryOnSocketException = true,
       retryOnRateLimit = false,
       retryOnServerError = false,
       failoverOnRateLimit = true,
       failoverOnServerError = true,
       failoverOnNotFound = true,
       failoverOnBadRequest = true,
       failoverOnException = true,
       failoverOnEmptyResponse = true;

  /// Policy giữ tương thích hành vi chỉ failover 404 của `askFinancialAdvice` và `transcribeAudio`.
  const GeminiRetryPolicy.notFoundFailoverOnly()
    : maxAttemptsPerModel = 1,
      maxTotalAttempts = 2,
      initialBackoff = Duration.zero,
      maxBackoff = Duration.zero,
      maxRetryAfter = const Duration(seconds: 30),
      retryOnSocketException = false,
      retryOnRateLimit = false,
      retryOnServerError = false,
      failoverOnRateLimit = false,
      failoverOnServerError = false,
      failoverOnNotFound = true,
      failoverOnBadRequest = false,
      failoverOnException = false,
      failoverOnEmptyResponse = false;

  int get effectiveMaxAttemptsPerModel =>
      maxAttemptsPerModel.clamp(1, hardCapAttemptsPerModel);

  int get effectiveMaxTotalAttempts =>
      maxTotalAttempts.clamp(1, hardCapTotalAttempts);

  /// Tính backoff mũ hữu hạn cho lần retry thứ [retryIndex] (0-based).
  Duration computeBackoff(int retryIndex) {
    if (initialBackoff <= Duration.zero || maxBackoff <= Duration.zero) {
      return Duration.zero;
    }
    final shift = retryIndex.clamp(0, 10);
    final rawMs = initialBackoff.inMilliseconds * (1 << shift);
    final cappedMs = rawMs > maxBackoff.inMilliseconds
        ? maxBackoff.inMilliseconds
        : rawMs;
    return Duration(milliseconds: cappedMs);
  }

  /// Giới hạn thời gian chờ `Retry-After` trong khoảng `[0, maxRetryAfter]`.
  Duration clampRetryAfter(Duration value) {
    if (value <= Duration.zero) return Duration.zero;
    if (maxRetryAfter <= Duration.zero) return Duration.zero;
    return value > maxRetryAfter ? maxRetryAfter : value;
  }

  bool canFailoverForErrorType(GeminiTransportErrorType type) {
    switch (type) {
      case GeminiTransportErrorType.unauthenticated:
      case GeminiTransportErrorType.forbidden:
      case GeminiTransportErrorType.cancelled:
      case GeminiTransportErrorType.accessDenied:
        return false;
      case GeminiTransportErrorType.rateLimited:
        return failoverOnRateLimit;
      case GeminiTransportErrorType.serverUnavailable:
        return failoverOnServerError;
      case GeminiTransportErrorType.modelNotFound:
        return failoverOnNotFound;
      case GeminiTransportErrorType.invalidRequest:
        return failoverOnBadRequest;
      case GeminiTransportErrorType.emptyOrInvalidResponse:
        return failoverOnEmptyResponse;
      case GeminiTransportErrorType.timeout:
      case GeminiTransportErrorType.network:
      case GeminiTransportErrorType.unknown:
        return failoverOnException;
    }
  }
}

/// Kết quả có kiểu trả về từ [GeminiTransport.generateContent].
class GeminiTransportResponse {
  final bool isSuccess;
  final String? text;
  final String? modelUsed;
  final int? statusCode;
  final GeminiTransportError? error;
  final CloudAiAccessDenialReason? denialReason;

  const GeminiTransportResponse.success({
    required this.text,
    required this.modelUsed,
    this.statusCode = 200,
  }) : isSuccess = true,
       error = null,
       denialReason = null;

  GeminiTransportResponse.denied({
    required CloudAiAccessDenialReason reason,
    String? correlationId,
  }) : isSuccess = false,
       text = null,
       modelUsed = null,
       statusCode = null,
       denialReason = reason,
       error = GeminiTransportError(
         type: GeminiTransportErrorType.accessDenied,
         errorKind: AiErrorKind.cancelled,
         userMessage: GeminiTransportError.defaultUserMessage(
           GeminiTransportErrorType.accessDenied,
         ),
         denialReason: reason,
         correlationId: correlationId,
       );

  GeminiTransportResponse.cancelled({
    this.modelUsed,
    String? correlationId,
  }) : isSuccess = false,
       text = null,
       statusCode = null,
       denialReason = null,
       error = GeminiTransportError(
         type: GeminiTransportErrorType.cancelled,
         errorKind: AiErrorKind.cancelled,
         userMessage: GeminiTransportError.defaultUserMessage(
           GeminiTransportErrorType.cancelled,
         ),
         model: modelUsed,
         correlationId: correlationId,
       );

  GeminiTransportResponse.failure(GeminiTransportError this.error)
    : isSuccess = false,
      text = null,
      modelUsed = error.model,
      statusCode = error.statusCode,
      denialReason = error.denialReason;

  bool get isDenied => denialReason != null;
  bool get isCancelled => error?.type == GeminiTransportErrorType.cancelled;
  AiErrorKind? get errorKind => error?.errorKind;
  String? get userSafeErrorMessage => error?.userMessage;
}

/// Tầng HTTP duy nhất giao tiếp với Google Gemini REST API.
///
/// Đảm nhận toàn bộ:
/// - URI `generateContent` (không chứa API key ở query string)
/// - Header `x-goog-api-key`
/// - Timeout hữu hạn, cancellation, `Retry-After` cho 429, backoff hữu hạn & failover
/// - Phân loại lỗi có kiểu ([GeminiTransportError]) & ghi log đã sanitize ([AiLogSanitizer])
/// - Cổng bảo mật fail-closed:
///   - Trước MỖI attempt: kiểm tra đầy đủ cancellation, consent, mode, UID/epoch, key, mạng.
///   - Sau response: kiểm tra lại cancellation, consent, mode, UID/epoch, key (không bỏ
///     response chỉ vì mất mạng sau khi đã nhận phản hồi).
class GeminiTransport {
  GeminiTransport({
    http.Client? client,
    AiConfigService? configService,
    CloudAiConsentService? consentService,
    SessionManager? sessionManager,
    bool Function()? isOnlineProvider,
    GeminiDelayProvider? delayProvider,
    DateTime Function()? clockProvider,
  }) : _customClient = client,
       _configService = configService ?? AiConfigService(),
       _consentService = consentService ?? CloudAiConsentService(),
       _sessionManager = sessionManager ?? SessionManager.instance,
       _isOnlineProvider = isOnlineProvider,
       _delayProvider = delayProvider,
       _clockProvider = clockProvider;

  static const String primaryModel = 'gemini-3.6-flash';
  static const String fallbackModel = 'gemini-flash-lite-latest';
  static const String secondaryFallbackModel = 'gemini-3.8-flash';

  final AiConfigService _configService;
  final CloudAiConsentService _consentService;
  final SessionManager _sessionManager;
  http.Client? _customClient;
  http.Client? _defaultClient;
  bool Function()? _isOnlineProvider;
  GeminiDelayProvider? _delayProvider;
  DateTime Function()? _clockProvider;

  http.Client get _client => _customClient ?? (_defaultClient ??= http.Client());

  bool get isOnline =>
      _isOnlineProvider?.call() ?? ConnectivityService().isOnline;

  DateTime get _now => _clockProvider?.call() ?? DateTime.now();

  void setHttpClient(http.Client? client) {
    _customClient = client;
  }

  void setOnlineProvider(bool Function()? provider) {
    _isOnlineProvider = provider;
  }

  void setDelayProvider(GeminiDelayProvider? provider) {
    _delayProvider = provider;
  }

  void setClockProvider(DateTime Function()? provider) {
    _clockProvider = provider;
  }

  /// Tạo URI chuẩn cho Gemini `generateContent` — TUYỆT ĐỐI không chứa API key ở query string.
  static Uri buildGenerateContentUri(String model) {
    return Uri.https(
      'generativelanguage.googleapis.com',
      '/v1beta/models/${model.trim()}:generateContent',
    );
  }

  /// Header chuẩn theo tài liệu chính thức Gemini REST API (`x-goog-api-key`).
  static Map<String, String> buildHeaders(String apiKey) {
    return <String, String>{
      'Content-Type': 'application/json',
      'x-goog-api-key': apiKey.trim(),
    };
  }

  /// Dựng chuỗi model failover chuẩn từ model cấu hình.
  static List<String> buildDefaultCandidateModels({
    required String initialModel,
  }) {
    final trimmed = initialModel.trim().isNotEmpty
        ? initialModel.trim()
        : primaryModel;
    return <String>[
      trimmed,
      if (trimmed != fallbackModel) fallbackModel,
      if (trimmed != secondaryFallbackModel &&
          fallbackModel != secondaryFallbackModel)
        secondaryFallbackModel,
    ];
  }

  /// Phân loại lỗi có kiểu từ HTTP status code hoặc exception (không đọc raw message).
  static GeminiTransportErrorType classifyTransportError({
    Object? error,
    int? statusCode,
  }) {
    if (statusCode != null) {
      if (statusCode == 401) return GeminiTransportErrorType.unauthenticated;
      if (statusCode == 403) return GeminiTransportErrorType.forbidden;
      if (statusCode == 400) return GeminiTransportErrorType.invalidRequest;
      if (statusCode == 404) return GeminiTransportErrorType.modelNotFound;
      if (statusCode == 429) return GeminiTransportErrorType.rateLimited;
      if (statusCode >= 500) return GeminiTransportErrorType.serverUnavailable;
    }
    if (error is TimeoutException) return GeminiTransportErrorType.timeout;
    if (error is SocketException || error is http.ClientException) {
      return GeminiTransportErrorType.network;
    }
    if (error is FormatException) {
      return GeminiTransportErrorType.emptyOrInvalidResponse;
    }
    return GeminiTransportErrorType.unknown;
  }

  /// Parse header `Retry-After` theo RFC 7231 (số giây hoặc HTTP-date).
  /// Trả về `null` nếu thiếu hoặc sai định dạng.
  static Duration? parseRetryAfter(String? rawValue, {DateTime? now}) {
    if (rawValue == null) return null;
    final trimmed = rawValue.trim();
    if (trimmed.isEmpty) return null;

    final seconds = int.tryParse(trimmed);
    if (seconds != null) {
      return seconds <= 0 ? Duration.zero : Duration(seconds: seconds);
    }

    try {
      final retryDate = HttpDate.parse(trimmed);
      final baseNow = (now ?? DateTime.now()).toUtc();
      final diff = retryDate.toUtc().difference(baseNow);
      return diff.isNegative ? Duration.zero : diff;
    } catch (_) {
      return null;
    }
  }

  static String? _readHeaderCaseInsensitive(
    Map<String, String> headers,
    String targetName,
  ) {
    final lowerTarget = targetName.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lowerTarget) {
        return entry.value;
      }
    }
    return null;
  }

  Future<void> _waitWithCancellation(
    Duration delay,
    GeminiCancellationToken? token,
  ) async {
    if (delay <= Duration.zero) return;
    if (token?.isCancelled == true) return;

    final delayFuture = (_delayProvider ?? Future<void>.delayed)(delay);
    if (token == null) {
      await delayFuture;
      return;
    }

    final completer = Completer<void>();
    void onCancel() {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }

    token.addListener(onCancel);
    unawaited(
      delayFuture.then(
        (_) {
          if (!completer.isCompleted) {
            completer.complete();
          }
        },
        onError: (Object _, StackTrace _) {
          if (!completer.isCompleted) {
            completer.complete();
          }
        },
      ),
    );

    try {
      await completer.future;
    } finally {
      token.removeListener(onCancel);
    }
  }

  /// Kiểm tra cổng bảo mật Cloud AI (fail-closed):
  /// UID/epoch hợp lệ -> chế độ Cloud (không ở Local) -> consent tính năng ON ->
  /// (nếu [requireOnline]) mạng online -> BYOK key hợp lệ.
  Future<CloudAiAccessDenialReason?> checkCloudAccess({
    required CloudAiFeature feature,
    bool requireOnline = true,
    String? apiKeyOverride,
    String? expectedUid,
    int? expectedEpoch,
  }) async {
    final currentUid = _sessionManager.uidOrNull;
    if (currentUid == null) {
      return CloudAiAccessDenialReason.unauthenticated;
    }
    if (expectedUid != null &&
        expectedEpoch != null &&
        !_sessionManager.isStillValid(expectedEpoch, expectedUid)) {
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

    if (_sessionManager.uidOrNull == null) {
      return CloudAiAccessDenialReason.unauthenticated;
    }
    if (expectedUid != null &&
        expectedEpoch != null &&
        !_sessionManager.isStillValid(expectedEpoch, expectedUid)) {
      return CloudAiAccessDenialReason.unauthenticated;
    }
    if (_configService.isLocalAi) {
      return CloudAiAccessDenialReason.localModeActive;
    }

    if (requireOnline && !isOnline) {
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

  /// Kiểm tra kết nối tới Gemini API bằng HTTP header `x-goog-api-key` (không đặt key trên URL).
  Future<bool> testConnection({String? customApiKey}) async {
    final key = (customApiKey != null && customApiKey.trim().isNotEmpty)
        ? customApiKey.trim()
        : _configService.apiKey;
    if (key.isEmpty) return false;

    const modelsToTry = <String>[
      primaryModel,
      fallbackModel,
      secondaryFallbackModel,
    ];

    for (final model in modelsToTry) {
      final watch = Stopwatch()..start();
      try {
        final url = buildGenerateContentUri(model);
        final response = await _client
            .post(
              url,
              headers: buildHeaders(key),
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
          elapsedMs: watch.elapsedMilliseconds,
        );
      } catch (e) {
        AiLogSanitizer.logRedacted(
          operation: 'test_connection',
          model: model,
          errorKind: AiLogSanitizer.classifyError(error: e),
          elapsedMs: watch.elapsedMilliseconds,
        );
      }
    }
    return false;
  }

  /// Gửi yêu cầu `generateContent` qua cổng bảo mật đầy đủ cho mọi caller production.
  Future<GeminiTransportResponse> generateContent({
    required Map<String, dynamic> bodyPayload,
    required CloudAiFeature feature,
    required String operation,
    required List<String> candidateModels,
    GeminiPayloadAdapter? payloadAdapter,
    Duration timeout = const Duration(seconds: 12),
    GeminiRetryPolicy retryPolicy = const GeminiRetryPolicy.standard(),
    GeminiCancellationToken? cancellationToken,
    String? apiKeyOverride,
    String? expectedUid,
    int? expectedEpoch,
  }) {
    return _executeGenerateContent(
      bodyPayload: bodyPayload,
      requiredFeature: feature,
      operation: operation,
      candidateModels: candidateModels,
      payloadAdapter: payloadAdapter,
      timeout: timeout,
      retryPolicy: retryPolicy,
      cancellationToken: cancellationToken,
      apiKeyOverride: apiKeyOverride,
      expectedUid: expectedUid,
      expectedEpoch: expectedEpoch,
    );
  }

  /// Điểm vào chỉ dành cho test cho phép kiểm thử riêng cơ chế failover/payload
  /// mà không bắt buộc cấu hình consent/session khi [requiredFeature] là `null`.
  @visibleForTesting
  Future<GeminiTransportResponse> generateContentForTesting({
    required Map<String, dynamic> bodyPayload,
    required String operation,
    required List<String> candidateModels,
    CloudAiFeature? requiredFeature,
    GeminiPayloadAdapter? payloadAdapter,
    Duration timeout = const Duration(seconds: 2),
    GeminiRetryPolicy retryPolicy = const GeminiRetryPolicy.nluCompatibility(
      retryDelay: Duration.zero,
    ),
    GeminiCancellationToken? cancellationToken,
    String? apiKeyOverride,
    String? expectedUid,
    int? expectedEpoch,
  }) {
    return _executeGenerateContent(
      bodyPayload: bodyPayload,
      requiredFeature: requiredFeature,
      operation: operation,
      candidateModels: candidateModels,
      payloadAdapter: payloadAdapter,
      timeout: timeout,
      retryPolicy: retryPolicy,
      cancellationToken: cancellationToken,
      apiKeyOverride: apiKeyOverride,
      expectedUid: expectedUid,
      expectedEpoch: expectedEpoch,
    );
  }

  Future<GeminiTransportResponse> _executeGenerateContent({
    required Map<String, dynamic> bodyPayload,
    required CloudAiFeature? requiredFeature,
    required String operation,
    required List<String> candidateModels,
    GeminiPayloadAdapter? payloadAdapter,
    required Duration timeout,
    required GeminiRetryPolicy retryPolicy,
    GeminiCancellationToken? cancellationToken,
    String? apiKeyOverride,
    String? expectedUid,
    int? expectedEpoch,
  }) async {
    final correlationId = AiLogSanitizer.generateCorrelationId();

    if (cancellationToken?.isCancelled == true) {
      return GeminiTransportResponse.cancelled(correlationId: correlationId);
    }

    final effectiveUid =
        expectedUid ??
        (requiredFeature != null ? _sessionManager.uidOrNull : null);
    final effectiveEpoch =
        expectedEpoch ??
        (requiredFeature != null ? _sessionManager.epoch : null);

    if (requiredFeature == null) {
      final initialKey = (apiKeyOverride ?? _configService.apiKey).trim();
      if (initialKey.isEmpty) {
        return GeminiTransportResponse.failure(
          GeminiTransportError(
            type: GeminiTransportErrorType.unauthenticated,
            errorKind: AiErrorKind.auth,
            userMessage: 'Chưa cấu hình Google Gemini API Key.',
            correlationId: correlationId,
          ),
        );
      }
    }

    final models = candidateModels.isNotEmpty
        ? candidateModels
        : const <String>[primaryModel];
    final maxAttemptsPerModel = retryPolicy.effectiveMaxAttemptsPerModel;
    final maxTotalAttempts = retryPolicy.effectiveMaxTotalAttempts;

    GeminiTransportError? lastError;
    int totalAttempts = 0;

    for (int modelIdx = 0; modelIdx < models.length; modelIdx++) {
      if (totalAttempts >= maxTotalAttempts) break;
      final currentModel = models[modelIdx];
      final hasNextModel = modelIdx + 1 < models.length;
      final modelPayload = payloadAdapter != null
          ? payloadAdapter(bodyPayload, model: currentModel)
          : bodyPayload;

      for (int attempt = 0; attempt < maxAttemptsPerModel; attempt++) {
        if (totalAttempts >= maxTotalAttempts) break;

        // Trước MỖI attempt (kể cả retry và failover): kiểm tra cancellation
        // và kiểm tra đầy đủ consent, mode, UID/epoch, key, mạng.
        if (cancellationToken?.isCancelled == true) {
          return GeminiTransportResponse.cancelled(
            modelUsed: currentModel,
            correlationId: correlationId,
          );
        }

        if (requiredFeature != null) {
          final denial = await checkCloudAccess(
            feature: requiredFeature,
            requireOnline: true,
            apiKeyOverride: apiKeyOverride,
            expectedUid: effectiveUid,
            expectedEpoch: effectiveEpoch,
          );
          if (denial != null) {
            return GeminiTransportResponse.denied(
              reason: denial,
              correlationId: correlationId,
            );
          }
        } else if (effectiveUid != null &&
            effectiveEpoch != null &&
            !_sessionManager.isStillValid(effectiveEpoch, effectiveUid)) {
          return GeminiTransportResponse.denied(
            reason: CloudAiAccessDenialReason.unauthenticated,
            correlationId: correlationId,
          );
        }

        if (cancellationToken?.isCancelled == true) {
          return GeminiTransportResponse.cancelled(
            modelUsed: currentModel,
            correlationId: correlationId,
          );
        }

        final activeKey =
            (apiKeyOverride != null && apiKeyOverride.trim().isNotEmpty)
            ? apiKeyOverride.trim()
            : _configService.apiKey.trim();
        if (activeKey.isEmpty) {
          if (requiredFeature != null) {
            return GeminiTransportResponse.denied(
              reason: CloudAiAccessDenialReason.missingApiKey,
              correlationId: correlationId,
            );
          }
          return GeminiTransportResponse.failure(
            GeminiTransportError(
              type: GeminiTransportErrorType.unauthenticated,
              errorKind: AiErrorKind.auth,
              userMessage: 'Chưa cấu hình Google Gemini API Key.',
              model: currentModel,
              correlationId: correlationId,
            ),
          );
        }

        totalAttempts++;
        final attemptWatch = Stopwatch()..start();

        try {
          final url = buildGenerateContentUri(currentModel);
          final response = await _client
              .post(
                url,
                headers: buildHeaders(activeKey),
                body: jsonEncode(modelPayload),
              )
              .timeout(timeout);

          if (cancellationToken?.isCancelled == true) {
            return GeminiTransportResponse.cancelled(
              modelUsed: currentModel,
              correlationId: correlationId,
            );
          }

          // Sau response: kiểm tra lại consent, mode, UID/epoch, key.
          // KHÔNG bỏ response chỉ vì mất mạng sau khi đã nhận phản hồi.
          if (requiredFeature != null) {
            final postDenial = await checkCloudAccess(
              feature: requiredFeature,
              requireOnline: false,
              apiKeyOverride: apiKeyOverride,
              expectedUid: effectiveUid,
              expectedEpoch: effectiveEpoch,
            );
            if (postDenial != null) {
              return GeminiTransportResponse.denied(
                reason: postDenial,
                correlationId: correlationId,
              );
            }
          } else if (effectiveUid != null &&
              effectiveEpoch != null &&
              !_sessionManager.isStillValid(effectiveEpoch, effectiveUid)) {
            return GeminiTransportResponse.denied(
              reason: CloudAiAccessDenialReason.unauthenticated,
              correlationId: correlationId,
            );
          }

          if (cancellationToken?.isCancelled == true) {
            return GeminiTransportResponse.cancelled(
              modelUsed: currentModel,
              correlationId: correlationId,
            );
          }

          if (response.statusCode == 200) {
            final data = jsonDecode(utf8.decode(response.bodyBytes));
            final candidates = data is Map ? data['candidates'] as List? : null;
            if (candidates == null || candidates.isEmpty) {
              lastError = GeminiTransportError(
                type: GeminiTransportErrorType.emptyOrInvalidResponse,
                errorKind: AiErrorKind.parse,
                userMessage: 'Không nhận được câu trả lời từ Trợ lý Mono.',
                statusCode: response.statusCode,
                model: currentModel,
                correlationId: correlationId,
              );
              AiLogSanitizer.logRedacted(
                operation: operation,
                model: currentModel,
                statusCode: response.statusCode,
                errorKind: AiErrorKind.parse,
                elapsedMs: attemptWatch.elapsedMilliseconds,
                correlationId: correlationId,
              );
              if (!retryPolicy.canFailoverForErrorType(
                GeminiTransportErrorType.emptyOrInvalidResponse,
              )) {
                return GeminiTransportResponse.failure(lastError);
              }
              break;
            }

            final parts = candidates[0]['content']?['parts'] as List?;
            if (parts == null || parts.isEmpty) {
              lastError = GeminiTransportError(
                type: GeminiTransportErrorType.emptyOrInvalidResponse,
                errorKind: AiErrorKind.parse,
                userMessage: 'Nội dung phản hồi trống.',
                statusCode: response.statusCode,
                model: currentModel,
                correlationId: correlationId,
              );
              AiLogSanitizer.logRedacted(
                operation: operation,
                model: currentModel,
                statusCode: response.statusCode,
                errorKind: AiErrorKind.parse,
                elapsedMs: attemptWatch.elapsedMilliseconds,
                correlationId: correlationId,
              );
              if (!retryPolicy.canFailoverForErrorType(
                GeminiTransportErrorType.emptyOrInvalidResponse,
              )) {
                return GeminiTransportResponse.failure(lastError);
              }
              break;
            }

            final text = parts[0]['text'] as String? ?? '';
            return GeminiTransportResponse.success(
              text: text,
              modelUsed: currentModel,
              statusCode: response.statusCode,
            );
          }

          final errorType = classifyTransportError(
            statusCode: response.statusCode,
          );
          final kind = AiLogSanitizer.classifyError(
            statusCode: response.statusCode,
          );
          final retryAfter = errorType == GeminiTransportErrorType.rateLimited
              ? parseRetryAfter(
                  _readHeaderCaseInsensitive(response.headers, 'retry-after'),
                  now: _now,
                )
              : null;

          AiLogSanitizer.logRedacted(
            operation: operation,
            model: currentModel,
            statusCode: response.statusCode,
            errorKind: kind,
            elapsedMs: attemptWatch.elapsedMilliseconds,
            correlationId: correlationId,
          );

          lastError = GeminiTransportError(
            type: errorType,
            errorKind: kind,
            userMessage: GeminiTransportError.defaultUserMessage(errorType),
            statusCode: response.statusCode,
            retryAfter: retryAfter,
            model: currentModel,
            correlationId: correlationId,
          );

          // 401/403: không bao giờ retry hoặc failover bằng cùng credential.
          if (errorType == GeminiTransportErrorType.unauthenticated ||
              errorType == GeminiTransportErrorType.forbidden) {
            return GeminiTransportResponse.failure(lastError);
          }

          final canRetrySameModel =
              attempt + 1 < maxAttemptsPerModel &&
              totalAttempts < maxTotalAttempts &&
              ((errorType == GeminiTransportErrorType.rateLimited &&
                      retryPolicy.retryOnRateLimit) ||
                  (errorType == GeminiTransportErrorType.serverUnavailable &&
                      retryPolicy.retryOnServerError));

          if (canRetrySameModel) {
            final waitDuration = retryAfter != null
                ? retryPolicy.clampRetryAfter(retryAfter)
                : retryPolicy.computeBackoff(attempt);
            await _waitWithCancellation(waitDuration, cancellationToken);
            if (cancellationToken?.isCancelled == true) {
              return GeminiTransportResponse.cancelled(
                modelUsed: currentModel,
                correlationId: correlationId,
              );
            }
            continue;
          }

          if (!retryPolicy.canFailoverForErrorType(errorType)) {
            return GeminiTransportResponse.failure(lastError);
          }

          // Nếu policy cho phép failover khi 429 và server có trả Retry-After,
          // vẫn tôn trọng thời gian chờ hữu hạn (đồng thời có thể bị cancel).
          if (errorType == GeminiTransportErrorType.rateLimited &&
              hasNextModel &&
              totalAttempts < maxTotalAttempts &&
              retryAfter != null &&
              retryAfter > Duration.zero) {
            await _waitWithCancellation(
              retryPolicy.clampRetryAfter(retryAfter),
              cancellationToken,
            );
            if (cancellationToken?.isCancelled == true) {
              return GeminiTransportResponse.cancelled(
                modelUsed: currentModel,
                correlationId: correlationId,
              );
            }
          }
          break;
        } catch (e) {
          if (cancellationToken?.isCancelled == true) {
            return GeminiTransportResponse.cancelled(
              modelUsed: currentModel,
              correlationId: correlationId,
            );
          }

          final errorType = classifyTransportError(error: e);
          final kind = AiLogSanitizer.classifyError(error: e);
          AiLogSanitizer.logRedacted(
            operation: operation,
            model: currentModel,
            errorKind: kind,
            elapsedMs: attemptWatch.elapsedMilliseconds,
            correlationId: correlationId,
          );

          lastError = GeminiTransportError(
            type: errorType,
            errorKind: kind,
            userMessage: GeminiTransportError.defaultUserMessage(errorType),
            model: currentModel,
            correlationId: correlationId,
          );

          final canRetrySocket =
              retryPolicy.retryOnSocketException &&
              e is SocketException &&
              attempt + 1 < maxAttemptsPerModel &&
              totalAttempts < maxTotalAttempts;

          if (canRetrySocket) {
            final waitDuration = retryPolicy.computeBackoff(attempt);
            await _waitWithCancellation(waitDuration, cancellationToken);
            if (cancellationToken?.isCancelled == true) {
              return GeminiTransportResponse.cancelled(
                modelUsed: currentModel,
                correlationId: correlationId,
              );
            }
            continue;
          }

          if (!retryPolicy.canFailoverForErrorType(errorType)) {
            return GeminiTransportResponse.failure(lastError);
          }
          break;
        }
      }
    }

    return GeminiTransportResponse.failure(
      lastError ??
          GeminiTransportError(
            type: GeminiTransportErrorType.unknown,
            errorKind: AiErrorKind.unknown,
            userMessage:
                'Trợ lý Mono hiện chưa thể xử lý yêu cầu lúc này. Bạn vui lòng thử lại nhé!',
            correlationId: correlationId,
          ),
    );
  }
}
