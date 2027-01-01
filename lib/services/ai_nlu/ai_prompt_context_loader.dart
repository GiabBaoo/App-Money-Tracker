import 'package:flutter/foundation.dart';

import '../../data/repositories/category_repository.dart';
import '../../data/repositories/wallet_repository.dart';
import 'ai_prompt_context.dart';

/// Nạp danh mục + ví thực tế của user để tiêm vào System Prompt.
class AiPromptContextLoader {
  AiPromptContextLoader._();

  static Future<AiPromptContext> load({DateTime? now}) async {
    final at = now ?? DateTime.now();
    try {
      final repo = CategoryRepository();
      final results = await Future.wait([
        repo.getExpenseCategories(includeAllOption: false),
        repo.getIncomeCategories(),
      ]);
      return AiPromptContext.fromModels(
        expenseCategories: results[0],
        incomeCategories: results[1],
        wallets: WalletRepository().latestWallets,
        now: at,
      );
    } catch (e) {
      debugPrint('AiPromptContextLoader: $e');
      return AiPromptContext.empty(at);
    }
  }
}
