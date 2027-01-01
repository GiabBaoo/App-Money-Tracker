import 'dart:convert';

import '../../models/category_model.dart';
import '../../models/wallet_model.dart';
import 'vn_normalizer.dart';

class AiCategoryRef {
  final String id;
  final String name;

  /// 'expense' | 'income'
  final String type;

  const AiCategoryRef({required this.id, required this.name, required this.type});

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'type': type};
}

class AiWalletRef {
  final String id;
  final String name;
  final bool isDefault;

  const AiWalletRef({required this.id, required this.name, this.isDefault = false});

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (isDefault) 'isDefault': true,
  };
}

/// Ngữ cảnh tiêm vào System Prompt: danh mục, ví của user và thời điểm hiện tại.
class AiPromptContext {
  final List<AiCategoryRef> categories;
  final List<AiWalletRef> wallets;
  final DateTime now;

  const AiPromptContext({
    required this.categories,
    required this.wallets,
    required this.now,
  });

  factory AiPromptContext.empty(DateTime now) =>
      AiPromptContext(categories: const [], wallets: const [], now: now);

  factory AiPromptContext.fromModels({
    required List<CategoryModel> expenseCategories,
    required List<CategoryModel> incomeCategories,
    required List<WalletModel> wallets,
    required DateTime now,
  }) {
    final seen = <String>{};
    final cats = <AiCategoryRef>[];
    void addAll(List<CategoryModel> list, String type) {
      for (final c in list) {
        if (c.id == 'all' || c.name.trim().isEmpty) continue;
        if (!seen.add('$type|${c.id}')) continue;
        cats.add(AiCategoryRef(id: c.id, name: c.name, type: type));
      }
    }

    addAll(expenseCategories, 'expense');
    addAll(incomeCategories, 'income');

    return AiPromptContext(
      categories: cats,
      wallets: wallets
          .where((w) => !w.isDeleted)
          .map((w) => AiWalletRef(id: w.id, name: w.name, isDefault: w.isDefault))
          .toList(),
      now: now,
    );
  }

  /// ISO-8601 kèm offset múi giờ, VD: 2026-12-17T10:03:59+07:00
  String get nowIso {
    final off = now.timeZoneOffset;
    final sign = off.isNegative ? '-' : '+';
    final h = off.inHours.abs().toString().padLeft(2, '0');
    final m = (off.inMinutes.abs() % 60).toString().padLeft(2, '0');
    return '${now.toIso8601String().substring(0, 19)}$sign$h:$m';
  }

  String toPromptJson() => jsonEncode({
    'now': nowIso,
    'categories': categories.map((c) => c.toJson()).toList(),
    'wallets': wallets.map((w) => w.toJson()).toList(),
  });

  AiWalletRef? get defaultWallet {
    for (final w in wallets) {
      if (w.isDefault) return w;
    }
    return wallets.isEmpty ? null : wallets.first;
  }

  AiCategoryRef? categoryById(String? id) {
    if (id == null) return null;
    for (final c in categories) {
      if (c.id == id) return c;
    }
    return null;
  }

  AiWalletRef? walletById(String? id) {
    if (id == null) return null;
    for (final w in wallets) {
      if (w.id == id) return w;
    }
    return null;
  }

  /// Tìm danh mục theo id hoặc tên (không phân biệt hoa thường / dấu).
  AiCategoryRef? findCategory(String? idOrName, {String? type}) {
    if (idOrName == null || idOrName.trim().isEmpty) return null;
    final byId = categoryById(idOrName);
    if (byId != null) return byId;
    final key = VnText.fold(idOrName.trim());
    AiCategoryRef? fallback;
    for (final c in categories) {
      if (VnText.fold(c.name) == key) {
        if (type == null || c.type == type) return c;
        fallback ??= c;
      }
    }
    return fallback;
  }

  /// Tìm ví theo id hoặc tên (khớp chứa, không dấu: "momo" ~ "Ví MoMo").
  AiWalletRef? findWallet(String? idOrName) {
    if (idOrName == null || idOrName.trim().isEmpty) return null;
    final byId = walletById(idOrName);
    if (byId != null) return byId;
    final key = VnText.fold(idOrName.trim());
    for (final w in wallets) {
      if (VnText.fold(w.name) == key) return w;
    }
    for (final w in wallets) {
      final n = VnText.fold(w.name);
      if (n.contains(key) || key.contains(n)) return w;
    }
    return null;
  }
}
