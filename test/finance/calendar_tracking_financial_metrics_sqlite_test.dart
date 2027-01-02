import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/data/local/database_helper.dart';
import 'package:money_tracker_app/data/repositories/transaction_repository.dart';
import 'package:money_tracker_app/data/repositories/wallet_repository.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/models/wallet_model.dart';
import 'package:money_tracker_app/modules/calendar/calendar_tracking_screen.dart';
import 'package:money_tracker_app/services/financial_calculation_service.dart';
import 'package:money_tracker_app/services/language_service.dart';
import 'package:money_tracker_app/services/transaction_balance_service.dart';
import 'package:money_tracker_app/utils/currency_format_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const uid = 'uid_calendar_metrics_test';
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mono_calendar_metrics_test_');
    await DatabaseHelper().close();
    await databaseFactoryFfi.setDatabasesPath(tempDir.path);
    SessionManager.instance.end();
    SessionManager.instance.activate(uid);
  });

  tearDown(() async {
    SessionManager.instance.end();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await DatabaseHelper().close();
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  testWidgets(
    'CalendarTrackingScreen dùng FinancialCalculationService: loại nạp/rút mục tiêu và tính phí chuyển khoản khớp Thống kê',
    (WidgetTester tester) async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day, 10, 0);

      final expected = await tester.runAsync(() async {
        final walletRepo = WalletRepository();
        final balanceSvc = TransactionBalanceService();
        final txRepo = TransactionRepository();

        final wCash = await walletRepo.addWallet(
          WalletModel(
            id: 'w_cash',
            uid: uid,
            name: 'Tiền mặt',
            type: WalletType.cash,
            balance: 10000000,
            initialBalance: 10000000,
            iconCode: 1,
            colorValue: 0xFF438883,
            isDefault: true,
          ),
        );
        final wBank = await walletRepo.addWallet(
          WalletModel(
            id: 'w_bank',
            uid: uid,
            name: 'Ngân hàng',
            type: WalletType.bank,
            balance: 5000000,
            initialBalance: 5000000,
            iconCode: 2,
            colorValue: 0xFF1429A0,
          ),
        );

        // 1. Thu nhập hoạt động: 3.000.000 + 2.000.000 = 5.000.000
        await balanceSvc.addTransactionAtomic(
          TransactionModel(
            id: 'tx_inc_1',
            uid: uid,
            type: 'income',
            category: 'Tiền lương',
            categoryIconCode: 1,
            amount: 3000000,
            date: today,
            walletId: wBank,
          ),
        );
        await balanceSvc.addTransactionAtomic(
          TransactionModel(
            id: 'tx_inc_2',
            uid: uid,
            type: 'income',
            category: 'Tiền thưởng',
            categoryIconCode: 1,
            amount: 2000000,
            date: today,
            walletId: wBank,
          ),
        );

        // 2. Chi tiêu hoạt động: 600.000 + 400.000 = 1.000.000
        await balanceSvc.addTransactionAtomic(
          TransactionModel(
            id: 'tx_exp_1',
            uid: uid,
            type: 'expense',
            category: 'Ăn uống',
            categoryIconCode: 2,
            amount: 600000,
            date: today,
            walletId: wCash,
          ),
        );
        await balanceSvc.addTransactionAtomic(
          TransactionModel(
            id: 'tx_exp_2',
            uid: uid,
            type: 'expense',
            category: 'Di chuyển',
            categoryIconCode: 2,
            amount: 400000,
            date: today,
            walletId: wCash,
          ),
        );

        // 3. Nạp mục tiêu tiết kiệm: 500.000 (Asset Reallocation -> KHÔNG tính chi)
        await balanceSvc.addTransactionAtomic(
          TransactionModel(
            id: 'tx_goal_in',
            uid: uid,
            type: 'expense',
            category: 'Tiết kiệm',
            categoryIconCode: 3,
            amount: 500000,
            date: today,
            walletId: wCash,
            goalId: 'goal_1',
          ),
        );

        // 4. Rút mục tiêu tiết kiệm: 200.000 (Asset Reallocation -> KHÔNG tính thu)
        await balanceSvc.addTransactionAtomic(
          TransactionModel(
            id: 'tx_goal_out',
            uid: uid,
            type: 'income',
            category: 'Rút tiết kiệm',
            categoryIconCode: 3,
            amount: 200000,
            date: today,
            walletId: wCash,
            goalId: 'goal_1',
          ),
        );

        // 5. Chuyển khoản có phí 5.500 (gốc 500.000 loại trừ, phí 5.500 tính vào chi)
        await walletRepo.transferMoney(
          fromWalletId: wBank,
          toWalletId: wCash,
          amount: 500000,
          fee: 5500,
        );

        final allTxs = await txRepo.getAllTransactions();
        await walletRepo.getWallets();
        return FinancialCalculationService.calculatePeriodMetrics(
          allTxs,
          filterMonth: now.month,
          filterYear: now.year,
        );
      });

      tester.view.physicalSize = const Size(1080, 2200);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: LanguageScope(
            service: LanguageService.instance,
            child: const MaterialApp(home: CalendarTrackingScreen()),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final expectedIncomeStr = CurrencyUtils.formatCurrency(expected!.totalIncome);
      final expectedExpenseStr = CurrencyUtils.formatCurrency(expected.totalExpense);
      final expectedNetStr = CurrencyUtils.formatCurrency(expected.netCashFlow);

      // Thanh tổng quan tháng (Tổng thu, Tổng chi, Chênh lệch)
      expect(find.text(expectedIncomeStr), findsAtLeastNWidgets(1));
      expect(find.text(expectedExpenseStr), findsAtLeastNWidgets(1));
      expect(find.text(expectedNetStr), findsAtLeastNWidgets(1));

      // Thẻ tóm tắt ngày đang chọn (+thu / -chi)
      expect(find.text('+$expectedIncomeStr'), findsOneWidget);
      expect(find.text('-$expectedExpenseStr'), findsOneWidget);

      // Không được hiện số sai do cộng mục tiêu hoặc thiếu phí chuyển khoản
      expect(find.text(CurrencyUtils.formatCurrency(5200000)), findsNothing);
      expect(find.text(CurrencyUtils.formatCurrency(1500000)), findsNothing);
      expect(find.text('+${CurrencyUtils.formatCurrency(5200000)}'), findsNothing);
      expect(find.text('-${CurrencyUtils.formatCurrency(1500000)}'), findsNothing);
      expect(find.text('-${CurrencyUtils.formatCurrency(1000000)}'), findsNothing);
    },
  );
}
