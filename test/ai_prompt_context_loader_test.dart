import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/data/repositories/category_repository.dart';
import 'package:money_tracker_app/data/repositories/wallet_repository.dart';
import 'package:money_tracker_app/models/category_model.dart';
import 'package:money_tracker_app/services/ai_nlu/ai_prompt_context_loader.dart';

class _MutableWalletDb implements DatabaseExecutor {
  List<Map<String, Object?>> walletRows;

  _MutableWalletDb(this.walletRows);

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
    expect(table, equals('wallets'));
    final uid = whereArgs!.first as String;
    return walletRows
        .where(
          (r) =>
              r['uid'] == uid &&
              ((r['isDeleted'] as int? ?? 0) == 0),
        )
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCategoryRepository implements CategoryRepository {
  final bool shouldThrow;

  _FakeCategoryRepository({this.shouldThrow = false});

  @override
  Future<List<CategoryModel>> getExpenseCategories({
    bool includeAllOption = false,
  }) async {
    if (shouldThrow) throw StateError('category error');
    return [
      CategoryModel(
        id: 'default_Ăn uống',
        name: 'Ăn uống',
        iconCode: Icons.restaurant.codePoint,
        isIncome: false,
        group: 'Thiết yếu',
      ),
    ];
  }

  @override
  Future<List<CategoryModel>> getIncomeCategories() async {
    if (shouldThrow) throw StateError('category error');
    return [
      CategoryModel(
        id: 'income_Tiền lương',
        name: 'Tiền lương',
        iconCode: Icons.payments.codePoint,
        isIncome: true,
        group: 'Thu nhập',
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?> _wRow({
  required String id,
  required String uid,
  required String name,
  int isDefault = 0,
  int isDeleted = 0,
}) => {
  'id': id,
  'uid': uid,
  'name': name,
  'type': 'cash',
  'balance': 500000,
  'initialBalance': 500000,
  'currency': 'VND',
  'iconCode': Icons.account_balance_wallet.codePoint,
  'colorValue': 0xFF438883,
  'isDefault': isDefault,
  'createdAt': 1700000000000,
  'updatedAt': 1700000000000,
  'syncStatus': 'synced',
  'isDeleted': isDeleted,
};

void main() {
  final fixedNow = DateTime(2026, 12, 17, 10, 0);

  setUp(() {
    SessionManager.instance.end();
  });

  tearDown(() {
    SessionManager.instance.end();
  });

  group('Phase D - AiPromptContextLoader wallet & session freshness', () {
    test('nạp đầy đủ danh sách ví ngay ở lần gọi đầu tiên khi latestWallets còn rỗng', () async {
      SessionManager.instance.activate('user_A');
      final db = _MutableWalletDb([
        _wRow(id: 'w_cash', uid: 'user_A', name: 'Ví tiền mặt', isDefault: 1),
        _wRow(id: 'w_momo', uid: 'user_A', name: 'MoMo'),
      ]);
      final walletRepo = WalletRepository.forTesting(
        dbProvider: () async => db,
      );

      // Mô phỏng thời điểm khởi tạo sớm: cache đồng bộ chưa có dữ liệu.
      expect(walletRepo.latestWallets, isEmpty);

      final ctx = await AiPromptContextLoader.load(
        now: fixedNow,
        categoryRepository: _FakeCategoryRepository(),
        walletRepository: walletRepo,
      );

      expect(ctx.wallets.map((w) => w.id), ['w_cash', 'w_momo']);
      expect(ctx.wallets.firstWhere((w) => w.id == 'w_cash').isDefault, isTrue);
      expect(ctx.categories.map((c) => c.id), [
        'default_Ăn uống',
        'income_Tiền lương',
      ]);
    });

    test('cập nhật đúng danh sách ví khi thêm/xóa ví hoặc chuyển phiên người dùng', () async {
      SessionManager.instance.activate('user_A');
      final db = _MutableWalletDb([
        _wRow(id: 'w_cash', uid: 'user_A', name: 'Ví tiền mặt', isDefault: 1),
        _wRow(id: 'w_momo', uid: 'user_A', name: 'MoMo'),
        _wRow(id: 'w_b_bank', uid: 'user_B', name: 'Vietcombank B', isDefault: 1),
      ]);
      final walletRepo = WalletRepository.forTesting(
        dbProvider: () async => db,
      );
      final categoryRepo = _FakeCategoryRepository();

      final initialCtx = await AiPromptContextLoader.load(
        now: fixedNow,
        categoryRepository: categoryRepo,
        walletRepository: walletRepo,
      );
      expect(initialCtx.wallets.map((w) => w.id), ['w_cash', 'w_momo']);

      // Người dùng A thêm ví VCB làm mặc định và xóa mềm MoMo (cache chưa kịp refresh)
      db.walletRows = [
        _wRow(id: 'w_vcb', uid: 'user_A', name: 'Vietcombank', isDefault: 1),
        _wRow(id: 'w_cash', uid: 'user_A', name: 'Ví tiền mặt', isDefault: 0),
        _wRow(id: 'w_momo', uid: 'user_A', name: 'MoMo', isDeleted: 1),
        _wRow(id: 'w_b_bank', uid: 'user_B', name: 'Vietcombank B', isDefault: 1),
      ];

      final refreshedCtx = await AiPromptContextLoader.load(
        now: fixedNow,
        categoryRepository: categoryRepo,
        walletRepository: walletRepo,
      );
      expect(refreshedCtx.wallets.map((w) => w.id), ['w_vcb', 'w_cash']);
      expect(
        refreshedCtx.wallets.firstWhere((w) => w.id == 'w_vcb').isDefault,
        isTrue,
      );

      // Chuyển phiên sang user_B -> không rò rỉ cache ví của user_A
      SessionManager.instance.activate('user_B');
      final userBCtx = await AiPromptContextLoader.load(
        now: fixedNow,
        categoryRepository: categoryRepo,
        walletRepository: walletRepo,
      );
      expect(userBCtx.wallets.map((w) => w.id), ['w_b_bank']);

      // Đăng xuất -> danh sách ví rỗng
      SessionManager.instance.end();
      final signedOutCtx = await AiPromptContextLoader.load(
        now: fixedNow,
        categoryRepository: categoryRepo,
        walletRepository: walletRepo,
      );
      expect(signedOutCtx.wallets, isEmpty);
    });

    test('giữ nguyên cơ chế bắt lỗi trả về AiPromptContext.empty khi repository ném lỗi', () async {
      SessionManager.instance.activate('user_A');
      final walletRepo = WalletRepository.forTesting(
        dbProvider: () async => _MutableWalletDb([]),
      );

      final ctx = await AiPromptContextLoader.load(
        now: fixedNow,
        categoryRepository: _FakeCategoryRepository(shouldThrow: true),
        walletRepository: walletRepo,
      );

      expect(ctx.now, fixedNow);
      expect(ctx.categories, isEmpty);
      expect(ctx.wallets, isEmpty);
    });
  });
}
