import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:money_tracker_app/services/ai_config_service.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_prompt_context.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_structured_response.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_system_prompt_builder.dart';
import 'package:money_tracker_app/services/gemini_ai_service.dart';

class _RecordingMockHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.Request request, int callIndex)
  handler;
  final List<({Uri url, Map<String, dynamic> body})> captured = [];
  int _callCount = 0;

  _RecordingMockHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    final idx = _callCount++;
    final decoded = jsonDecode(req.body) as Map<String, dynamic>;
    captured.add((url: req.url, body: decoded));
    final resp = await handler(req, idx);
    return http.StreamedResponse(
      Stream<List<int>>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: req,
    );
  }
}

http.Response _geminiJsonOkResponse(Map<String, dynamic> nluJson) {
  final envelope = {
    'candidates': [
      {
        'content': {
          'parts': [
            {'text': jsonEncode(nluJson)},
          ],
        },
      },
    ],
  };
  return http.Response.bytes(
    utf8.encode(jsonEncode(envelope)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    GeminiAiService().setHttpClientForTesting(null);
  });

  group('Gemini API Upgrade & Multi-Model Failover Tests', () {
    test('AiConfigService defaults to gemini-3.6-flash', () {
      final config = AiConfigService();
      expect(config.modelName, equals('gemini-3.6-flash'));
      expect(AiConfigService.latestModel, equals('gemini-3.6-flash'));
    });

    test(
      'GeminiAiService primary and fallback models are updated and supported',
      () {
        expect(GeminiAiService.primaryModel, equals('gemini-3.6-flash'));
        expect(
          GeminiAiService.fallbackModel,
          equals('gemini-flash-lite-latest'),
        );
        // Đảm bảo không còn chứa các model đã bị Google khai tử
        expect(
          GeminiAiService.primaryModel,
          isNot(contains('gemini-2.0-flash')),
        );
        expect(
          GeminiAiService.primaryModel,
          isNot(contains('gemini-1.5-flash')),
        );
        expect(
          GeminiAiService.fallbackModel,
          isNot(contains('gemini-2.0-flash')),
        );
        expect(
          GeminiAiService.fallbackModel,
          isNot(contains('gemini-1.5-flash')),
        );
      },
    );

    test(
      'buildNluRequestPayload uses top-level system_instruction and clean alternating contents without prefilled model turn',
      () {
        final basePayload = GeminiAiService.buildNluRequestPayload(
          systemInstruction: 'Bạn là Trợ lý Mono.',
          userPrompt: '45k',
          conversationHistory: const [
            {'role': 'model', 'text': '👋 Chào bạn! Mình là Mono.'},
            {'role': 'user', 'text': 'vừa ăn bún bò'},
            {'role': 'model', 'text': 'Bạn ăn bún bò hết bao nhiêu tiền?'},
            {'role': 'user', 'text': '45k'},
          ],
        );

        final sys = basePayload['system_instruction'] as Map<String, dynamic>;
        expect((sys['parts'] as List).single['text'], 'Bạn là Trợ lý Mono.');

        final contents = basePayload['contents'] as List;
        expect(contents, hasLength(3));
        expect(contents[0]['role'], 'user');
        expect((contents[0]['parts'] as List).single['text'], 'vừa ăn bún bò');
        expect(contents[1]['role'], 'model');
        expect(
          (contents[1]['parts'] as List).single['text'],
          'Bạn ăn bún bò hết bao nhiêu tiền?',
        );
        expect(contents[2]['role'], 'user');
        expect((contents[2]['parts'] as List).single['text'], '45k');
      },
    );

    test(
      'buildPayloadForModel adapts payload per candidate model (3.6, flash-lite-latest, 3.8, legacy 2.5)',
      () {
        final base = GeminiAiService.buildNluRequestPayload(
          systemInstruction: 'System rule',
          userPrompt: 'ăn phở 50k',
        );
        // Thêm top_p giả định và thử cả trường hợp prefilled model turn bị truyền vào
        (base['generationConfig'] as Map<String, dynamic>)['top_p'] = 0.95;

        // 1. gemini-3.6-flash: dùng thinkingLevel, xóa temperature/top_p, giữ responseSchema
        final p36 = GeminiAiService.buildPayloadForModel(
          base,
          model: 'gemini-3.6-flash',
        );
        final gen36 = p36['generationConfig'] as Map<String, dynamic>;
        expect(gen36.containsKey('temperature'), isFalse);
        expect(gen36.containsKey('top_p'), isFalse);
        expect(gen36['thinkingConfig'], {'thinkingLevel': 'LOW'});
        expect(gen36['responseMimeType'], 'application/json');
        expect(gen36['responseSchema'], AiSystemPromptBuilder.geminiResponseSchema);

        // 2. gemini-flash-lite-latest: bỏ thinkingConfig và sampling cũ, giữ responseSchema
        final pLite = GeminiAiService.buildPayloadForModel(
          base,
          model: 'gemini-flash-lite-latest',
        );
        final genLite = pLite['generationConfig'] as Map<String, dynamic>;
        expect(genLite.containsKey('temperature'), isFalse);
        expect(genLite.containsKey('top_p'), isFalse);
        expect(genLite.containsKey('thinkingConfig'), isFalse);
        expect(genLite['responseMimeType'], 'application/json');
        expect(genLite['responseSchema'], isNotNull);

        // 3. gemini-3.8-flash: không cho phép prefilled model turn, không có thinkingBudget/temperature/MINIMAL
        final dirtyWithPrefill = <String, dynamic>{
          'system_instruction': base['system_instruction'],
          'contents': [
            {
              'role': 'user',
              'parts': [
                {'text': 'ăn phở 50k'},
              ],
            },
            {
              'role': 'model',
              'parts': [
                {'text': '{"intent":"unknown"}'},
              ],
            },
          ],
          'generationConfig': {
            'temperature': 0.2,
            'topP': 0.9,
            'responseMimeType': 'application/json',
            'responseSchema': AiSystemPromptBuilder.geminiResponseSchema,
            'thinkingConfig': {'thinkingBudget': 0, 'thinkingLevel': 'MINIMAL'},
          },
        };
        final p38 = GeminiAiService.buildPayloadForModel(
          dirtyWithPrefill,
          model: 'gemini-3.8-flash',
        );
        final contents38 = p38['contents'] as List;
        expect(contents38, hasLength(1));
        expect(contents38.last['role'], 'user');
        final gen38 = p38['generationConfig'] as Map<String, dynamic>;
        expect(gen38.containsKey('temperature'), isFalse);
        expect(gen38.containsKey('topP'), isFalse);
        expect(gen38['thinkingConfig'], {'thinkingLevel': 'LOW'});
        expect(
          (gen38['thinkingConfig'] as Map).containsKey('thinkingBudget'),
          isFalse,
        );
        expect(gen38['responseSchema'], isNotNull);

        // 4. Legacy gemini-2.5-flash (nếu được cấu hình thủ công): giữ temperature & dùng thinkingBudget: 0
        final p25 = GeminiAiService.buildPayloadForModel(
          base,
          model: 'gemini-2.5-flash',
        );
        final gen25 = p25['generationConfig'] as Map<String, dynamic>;
        expect(gen25['temperature'], 0.2);
        expect(gen25['thinkingConfig'], {'thinkingBudget': 0});
      },
    );

    test(
      'Failover 429 -> 503 -> gemini-3.8-flash sends model-compatible payloads and preserves structured JSON parsing',
      () async {
        final service = GeminiAiService();
        final mockClient = _RecordingMockHttpClient((req, idx) async {
          if (req.url.path.contains('gemini-3.6-flash')) {
            return http.Response('{"error":"rate_limited"}', 429);
          }
          if (req.url.path.contains('gemini-flash-lite-latest')) {
            return http.Response('{"error":"unavailable"}', 503);
          }
          expect(req.url.path, contains('gemini-3.8-flash'));
          return _geminiJsonOkResponse({
            'intent': 'add_transactions',
            'action': 'none',
            'transactions': [
              {
                'type': 'expense',
                'amount': 50000,
                'categoryId': 'default_Ăn uống',
                'walletId': 'w_cash',
                'note': 'Phở bò',
                'date': '2026-12-17T08:00:00',
                'confidence': 0.96,
              },
            ],
            'missingFields': <String>[],
            'clarifyQuestion': null,
            'reply': 'Đã ghi **50.000đ** Phở bò 🍜',
          });
        });
        service.setHttpClientForTesting(mockClient);

        // Thiết lập ngữ cảnh để _fromStructured ánh xạ tên danh mục & ví
        service.parseJsonFromAiTextForTesting(
          '{"intent":"unknown","action":"generalChat","transactions":[],"missingFields":[],"reply":"init"}',
          context: AiPromptContext(
            now: DateTime(2026, 12, 17, 8, 0),
            categories: const [
              AiCategoryRef(
                id: 'default_Ăn uống',
                name: 'Ăn uống',
                type: 'expense',
              ),
            ],
            wallets: const [
              AiWalletRef(id: 'w_cash', name: 'Tiền mặt', isDefault: true),
            ],
          ),
          userText: 'ăn phở bò 50k',
        );

        final payload = GeminiAiService.buildNluRequestPayload(
          systemInstruction: 'System prompt',
          userPrompt: 'ăn phở bò 50k',
        );
        final res = await service.sendRequestForTesting(
          payload,
          apiKeyOverride: 'test_fake_key',
          initialModelOverride: 'gemini-3.6-flash',
        );

        expect(res.isSuccess, isTrue);
        expect(res.nluIntent, AiIntent.addTransactions);
        expect(res.transactions, hasLength(1));
        expect(res.transactions.single.amount, 50000);
        expect(res.transactions.single.category, 'Ăn uống');
        expect(res.transactions.single.walletId, 'w_cash');

        // Xác minh cả 3 model được gọi theo đúng thứ tự với payload riêng biệt
        expect(mockClient.captured, hasLength(3));
        expect(mockClient.captured[0].url.path, contains('gemini-3.6-flash'));
        expect(
          mockClient.captured[1].url.path,
          contains('gemini-flash-lite-latest'),
        );
        expect(mockClient.captured[2].url.path, contains('gemini-3.8-flash'));

        final body38 = mockClient.captured[2].body;
        expect(body38.containsKey('system_instruction'), isTrue);
        final contents38 = body38['contents'] as List;
        expect(contents38.any((c) => c['role'] == 'model'), isFalse);
        final gen38 = body38['generationConfig'] as Map<String, dynamic>;
        expect(gen38['thinkingConfig'], {'thinkingLevel': 'LOW'});
        expect(gen38.containsKey('temperature'), isFalse);
        expect(gen38['responseSchema'], isNotNull);
      },
    );

    test(
      'Failover handles TimeoutException and SocketException safely across candidate models',
      () async {
        final service = GeminiAiService();
        final mockClient = _RecordingMockHttpClient((req, idx) async {
          if (req.url.path.contains('gemini-3.6-flash')) {
            throw TimeoutException('Model timed out');
          }
          if (req.url.path.contains('gemini-flash-lite-latest')) {
            throw const SocketException('Network unreachable');
          }
          return _geminiJsonOkResponse({
            'intent': 'unknown',
            'action': 'generalChat',
            'transactions': <Map<String, dynamic>>[],
            'missingFields': <String>[],
            'reply': 'Đã kết nối qua model dự phòng 3.8! ✨',
          });
        });
        service.setHttpClientForTesting(mockClient);

        final payload = GeminiAiService.buildNluRequestPayload(
          systemInstruction: 'System prompt',
          userPrompt: 'xin chào',
        );
        final okRes = await service.sendRequestForTesting(
          payload,
          apiKeyOverride: 'test_fake_key',
          initialModelOverride: 'gemini-3.6-flash',
        );

        expect(okRes.isSuccess, isTrue);
        expect(okRes.aiReply, contains('3.8'));
        // 3.6 timeout (1 lần) + flash-lite SocketException (retry 1 lần = 2 lần) + 3.8 thành công (1 lần) = 4 calls
        expect(mockClient.captured, hasLength(4));

        // Khi tất cả model đều lỗi mạng, trả về AiParsedResult.error an toàn
        final allFailClient = _RecordingMockHttpClient((req, idx) async {
          throw http.ClientException('Connection reset');
        });
        service.setHttpClientForTesting(allFailClient);
        final errRes = await service.sendRequestForTesting(
          payload,
          apiKeyOverride: 'test_fake_key',
          initialModelOverride: 'gemini-3.6-flash',
        );
        expect(errRes.isSuccess, isFalse);
        expect(errRes.errorMessage, isNotEmpty);
      },
    );
  });
}
