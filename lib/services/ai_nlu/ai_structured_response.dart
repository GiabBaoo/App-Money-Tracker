import 'dart:convert';

import 'ai_prompt_context.dart';
import 'vn_normalizer.dart';

enum AiIntent { addTransactions, queryStats, clarify, unknown }

extension AiIntentWire on AiIntent {
  String get wire => const {
    AiIntent.addTransactions: 'add_transactions',
    AiIntent.queryStats: 'query_stats',
    AiIntent.clarify: 'clarify',
    AiIntent.unknown: 'unknown',
  }[this]!;

  static AiIntent? tryParse(Object? raw) {
    final s = (raw ?? '').toString().trim().toLowerCase();
    switch (s) {
      case 'add_transactions':
      case 'add_transaction':
      case 'record_transaction':
        return AiIntent.addTransactions;
      case 'query_stats':
      case 'spending_query':
        return AiIntent.queryStats;
      case 'clarify':
        return AiIntent.clarify;
      case 'unknown':
        return AiIntent.unknown;
    }
    return null;
  }
}

class AiStructuredTransaction {
  final String type; // 'expense' | 'income'
  final double? amount;
  final String? categoryId;
  final String? walletId;
  final String note;
  final DateTime date;
  final double confidence;

  const AiStructuredTransaction({
    required this.type,
    required this.amount,
    required this.categoryId,
    required this.walletId,
    required this.note,
    required this.date,
    required this.confidence,
  });

  bool get hasAmount => amount != null && amount! > 0;

  Map<String, dynamic> toJson() => {
    'type': type,
    'amount': amount,
    'categoryId': categoryId,
    'walletId': walletId,
    'note': note,
    'date': date.toIso8601String(),
    'confidence': confidence,
  };
}

class AiStatsQuery {
  final String metric;
  final DateTime? from;
  final DateTime? to;
  final String? categoryId;

  const AiStatsQuery({required this.metric, this.from, this.to, this.categoryId});
}

/// Kết quả NLU đã qua hậu kiểm (validator) — luôn an toàn để dùng ở UI.
class AiStructuredResponse {
  final AiIntent intent;
  final String action;
  final List<AiStructuredTransaction> transactions;
  final AiStatsQuery? query;
  final List<String> missingFields;
  final String? clarifyQuestion;
  final String reply;

  const AiStructuredResponse({
    required this.intent,
    this.action = 'none',
    this.transactions = const [],
    this.query,
    this.missingFields = const [],
    this.clarifyQuestion,
    this.reply = '',
  });

  bool get needsAmount => missingFields.any((f) => f.endsWith('amount'));

  /// JSON có theo schema mới hay không (để tương thích ngược format cũ).
  static bool looksStructured(Map<String, dynamic> json) =>
      AiIntent.values.any((i) => i.wire == json['intent']) ||
      json.containsKey('missingFields');

  /// Parse text thô từ LLM (có thể kèm ```json, chữ thừa, dấu phẩy thừa).
  /// Không bao giờ throw: JSON hỏng → intent unknown.
  static AiStructuredResponse parseRaw(
    String raw, {
    required AiPromptContext context,
    String? userText,
  }) {
    try {
      var s = raw.trim();
      final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(s);
      if (fence != null) s = fence.group(1)!.trim();
      final a = s.indexOf('{');
      final b = s.lastIndexOf('}');
      if (a == -1 || b <= a) throw const FormatException('no json');
      s = s
          .substring(a, b + 1)
          .replaceAll(RegExp(r',\s*}'), '}')
          .replaceAll(RegExp(r',\s*]'), ']');
      final map = jsonDecode(s);
      if (map is! Map<String, dynamic>) throw const FormatException('not object');
      return fromJson(map, context: context, userText: userText);
    } catch (_) {
      return const AiStructuredResponse(
        intent: AiIntent.unknown,
        reply: 'Mono chưa hiểu ý bạn, bạn nói lại giúp mình nhé! 🙏',
      );
    }
  }

  static AiStructuredResponse fromJson(
    Map<String, dynamic> json, {
    required AiPromptContext context,
    String? userText,
  }) {
    var intent = AiIntentWire.tryParse(json['intent']) ?? AiIntent.unknown;
    final action = (json['action'] ?? 'none').toString();
    final reply = (json['reply'] ?? json['aiReply'] ?? '').toString();

    final rawTx = json['transactions'] is List ? json['transactions'] as List : const [];
    final txs = <AiStructuredTransaction>[];
    for (final item in rawTx) {
      if (item is Map) txs.add(_parseTx(Map<String, dynamic>.from(item), context, userText));
    }

    _reconcileAmounts(txs, userText);

    final missing = <String>{
      if (json['missingFields'] is List)
        ...(json['missingFields'] as List).map((e) => e.toString()).where((e) => e.isNotEmpty),
    };
    for (var i = 0; i < txs.length; i++) {
      final key = 'transactions[$i].amount';
      if (!txs[i].hasAmount) {
        missing.add(key);
      } else {
        missing.remove(key);
        if (txs.length == 1) missing.remove('amount');
      }
    }
    if (intent == AiIntent.addTransactions && txs.isEmpty) {
      missing.add('transactions');
    }

    if (intent == AiIntent.addTransactions && missing.isNotEmpty) {
      intent = AiIntent.clarify;
    }
    if (intent == AiIntent.clarify && missing.isEmpty && txs.isNotEmpty) {
      intent = AiIntent.addTransactions;
    }

    String? question = (json['clarifyQuestion'] ?? '').toString().trim();
    if (question.isEmpty || question == 'null') question = null;
    if (intent == AiIntent.clarify && question == null) {
      question = _defaultQuestion(txs);
    }
    if (intent != AiIntent.clarify) question = null;

    AiStatsQuery? query;
    if (intent == AiIntent.queryStats) {
      query = _parseQuery(json['query'], context, userText);
    }

    return AiStructuredResponse(
      intent: intent,
      action: action,
      transactions: intent == AiIntent.queryStats ? const [] : txs,
      query: query,
      missingFields: missing.toList(),
      clarifyQuestion: question,
      reply: reply,
    );
  }

