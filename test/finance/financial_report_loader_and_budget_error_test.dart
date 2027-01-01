import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:money_tracker_app/core/errors/business_exception.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/data/repositories/budget_repository.dart';
import 'package:money_tracker_app/data/repositories/goal_repository.dart';
import 'package:money_tracker_app/data/repositories/transaction_repository.dart';
import 'package:money_tracker_app/data/repositories/wallet_repository.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';
import 'package:money_tracker_app/services/financial_report_loader.dart';

class _FakeTableDbExecutor implements DatabaseExecutor {
  final Map<String, List<Map<String, Object?>>> tables;
  final Map<String, Object> tableErrors;

  _FakeTableDbExecutor({
    this.tables = const {},
    this.tableErrors = const {},
  });

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    final err = tableErrors[table];
    if (err != null) {
      throw err;
    }
    final rows = tables[table] ?? const [];
    final uid = (whereArgs != null && whereArgs.isNotEmpty)
        ? whereArgs.first?.toString()
        : null;
    final filterDeleted =
        where != null && where.contains('isDeleted = 0');
    return rows.where((r) {
      if (uid != null && r['uid'] != uid) return false;
      if (filterDeleted && (r['isDeleted'] as int? ?? 0) == 1) return false;
      if (table == 'budgets' && whereArgs != null && whereArgs.length >= 3) {
        if (r['month'] != whereArgs[1] || r['year'] != whereArgs[2]) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTransactionRepository implements TransactionRepository {
  final List<TransactionModel> items;
  final Object? errorToThrow;

  _FakeTransactionRepository({
    this.items = const [],
    this.errorToThrow,
  });

  @override
  Future<List<TransactionModel>> getTransactionsByDateRange({
    required DateTime startDate,
    required DateTime endDate,
    String? type,
    bool includeDeleted = false,
  }) async {
    if (errorToThrow != null) throw errorToThrow!;
    return items;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeGoalRepository implements GoalRepository {
  final Object? errorToThrow;

  _FakeGoalRepository({this.errorToThrow});

  @override
  Future<List<GoalModel>> getAllGoals() async {
    if (errorToThrow != null) throw errorToThrow!;
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?> _walletRow({
  required String id,
  required String uid,
  String name = 'Ví tiền mặt',
  String currency = 'VND',
  int isDefault = 1,
  int isDeleted = 0,
}) => {
  'id': id,
  'uid': uid,
  'name': name,
  'type': 'cash',
  'balance': 1000000,
  'initialBalance': 1000000,
  'currency': currency,
  'iconCode': 0xe850,
  'colorValue': 0xFF438883,
  'isDefault': isDefault,
  'createdAt': 1700000000000,
  'updatedAt': 1700000000000,
  'syncStatus': 'synced',
  'isDeleted': isDeleted,
};

Map<String, Object?> _budgetRow({
  required String id,
  required String uid,
  required String category,
  required Object? limitAmount,
  int month = 5,
  int year = 2026,
}) => {
  'id': id,
  'uid': uid,
  'category': category,
  'categoryIconCode': 0xe148,
  'limitAmount': limitAmount,
  'period': 'monthly',
  'month': month,
  'year': year,
  'createdAt': 1700000000000,
  'updatedAt': 1700000000000,
  'syncStatus': 'synced',
  'isDeleted': 0,
};

void main() {
  const uid = 'user_report_test';

  setUp(() {
    SessionManager.instance.activate(uid);
  });

  tearDown(() {
    SessionManager.instance.end();
  });

  group('Phase C - BudgetRepository.getRawBudgets error transparency', () {
    test('trả về danh sách rỗng khi người dùng thực sự không có ngân sách', () async {
      final repo = BudgetRepository.forTesting(
        dbProvider: () async => _FakeTableDbExecutor(tables: {'budgets': []}),
      );

      final result = await repo.getRawBudgets(month: 5, year: 2026);
      expect(result, isEmpty);
    });

    test('ném BudgetLoadException khi truy vấn SQLite thất bại thay vì trả về []', () async {
      final repo = BudgetRepository.forTesting(
        dbProvider: () async => _FakeTableDbExecutor(
          tableErrors: {'budgets': StateError('SQLite disk I/O error')},
        ),
      );

      await expectLater(
        () => repo.getRawBudgets(month: 5, year: 2026),
        throwsA(
          isA<BudgetLoadException>().having(
            (e) => e.cause.toString(),
            'cause',
            contains('SQLite disk I/O error'),
          ),
        ),
      );
    });

    test('ném BudgetLoadException khi dữ liệu bản ghi ngân sách lỗi kiểu (parse failure)', () async {
      final repo = BudgetRepository.forTesting(
        dbProvider: () async => _FakeTableDbExecutor(
          tables: {
            'budgets': [
              _budgetRow(
                id: 'b_corrupt',
                uid: uid,
                category: 'Ăn uống',
                limitAmount: 'corrupt_number',
              ),
            ],
          },
        ),
      );

      await expectLater(
        () => repo.getRawBudgets(month: 5, year: 2026),
        throwsA(isA<BudgetLoadException>()),
      );
    });
  });

  group('Phase B & C - FinancialReportLoader integrity & deleted wallet resolution', () {
    final sampleTx = TransactionModel(
      id: 'tx_1',
      uid: uid,
      type: 'expense',
      category: 'Ăn uống',
      categoryIconCode: 1,
      amount: 150000,
      date: DateTime(2026, 5, 10, 12, 0),
      walletId: 'w_cash',
    );

    test('không âm thầm trả báo cáo rỗng khi chưa đăng nhập (unauthenticated)', () async {
      SessionManager.instance.end();
      final loader = FinancialReportLoader(
        transactions: _FakeTransactionRepository(),
        budgets: BudgetRepository.forTesting(
          dbProvider: () async => _FakeTableDbExecutor(),
        ),
        goals: _FakeGoalRepository(),
        wallets: WalletRepository.forTesting(
          dbProvider: () async => _FakeTableDbExecutor(),
        ),
      );

      await expectLater(
        () => loader.loadMonth(year: 2026, month: 5),
        throwsA(
          isA<BusinessException>().having(
            (e) => e.code,
            'code',
            BusinessErrorCode.unauthenticated,
          ),
        ),
      );
    });

    test('lan truyền lỗi tải ngân sách, ví, giao dịch, mục tiêu thay vì trả báo cáo thiếu dữ liệu', () async {
      // 1. Lỗi tải ngân sách
      final failingBudgetsLoader = FinancialReportLoader(
        transactions: _FakeTransactionRepository(items: [sampleTx]),
        budgets: BudgetRepository.forTesting(
          dbProvider: () async => _FakeTableDbExecutor(
            tableErrors: {'budgets': StateError('budgets table locked')},
          ),
        ),
        goals: _FakeGoalRepository(),
        wallets: WalletRepository.forTesting(
          dbProvider: () async => _FakeTableDbExecutor(
            tables: {
              'wallets': [_walletRow(id: 'w_cash', uid: uid)],
            },
          ),
        ),
      );
      await expectLater(
        () => failingBudgetsLoader.loadMonth(year: 2026, month: 5),
        throwsA(isA<BudgetLoadException>()),
      );

      // 2. Lỗi tải ví (không dùng _cachedWallets cũ để che giấu lỗi DB)
      final walletDb = _FakeTableDbExecutor(
        tables: {
          'wallets': [_walletRow(id: 'w_cash', uid: uid)],
        },
      );
      var failWalletsNow = false;
      final walletRepo = WalletRepository.forTesting(
        dbProvider: () async => failWalletsNow
            ? _FakeTableDbExecutor(
                tableErrors: {'wallets': StateError('wallets query failed')},
              )
            : walletDb,
      );
      // Nạp sẵn cache trước khi lỗi xảy ra
      expect(await walletRepo.getWallets(), hasLength(1));
      failWalletsNow = true;

      final failingWalletsLoader = FinancialReportLoader(
        transactions: _FakeTransactionRepository(items: [sampleTx]),
        budgets: BudgetRepository.forTesting(
          dbProvider: () async => _FakeTableDbExecutor(),
        ),
        goals: _FakeGoalRepository(),
        wallets: walletRepo,
      );
      await expectLater(
        () => failingWalletsLoader.loadMonth(year: 2026, month: 5),
        throwsA(isA<StateError>()),
      );

      // 3. Lỗi tải mục tiêu
      final failingGoalsLoader = FinancialReportLoader(
        transactions: _FakeTransactionRepository(items: [sampleTx]),
        budgets: BudgetRepository.forTesting(
          dbProvider: () async => _FakeTableDbExecutor(),
        ),
        goals: _FakeGoalRepository(errorToThrow: StateError('goals failed')),
        wallets: WalletRepository.forTesting(
          dbProvider: () async => walletDb,
        ),
      );
      await expectLater(
        () => failingGoalsLoader.loadMonth(year: 2026, month: 5),
        throwsA(isA<StateError>()),
      );

      // 4. Lỗi tải giao dịch
      final failingTxLoader = FinancialReportLoader(
        transactions: _FakeTransactionRepository(
          errorToThrow: StateError('transactions failed'),
        ),
        budgets: BudgetRepository.forTesting(
          dbProvider: () async => _FakeTableDbExecutor(),
        ),
        goals: _FakeGoalRepository(),
        wallets: WalletRepository.forTesting(
          dbProvider: () async => walletDb,
        ),
      );
      await expectLater(
        () => failingTxLoader.loadMonth(year: 2026, month: 5),
        throwsA(isA<StateError>()),
      );
    });

    test('xác minh được tiền tệ của ví đã xóa mềm còn trong SQLite và giữ đúng logic tiêu thụ ngân sách', () async {
      final txOnSoftDeletedVnd = TransactionModel(
        id: 'tx_del_w',
        uid: uid,
        type: 'expense',
        category: 'Ăn uống',
        categoryIconCode: 1,
        amount: 200000,
        date: DateTime(2026, 5, 12, 9, 0),
        walletId: 'w_old_deleted',
      );

      final db = _FakeTableDbExecutor(
        tables: {
          'wallets': [
            _walletRow(id: 'w_active', uid: uid, currency: 'VND', isDefault: 1),
            _walletRow(
              id: 'w_old_deleted',
              uid: uid,
              currency: 'VND',
              isDefault: 0,
              isDeleted: 1,
            ),
          ],
          'budgets': [
            _budgetRow(
              id: 'b_food',
              uid: uid,
              category: 'Ăn uống',
              limitAmount: 250000,
              month: 5,
              year: 2026,
            ),
          ],
        },
      );

      final loader = FinancialReportLoader(
        transactions: _FakeTransactionRepository(items: [txOnSoftDeletedVnd]),
        budgets: BudgetRepository.forTesting(dbProvider: () async => db),
        goals: _FakeGoalRepository(),
        wallets: WalletRepository.forTesting(dbProvider: () async => db),
      );

      final report = await loader.loadMonth(year: 2026, month: 5);
      expect(report.summary.totalExpense, 200000);
      expect(report.budgets.items.single.spent, 200000);
      expect(report.budgets.items.single.status, 'near');

      // Nếu ví đã xóa mềm là USD thì vẫn bị từ chối chuẩn xác.
      final usdDeletedDb = _FakeTableDbExecutor(
        tables: {
          'wallets': [
            _walletRow(
              id: 'w_old_deleted',
              uid: uid,
              currency: 'USD',
              isDeleted: 1,
            ),
          ],
        },
      );
      final usdLoader = FinancialReportLoader(
        transactions: _FakeTransactionRepository(items: [txOnSoftDeletedVnd]),
        budgets: BudgetRepository.forTesting(dbProvider: () async => usdDeletedDb),
        goals: _FakeGoalRepository(),
        wallets: WalletRepository.forTesting(dbProvider: () async => usdDeletedDb),
      );
      await expectLater(
        () => usdLoader.loadMonth(year: 2026, month: 5),
        throwsA(isA<UnsupportedError>()),
      );

      // Nếu ví đã mất hoàn toàn khỏi SQLite thì ném ReportCurrencyValidationException.
      final missingWalletDb = _FakeTableDbExecutor(
        tables: {
          'wallets': [
            _walletRow(id: 'w_active', uid: uid, currency: 'VND'),
          ],
        },
      );
      final missingLoader = FinancialReportLoader(
        transactions: _FakeTransactionRepository(items: [txOnSoftDeletedVnd]),
        budgets: BudgetRepository.forTesting(
          dbProvider: () async => missingWalletDb,
        ),
        goals: _FakeGoalRepository(),
        wallets: WalletRepository.forTesting(
          dbProvider: () async => missingWalletDb,
        ),
      );
      await expectLater(
        () => missingLoader.loadMonth(year: 2026, month: 5),
        throwsA(isA<ReportCurrencyValidationException>()),
      );
    });
  });
}
