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

/// Kết quả có kiểu trả về từ [GeminiTransport.generateContent].
class GeminiTransportResponse {
  final bool isSuccess;
  final String? text;
  final String? modelUsed;
  final int? statusCode;
  final AiErrorKind? errorKind;
  final String? userSafeErrorMessage;
  final CloudAiAccessDenialReason? denialReason;

  const GeminiTransportResponse.success({
    required this.text,
    required this.modelUsed,
    this.statusCode = 200,
  }) : isSuccess = true,
       errorKind = null,
       userSafeErrorMessage = null,
       denialReason = null;

  const GeminiTransportResponse.denied({
    required CloudAiAccessDenialReason reason,
  }) : isSuccess = false,
       text = null,
       modelUsed = null,
       statusCode = null,
       errorKind = AiErrorKind.cancelled,
       userSafeErrorMessage = null,
       denialReason = reason;

  const GeminiTransportResponse.error({
    required this.errorKind,
    required this.userSafeErrorMessage,
    this.modelUsed,
    this.statusCode,
  }) : isSuccess = false,
       text = null,
       denialReason = null;

  bool get isDenied => denialReason != null;
}

/// Tầng HTTP duy nhất giao tiếp với Google Gemini REST API.
///
/// Đảm nhận toàn bộ:
/// - URI `generateContent` (không chứa API key ở query string)
/// - Header `x-goog-api-key`
/// - Timeout, retry & multi-model failover
/// - Phân loại lỗi & ghi log đã sanitize ([AiLogSanitizer])
/// - Cổng bảo mật fail-closed:
///   - Trước MỖI attempt: kiểm tra đầy đủ consent, mode, UID/epoch, key, mạng.
///   - Sau response: kiểm tra lại consent, mode, UID/epoch, key (không bỏ
///     response chỉ vì mất mạng sau khi đã nhận phản hồi).
class GeminiTransport {
  GeminiTransport({
    http.Client? client,
    AiConfigService? configService,
    CloudAiConsentService? consentService,
    SessionManager? sessionManager,
    bool Function()? isOnlineProvider,
  }) : _customClient = client,
       _configService = configService ?? AiConfigService(),
       _consentService = consentService ?? CloudAiConsentService(),
       _sessionManager = sessionManager ?? SessionManager.instance,
       _isOnlineProvider = isOnlineProvider;

  static const String primaryModel = 'gemini-3.6-flash';
  static const String fallbackModel = 'gemini-flash-lite-latest';
  static const String secondaryFallbackModel = 'gemini-3.8-flash';

  final AiConfigService _configService;
  final CloudAiConsentService _consentService;
  final SessionManager _sessionManager;
  http.Client? _customClient;
  http.Client? _defaultClient;
  bool Function()? _isOnlineProvider;

  http.Client get _client => _customClient ?? (_defaultClient ??= http.Client());

  bool get isOnline =>
      _isOnlineProvider?.call() ?? ConnectivityService().isOnline;

  void setHttpClient(http.Client? client) {
    _customClient = client;
  }

