import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/modules/ai_assistant/ai_assistant_screen.dart';
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_financial_context_service.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_prompt_context.dart';
import 'package:money_tracker_app/services/cloud_ai_consent_service.dart';
import 'package:money_tracker_app/services/gemini_ai_service.dart';
import 'package:money_tracker_app/services/local_qwen_service.dart';

class _MemKeyStorage implements AiKeyValueStorage {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({required String key}) async => values.remove(key);
}

class _MemConsentStore implements CloudAiConsentStore {
  final Map<String, bool> values = <String, bool>{};

  @override
  Future<bool?> readBool(String key) async => values[key];

  @override
  Future<void> writeBool(String key, bool value) async => values[key] = value;

  @override
  Future<void> deleteKey(String key) async => values.remove(key);
}

class _RecordingClient extends http.BaseClient {
  final Future<http.Response> Function(http.Request req, int idx) handler;
  final List<http.Request> requests = <http.Request>[];

  _RecordingClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    final idx = requests.length;
    requests.add(req);
    final resp = await handler(req, idx);
    return http.StreamedResponse(
      Stream<List<int>>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: req,
    );
  }
}

http.Response _qwenOkResponse(String reply) {
  final body = {
    'message': {
      'content': jsonEncode({
        'actionType': 'generalChat',
        'aiReply': reply,
        'transactions': <Object>[],
      }),
    },
  };
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

http.Response _geminiOkResponse(String reply) {
  final body = {
    'candidates': [
      {
        'content': {
          'parts': [
            {
              'text': jsonEncode({
                'actionType': 'generalChat',
                'reply': reply,
                'needs_amount': false,
                'transactions': <Object>[],
              }),
            },
          ],
        },
      },
    ],
  };
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final config = AiConfigService();
  final consent = CloudAiConsentService();
  final gemini = GeminiAiService();
  final qwen = LocalQwenService();

  setUp(() async {
    SessionManager.instance.end();
    config.configureForTesting(storage: _MemKeyStorage());
    consent.configureForTesting(store: _MemConsentStore());
    SessionManager.instance.activate('uid_widget_local_cloud');
    await config.init();

    gemini.setHttpClientForTesting(null);
    gemini.setOnlineProviderForTesting(() => true);
    gemini.setContextProvidersForTesting(
      financialContextProvider: () async => '',
      promptContextProvider: (now) async => AiPromptContext.empty(now),
    );
    gemini.clearHistory();

    qwen.setHttpClientForTesting(null);
    qwen.setContextProvidersForTesting(
      financialContextProvider: () async => '',
      promptContextProvider: (now) async => AiPromptContext.empty(now),
    );
    qwen.clearHistory();
    AiFinancialContextService().invalidateCache();
  });

  tearDown(() {
    gemini.setHttpClientForTesting(null);
    gemini.setOnlineProviderForTesting(null);
    gemini.setContextProvidersForTesting();
    gemini.clearHistory();
    qwen.setHttpClientForTesting(null);
    qwen.setContextProvidersForTesting();
    qwen.clearHistory();
    SessionManager.instance.end();
    config.resetForTesting();
    consent.resetForTesting();
  });

  testWidgets(
    'AiAssistantScreen: tin nhắn tạo ở chế độ Local không bao giờ nằm trong request gửi lên Cloud Gemini',
    (tester) async {
      await config.setEngineMode(AiConfigService.engineModeLocal);

      final qwenClient = _RecordingClient((req, idx) async {
        return _qwenOkResponse('BI_MAT_LOCAL_WIDGET_REPLY_8822');
      });
      final geminiClient = _RecordingClient((req, idx) async {
        return _geminiOkResponse('Phản hồi Cloud lượt ${idx + 1}');
      });

      qwen.setHttpClientForTesting(qwenClient);
      gemini.setHttpClientForTesting(geminiClient);

      await tester.pumpWidget(const MaterialApp(home: AiAssistantScreen()));
      await tester.pump();

      // 1. Gửi tin nhắn ở chế độ Local trên chính AiAssistantScreen
      final inputField = find.byType(TextField);
      expect(inputField, findsOneWidget);

      await tester.enterText(inputField, 'BI_MAT_LOCAL_WIDGET_USER_9911');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(qwenClient.requests, hasLength(1));
      expect(geminiClient.requests, isEmpty);
      expect(
        find.textContaining('BI_MAT_LOCAL_WIDGET_USER_9911'),
        findsOneWidget,
      );
      expect(
        find.textContaining('BI_MAT_LOCAL_WIDGET_REPLY_8822'),
        findsOneWidget,
      );

      // 2. Chuyển sang chế độ Cloud ngay trong cùng phiên màn hình
      await config.setEngineMode(AiConfigService.engineModeCloud);
      await config.setApiKey('AIzaSyWidgetIsolationTestKey12345');
      await consent.grant(CloudAiFeature.chat);

      await tester.enterText(inputField, 'xin chào cloud lượt 1');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(geminiClient.requests, hasLength(1));
      final firstCloudBody = geminiClient.requests[0].body;
      expect(firstCloudBody, contains('xin chào cloud lượt 1'));
      expect(firstCloudBody, isNot(contains('BI_MAT_LOCAL_WIDGET_USER_9911')));
      expect(firstCloudBody, isNot(contains('BI_MAT_LOCAL_WIDGET_REPLY_8822')));
      expect(firstCloudBody, isNot(contains('Toàn bộ dữ liệu thu chi')));

      // 3. Gửi lượt Cloud thứ 2: lịch sử Cloud lượt 1 được giữ, tin nhắn Local vẫn tuyệt đối vắng mặt
      await tester.enterText(inputField, 'hỏi tiếp cloud lượt 2');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(geminiClient.requests, hasLength(2));
      final secondCloudBody = geminiClient.requests[1].body;
      expect(secondCloudBody, contains('xin chào cloud lượt 1'));
      expect(secondCloudBody, contains('Phản hồi Cloud lượt 1'));
      expect(secondCloudBody, contains('hỏi tiếp cloud lượt 2'));
      expect(secondCloudBody, isNot(contains('BI_MAT_LOCAL_WIDGET_USER_9911')));
      expect(
        secondCloudBody,
        isNot(contains('BI_MAT_LOCAL_WIDGET_REPLY_8822')),
      );
      expect(secondCloudBody, isNot(contains('Toàn bộ dữ liệu thu chi')));

      // Chờ kết thúc mọi pending timer/animation nếu có trước khi teardown
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