  static AiStructuredTransaction _parseTx(
    Map<String, dynamic> m,
    AiPromptContext ctx,
    String? userText,
  ) {
    final rawType = (m['type'] ?? 'expense').toString().toLowerCase();
    final type = (rawType == 'income' || rawType == 'thu') ? 'income' : 'expense';

    double? amount;
    final ra = m['amount'];
    if (ra is num) {
      amount = ra.toDouble();
    } else if (ra != null && ra.toString().trim().isNotEmpty) {
      amount = VnAmountParser.parse(ra.toString());
    }
    if (amount != null && amount <= 0) amount = null;

    var confidence = m['confidence'] is num
        ? (m['confidence'] as num).toDouble()
        : double.tryParse('${m['confidence']}') ?? 0.8;
    if (confidence.isNaN) confidence = 0.5;

    // Danh mục: id hợp lệ → giữ; sai id → thử khớp theo tên; không được → null.
    final rawCat = (m['categoryId'] ?? m['category'])?.toString();
    var cat = ctx.findCategory(rawCat, type: type);
    if (rawCat != null && rawCat.isNotEmpty) {
      if (cat == null) {
        confidence -= 0.3;
      } else if (cat.type != type) {
        cat = null;
        confidence -= 0.2;
      }
    }

    final rawWallet = (m['walletId'] ?? m['walletName'])?.toString();
    final wallet = ctx.findWallet(rawWallet);
    if (rawWallet != null && rawWallet.isNotEmpty && wallet == null) {
      confidence -= 0.1;
    }

    DateTime? date;
    final rd = m['date']?.toString();
    if (rd != null && rd.isNotEmpty) {
      date = DateTime.tryParse(rd);
      if (date != null && date.isUtc) date = date.toLocal();
    }
    date ??= userText != null
        ? VnRelativeDateResolver.resolve(userText, ctx.now)
        : ctx.now;

    return AiStructuredTransaction(
      type: type,
      amount: amount,
      categoryId: cat?.id,
      walletId: wallet?.id,
      note: (m['note'] ?? m['description'] ?? '').toString().trim(),
      date: date,
      confidence: confidence.clamp(0.0, 1.0).toDouble(),
    );
  }

  /// Hậu kiểm số tiền bằng parser tất định: nếu số khoản trong câu khớp số
  /// giao dịch LLM trả về thì dùng giá trị parser (sửa lỗi "2 xị" → 2000...).
  static void _reconcileAmounts(List<AiStructuredTransaction> txs, String? userText) {
    if (userText == null || txs.isEmpty) return;
    final amounts = VnAmountParser.extractAll(userText);
    if (amounts.length != txs.length) return;
    for (var i = 0; i < txs.length; i++) {
      final t = txs[i];
      if (t.amount != amounts[i]) {
        txs[i] = AiStructuredTransaction(
          type: t.type,
          amount: amounts[i],
          categoryId: t.categoryId,
          walletId: t.walletId,
          note: t.note,
          date: t.date,
          confidence: t.confidence,
        );
      }
    }
  }

  static String _defaultQuestion(List<AiStructuredTransaction> txs) {
    final pending = txs.where((t) => !t.hasAmount).toList();
    if (pending.isEmpty) return 'Bạn nói rõ hơn giúp Mono nhé?';
    final t = pending.first;
    final note = t.note.isEmpty ? 'khoản này' : '"${t.note}"';
    return t.type == 'income'
        ? 'Bạn nhận được bao nhiêu tiền cho $note?'
        : 'Bạn chi bao nhiêu tiền cho $note?';
  }

  static AiStatsQuery _parseQuery(Object? raw, AiPromptContext ctx, String? userText) {
    final m = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    DateTime? from = DateTime.tryParse('${m['from']}');
    DateTime? to = DateTime.tryParse('${m['to']}');
    if ((from == null || to == null) && userText != null) {
      final r = VnRelativeDateResolver.resolveRange(userText, ctx.now);
      from ??= r?.from;
      to ??= r?.to;
    }
    if (to != null && to.hour == 0 && to.minute == 0 && to.second == 0) {
      to = DateTime(to.year, to.month, to.day, 23, 59, 59);
    }
    final rawCat = m['categoryId']?.toString();
    return AiStatsQuery(
      metric: (m['metric'] ?? 'total_expense').toString(),
      from: from,
      to: to,
      categoryId: ctx.findCategory(rawCat)?.id,
    );
  }
}
