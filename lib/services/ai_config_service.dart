import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/session/session_manager.dart';
import 'ai_log_sanitizer.dart';

/// Lớp trừu tượng tối giản cho SecureStorage giúp unit test per-UID isolation
/// không phụ thuộc platform channel.
abstract class AiKeyValueStorage {
  Future<String?> read({required String key});
  Future<void> write({required String key, required String? value});
  Future<void> delete({required String key});
}

class _FlutterSecureStorageAdapter implements AiKeyValueStorage {
  const _FlutterSecureStorageAdapter();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  @override
  Future<String?> read({required String key}) => _storage.read(key: key);

  @override
  Future<void> write({required String key, required String? value}) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete({required String key}) => _storage.delete(key: key);
}

class AiConfigService extends ChangeNotifier {
  static final AiConfigService _instance = AiConfigService._internal();
  factory AiConfigService() => _instance;

  AiConfigService._internal() {
    _sessionSub = SessionManager.instance.changes.listen(_onSessionChanged);
  }

  /// Legacy global key từ phiên bản cũ — KHÔNG BAO GIỜ dùng cho bất kỳ UID nào
  /// và KHÔNG tự migrate sang tài khoản hiện tại.
  static const String legacyGlobalKeyStorageKey = 'gemini_api_key';
  static const String _perUidKeyPrefix = 'gemini_api_key_u_';

  static const String _modelStorageKey = 'gemini_model_name';
  static const String _silenceDurationKey = 'voice_silence_duration_ms';
  static const String _responseDelayKey = 'mono_response_delay_ms';
  static const String _engineModeStorageKey = 'ai_engine_mode';
  static const String _localModelStorageKey = 'local_model_name';
  static const String _localEndpointStorageKey = 'local_ai_endpoint';

  static const String engineModeLocal = 'local_qwen';
  static const String engineModeCloud = 'cloud_gemini';

  AiKeyValueStorage _secureStorage = const _FlutterSecureStorageAdapter();

  // Giữ subscription duy nhất của singleton.
  // ignore: unused_field
  StreamSubscription<SessionSnapshot?>? _sessionSub;

  String _apiKey = '';
  String? _activeKeyUid;
  int _activeKeyEpoch = -1;
  String? _loadedKeyUid;
  bool _hasStoredKeyForCurrentUid = false;
  String _maskedSuffix = '';
  bool _legacyKeyClearedNotice = false;

  static const String latestModel = 'gemini-3.6-flash';
  String _modelName = latestModel;
  int _voiceSilenceDurationMs = 2000; // Mặc định 2.0 giây
  int _responseDelayMs = 700; // Mặc định 700ms (Chuẩn / Cân bằng)

  // Cấu hình AI Local (Mặc định: Qwen 2.5 1.5B-Instruct On-Device/Local)
  static const String defaultLocalModel = 'qwen2.5:1.5b';
  static const String defaultLocalEndpoint = 'http://10.0.2.2:11434';
  String _engineMode = engineModeLocal; // 'local_qwen' hoặc 'cloud_gemini'
  String _localModelName = defaultLocalModel;
  String _localEndpoint = defaultLocalEndpoint;
  bool _prefsInitialized = false;

  /// Tên khóa lưu trữ tách biệt theo UID (băm SHA-256 để không lộ raw UID).
  static String storageKeyForUid(String uid) {
    final digest = sha256.convert(utf8.encode(uid)).toString();
    return '$_perUidKeyPrefix$digest';
  }

  /// Trả về API key đang active trong bộ nhớ CHỈ khi:
  /// - đang ở chế độ `cloud_gemini`,
  /// - có phiên đăng nhập hợp lệ khớp UID và epoch lúc nạp key.
  String get apiKey {
    final currentUid = SessionManager.instance.uidOrNull;
    final currentEpoch = SessionManager.instance.epoch;
    if (isLocalAi ||
        currentUid == null ||
        _activeKeyUid != currentUid ||
        _activeKeyEpoch != currentEpoch) {
      return '';
    }
    return _apiKey;
  }

  String get modelName => _modelName;
  int get voiceSilenceDurationMs => _voiceSilenceDurationMs;
  int get responseDelayMs => _responseDelayMs;

  /// Có API key đang active trong bộ nhớ cho phiên hiện tại.
  bool get hasValidKey => apiKey.trim().isNotEmpty;

