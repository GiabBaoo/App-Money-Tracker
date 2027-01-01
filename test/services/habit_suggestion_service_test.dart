import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/core/theme/app_theme.dart';
import 'package:money_tracker_app/models/wallet_model.dart';
import 'package:money_tracker_app/modules/transaction/add_transaction_screen.dart';
import 'package:money_tracker_app/services/habit_suggestion_service.dart';

class _FakeHabitDatabaseExecutor implements DatabaseExecutor {
  final List<Map<String, Object?>> rows;
  int queryCount = 0;

  _FakeHabitDatabaseExecutor(this.rows);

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
    queryCount++;
    expect(table, equals('transactions'));
    final targetUid = whereArgs![0] as String;
    final sinceMs = whereArgs[1] as int;

    return rows.where((r) {
      if (r['uid'] != targetUid) return false;
      if ((r['isDeleted'] as int? ?? 0) == 1) return false;
      final source = r['source'] as String? ?? 'personal';
      if (source != 'personal') return false;
      final transferId = r['transferId'] as String?;
      if (transferId != null && transferId.isNotEmpty) return false;
      final goalId = r['goalId'] as String?;
      if (goalId != null && goalId.isNotEmpty) return false;
      final dateMs = r['date'] as int? ?? 0;
      return dateMs >= sinceMs;
    }).toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?> _txRow({
  required String uid,
  String type = 'expense',
  required String category,
  int categoryIconCode = 0xe532,
  required int amount,
  required DateTime dateTime,
  required String description,
  String walletId = 'w_cash',
  int isDeleted = 0,
  String source = 'personal',
  String? transferId,
  String? goalId,
}) {
  final dayOnly = DateTime(dateTime.year, dateTime.month, dateTime.day);
  final hh = dateTime.hour.toString().padLeft(2, '0');
  final mm = dateTime.minute.toString().padLeft(2, '0');
  return {
    'uid': uid,
    'type': type,
    'category': category,
    'categoryIconCode': categoryIconCode,
    'amount': amount,
    'date': dayOnly.millisecondsSinceEpoch,
    'time': '$hh:$mm',
    'description': description,
    'walletId': walletId,
    'createdAt': dateTime.millisecondsSinceEpoch,
    'isDeleted': isDeleted,
    'source': source,
    'transferId': transferId,
    'goalId': goalId,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const testUid = 'uid_habit_tester_01';
  final fixedNow = DateTime(2026, 12, 17, 8, 0); // 08:00 sáng

  setUp(() {
    SessionManager.instance.activate(testUid);
    HabitSuggestionService.debugOverride = null;
  });

  tearDown(() {
    HabitSuggestionService.debugOverride = null;
    SessionManager.instance.end();
  });

  group('HabitSuggestionService - SQLite 60-day & Scoring', () {
    test(
      '1. Lọc đúng cửa sổ 60 ngày, uid hiện tại, bỏ qua isDeleted, chuyển ví và tiết kiệm',
      () async {
        final db = _FakeHabitDatabaseExecutor([
          // Ngoài 60 ngày (61 ngày trước) -> bị loại
          _txRow(
            uid: testUid,
            category: 'Ăn uống',
            amount: 35000,
            dateTime: fixedNow.subtract(const Duration(days: 61)),
            description: 'Phở bò cũ',
          ),
          // Khác UID -> bị loại
          _txRow(
            uid: 'other_user_uid',
            category: 'Ăn uống',
            amount: 40000,
            dateTime: fixedNow.subtract(const Duration(days: 2)),
            description: 'Phở bò người khác',
          ),
          // Soft-deleted -> bị loại
          _txRow(
            uid: testUid,
            category: 'Ăn uống',
            amount: 45000,
            dateTime: fixedNow.subtract(const Duration(days: 1)),
            description: 'Phở bò đã xoá',
            isDeleted: 1,
          ),
          // Giao dịch chuyển ví -> bị loại
          _txRow(
            uid: testUid,
            category: 'Chuyển tiền',
            amount: 500000,
            dateTime: fixedNow.subtract(const Duration(days: 1)),
            description: 'Chuyển khoản nội bộ',
            transferId: 'tr_01',
          ),
          // Hợp lệ trong 60 ngày (2 lần)
          _txRow(
            uid: testUid,
            category: 'Ăn uống',
            amount: 50000,
            dateTime: fixedNow.subtract(const Duration(days: 5)),
            description: 'Phở bò tái nạm',
            walletId: 'w_momo',
          ),
          _txRow(
            uid: testUid,
            category: 'Ăn uống',
            amount: 50000,
            dateTime: fixedNow.subtract(const Duration(days: 2)),
            description: 'Phở bò tái nạm',
            walletId: 'w_momo',
          ),
        ]);

        final service = HabitSuggestionService.forTesting(
          dbProvider: () async => db,
          clock: () => fixedNow,
        );

        expect(await service.suggestByNote('pho bo cu'), isNull);
        expect(await service.suggestByNote('pho bo nguoi khac'), isNull);
        expect(await service.suggestByNote('pho bo da xoa'), isNull);
        expect(await service.suggestByNote('chuyen khoan'), isNull);

        final valid = await service.suggestByNote('pho bo');
        expect(valid, isNotNull);
        expect(valid!.suggestedNote, equals('Phở bò tái nạm'));
        expect(valid.walletId, equals('w_momo'));
        expect(valid.autoFillAmount, equals(50000));
      },
    );

    test(
      '2. Khớp tiếng Việt không dấu & ưu tiên khung giờ ±2 tiếng (kể cả qua nửa đêm)',
      () async {
        final db = _FakeHabitDatabaseExecutor([
          // Cà phê sáng lúc 07:45 (3 lần)
          for (int d = 1; d <= 3; d++)
            _txRow(
              uid: testUid,
              category: 'Ăn uống',
              amount: 30000,
              dateTime: DateTime(2026, 12, 17 - d, 7, 45),
              description: 'Cà phê sáng',
              walletId: 'w_cash',
            ),
          // Cà phê chiều lúc 15:30 (3 lần cùng tần suất & ngày)
          for (int d = 1; d <= 3; d++)
            _txRow(
              uid: testUid,
              category: 'Ăn uống',
              amount: 55000,
              dateTime: DateTime(2026, 12, 17 - d, 15, 30),
              description: 'Cà phê chiều khách hàng',
              walletId: 'w_bank',
            ),
        ]);

        final service = HabitSuggestionService.forTesting(
          dbProvider: () async => db,
          clock: () => fixedNow,
        );

        // Lúc 08:15 sáng -> ưu tiên "Cà phê sáng" (ví tiền mặt, 30k)
        final morning = await service.suggestByNote(
          'ca phe',
          currentTime: const TimeOfDay(hour: 8, minute: 15),
        );
        expect(morning, isNotNull);
        expect(morning!.suggestedNote, equals('Cà phê sáng'));
        expect(morning.walletId, equals('w_cash'));
        expect(morning.autoFillAmount, equals(30000));

        // Lúc 15:00 chiều -> ưu tiên "Cà phê chiều khách hàng" (ví ngân hàng, 55k)
        final afternoon = await service.suggestByNote(
          'ca phe',
          currentTime: const TimeOfDay(hour: 15, minute: 0),
        );
        expect(afternoon, isNotNull);
        expect(afternoon!.suggestedNote, equals('Cà phê chiều khách hàng'));
        expect(afternoon.walletId, equals('w_bank'));
        expect(afternoon.autoFillAmount, equals(55000));

        // Kiểm tra khoảng cách giờ vòng tròn qua nửa đêm (23:30 <-> 00:45 = 1.25h <= 2h)
        expect(HabitSuggestionService.circularHourDiff(23.5, 0.75), closeTo(1.25, 1e-6));
      },
    );

    test(
      '3. Độ biến động số tiền: >=70% tự điền cố định vs <70% trả về 2-3 chip phổ biến',
      () async {
        final db = _FakeHabitDatabaseExecutor([
          // Cụm 1: Tiền gửi xe (4/5 = 80% là 5.000đ -> cố định)
          for (int d = 1; d <= 4; d++)
            _txRow(
              uid: testUid,
              category: 'Di chuyển',
              amount: 5000,
              dateTime: fixedNow.subtract(Duration(days: d)),
              description: 'Gửi xe công ty',
            ),
          _txRow(
            uid: testUid,
            category: 'Di chuyển',
            amount: 10000,
            dateTime: fixedNow.subtract(const Duration(days: 6)),
            description: 'Gửi xe công ty',
          ),

          // Cụm 2: Đổ xăng (2 lần 50k, 2 lần 70k, 1 lần 60k, 1 lần 40k -> max 33% < 70%)
          _txRow(
            uid: testUid,
            category: 'Di chuyển',
            amount: 50000,
            dateTime: fixedNow.subtract(const Duration(days: 1)),
            description: 'Đổ xăng xe máy',
          ),
          _txRow(
            uid: testUid,
            category: 'Di chuyển',
            amount: 50000,
            dateTime: fixedNow.subtract(const Duration(days: 5)),
            description: 'Đổ xăng xe máy',
          ),
          _txRow(
            uid: testUid,
            category: 'Di chuyển',
            amount: 70000,
            dateTime: fixedNow.subtract(const Duration(days: 2)),
            description: 'Đổ xăng xe máy',
          ),
          _txRow(
            uid: testUid,
            category: 'Di chuyển',
            amount: 70000,
            dateTime: fixedNow.subtract(const Duration(days: 8)),
            description: 'Đổ xăng xe máy',
          ),
          _txRow(
            uid: testUid,
            category: 'Di chuyển',
            amount: 60000,
            dateTime: fixedNow.subtract(const Duration(days: 3)),
            description: 'Đổ xăng xe máy',
          ),
          _txRow(
            uid: testUid,
            category: 'Di chuyển',
            amount: 40000,
            dateTime: fixedNow.subtract(const Duration(days: 12)),
            description: 'Đổ xăng xe máy',
          ),
        ]);

        final service = HabitSuggestionService.forTesting(
          dbProvider: () async => db,
          clock: () => fixedNow,
        );

        final fixedRes = await service.suggestByNote('gui xe');
        expect(fixedRes, isNotNull);
        expect(fixedRes!.categoryId, equals('Di chuyển'));
        expect(fixedRes.autoFillAmount, equals(5000));
        expect(fixedRes.popularAmounts, isEmpty);

        final volatileRes = await service.suggestByNote('do xang');
        expect(volatileRes, isNotNull);
        expect(volatileRes!.categoryId, equals('Di chuyển'));
        expect(volatileRes.autoFillAmount, isNull);
        expect(volatileRes.popularAmounts.length, equals(3));
        expect(volatileRes.popularAmounts, equals([50000.0, 70000.0, 60000.0]));
      },
    );
  });

  group('AddTransactionScreen - Debounce 250ms & Dirty-field Protection', () {
    final walletCash = WalletModel(
      id: 'w_cash',
      uid: testUid,
      name: 'Tiền mặt',
      type: 'cash',
      balance: 1000000,
      iconCode: Icons.payments_outlined.codePoint,
      colorValue: 0xFF10B981,
      isDefault: true,
    );
    final walletMomo = WalletModel(
      id: 'w_momo',
      uid: testUid,
      name: 'Ví MoMo',
      type: 'ewallet',
      balance: 2000000,
      iconCode: Icons.account_balance_wallet_outlined.codePoint,
      colorValue: 0xFFD946EF,
      isDefault: false,
    );

    testWidgets(
      '4. Debounce 250ms tự điền đầy đủ (type, category, wallet, fixed amount) và gợi ý chip note',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final db = _FakeHabitDatabaseExecutor([
          for (int d = 1; d <= 3; d++)
            _txRow(
              uid: testUid,
              type: 'income',
              category: 'Tiền thưởng',
              amount: 500000,
              dateTime: fixedNow.subtract(Duration(days: d)),
              description: 'Thưởng dự án freelance',
              walletId: 'w_momo',
            ),
        ]);
        HabitSuggestionService.debugOverride = HabitSuggestionService.forTesting(
          dbProvider: () async => db,
          clock: () => fixedNow,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              home: AddTransactionScreen(
                debugInitialWallets: [walletCash, walletMomo],
              ),
            ),
          ),
        );
        await tester.pump();

        // Gõ không dấu vào ô ghi chú
        await tester.enterText(find.byType(TextField), 'thuong du an');

        // Trước 250ms (mới 150ms) -> chưa tự điền
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('500.000đ'), findsNothing);
        expect(find.text('Ví MoMo'), findsNothing);

        // Đủ 250ms -> tự chuyển sang Thu nhập, danh mục Tiền thưởng, Ví MoMo, số tiền 500.000đ & chip ghi chú đầy đủ
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump();

        expect(find.text('500.000đ'), findsOneWidget);
        expect(find.text('Ví MoMo'), findsOneWidget);
        expect(find.text('Thưởng dự án freelance'), findsOneWidget);
      },
    );

