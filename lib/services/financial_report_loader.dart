import '../core/session/session_manager.dart';
import '../data/repositories/budget_repository.dart';
import '../data/repositories/goal_repository.dart';
import '../data/repositories/transaction_repository.dart';
import '../data/repositories/wallet_repository.dart';
import '../models/financial_report.dart';
import 'financial_report_builder.dart';

/// Nạp dữ liệu từ SQLite (cùng nguồn StatisticsScreen) rồi dựng [FinancialReport].
class FinancialReportLoader {
  FinancialReportLoader({
    TransactionRepository? transactions,
    BudgetRepository? budgets,
    GoalRepository? goals,
    WalletRepository? wallets,
  }) : _tx = transactions ?? TransactionRepository(),
       _budgets = budgets ?? BudgetRepository(),
       _goals = goals ?? GoalRepository(),
       _wallets = wallets ?? WalletRepository();

  final TransactionRepository _tx;
  final BudgetRepository _budgets;
  final GoalRepository _goals;
  final WalletRepository _wallets;

  /// Báo cáo một tháng (mặc định tháng hiện tại).
  Future<FinancialReport> loadMonth({int? year, int? month}) async {
    // Yêu cầu phiên đăng nhập hợp lệ để không trả về báo cáo rỗng giả khi chưa có UID.
    SessionManager.instance.requireUid();

    final now = DateTime.now();
    final y = year ?? now.year;
    final m = month ?? now.month;
    final range = FinancialReportBuilder.monthRange(y, m);
    final prev = FinancialReportBuilder.monthRange(y, m - 1);

    // Đọc 1 lần duy nhất cho cả kỳ trước và kỳ hiện tại (kèm bản ghi đã xóa để đếm excludedDeleted).
    final periodTx = await _tx.getTransactionsByDateRange(
      startDate: prev.start,
      endDate: range.end,
      includeDeleted: true,
    );
    final budgets = await _budgets.getRawBudgets(month: m, year: y);
    final goals = await _goals.getAllGoals();
    // Gồm cả ví đã xóa mềm còn trong SQLite để xác minh đúng tiền tệ lịch sử và không nuốt lỗi DB.
    final wallets = await _wallets.getAllWallets(includeDeleted: true);
    final walletCurrencies = {
      for (final w in wallets) w.id: w.currency,
    };

    return FinancialReportBuilder.build(
      transactions: periodTx,
      start: range.start,
      end: range.end,
      budgets: budgets,
      goals: goals,
      previousTransactions: periodTx,
      previousRange: prev,
      walletCurrencies: walletCurrencies,
      now: now,
    );
  }
}