  /// Tài khoản hiện tại đã lưu BYOK key riêng trong SecureStorage hay chưa
  /// (kể cả khi đang ở chế độ Local nên chưa nạp key vào memory).
  bool get hasStoredKeyForCurrentUser {
    final currentUid = SessionManager.instance.uidOrNull;
    if (currentUid == null || _loadedKeyUid != currentUid) {
      return false;
    }
    return _hasStoredKeyForCurrentUid;
  }

  /// Báo cho UI biết legacy global key cũ đã được gỡ bỏ và user cần tự nhập lại key riêng.
  bool get requiresApiKeyReentry =>
      _legacyKeyClearedNotice && !hasStoredKeyForCurrentUser && !hasValidKey;

  String get engineMode => _engineMode;
  bool get isLocalAi => _engineMode == engineModeLocal;
  String get localModelName => _localModelName;
  String get localEndpoint => _localEndpoint;
  bool get isReady => isLocalAi || hasValidKey;

  void _onSessionChanged(SessionSnapshot? snapshot) {
    clearInMemoryApiKey(notify: false);
    _loadedKeyUid = null;
    _hasStoredKeyForCurrentUid = false;
    _maskedSuffix = '';
    _legacyKeyClearedNotice = false;
    notifyListeners();
  }

  /// Xóa ngay API key đang active khỏi bộ nhớ (không xóa key đã lưu trong storage).
  void clearInMemoryApiKey({bool notify = true}) {
    _apiKey = '';
    _activeKeyUid = null;
    _activeKeyEpoch = -1;
    if (notify) {
      notifyListeners();
    }
  }

  /// Khởi tạo cấu hình chung và đồng bộ trạng thái BYOK key cho UID hiện tại.
  Future<void> init() async {
    final currentUid = SessionManager.instance.uidOrNull;
    if (_prefsInitialized && _loadedKeyUid == currentUid) {
      // Nếu chế độ đang là cloud mà key chưa nạp vào memory cho đúng epoch thì nạp lại.
      if (!isLocalAi &&
          currentUid != null &&
          _hasStoredKeyForCurrentUid &&
          _activeKeyEpoch != SessionManager.instance.epoch) {
        await reloadForCurrentSession();
      }
      return;
    }

    try {
      if (!_prefsInitialized) {
        await _loadNonSecretPreferences();
        _prefsInitialized = true;
      }
      await reloadForCurrentSession();
    } catch (_) {
      AiLogSanitizer.logRedacted(
        operation: 'ai_config_init',
        errorKind: AiErrorKind.unknown,
      );
    }
  }

  Future<void> _loadNonSecretPreferences() async {
    final savedModel = await _secureStorage.read(key: _modelStorageKey);
    // Tự động nâng cấp các model đã bị Google khai tử (2.0, 1.5, 2.5) hoặc model 3.8 đang dính 503 spike lên 3.6-flash ổn định
    if (savedModel != null &&
        savedModel.isNotEmpty &&
        !savedModel.contains('2.0') &&
        !savedModel.contains('1.5') &&
        !savedModel.contains('2.5') &&
        savedModel != 'gemini-3.8-flash') {
      _modelName = savedModel;
    } else {
      _modelName = latestModel;
      await _secureStorage.write(key: _modelStorageKey, value: latestModel);
    }

    final savedSilence = await _secureStorage.read(key: _silenceDurationKey);
    if (savedSilence != null) {
      final parsed = int.tryParse(savedSilence);
      if (parsed != null && parsed >= 1500 && parsed <= 5000) {
        _voiceSilenceDurationMs = parsed;
      } else {
        _voiceSilenceDurationMs = 2000;
        await _secureStorage.write(key: _silenceDurationKey, value: '2000');
      }
    }

    final savedDelay = await _secureStorage.read(key: _responseDelayKey);
    if (savedDelay != null) {
      final parsed = int.tryParse(savedDelay);
      if (parsed != null &&
          (parsed == 300 || parsed == 700 || parsed == 1500)) {
        _responseDelayMs = parsed;
      } else {
        _responseDelayMs = 700;
        await _secureStorage.write(key: _responseDelayKey, value: '700');
      }
    }

    final savedEngineMode = await _secureStorage.read(
      key: _engineModeStorageKey,
    );
    if (savedEngineMode == engineModeLocal ||
        savedEngineMode == engineModeCloud) {
      _engineMode = savedEngineMode!;
    } else {
      _engineMode = engineModeLocal;
      await _secureStorage.write(
        key: _engineModeStorageKey,
        value: engineModeLocal,
      );
    }

    final savedLocalModel = await _secureStorage.read(
      key: _localModelStorageKey,
    );
    if (savedLocalModel != null && savedLocalModel.isNotEmpty) {
      _localModelName = savedLocalModel;
    } else {
      _localModelName = defaultLocalModel;
      await _secureStorage.write(
        key: _localModelStorageKey,
        value: defaultLocalModel,
      );
    }

    final savedEndpoint = await _secureStorage.read(
      key: _localEndpointStorageKey,
    );
    if (savedEndpoint != null && savedEndpoint.isNotEmpty) {
      _localEndpoint = savedEndpoint.trim();
    } else {
      _localEndpoint = defaultLocalEndpoint;
      await _secureStorage.write(
        key: _localEndpointStorageKey,
        value: defaultLocalEndpoint,
      );
    }
  }

