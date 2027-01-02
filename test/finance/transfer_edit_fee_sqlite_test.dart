import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:money_tracker_app/core/errors/business_exception.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/data/local/database_helper.dart';
import 'package:money_tracker_app/data/repositories/transaction_repository.dart';
import 'package:money_tracker_app/data/repositories/wallet_repository.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/models/wallet_model.dart';
import 'package:money_tracker_app/services/financial_calculation_service.dart';
import 'package:money_tracker_app/services/transaction_balance_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const uid = 'uid_transfer_sqlite_test';
  late Directory tempDir;

  Future<({WalletModel from, WalletModel to, TransactionModel outTx, TransactionModel inTx})>
      seedTransferWithFee({
    double fromInitial = 5000000,
    double toInitial = 2000000,
    double amount = 1000000,
    double fee = 5500,
  }) async {
    final walletRepo = WalletRepository();
    final txRepo = TransactionRepository();

    final fromId = await walletRepo.addWallet(
      WalletModel(
        id: 'w_from',
        uid: uid,
        name: 'Ngân hàng',
        type: WalletType.bank,
        balance: fromInitial,
        initialBalance: fromInitial,
        iconCode: 1,
        colorValue: 0xFF1429A0,
        isDefault: true,
      ),
    );
    final toId = await walletRepo.addWallet(
      WalletModel(
        id: 'w_to',
        uid: uid,
        name: 'Ví điện tử',
        type: WalletType.eWallet,
        balance: toInitial,
        initialBalance: toInitial,
        iconCode: 2,
        colorValue: 0xFFD82D8B,
      ),
    );

    final ok = await walletRepo.transferMoney(
      fromWalletId: fromId,
      toWalletId: toId,
      amount: amount,
      fee: fee,
      note: 'Chuyen khoan co phi',
    );
    expect(ok, isTrue);

    final wallets = await walletRepo.getWallets();
    final txs = await txRepo.getAllTransactions();
    final outTx = txs.firstWhere((t) => t.type == 'expense' && t.isTransfer);
    final inTx = txs.firstWhere((t) => t.type == 'income' && t.isTransfer);
    final fromW = wallets.firstWhere((w) => w.id == fromId);
    final toW = wallets.firstWhere((w) => w.id == toId);

    return (from: fromW, to: toW, outTx: outTx, inTx: inTx);
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mono_transfer_edit_test_');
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

  group('editTransactionAtomic & deleteTransactionAtomic with transfer fee (real SQLite FFI)', () {
    test('sửa số tiền vế chi giữ nguyên phí chuyển khoản ở cả 2 vế và số dư 2 ví', () async {
      final seeded = await seedTransferWithFee();
      final svc = TransactionBalanceService();
      final walletRepo = WalletRepository();
      final txRepo = TransactionRepository();

      // Ban đầu: ví nguồn 3.994.500, ví đích 3.000.000, vế chi 1.005.500, vế thu 1.000.000
      expect(seeded.outTx.amount, 1005500);
      expect(seeded.inTx.amount, 1000000);
      expect(seeded.from.balance, 3994500);
      expect(seeded.to.balance, 3000000);

      // Sửa vế chi từ 1.005.500 -> 2.005.500 (phí 5.500 phải giữ nguyên -> vế thu 2.000.000)
      await svc.editTransactionAtomic(
        oldTx: seeded.outTx,
        newTx: seeded.outTx.copyWith(amount: 2005500, description: 'Da sua ve chi'),
      );

      final txs = await txRepo.getAllTransactions();
      final updatedOut = txs.firstWhere((t) => t.id == seeded.outTx.id);
      final updatedIn = txs.firstWhere((t) => t.id == seeded.inTx.id);
      final wallets = await walletRepo.getWallets();
      final fromW = wallets.firstWhere((w) => w.id == seeded.from.id);
      final toW = wallets.firstWhere((w) => w.id == seeded.to.id);

      expect(updatedOut.amount, 2005500);
      expect(updatedIn.amount, 2000000);
      expect(fromW.balance, 2994500);
      expect(toW.balance, 4000000);

      final metrics = FinancialCalculationService.calculatePeriodMetrics(txs);
      expect(metrics.transferFeeTotal, 5500);
      expect(metrics.totalExpense, 5500);

      final reconcile = await svc.reconcileWalletBalances(targetUid: uid);
      expect(reconcile.hasDiscrepancy, isFalse);
    });

    test('chỉ sửa ghi chú vế chi không làm mất phí ở vế thu', () async {
      final seeded = await seedTransferWithFee();
      final svc = TransactionBalanceService();
      final walletRepo = WalletRepository();
      final txRepo = TransactionRepository();

      await svc.editTransactionAtomic(
        oldTx: seeded.outTx,
        newTx: seeded.outTx.copyWith(description: 'Chi sua ghi chu'),
      );

      final txs = await txRepo.getAllTransactions();
      final updatedOut = txs.firstWhere((t) => t.id == seeded.outTx.id);
      final updatedIn = txs.firstWhere((t) => t.id == seeded.inTx.id);
      final wallets = await walletRepo.getWallets();
      final fromW = wallets.firstWhere((w) => w.id == seeded.from.id);
      final toW = wallets.firstWhere((w) => w.id == seeded.to.id);

      expect(updatedOut.amount, 1005500);
      expect(updatedIn.amount, 1000000);
      expect(fromW.balance, 3994500);
      expect(toW.balance, 3000000);
      expect(FinancialCalculationService.calculatePeriodMetrics(txs).transferFeeTotal, 5500);
      expect((await svc.reconcileWalletBalances(targetUid: uid)).hasDiscrepancy, isFalse);
    });

    test('chặn sửa vế chi nhỏ hơn hoặc bằng phí hiện tại và rollback nguyên tử', () async {
      final seeded = await seedTransferWithFee();
      final svc = TransactionBalanceService();
      final walletRepo = WalletRepository();
      final txRepo = TransactionRepository();

      await expectLater(
        svc.editTransactionAtomic(
          oldTx: seeded.outTx,
          newTx: seeded.outTx.copyWith(amount: 5500),
        ),
        throwsA(
          isA<BusinessException>().having(
            (e) => e.code,
            'code',
            BusinessErrorCode.invalidAmount,
          ),
        ),
      );

      final txs = await txRepo.getAllTransactions();
      final wallets = await walletRepo.getWallets();
      expect(txs.firstWhere((t) => t.id == seeded.outTx.id).amount, 1005500);
      expect(txs.firstWhere((t) => t.id == seeded.inTx.id).amount, 1000000);
      expect(wallets.firstWhere((w) => w.id == seeded.from.id).balance, 3994500);
      expect(wallets.firstWhere((w) => w.id == seeded.to.id).balance, 3000000);
    });

    test('sửa số tiền vế thu giữ nguyên phí chuyển khoản ở cả 2 vế và số dư 2 ví', () async {
      final seeded = await seedTransferWithFee();
      final svc = TransactionBalanceService();
      final walletRepo = WalletRepository();
      final txRepo = TransactionRepository();

      // Sửa vế thu từ 1.000.000 -> 2.500.000 (phí 5.500 phải giữ nguyên -> vế chi 2.505.500)
      await svc.editTransactionAtomic(
        oldTx: seeded.inTx,
        newTx: seeded.inTx.copyWith(amount: 2500000, description: 'Da sua ve thu'),
      );

      final txs = await txRepo.getAllTransactions();
      final updatedOut = txs.firstWhere((t) => t.id == seeded.outTx.id);
      final updatedIn = txs.firstWhere((t) => t.id == seeded.inTx.id);
      final wallets = await walletRepo.getWallets();
      final fromW = wallets.firstWhere((w) => w.id == seeded.from.id);
      final toW = wallets.firstWhere((w) => w.id == seeded.to.id);

      expect(updatedIn.amount, 2500000);
      expect(updatedOut.amount, 2505500);
      expect(fromW.balance, 2494500);
      expect(toW.balance, 4500000);

      final metrics = FinancialCalculationService.calculatePeriodMetrics(txs);
      expect(metrics.transferFeeTotal, 5500);
      expect(metrics.totalExpense, 5500);

      final reconcile = await svc.reconcileWalletBalances(targetUid: uid);
      expect(reconcile.hasDiscrepancy, isFalse);
    });

    test('xóa chuyển khoản từ vế chi hoàn đủ tiền gốc + phí cho ví nguồn và trừ ví đích', () async {
      final seeded = await seedTransferWithFee();
      final svc = TransactionBalanceService();
      final walletRepo = WalletRepository();
      final txRepo = TransactionRepository();

      await svc.deleteTransactionAtomic(seeded.outTx);

      final activeTxs = await txRepo.getAllTransactions();
      final wallets = await walletRepo.getWallets();
      final fromW = wallets.firstWhere((w) => w.id == seeded.from.id);
      final toW = wallets.firstWhere((w) => w.id == seeded.to.id);

      expect(activeTxs, isEmpty);
      expect(fromW.balance, 5000000);
      expect(toW.balance, 2000000);
      expect(FinancialCalculationService.calculatePeriodMetrics(activeTxs).transferFeeTotal, 0);
      expect((await svc.reconcileWalletBalances(targetUid: uid)).hasDiscrepancy, isFalse);
    });

    test('xóa chuyển khoản từ vế thu sau khi đã sửa hoàn đủ số dư 2 ví', () async {
      final seeded = await seedTransferWithFee();
      final svc = TransactionBalanceService();
      final walletRepo = WalletRepository();
      final txRepo = TransactionRepository();

      await svc.editTransactionAtomic(
        oldTx: seeded.inTx,
        newTx: seeded.inTx.copyWith(amount: 1800000),
      );
      final editedIn = (await txRepo.getAllTransactions()).firstWhere(
        (t) => t.id == seeded.inTx.id,
      );

      await svc.deleteTransactionAtomic(editedIn);

      final activeTxs = await txRepo.getAllTransactions();
      final wallets = await walletRepo.getWallets();
      expect(activeTxs, isEmpty);
      expect(wallets.firstWhere((w) => w.id == seeded.from.id).balance, 5000000);
      expect(wallets.firstWhere((w) => w.id == seeded.to.id).balance, 2000000);
      expect((await svc.reconcileWalletBalances(targetUid: uid)).hasDiscrepancy, isFalse);
    });
  });
}
