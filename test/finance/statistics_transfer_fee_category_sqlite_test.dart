import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/data/local/database_helper.dart';
import 'package:money_tracker_app/data/repositories/transaction_repository.dart';
import 'package:money_tracker_app/data/repositories/wallet_repository.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/models/wallet_model.dart';
import 'package:money_tracker_app/modules/home/category_statistics_screen.dart';
import 'package:money_tracker_app/modules/home/statistics_screen.dart';
import 'package:money_tracker_app/services/financial_calculation_service.dart';
import 'package:money_tracker_app/services/language_service.dart';
import 'package:money_tracker_app/services/transaction_balance_service.dart';
import 'package:money_tracker_app/utils/currency_format_utils.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const uid = 'uid_stats_transfer_fee_test';
  late Directory tempDir;

  Future<({String wCash, String wBank})> seedWallets() async {
    final walletRepo = WalletRepository();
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
        balance: 10000000,
        initialBalance: 10000000,
        iconCode: 2,
        colorValue: 0xFF1429A0,
      ),
    );
    return (wCash: wCash, wBank: wBank);
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mono_stats_fee_test_');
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
    'StatisticsScreen hiện Phí chuyển khoản thành mục riêng để tổng các mục bằng tổng chi',
    (WidgetTester tester) async {
      final now = DateTime.now();
      final expected = await tester.runAsync(() async {
        final wallets = await seedWallets();
        final balanceSvc = TransactionBalanceService();
        final walletRepo = WalletRepository();
        final txRepo = TransactionRepository();

        await balanceSvc.addTransactionAtomic(
          TransactionModel(
            id: 'tx_food',
            uid: uid,
            type: 'expense',
            category: 'Ăn uống',
            categoryIconCode: 1,
            amount: 1000000,
            date: DateTime(now.year, now.month, now.day, 9, 0),
            walletId: wallets.wCash,
          ),
        );
        await walletRepo.transferMoney(
          fromWalletId: wallets.wBank,
          toWalletId: wallets.wCash,
          amount: 500000,
          fee: 5500,
        );

        final allTxs = await txRepo.getAllTransactions();
        return FinancialCalculationService.calculatePeriodMetrics(
          allTxs,
          filterMonth: now.month,
          filterYear: now.year,
        );
      });
      expect(expected!.transferFeeTotal, 5500);
      expect(expected.totalExpense, 1005500);

      tester.view.physicalSize = const Size(1080, 2600);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        LanguageScope(
          service: LanguageService.instance,
          child: const MaterialApp(home: StatisticsScreen()),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Tổng chi trên Hero card = 1.005.500 ₫
      expect(
        find.text(CurrencyUtils.formatCurrency(expected.totalExpense)),
        findsAtLeastNWidgets(1),
      );

      // Mục riêng 'Phí chuyển khoản' hiển thị cùng số tiền 5.500 ₫ và 'Ăn uống' 1.000.000 ₫
      expect(find.text('Phí chuyển khoản'), findsOneWidget);
      expect(find.text('Ăn uống'), findsOneWidget);
      expect(find.text(CurrencyUtils.formatCurrency(5500)), findsAtLeastNWidgets(1));
      expect(find.text(CurrencyUtils.formatCurrency(1000000)), findsAtLeastNWidgets(1));
    },
  );

  testWidgets(
    'CategoryStatisticsScreen hiện Phí chuyển khoản thành mục riêng và tổng chi khớp FinancialCalculationService',
    (WidgetTester tester) async {
      final now = DateTime.now();
      final expected = await tester.runAsync(() async {
        final wallets = await seedWallets();
        final balanceSvc = TransactionBalanceService();
        final walletRepo = WalletRepository();
        final txRepo = TransactionRepository();

        await balanceSvc.addTransactionAtomic(
          TransactionModel(
            id: 'tx_food',
            uid: uid,
            type: 'expense',
            category: 'Ăn uống',
            categoryIconCode: 1,
            amount: 1000000,
            date: DateTime(now.year, now.month, now.day, 9, 0),
            walletId: wallets.wCash,
          ),
        );
        await walletRepo.transferMoney(
          fromWalletId: wallets.wBank,
          toWalletId: wallets.wCash,
          amount: 500000,
          fee: 5500,
        );

        final allTxs = await txRepo.getAllTransactions();
        return FinancialCalculationService.calculatePeriodMetrics(
          allTxs,
          filterMonth: now.month,
          filterYear: now.year,
        );
      });

      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        LanguageScope(
          service: LanguageService.instance,
          child: const MaterialApp(
            home: CategoryStatisticsScreen(type: 'expense'),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final expectedDonutTotal = CurrencyUtils.formatCurrency(
        expected!.totalExpense,
      ).replaceAll(' ₫', '');

      expect(find.text(expectedDonutTotal), findsOneWidget);
      expect(find.text('2 danh mục'), findsOneWidget);
      expect(find.text('Phí chuyển khoản'), findsOneWidget);
      expect(find.text(CurrencyUtils.formatCurrency(5500)), findsOneWidget);
      expect(find.text('Ăn uống'), findsOneWidget);
      expect(find.text(CurrencyUtils.formatCurrency(1000000)), findsOneWidget);
    },
  );

  testWidgets(
    'CategoryStatisticsScreen tháng chỉ có phí chuyển khoản (không có chi thường) vẫn hiện mục Phí chuyển khoản',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final wallets = await seedWallets();
        await WalletRepository().transferMoney(
          fromWalletId: wallets.wBank,
          toWalletId: wallets.wCash,
          amount: 500000,
          fee: 5500,
        );
        await TransactionRepository().getAllTransactions();
      });

      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        LanguageScope(
          service: LanguageService.instance,
          child: const MaterialApp(
            home: CategoryStatisticsScreen(type: 'expense'),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Phí chuyển khoản'), findsOneWidget);
      expect(find.text('1 danh mục'), findsOneWidget);
      // 1 ở tâm Donut (tổng chi) + 1 ở thẻ hạng mục Phí chuyển khoản
      expect(find.text(CurrencyUtils.formatCurrency(5500)), findsNWidgets(2));
      expect(find.text('100.0%'), findsOneWidget);
    },
  );
}
