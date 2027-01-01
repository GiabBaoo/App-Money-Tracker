import 'package:flutter_test/flutter_test.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_prompt_context.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_structured_response.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_system_prompt_builder.dart';
import 'package:money_tracker_app/services/ai_nlu/vn_normalizer.dart';

/// Test NLU tiếng Việt: tất định, không gọi mạng.
/// "Bây giờ" cố định = Thứ 5, 2026-12-17 10:03:59.
void main() {
  final now = DateTime(2026, 12, 17, 10, 3, 59);

  final ctx = AiPromptContext(
    now: now,
    categories: const [
      AiCategoryRef(id: 'default_Ăn uống', name: 'Ăn uống', type: 'expense'),
      AiCategoryRef(id: 'default_Di chuyển', name: 'Di chuyển', type: 'expense'),
      AiCategoryRef(id: 'default_Tiền nhà', name: 'Tiền nhà', type: 'expense'),
      AiCategoryRef(id: 'default_Chi khác', name: 'Chi khác', type: 'expense'),
      AiCategoryRef(id: 'income_Tiền lương', name: 'Tiền lương', type: 'income'),
      AiCategoryRef(id: 'income_Được cho/Tặng', name: 'Được cho/Tặng', type: 'income'),
      AiCategoryRef(id: 'income_Thu khác', name: 'Thu khác', type: 'income'),
    ],
    wallets: const [
      AiWalletRef(id: 'w_cash', name: 'Tiền mặt', isDefault: true),
      AiWalletRef(id: 'w_momo', name: 'MoMo'),
      AiWalletRef(id: 'w_vcb', name: 'Vietcombank'),
    ],
  );

  AiStructuredResponse parse(Map<String, dynamic> json, String userText) =>
      AiStructuredResponse.fromJson(json, context: ctx, userText: userText);

  group('System prompt - context injection', () {
    test('Prompt chứa categories, wallets, now ISO-8601 và bảng ngày', () {
      final prompt = AiSystemPromptBuilder.build(ctx);
      expect(prompt, contains('"id":"default_Ăn uống"'));
      expect(prompt, contains('"id":"w_momo"'));
      expect(prompt, contains('2026-12-17T10:03:59'));
      expect(prompt, contains('"hôm qua", "bữa qua", "sáng qua", "tối qua", "đêm qua" = 2026-12-16'));
      expect(prompt, contains('"tuần trước" (thống kê) = 2026-12-07 → 2026-12-13'));
    });
  });

  group('NLU tiếng Việt - 10 câu mẫu', () {
    test('1. Tiếng lóng "50k" + "sáng nay": "sáng nay ăn phở 50k"', () {
      const text = 'sáng nay ăn phở 50k';
      expect(VnAmountParser.extractAll(text), [50000]);
      expect(VnRelativeDateResolver.resolve(text, now), DateTime(2026, 12, 17, 8, 0));

      final r = parse({
        'intent': 'add_transactions',
        'transactions': [
          {
            'type': 'expense',
            'amount': 50000,
            'categoryId': 'default_Ăn uống',
            'walletId': null,
            'note': 'Phở',
            'date': '2026-12-17T08:00:00',
            'confidence': 0.95,
          },
        ],
        'missingFields': [],
        'reply': 'ok',
      }, text);
      expect(r.intent, AiIntent.addTransactions);
      expect(r.transactions.single.amount, 50000);
      expect(r.transactions.single.categoryId, 'default_Ăn uống');
      expect(r.transactions.single.date, DateTime(2026, 12, 17, 8, 0));
      expect(r.missingFields, isEmpty);
    });

    test('2. "2 xị" + "tối qua": LLM trả sai 2000 → hậu kiểm sửa thành 200000', () {
      const text = 'tối qua nhậu hết 2 xị';
      expect(VnAmountParser.extractAll(text), [200000]);
      expect(VnRelativeDateResolver.resolve(text, now), DateTime(2026, 12, 16, 19, 0));

      final r = parse({
        'intent': 'add_transactions',
        'transactions': [
          {
            'type': 'expense',
            'amount': 2000,
            'categoryId': 'default_Ăn uống',
            'note': 'Nhậu',
            'date': '2026-12-16T19:00:00',
            'confidence': 0.9,
          },
        ],
      }, text);
      expect(r.transactions.single.amount, 200000);
      expect(r.transactions.single.date.day, 16);
    });

    test('3. "1tr2" + ví nói tắt: "lương về 1tr2 vô vcb"', () {
      const text = 'lương về 1tr2 vô vcb';
      expect(VnAmountParser.extractAll(text), [1200000]);

      final r = parse({
        'intent': 'add_transactions',
        'transactions': [
          {
            'type': 'income',
            'amount': 1200000,
            'categoryId': 'income_Tiền lương',
            'walletId': 'Vietcombank', // LLM trả tên thay vì id
            'note': 'Lương',
            'date': '2026-12-17T10:03:00',
            'confidence': 0.9,
          },
        ],
        'missingFields': [],
      }, text);
      final tx = r.transactions.single;
      expect(tx.type, 'income');
      expect(tx.amount, 1200000);
      expect(tx.walletId, 'w_vcb');
      expect(tx.categoryId, 'income_Tiền lương');
    });

    test('4. "nửa triệu" và bảng tiếng lóng tiền tệ', () {
      const text = 'mẹ cho nửa triệu';
      expect(VnAmountParser.extractAll(text), [500000]);
      expect(VnAmountParser.parse('1 củ'), 1000000);
      expect(VnAmountParser.parse('1 củ 2'), 1200000);
      expect(VnAmountParser.parse('hai xị'), 200000);
      expect(VnAmountParser.parse('2 xị rưỡi'), 250000);
      expect(VnAmountParser.parse('nửa xị'), 50000);
      expect(VnAmountParser.parse('1tr250'), 1250000);
      expect(VnAmountParser.parse('1.5tr'), 1500000);
      expect(VnAmountParser.parse('9.880đ'), 9880);

      final r = parse({
        'intent': 'add_transactions',
        'transactions': [
          {
            'type': 'income',
            'amount': 'nửa triệu', // amount dạng chuỗi
            'categoryId': 'income_Được cho/Tặng',
            'note': 'Mẹ cho',
            'date': '2026-12-17T10:03:00',
            'confidence': 0.95,
          },
        ],
      }, text);
      expect(r.transactions.single.amount, 500000);
      expect(r.transactions.single.type, 'income');
    });

    test('5. Đa giao dịch cùng ngày & ví: "hôm qua đổ xăng 70k, gửi xe 5k, trà sữa 35k bằng momo"', () {
      const text = 'hôm qua đổ xăng 70k, gửi xe 5k, trà sữa 35k bằng momo';
      expect(VnAmountParser.extractAll(text), [70000, 5000, 35000]);
      expect(VnRelativeDateResolver.resolve(text, now), DateTime(2026, 12, 16, 10, 3));

      Map<String, dynamic> tx(int amount, String cat, String note) => {
        'type': 'expense',
        'amount': amount,
        'categoryId': cat,
        'walletId': 'w_momo',
        'note': note,
        'date': '2026-12-16T10:03:00',
        'confidence': 0.9,
      };
      final r = parse({
        'intent': 'add_transactions',
        'transactions': [
          tx(70000, 'default_Di chuyển', 'Đổ xăng'),
          tx(5000, 'default_Di chuyển', 'Gửi xe'),
          tx(35000, 'default_Ăn uống', 'Trà sữa'),
        ],
        'missingFields': [],
      }, text);
      expect(r.intent, AiIntent.addTransactions);
      expect(r.transactions.map((t) => t.amount), [70000, 5000, 35000]);
      expect(r.transactions.every((t) => t.walletId == 'w_momo'), isTrue);
      expect(r.transactions.every((t) => t.date.day == 16), isTrue);
    });

    test('6. Thu + chi trong 1 câu: "nhận lương 15 củ rồi trả tiền nhà 4 củ rưỡi"', () {
      const text = 'nhận lương 15 củ rồi trả tiền nhà 4 củ rưỡi';
      expect(VnAmountParser.extractAll(text), [15000000, 4500000]);

      final r = parse({
        'intent': 'add_transactions',
        'transactions': [
          {'type': 'income', 'amount': 15000000, 'categoryId': 'income_Tiền lương', 'note': 'Lương', 'date': '2026-12-17T10:03:00', 'confidence': 0.95},
          {'type': 'expense', 'amount': 4500000, 'categoryId': 'default_Tiền nhà', 'note': 'Tiền nhà', 'date': '2026-12-17T10:03:00', 'confidence': 0.95},
        ],
        'missingFields': [],
      }, text);
      expect(r.transactions.length, 2);
      expect(r.transactions[0].type, 'income');
      expect(r.transactions[1].type, 'expense');
      expect(r.transactions[1].categoryId, 'default_Tiền nhà');
    });

    test('7. Thiếu số tiền: "vừa ăn bún bò" → clarify + missingFields + câu hỏi', () {
      const text = 'vừa ăn bún bò';
      expect(VnAmountParser.extractAll(text), isEmpty);

      // LLM quên đánh dấu thiếu → validator tự bổ sung
      final r = parse({
        'intent': 'add_transactions',
        'transactions': [
          {'type': 'expense', 'amount': null, 'categoryId': 'default_Ăn uống', 'note': 'Bún bò', 'date': '2026-12-17T10:03:00', 'confidence': 0.8},
        ],
        'missingFields': [],
        'clarifyQuestion': null,
      }, text);
      expect(r.intent, AiIntent.clarify);
      expect(r.missingFields, contains('transactions[0].amount'));
      expect(r.needsAmount, isTrue);
      expect(r.clarifyQuestion, isNotNull);
      expect(r.clarifyQuestion, contains('Bún bò'));
    });

    test('8. Hỏi thống kê: "tuần trước tiêu bao nhiêu cho ăn uống"', () {
      const text = 'tuần trước tiêu bao nhiêu cho ăn uống';
      final range = VnRelativeDateResolver.resolveRange(text, now)!;
      expect(range.from, DateTime(2026, 12, 7));
      expect(range.to, DateTime(2026, 12, 13, 23, 59, 59));

      // LLM bỏ trống from/to và trả tên danh mục → validator tự điền & map id
      final r = parse({
        'intent': 'query_stats',
        'transactions': [],
        'query': {'metric': 'total_expense', 'categoryId': 'Ăn uống'},
        'missingFields': [],
      }, text);
      expect(r.intent, AiIntent.queryStats);
      expect(r.transactions, isEmpty);
      expect(r.query!.metric, 'total_expense');
      expect(r.query!.categoryId, 'default_Ăn uống');
      expect(r.query!.from, DateTime(2026, 12, 7));
      expect(r.query!.to, DateTime(2026, 12, 13, 23, 59, 59));
    });

    test('9. Validator: id lạ, confidence ngoài [0,1], amount dạng "50k"', () {
      final r = AiStructuredResponse.fromJson({
        'intent': 'add_transactions',
        'transactions': [
          {'type': 'expense', 'amount': '50k', 'categoryId': 'default_Ăn uống', 'note': 'Cơm', 'date': '2026-12-17T12:00:00', 'confidence': 1.7},
          {'type': 'expense', 'amount': 30000, 'categoryId': 'cat_xyz', 'walletId': 'w_unknown', 'note': 'Linh tinh', 'date': 'không phải ngày', 'confidence': 0.9},
          {'type': 'expense', 'amount': 20000, 'categoryId': 'income_Tiền lương', 'note': 'Sai loại', 'date': '2026-12-17T12:00:00', 'confidence': 0.9},
        ],
      }, context: ctx);
      final t = r.transactions;
      expect(t[0].amount, 50000);
      expect(t[0].confidence, 1.0);
      expect(t[1].categoryId, isNull);
      expect(t[1].walletId, isNull);
      expect(t[1].confidence, closeTo(0.5, 1e-9));
      expect(t[1].date, now); // ngày lỗi → now
      expect(t[2].categoryId, isNull); // danh mục thu gán cho khoản chi → loại
      expect(t.every((x) => x.confidence >= 0 && x.confidence <= 1), isTrue);
    });

    test('10. Câu không liên quan / JSON hỏng: "hôm nay trời đẹp quá" → unknown, không crash', () {
      const text = 'hôm nay trời đẹp quá';
      expect(VnAmountParser.extractAll(text), isEmpty);

      final broken = AiStructuredResponse.parseRaw(
        '```json\n{"intent": "add_transactions", "transactions": [ {"type": ',
        context: ctx,
        userText: text,
      );
      expect(broken.intent, AiIntent.unknown);
      expect(broken.transactions, isEmpty);

      final weird = AiStructuredResponse.parseRaw(
        'Đây là kết quả: {"intent": "chit_chat", "transactions": [], "reply": "Đúng vậy! ☀️",}',
        context: ctx,
        userText: text,
      );
      expect(weird.intent, AiIntent.unknown);
      expect(weird.reply, contains('☀️'));
    });
  });
}
