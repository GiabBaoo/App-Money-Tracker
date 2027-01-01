import 'package:flutter/foundation.dart';

import '../../data/repositories/category_repository.dart';
import '../../data/repositories/wallet_repository.dart';
import '../../models/category_model.dart';
import '../../models/wallet_model.dart';
import 'ai_prompt_context.dart';

/// Nạp danh mục + ví thực tế của user để tiêm vào System Prompt.
class AiPromptContextLoader {
  AiPromptContextLoader._();

  static Future<AiPromptContext> load({
    DateTime? now,
    CategoryRepository? categoryRepository,
    WalletRepository? walletRepository,
  }) async {
    final at = now ?? DateTime.now();
    try {
      final categoryRepo = categoryRepository ?? CategoryRepository();
      final walletRepo = walletRepository ?? WalletRepository();
      final results = await Future.wait<Object>([
        categoryRepo.getExpenseCategories(includeAllOption: false),
        categoryRepo.getIncomeCategories(),
        walletRepo.getWallets(),
      ]);
      return AiPromptContext.fromModels(
        expenseCategories: results[0] as List<CategoryModel>,
        incomeCategories: results[1] as List<CategoryModel>,
        wallets: results[2] as List<WalletModel>,
        now: at,
      );
    } catch (e) {
      debugPrint('AiPromptContextLoader: $e');
      return AiPromptContext.empty(at);
    }
  }
}