  void setOnlineProvider(bool Function()? provider) {
    _isOnlineProvider = provider;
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

  /// Gửi yêu cầu `generateContent` qua cổng bảo mật đầy đủ cho mọi caller production.
  Future<GeminiTransportResponse> generateContent({
    required Map<String, dynamic> bodyPayload,
    required CloudAiFeature feature,
    required String operation,
    required List<String> candidateModels,
    GeminiPayloadAdapter? payloadAdapter,
    Duration timeout = const Duration(seconds: 12),
    int maxAttemptsPerModel = 2,
    Duration retryDelay = const Duration(milliseconds: 600),
    bool retryOnSocketException = true,
    bool Function(int statusCode)? shouldFailoverOnStatus,
    bool failoverOnException = true,
    bool failoverOnEmptyResponse = true,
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
      maxAttemptsPerModel: maxAttemptsPerModel,
      retryDelay: retryDelay,
      retryOnSocketException: retryOnSocketException,
      shouldFailoverOnStatus: shouldFailoverOnStatus,
      failoverOnException: failoverOnException,
      failoverOnEmptyResponse: failoverOnEmptyResponse,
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
    int maxAttemptsPerModel = 2,
    Duration retryDelay = Duration.zero,
    bool retryOnSocketException = true,
    bool Function(int statusCode)? shouldFailoverOnStatus,
    bool failoverOnException = true,
    bool failoverOnEmptyResponse = true,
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
      maxAttemptsPerModel: maxAttemptsPerModel,
      retryDelay: retryDelay,
      retryOnSocketException: retryOnSocketException,
      shouldFailoverOnStatus: shouldFailoverOnStatus,
      failoverOnException: failoverOnException,
      failoverOnEmptyResponse: failoverOnEmptyResponse,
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
    required int maxAttemptsPerModel,
    required Duration retryDelay,
    required bool retryOnSocketException,
    bool Function(int statusCode)? shouldFailoverOnStatus,
    required bool failoverOnException,
    required bool failoverOnEmptyResponse,
    String? apiKeyOverride,
    String? expectedUid,
    int? expectedEpoch,
  }) async {
    final effectiveUid =
        expectedUid ?? (requiredFeature != null ? _sessionManager.uidOrNull : null);
    final effectiveEpoch =
        expectedEpoch ?? (requiredFeature != null ? _sessionManager.epoch : null);

    if (requiredFeature == null) {
      final initialKey = (apiKeyOverride ?? _configService.apiKey).trim();
      if (initialKey.isEmpty) {
        return const GeminiTransportResponse.error(
          errorKind: AiErrorKind.auth,
          userSafeErrorMessage: 'Chưa cấu hình Google Gemini API Key.',
        );
      }
    }

    final models = candidateModels.isNotEmpty
        ? candidateModels
        : const <String>[primaryModel];

    String? lastErrorMessage;
    AiErrorKind? lastErrorKind;
    String? lastModel;
    int? lastStatusCode;

    for (final currentModel in models) {
      final modelPayload = payloadAdapter != null
          ? payloadAdapter(bodyPayload, model: currentModel)
          : bodyPayload;

      for (int attempt = 0; attempt < maxAttemptsPerModel; attempt++) {
        // Trước MỖI attempt (kể cả retry và failover): kiểm tra đầy đủ
        // consent, mode, UID/epoch, key, và trạng thái mạng.
        if (requiredFeature != null) {
          final denial = await checkCloudAccess(
            feature: requiredFeature,
            requireOnline: true,
            apiKeyOverride: apiKeyOverride,
            expectedUid: effectiveUid,
            expectedEpoch: effectiveEpoch,
          );
          if (denial != null) {
            return GeminiTransportResponse.denied(reason: denial);
          }
        } else if (effectiveUid != null &&
            effectiveEpoch != null &&
            !_sessionManager.isStillValid(effectiveEpoch, effectiveUid)) {
          return const GeminiTransportResponse.denied(
            reason: CloudAiAccessDenialReason.unauthenticated,
          );
        }

        final activeKey =
            (apiKeyOverride != null && apiKeyOverride.trim().isNotEmpty)
            ? apiKeyOverride.trim()
            : _configService.apiKey.trim();
        if (activeKey.isEmpty) {
          if (requiredFeature != null) {
            return const GeminiTransportResponse.denied(
              reason: CloudAiAccessDenialReason.missingApiKey,
            );
          }
          return const GeminiTransportResponse.error(
            errorKind: AiErrorKind.auth,
            userSafeErrorMessage: 'Chưa cấu hình Google Gemini API Key.',
          );
        }

        try {
          final url = buildGenerateContentUri(currentModel);
          final response = await _client
              .post(
                url,
                headers: buildHeaders(activeKey),
                body: jsonEncode(modelPayload),
              )
              .timeout(timeout);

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
              return GeminiTransportResponse.denied(reason: postDenial);
            }
          } else if (effectiveUid != null &&
              effectiveEpoch != null &&
              !_sessionManager.isStillValid(effectiveEpoch, effectiveUid)) {
            return const GeminiTransportResponse.denied(
              reason: CloudAiAccessDenialReason.unauthenticated,
            );
          }

          if (response.statusCode == 200) {
            final data = jsonDecode(utf8.decode(response.bodyBytes));
            final candidates = data is Map ? data['candidates'] as List? : null;
            if (candidates == null || candidates.isEmpty) {
              lastErrorKind = AiErrorKind.parse;
              lastErrorMessage = 'Không nhận được câu trả lời từ Trợ lý Mono.';
              lastModel = currentModel;
              lastStatusCode = response.statusCode;
              if (!failoverOnEmptyResponse) {
                return GeminiTransportResponse.error(
                  errorKind: lastErrorKind,
                  userSafeErrorMessage: lastErrorMessage,
                  modelUsed: currentModel,
                  statusCode: response.statusCode,
                );
              }
              break;
            }

            final parts = candidates[0]['content']?['parts'] as List?;
            if (parts == null || parts.isEmpty) {
              lastErrorKind = AiErrorKind.parse;
              lastErrorMessage = 'Nội dung phản hồi trống.';
              lastModel = currentModel;
              lastStatusCode = response.statusCode;
              if (!failoverOnEmptyResponse) {
                return GeminiTransportResponse.error(
                  errorKind: lastErrorKind,
                  userSafeErrorMessage: lastErrorMessage,
                  modelUsed: currentModel,
                  statusCode: response.statusCode,
                );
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

          final kind = AiLogSanitizer.classifyError(
            statusCode: response.statusCode,
          );
          AiLogSanitizer.logRedacted(
            operation: operation,
            model: currentModel,
            statusCode: response.statusCode,
            errorKind: kind,
          );
          lastErrorKind = kind;
          lastErrorMessage = AiLogSanitizer.userSafeErrorMessage(kind);
          lastModel = currentModel;
          lastStatusCode = response.statusCode;

          final canFailover =
              shouldFailoverOnStatus?.call(response.statusCode) ??
              (kind != AiErrorKind.auth);
          if (!canFailover) {
            return GeminiTransportResponse.error(
              errorKind: kind,
              userSafeErrorMessage: lastErrorMessage,
              modelUsed: currentModel,
              statusCode: response.statusCode,
            );
          }
          break;
        } catch (e) {
          final kind = AiLogSanitizer.classifyError(error: e);
          AiLogSanitizer.logRedacted(
            operation: operation,
            model: currentModel,
            errorKind: kind,
          );
          lastErrorKind = kind;
          lastErrorMessage = AiLogSanitizer.userSafeErrorMessage(kind);
          lastModel = currentModel;
          lastStatusCode = null;

          if (retryOnSocketException &&
              attempt == 0 &&
              attempt + 1 < maxAttemptsPerModel &&
              e is SocketException) {
            if (retryDelay > Duration.zero) {
              await Future.delayed(retryDelay);
            }
            continue;
          }
          if (!failoverOnException) {
            return GeminiTransportResponse.error(
              errorKind: kind,
              userSafeErrorMessage: lastErrorMessage,
              modelUsed: currentModel,
            );
          }
          break;
        }
      }
    }

    return GeminiTransportResponse.error(
      errorKind: lastErrorKind ?? AiErrorKind.unknown,
      userSafeErrorMessage:
          lastErrorMessage ??
          'Trợ lý Mono hiện chưa thể xử lý yêu cầu lúc này. Bạn vui lòng thử lại nhé!',
      modelUsed: lastModel,
      statusCode: lastStatusCode,
    );
  }
}
