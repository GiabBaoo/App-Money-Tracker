import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/session/session_manager.dart';

/// Các tính năng Cloud AI (Google Gemini) cần consent độc lập theo từng UID.
enum CloudAiFeature {
  chat('chat'),
  receiptOcr('receipt_ocr'),
  voice('voice'),
  financialInsights('financial_insights');

  const CloudAiFeature(this.storageKey);

  final String storageKey;

  String title({bool isVietnamese = true}) {
    switch (this) {
      case CloudAiFeature.chat:
        return isVietnamese
            ? 'Trò chuyện Mono AI (Cloud Gemini)'
            : 'Mono AI Chat (Cloud Gemini)';
      case CloudAiFeature.receiptOcr:
        return isVietnamese
            ? 'Quét hóa đơn OCR (Cloud Gemini)'
            : 'Receipt OCR Scan (Cloud Gemini)';
      case CloudAiFeature.voice:
        return isVietnamese
            ? 'Chuyển giọng nói dự phòng (Cloud Gemini)'
            : 'Fallback Voice STT (Cloud Gemini)';
      case CloudAiFeature.financialInsights:
        return isVietnamese
            ? 'Phân tích tài chính AI (Cloud Gemini)'
            : 'AI Financial Insights (Cloud Gemini)';
    }
  }

  /// Mô tả rõ ràng dữ liệu sẽ được gửi tới Google Gemini cho từng tính năng.
  String disclosure({bool isVietnamese = true}) {
    switch (this) {
      case CloudAiFeature.chat:
        return isVietnamese
            ? 'Khi bật, dữ liệu sau sẽ được gửi tới Google Gemini bằng API Key cá nhân của bạn: tin nhắn trò chuyện hiện tại, tối đa 10 lượt hội thoại Cloud gần nhất, danh sách tên danh mục thu/chi (gồm danh mục tùy chỉnh), tên và số dư các ví, tổng thu/chi hôm nay và tháng này, top 3 danh mục chi, hạn mức ngân sách tháng, tên và tiến độ mục tiêu tiết kiệm, cùng tóm tắt cố vấn tài chính khi câu hỏi yêu cầu.'
            : 'When enabled, the following data is sent to Google Gemini using your personal API key: your current chat message, up to 10 recent Cloud conversation turns, category names (including custom categories), wallet names and balances, today and monthly income/expense totals, top 3 expense categories, monthly budgets, savings goal titles and progress, plus advisor summaries when relevant to your query.';
      case CloudAiFeature.receiptOcr:
        return isVietnamese
            ? 'Khi bật, hình ảnh hóa đơn bạn chụp hoặc chọn sẽ được gửi tới dịch vụ Google Gemini để trích xuất số tiền, ngày và mô tả giao dịch.'
            : 'When enabled, receipt photos you capture or select are sent to Google Gemini to extract transaction details.';
      case CloudAiFeature.voice:
        return isVietnamese
            ? 'Khi bật, đoạn ghi âm giọng nói sẽ được gửi tới dịch vụ Google Gemini để chuyển thành văn bản nếu thiết bị không hỗ trợ nhận diện giọng nói nội bộ.'
            : 'When enabled, recorded voice audio is sent to Google Gemini for transcription when on-device speech recognition is unavailable.';
      case CloudAiFeature.financialInsights:
        return isVietnamese
            ? 'Khi bật và bạn bấm phân tích, chỉ dữ liệu tổng hợp đã ẩn danh được gửi tới Google Gemini: tổng thu/chi, phân bổ danh mục ẩn danh, chỉ số hành vi tổng hợp, ngân sách và nhãn mục tiêu ẩn danh. Không gửi danh sách giao dịch chi tiết, mã ví, mô tả giao dịch, vị trí GPS hay hình ảnh.'
            : 'When enabled and you tap Analyze, only anonymized aggregated metrics are sent to Google Gemini: total income/expense, anonymized category shares, aggregated spending behavior, and anonymized budget/goal labels. Raw transactions, wallet IDs, descriptions, GPS locations, and images are never sent.';
    }
  }
}

/// Lý do fail-closed khi chặn một yêu cầu Cloud AI.
enum CloudAiAccessDenialReason {
  unauthenticated,
  localModeActive,
  consentNotGranted,
  missingApiKey,
  offline,
}

/// Giao diện lưu trữ tối giản phục vụ persistence và unit test không cần plugin thật.
abstract class CloudAiConsentStore {
  Future<bool?> readBool(String key);
  Future<void> writeBool(String key, bool value);
  Future<void> deleteKey(String key);
}

class _SharedPrefsConsentStore implements CloudAiConsentStore {
  const _SharedPrefsConsentStore();

  @override
  Future<bool?> readBool(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(key);
  }

  @override
  Future<void> writeBool(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, value);
  }

  @override
  Future<void> deleteKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }
}

/// Quản lý Cloud AI Consent tập trung, tách biệt theo từng UID và từng [CloudAiFeature].
///
/// Quy tắc an toàn:
/// - Mặc định OFF cho mọi tính năng.
/// - Không dùng một cờ chung cho nhiều tính năng.
/// - Không lưu chung trong SecureStorage của API key (dùng SharedPreferences riêng biệt).
/// - Mọi thao tác đều resolve UID trực tiếp tại thời điểm gọi từ [SessionManager].
/// - Fail-closed: chưa đăng nhập, UID không hợp lệ hoặc lỗi đọc storage luôn trả `false`.
/// - Không ghi UID hay nội dung nhạy cảm ra log.
class CloudAiConsentService extends ChangeNotifier {
  static final CloudAiConsentService _instance =
      CloudAiConsentService._internal();
  factory CloudAiConsentService() => _instance;