  /// Nạp lại trạng thái API key riêng cho UID đang đăng nhập.
  ///
  /// - Nếu chưa đăng nhập: xóa key khỏi bộ nhớ.
  /// - Nếu còn legacy global key (`gemini_api_key`): xóa an toàn mà KHÔNG đọc
  ///   hay gán cho UID hiện tại, đồng thời bật cờ [requiresApiKeyReentry].
  /// - Chỉ nạp key vào memory khi người dùng đang bật chế độ `cloud_gemini`.
  Future<void> reloadForCurrentSession() async {
    clearInMemoryApiKey(notify: false);
    _hasStoredKeyForCurrentUid = false;
    _maskedSuffix = '';

    final uid = SessionManager.instance.uidOrNull;
    final epoch = SessionManager.instance.epoch;
    if (uid == null) {
      _loadedKeyUid = null;
      notifyListeners();
      return;
    }

    // Dọn legacy global key mà không đọc vào memory và không gán cho UID nào.
    try {
      final legacy = await _secureStorage.read(key: legacyGlobalKeyStorageKey);
      if (legacy != null && legacy.trim().isNotEmpty) {
        await _secureStorage.delete(key: legacyGlobalKeyStorageKey);
        _legacyKeyClearedNotice = true;
      }
    } catch (_) {
      // Bỏ qua lỗi đọc legacy một cách an toàn; không log raw error.
    }

    if (!SessionManager.instance.isStillValid(epoch, uid)) {
      _loadedKeyUid = null;
      notifyListeners();
      return;
    }

    try {
      final userKey = await _secureStorage.read(key: storageKeyForUid(uid));
      if (!SessionManager.instance.isStillValid(epoch, uid)) {
        clearInMemoryApiKey(notify: false);
        _loadedKeyUid = null;
        notifyListeners();
        return;
      }

      _loadedKeyUid = uid;
      final trimmed = userKey?.trim() ?? '';
      if (trimmed.isNotEmpty) {
        _hasStoredKeyForCurrentUid = true;
        _maskedSuffix = trimmed.length > 6
            ? trimmed.substring(trimmed.length - 4)
            : '';
        // Chỉ giữ key trong memory khi chế độ Cloud Gemini đang được bật.
        if (!isLocalAi) {
          _apiKey = trimmed;
          _activeKeyUid = uid;
          _activeKeyEpoch = epoch;
        }
      }
    } catch (_) {
      clearInMemoryApiKey(notify: false);
      AiLogSanitizer.logRedacted(
        operation: 'ai_config_reload_key',
        errorKind: AiErrorKind.unknown,
      );
    }

    notifyListeners();
  }

  /// Cập nhật chế độ Engine ('local_qwen' hoặc 'cloud_gemini').
  /// Khi tắt Cloud (`local_qwen`), xóa ngay API key khỏi memory.
  Future<void> setEngineMode(String mode) async {
    final normalized = mode == engineModeCloud
        ? engineModeCloud
        : engineModeLocal;
    _engineMode = normalized;
    await _secureStorage.write(key: _engineModeStorageKey, value: _engineMode);

    if (isLocalAi) {
      clearInMemoryApiKey(notify: false);
      notifyListeners();
    } else {
      await reloadForCurrentSession();
    }
  }

