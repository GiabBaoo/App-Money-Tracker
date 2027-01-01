import '../core/session/session_manager.dart';
import '../data/repositories/budget_repository.dart';
import '../data/repositories/goal_repository.dart';
import '../data/repositories/transaction_repository.dart';
import '../data/repositories/wallet_repository.dart';
import '../models/budget_model.dart';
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
    final now = DateTime.now();
    final y = year ?? now.year;
    final m = month ?? now.month;
    final range = FinancialReportBuilder.monthRange(y, m);
    return loadRange(start: range.start, end: range.end, now: now);
  }

  /// Báo cáo cho một khoảng ngày tùy ý `[start, end]` (bao trọn 2 đầu ngày theo local time).
  ///
  /// - Khoảng đúng 1 tháng dương lịch trọn vẹn: dùng tháng liền trước để so sánh (giống [loadMonth]).
  /// - Khoảng nằm trong cùng 1 tháng dương lịch: vẫn nạp ngân sách tháng đó để [FinancialReportBuilder]
  ///   tính mức tiêu thụ đúng theo quy tắc hiện tại.
  /// - Khoảng trải qua nhiều tháng: không gộp ngân sách tháng (giữ nguyên hành vi
  ///   [FinancialReportBuilder]) và so sánh với kỳ liền trước có cùng số ngày lịch.
  Future<FinancialReport> loadRange({
    required DateTime start,
    required DateTime end,
    DateTime? now,
  }) async {
    // Yêu cầu phiên đăng nhập hợp lệ để không trả về báo cáo rỗng giả khi chưa có UID.
    SessionManager.instance.requireUid();

    final current = now ?? DateTime.now();
    final rangeStart = DateTime(start.year, start.month, start.day);
    final rangeEnd = DateTime(end.year, end.month, end.day, 23, 59, 59, 999);
    if (rangeEnd.isBefore(rangeStart)) {
      throw ArgumentError('Ngày kết thúc phải lớn hơn hoặc bằng ngày bắt đầu.');
    }

    final sameMonth =
        rangeStart.year == rangeEnd.year && rangeStart.month == rangeEnd.month;
    final lastDayOfMonth = DateTime(
      rangeStart.year,
      rangeStart.month + 1,
      0,
    ).day;
    final isFullCalendarMonth =
        sameMonth && rangeStart.day == 1 && rangeEnd.day == lastDayOfMonth;

    final ({DateTime start, DateTime end}) prev = isFullCalendarMonth
        ? FinancialReportBuilder.monthRange(
            rangeStart.year,
            rangeStart.month - 1,
          )
        : () {
            final startDay = DateTime(
              rangeStart.year,
              rangeStart.month,
              rangeStart.day,
            );
            final endDay = DateTime(rangeEnd.year, rangeEnd.month, rangeEnd.day);
            final days = endDay.difference(startDay).inDays + 1;
            final prevStart = DateTime(
              rangeStart.year,
              rangeStart.month,
              rangeStart.day - days,
            );
            final prevEnd = DateTime(
              rangeStart.year,
              rangeStart.month,
              rangeStart.day - 1,
              23,
              59,
              59,
              999,
            );
            return (start: prevStart, end: prevEnd);
          }();

    // Đọc 1 lần duy nhất cho cả kỳ trước và kỳ hiện tại (kèm bản ghi đã xóa để đếm excludedDeleted).
    final periodTx = await _tx.getTransactionsByDateRange(
      startDate: prev.start,
      endDate: rangeEnd,
      includeDeleted: true,
    );
    final budgets = sameMonth
        ? await _budgets.getRawBudgets(
            month: rangeStart.month,
            year: rangeStart.year,
          )
        : const <BudgetModel>[];
    final goals = await _goals.getAllGoals();
    // Gồm cả ví đã xóa mềm còn trong SQLite để xác minh đúng tiền tệ lịch sử và không nuốt lỗi DB.
    final wallets = await _wallets.getAllWallets(includeDeleted: true);
    final walletCurrencies = {
      for (final w in wallets) w.id: w.currency,
    };

    return FinancialReportBuilder.build(
      transactions: periodTx,
      start: rangeStart,
      end: rangeEnd,
      budgets: budgets,
      goals: goals,
      previousTransactions: periodTx,
      previousRange: prev,
      walletCurrencies: walletCurrencies,
      now: current,
    );
  }
}
