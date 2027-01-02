import 'package:flutter_test/flutter_test.dart';
import 'package:money_tracker_app/core/errors/business_exception.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_prompt_context.dart';
import 'package:money_tracker_app/services/cloud_ai_consent_service.dart';
import 'package:money_tracker_app/services/local_qwen_service.dart';

class _InMemoryConsentStore implements CloudAiConsentStore {
  final Map<String, bool> data = <String, bool>{};
  bool throwOnRead = false;

  @override
  Future<bool?> readBool(String key) async {
    if (throwOnRead) {
      throw StateError('Simulated storage read failure');
    }
    return data[key];
  }

  @override
  Future<void> writeBool(String key, bool value) async {
    data[key] = value;
  }

  @override
  Future<void> deleteKey(String key) async {
    data.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _InMemoryConsentStore store;
  final consent = CloudAiConsentService();

  setUp(() {
    store = _InMemoryConsentStore();
    SessionManager.instance.end();
    consent.configureForTesting(store: store);
    AiConfigService().configureForTesting();
    LocalQwenService().setContextProvidersForTesting(
      financialContextProvider: () async => '',
      promptContextProvider: (now) async => AiPromptContext.empty(now),
    );
  });

  tearDown(() {
    SessionManager.instance.end();
    consent.resetForTesting();
    AiConfigService().resetForTesting();
    LocalQwenService().setContextProvidersForTesting();
  });

  group('F1 - CloudAiConsentService (per-UID, per-feature, fail-closed)', () {
    test('mặc định OFF cho cả 4 tính năng ngay cả khi đã đăng nhập', () async {
      SessionManager.instance.activate('user_alpha_001');

      for (final feature in CloudAiFeature.values) {
        expect(await consent.isGranted(feature), isFalse);
      }
      final all = await consent.getAllStatuses();
      expect(all.values.every((v) => v == false), isTrue);
    });

    test('grant Chat không grant OCR, Voice hay Financial Insights; grant độc lập từng feature', () async {
      SessionManager.instance.activate('user_alpha_001');

      await consent.grant(CloudAiFeature.chat);
      expect(await consent.isGranted(CloudAiFeature.chat), isTrue);
      expect(await consent.isGranted(CloudAiFeature.receiptOcr), isFalse);
      expect(await consent.isGranted(CloudAiFeature.voice), isFalse);
      expect(await consent.isGranted(CloudAiFeature.financialInsights), isFalse);

      await consent.grant(CloudAiFeature.receiptOcr);
      expect(await consent.isGranted(CloudAiFeature.receiptOcr), isTrue);
      expect(await consent.isGranted(CloudAiFeature.voice), isFalse);
      expect(await consent.isGranted(CloudAiFeature.financialInsights), isFalse);

      await consent.revoke(CloudAiFeature.chat);
      expect(await consent.isGranted(CloudAiFeature.chat), isFalse);
      expect(await consent.isGranted(CloudAiFeature.receiptOcr), isTrue);
    });

    test('cách ly hoàn toàn theo UID và không lưu raw UID trong storage key', () async {
      const uidA = 'uid_secret_account_A';
      const uidB = 'uid_secret_account_B';

      SessionManager.instance.activate(uidA);
      await consent.grant(CloudAiFeature.chat);
      await consent.grant(CloudAiFeature.voice);
      expect(await consent.isGranted(CloudAiFeature.chat), isTrue);
      expect(await consent.isGranted(CloudAiFeature.voice), isTrue);

      // Không lưu raw UID trong tên key storage.
      for (final k in store.data.keys) {
        expect(k.contains(uidA), isFalse);
      }

      // Chuyển sang UID B -> tất cả consent đều OFF.
      SessionManager.instance.beginSwitch();
      SessionManager.instance.activate(uidB);
      for (final feature in CloudAiFeature.values) {
        expect(await consent.isGranted(feature), isFalse);
      }

      // Đăng nhập lại UID A -> giữ đúng trạng thái riêng của UID A.
      SessionManager.instance.beginSwitch();
      SessionManager.instance.activate(uidA);
      expect(await consent.isGranted(CloudAiFeature.chat), isTrue);
      expect(await consent.isGranted(CloudAiFeature.voice), isTrue);
      expect(await consent.isGranted(CloudAiFeature.receiptOcr), isFalse);
    });

    test('fail-closed khi chưa đăng nhập, UID không hợp lệ hoặc storage lỗi', () async {
      // Chưa đăng nhập
      for (final feature in CloudAiFeature.values) {
        expect(await consent.isGranted(feature), isFalse);
      }
      await expectLater(
        () => consent.grant(CloudAiFeature.chat),
        throwsA(
          isA<BusinessException>().having(
            (e) => e.code,
            'code',
            BusinessErrorCode.unauthenticated,
          ),
        ),
      );

      // Đăng nhập rồi grant, sau đó storage lỗi đọc -> phải trả false (fail-closed)
      SessionManager.instance.activate('user_alpha_001');
      await consent.grant(CloudAiFeature.chat);
      expect(await consent.isGranted(CloudAiFeature.chat), isTrue);

      store.throwOnRead = true;
      expect(await consent.isGranted(CloudAiFeature.chat), isFalse);
      store.throwOnRead = false;

      // Logout -> không còn granted
      SessionManager.instance.end();
      expect(await consent.isGranted(CloudAiFeature.chat), isFalse);
      expect(consent.isGrantedInSnapshot(CloudAiFeature.chat), isFalse);

      // UID không hợp lệ từ resolver -> fail-closed
      consent.configureForTesting(store: store, uidResolver: () => 'null');
      expect(await consent.isGranted(CloudAiFeature.chat), isFalse);
    });

    test('Local Qwen vẫn hoạt động bình thường khi toàn bộ Cloud consent OFF và không có API key', () async {
      SessionManager.instance.activate('user_local_only');
      expect(await consent.isGranted(CloudAiFeature.chat), isFalse);
      expect(AiConfigService().isLocalAi, isTrue);
      expect(AiConfigService().apiKey, isEmpty);

      final res = await LocalQwenService().parseNaturalLanguage(
        'ăn phở 45k tiền mặt',
      );
      expect(res.isSuccess, isTrue);
      expect(res.transactions, isNotEmpty);
      expect(res.transactions.first.amount, 45000.0);
    });
  });
}