  /// Cập nhật tên mô hình Local (VD: 'qwen2.5:1.5b' hoặc 'qwen2.5:0.5b')
  Future<void> setLocalModelName(String model) async {
    _localModelName = model;
    await _secureStorage.write(
      key: _localModelStorageKey,
      value: _localModelName,
    );
    notifyListeners();
  }

  /// Cập nhật endpoint Local AI (VD: 'http://10.0.2.2:11434' hoặc 'http://127.0.0.1:11434')
  Future<void> setLocalEndpoint(String endpoint) async {
    _localEndpoint = endpoint.trim();
    await _secureStorage.write(
      key: _localEndpointStorageKey,
      value: _localEndpoint,
    );
    notifyListeners();
  }

  /// Cập nhật độ trễ phản hồi của Mono (ms)
  Future<void> setResponseDelayMs(int ms) async {
    _responseDelayMs = ms;
    await _secureStorage.write(key: _responseDelayKey, value: ms.toString());
    notifyListeners();
  }

  /// Cập nhật thời gian chờ im lặng giọng nói (ms)
  Future<void> setVoiceSilenceDurationMs(int ms) async {
    final validMs = ms < 1500 ? 2000 : ms;
    _voiceSilenceDurationMs = validMs;
    await _secureStorage.write(
      key: _silenceDurationKey,
      value: validMs.toString(),
    );
    notifyListeners();
  }

  /// Lưu BYOK Gemini API Key riêng cho UID hiện tại vào SecureStorage.
  /// Ném `BusinessException(unauthenticated)` nếu chưa có phiên hợp lệ.
  Future<void> setApiKey(String newKey) async {
    final uid = SessionManager.instance.requireUid();
    final epoch = SessionManager.instance.epoch;
    final trimmed = newKey.trim();
    if (trimmed.isEmpty) {
      await clearApiKey();
      return;
    }

    await _secureStorage.write(key: storageKeyForUid(uid), value: trimmed);
    if (!SessionManager.instance.isStillValid(epoch, uid)) {
      clearInMemoryApiKey();
      return;
    }

    _loadedKeyUid = uid;
    _hasStoredKeyForCurrentUid = true;
    _maskedSuffix = trimmed.length > 6
        ? trimmed.substring(trimmed.length - 4)
        : '';
    _legacyKeyClearedNotice = false;

    if (!isLocalAi) {
      _apiKey = trimmed;
      _activeKeyUid = uid;
      _activeKeyEpoch = epoch;
    } else {
      clearInMemoryApiKey(notify: false);
    }
    notifyListeners();
  }

  /// Cập nhật model name
  Future<void> setModelName(String model) async {
    _modelName = model;
    await _secureStorage.write(key: _modelStorageKey, value: _modelName);
    notifyListeners();
  }

  /// Trả về chuỗi API key đã che mờ để hiển thị UI (không bao giờ trả key đầy đủ hay prefix).
  String getMaskedApiKey() {
    final currentUid = SessionManager.instance.uidOrNull;
    if (currentUid == null || !hasStoredKeyForCurrentUser) {
      return 'Chưa cấu hình API Key';
    }
    if (_maskedSuffix.isEmpty) return '••••••••••••';
    return '••••••••$_maskedSuffix';
  }

  /// Xóa API key của UID hiện tại khỏi memory và SecureStorage.
  Future<void> clearApiKey() async {
    final uid = SessionManager.instance.uidOrNull;
    clearInMemoryApiKey(notify: false);
    _hasStoredKeyForCurrentUid = false;
    _maskedSuffix = '';
    if (uid != null) {
      await _secureStorage.delete(key: storageKeyForUid(uid));
    }
    notifyListeners();
  }

  @visibleForTesting
  void configureForTesting({AiKeyValueStorage? storage}) {
    _secureStorage = storage ?? const _FlutterSecureStorageAdapter();
    clearInMemoryApiKey(notify: false);
    _loadedKeyUid = null;
    _hasStoredKeyForCurrentUid = false;
    _maskedSuffix = '';
    _legacyKeyClearedNotice = false;
    _engineMode = engineModeLocal;
    _modelName = latestModel;
    _localModelName = defaultLocalModel;
    _localEndpoint = defaultLocalEndpoint;
    _voiceSilenceDurationMs = 2000;
    _responseDelayMs = 700;
    _prefsInitialized = false;
  }

  @visibleForTesting
  void resetForTesting() {
    configureForTesting(storage: const _FlutterSecureStorageAdapter());
  }
}
