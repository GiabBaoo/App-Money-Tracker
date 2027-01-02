import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Phân loại lỗi chuẩn hóa, không chứa thông tin nhạy cảm.
enum AiErrorKind {
  timeout,
  network,
  auth,
  quota,
  notFound,
  server,
  badRequest,
  parse,
  cancelled,
  unknown,
}

/// Bộ lọc log và thông báo lỗi cho toàn bộ tầng AI Cloud/Local.
///
/// Đảm bảo không bao giờ ghi API key (kể cả prefix/suffix), query string chứa key,
/// header xác thực, response body, prompt, ảnh/audio/base64 hoặc UID vào log/UI.
class AiLogSanitizer {
  const AiLogSanitizer._();

  static final Random _secureRandom = Random.secure();

  static final RegExp _googleKeyRegex = RegExp(r'AIza[0-9A-Za-z\-_]{10,}');
  static final RegExp _querySecretRegex = RegExp(
    r'([?&](?:key|api_key|apikey|token|access_token|auth)=)[^&\s"\x27]+',
    caseSensitive: false,
  );
  static final RegExp _headerSecretRegex = RegExp(
    r'(x-goog-api-key|authorization|bearer)["\s:=]+([^\s,;"]+)',
    caseSensitive: false,
  );

  /// Tạo correlation ID ngẫu nhiên (không chứa UID hoặc timestamp định danh).
  static String generateCorrelationId() {
    final buffer = StringBuffer('corr_');
    for (var i = 0; i < 8; i++) {
      buffer.write(_secureRandom.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }

  /// Phân loại lỗi dựa trên HTTP status code hoặc kiểu exception (không đọc message thô).
  static AiErrorKind classifyError({Object? error, int? statusCode}) {
    if (statusCode != null) {
      if (statusCode == 401 || statusCode == 403) return AiErrorKind.auth;
      if (statusCode == 429) return AiErrorKind.quota;
      if (statusCode == 404) return AiErrorKind.notFound;
      if (statusCode == 400) return AiErrorKind.badRequest;
      if (statusCode >= 500) return AiErrorKind.server;
    }
    if (error is TimeoutException) return AiErrorKind.timeout;
    if (error is SocketException || error is http.ClientException) {
      return AiErrorKind.network;
    }
    if (error is FormatException) return AiErrorKind.parse;
    return AiErrorKind.unknown;
  }

  /// Tạo dòng log có cấu trúc an toàn: chỉ gồm operation, model, statusCode,
  /// loại lỗi, thời lượng (elapsedMs) và correlationId ngẫu nhiên.
  static String formatRedactedLog({
    required String operation,
    String? model,
    int? statusCode,
    required AiErrorKind errorKind,
    int? elapsedMs,
    String? correlationId,
  }) {
    final cid = correlationId ?? generateCorrelationId();
    final parts = <String>[
      'op=$operation',
      if (model != null && model.trim().isNotEmpty) 'model=${model.trim()}',
      if (statusCode != null) 'status=$statusCode',
      'kind=${errorKind.name}',
      if (elapsedMs != null) 'elapsedMs=$elapsedMs',
      'cid=$cid',
    ];
    return 'GeminiAiService [${parts.join(' ')}]';
  }

  /// Thông báo lỗi an toàn hiển thị cho người dùng (không trả raw exception hay URL).
  static String userSafeErrorMessage(AiErrorKind kind) {
    switch (kind) {
      case AiErrorKind.timeout:
        return 'Kết nối mạng đang chậm khiến yêu cầu phản hồi lâu hơn thường lệ. Bạn vui lòng thử gửi lại nhé!';
      case AiErrorKind.network:
        return 'Không thể kết nối đến máy chủ AI. Bạn vui lòng kiểm tra lại kết nối WiFi hoặc dữ liệu di động nhé!';
      case AiErrorKind.auth:
        return 'API Key Google Gemini không hợp lệ hoặc đã bị từ chối. Vui lòng kiểm tra lại trong Cài đặt AI.';
      case AiErrorKind.quota:
        return 'API Key của bạn đã chạm giới hạn truy vấn tạm thời. Vui lòng thử lại sau ít phút.';
      case AiErrorKind.notFound:
      case AiErrorKind.server:
        return 'Hệ thống AI hiện đang quá tải hoặc bảo trì. Bạn vui lòng thử lại sau giây lát nhé!';
      case AiErrorKind.badRequest:
      case AiErrorKind.parse:
        return 'Không thể xử lý phản hồi từ dịch vụ AI lúc này. Bạn vui lòng thử lại.';
      case AiErrorKind.cancelled:
        return 'Yêu cầu đã được hủy do thay đổi phiên hoặc quyền truy cập Cloud AI.';
      case AiErrorKind.unknown:
        return 'Trợ lý Mono đang tạm thời gián đoạn kết nối. Bạn hãy thử lại sau ít giây nhé!';
    }
  }

  /// Che mờ mọi chuỗi có dấu hiệu chứa API key, query key hoặc header bí mật.
  static String redactSensitiveText(String input) {
    if (input.isEmpty) return input;
    var out = input.replaceAllMapped(_querySecretRegex, (m) {
      return '${m.group(1)}[REDACTED]';
    });
    out = out.replaceAllMapped(_headerSecretRegex, (m) {
      return '${m.group(1)}: [REDACTED]';
    });
    out = out.replaceAll(_googleKeyRegex, '[REDACTED_KEY]');
    return out;
  }

  /// Ghi log debug đã lọc hoàn toàn (có seam cho test bắt log output).
  static void Function(String line)? _logSinkForTesting;

  static void logRedacted({
    required String operation,
    String? model,
    int? statusCode,
    required AiErrorKind errorKind,
    int? elapsedMs,
    String? correlationId,
  }) {
    final line = formatRedactedLog(
      operation: operation,
      model: model,
      statusCode: statusCode,
      errorKind: errorKind,
      elapsedMs: elapsedMs,
      correlationId: correlationId,
    );
    final sink = _logSinkForTesting;
    if (sink != null) {
      sink(line);
      return;
    }
    debugPrint(line);
  }

  @visibleForTesting
  static void setLogSinkForTesting(void Function(String line)? sink) {
    _logSinkForTesting = sink;
  }
}