  CloudAiConsentService._internal() {
    _sessionSub = SessionManager.instance.changes.listen((_) {
      clearInMemoryState();
    });
  }

  static const String _storageKeyPrefix = 'cloud_ai_consent_v1';

  CloudAiConsentStore _store = const _SharedPrefsConsentStore();
  String? Function() _uidResolver = () => SessionManager.instance.uidOrNull;

  // Giữ tham chiếu subscription duy nhất của singleton (không đăng ký trùng).
  // ignore: unused_field
  StreamSubscription<SessionSnapshot?>? _sessionSub;

  /// Snapshot chỉ dùng cho hiển thị UI đồng bộ; KHÔNG dùng làm nguồn kiểm soát
  /// bảo mật ở network boundary (network boundary luôn gọi [isGranted]).
  final Map<CloudAiFeature, bool> _uiSnapshot = <CloudAiFeature, bool>{};
  String? _snapshotUid;
  int _snapshotEpoch = -1;

  static String storageKeyFor({
    required String uid,
    required CloudAiFeature feature,
  }) {
    final uidDigest = sha256.convert(utf8.encode(uid)).toString();
    return '${_storageKeyPrefix}_${uidDigest}_${feature.storageKey}';
  }

  String? _resolveValidUid() {
    final uid = _uidResolver();
    if (!SessionManager.isValidUid(uid)) return null;
    return uid;
  }

  void _syncSnapshotSession() {
    final uid = _resolveValidUid();
    final epoch = SessionManager.instance.epoch;
    if (_snapshotUid != uid || _snapshotEpoch != epoch) {
      _uiSnapshot.clear();
      _snapshotUid = uid;
      _snapshotEpoch = epoch;
    }
  }

  /// Trạng thái gần nhất đã nạp để render UI đồng bộ (mặc định `false`).
  bool isGrantedInSnapshot(CloudAiFeature feature) {
    _syncSnapshotSession();
    if (_snapshotUid == null) return false;
    return _uiSnapshot[feature] ?? false;
  }

  /// Kiểm tra consent trực tiếp từ persistence cho UID hiện tại và [feature].
  /// Luôn fail-closed (`false`) khi chưa đăng nhập, UID không hợp lệ hoặc lỗi storage.
  Future<bool> isGranted(CloudAiFeature feature) async {
    final uid = _resolveValidUid();
    final epoch = SessionManager.instance.epoch;
    if (uid == null) {
      clearInMemoryState();
      return false;
    }
    try {
      final key = storageKeyFor(uid: uid, feature: feature);
      final value = await _store.readBool(key);
      final granted = value == true;
      // Chỉ cập nhật UI snapshot nếu phiên chưa đổi trong lúc await.
      if (_resolveValidUid() == uid && SessionManager.instance.epoch == epoch) {
        _snapshotUid = uid;
        _snapshotEpoch = epoch;
        _uiSnapshot[feature] = granted;
      }
      return granted;
    } catch (_) {
      // Fail-closed; không log UID hay raw exception.
      return false;
    }
  }

  /// Cấp quyền gửi dữ liệu Cloud Gemini cho duy nhất [feature] của UID hiện tại.
  Future<void> grant(CloudAiFeature feature) async {
    final uid = SessionManager.instance.requireUid();
    final epoch = SessionManager.instance.epoch;
    final key = storageKeyFor(uid: uid, feature: feature);
    await _store.writeBool(key, true);
    if (_resolveValidUid() == uid && SessionManager.instance.epoch == epoch) {
      _snapshotUid = uid;
      _snapshotEpoch = epoch;
      _uiSnapshot[feature] = true;
      notifyListeners();
    }
  }

  /// Thu hồi quyền Cloud Gemini cho duy nhất [feature] của UID hiện tại.
  /// Có hiệu lực ngay cho mọi request kế tiếp.
  Future<void> revoke(CloudAiFeature feature) async {
    final uid = SessionManager.instance.requireUid();
    final epoch = SessionManager.instance.epoch;
    final key = storageKeyFor(uid: uid, feature: feature);
    await _store.writeBool(key, false);
    if (_resolveValidUid() == uid && SessionManager.instance.epoch == epoch) {
      _snapshotUid = uid;
      _snapshotEpoch = epoch;
      _uiSnapshot[feature] = false;
      notifyListeners();
    }
  }

  /// Tải trạng thái tất cả 4 tính năng cho UID hiện tại (mặc định `false`).
  Future<Map<CloudAiFeature, bool>> getAllStatuses() async {
    final result = <CloudAiFeature, bool>{};
    for (final feature in CloudAiFeature.values) {
      result[feature] = await isGranted(feature);
    }
    notifyListeners();
    return Map<CloudAiFeature, bool>.unmodifiable(result);
  }

  /// Xóa toàn bộ trạng thái consent trong bộ nhớ (gọi khi đổi phiên/logout).
  void clearInMemoryState() {
    final hadState = _uiSnapshot.isNotEmpty || _snapshotUid != null;
    _uiSnapshot.clear();
    _snapshotUid = null;
    _snapshotEpoch = -1;
    if (hadState) {
      notifyListeners();
    }
  }

  @visibleForTesting
  void configureForTesting({
    CloudAiConsentStore? store,
    String? Function()? uidResolver,
  }) {
    _store = store ?? const _SharedPrefsConsentStore();
    _uidResolver = uidResolver ?? () => SessionManager.instance.uidOrNull;
    clearInMemoryState();
  }

  @visibleForTesting
  void resetForTesting() {
    _store = const _SharedPrefsConsentStore();
    _uidResolver = () => SessionManager.instance.uidOrNull;
    clearInMemoryState();
  }
}