    testWidgets(
      '5. Dirty-field tracking: Không bao giờ ghi đè Category, Wallet, Amount mà user đã chỉnh tay',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final db = _FakeHabitDatabaseExecutor([
          for (int d = 1; d <= 3; d++)
            _txRow(
              uid: testUid,
              type: 'expense',
              category: 'Di chuyển',
              amount: 45000,
              dateTime: fixedNow.subtract(Duration(days: d)),
              description: 'Đặt xe Grab đi làm',
              walletId: 'w_momo',
            ),
        ]);
        HabitSuggestionService.debugOverride = HabitSuggestionService.forTesting(
          dbProvider: () async => db,
          clock: () => fixedNow,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              home: AddTransactionScreen(
                debugInitialWallets: [walletCash, walletMomo],
              ),
            ),
          ),
        );
        await tester.pump();

        // 1) User tự bấm số tiền 99.000đ trên FintechKeypad -> isAmountManuallySet = true
        await tester.tap(find.text('9'));
        await tester.pump();
        await tester.tap(find.text('9'));
        await tester.pump();
        await tester.tap(find.text('.000'));
        await tester.pump();
        expect(find.text('99.000đ'), findsOneWidget);

        // 2) User tự chọn danh mục 'Mua sắm' -> isCategoryManuallySet = true
        await tester.tap(find.text('Mua sắm'));
        await tester.pump();

        // 3) User tự chọn ví 'Tiền mặt' trong bottom sheet -> isWalletManuallySet = true
        await tester.tap(find.text('Tiền mặt'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Tiền mặt').last);
        await tester.pumpAndSettle();

        // 4) User gõ ghi chú khớp 100% thói quen Grab (vốn có category 'Di chuyển', ví 'Ví MoMo', số tiền 45.000đ)
        await tester.enterText(find.byType(TextField), 'dat xe grab');
        await tester.pump(const Duration(milliseconds: 260));
        await tester.pump();

        // Số tiền 99.000đ và Ví Tiền mặt của user được bảo toàn tuyệt đối, không bị ghi đè thành 45.000đ / Ví MoMo
        expect(find.text('99.000đ'), findsOneWidget);
        expect(find.text('45.000đ'), findsNothing);
        expect(find.text('Tiền mặt'), findsOneWidget);
        expect(find.text('Ví MoMo'), findsNothing);
        // Chip gợi ý hoàn tất ghi chú vẫn hoạt động bình thường
        expect(find.text('Đặt xe Grab đi làm'), findsOneWidget);
      },
    );

    testWidgets(
      '6. Số tiền biến động (<70%): không tự điền số tiền, hiển thị 2-3 chip phổ biến để bấm chọn',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final db = _FakeHabitDatabaseExecutor([
          _txRow(
            uid: testUid,
            category: 'Ăn uống',
            amount: 35000,
            dateTime: fixedNow.subtract(const Duration(days: 1)),
            description: 'Bún bò Huế',
            walletId: 'w_cash',
          ),
          _txRow(
            uid: testUid,
            category: 'Ăn uống',
            amount: 45000,
            dateTime: fixedNow.subtract(const Duration(days: 2)),
            description: 'Bún bò Huế',
            walletId: 'w_cash',
          ),
          _txRow(
            uid: testUid,
            category: 'Ăn uống',
            amount: 55000,
            dateTime: fixedNow.subtract(const Duration(days: 3)),
            description: 'Bún bò Huế',
            walletId: 'w_cash',
          ),
        ]);
        HabitSuggestionService.debugOverride = HabitSuggestionService.forTesting(
          dbProvider: () async => db,
          clock: () => fixedNow,
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              home: AddTransactionScreen(
                debugInitialWallets: [walletCash, walletMomo],
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.enterText(find.byType(TextField), 'bun bo');
        await tester.pump(const Duration(milliseconds: 260));
        await tester.pump();

        // Số tiền chính vẫn là 0đ (không tự điền bừa), hiện đủ 3 chip mức tiền phổ biến
        expect(find.text('0đ'), findsOneWidget);
        expect(find.text('35.000đ'), findsOneWidget);
        expect(find.text('45.000đ'), findsOneWidget);
        expect(find.text('55.000đ'), findsOneWidget);

        // User bấm chọn chip 45.000đ -> điền vào Hero Amount Card
        await tester.tap(find.text('45.000đ'));
        await tester.pump();
        expect(find.text('0đ'), findsNothing);
        expect(find.text('45.000đ'), findsNWidgets(2)); // 1 trên Hero Card + 1 trên Chip đang chọn
      },
    );
  });
}
