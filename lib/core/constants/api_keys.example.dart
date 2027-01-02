/// File mẫu cấu hình API Keys (Được theo dõi trên Git).
///
/// Chính sách BYOK (Bring Your Own Key) per-UID:
/// - KHÔNG điền hoặc hardcode Gemini API Key vào source code hay `--dart-define`.
/// - Mỗi người dùng tự nhập Google Gemini API Key cá nhân tại màn hình
///   "Cài đặt Trợ lý AI Mono" trong ứng dụng (lưu tách biệt theo từng UID
///   trong FlutterSecureStorage và chỉ kích hoạt khi người dùng chủ động bật
///   Cloud Gemini + cấp quyền consent theo từng tính năng).
class ApiKeys {
  const ApiKeys._();

  /// Luôn để rỗng theo chính sách BYOK per-UID.
  static const String defaultGeminiApiKey = '';
}
