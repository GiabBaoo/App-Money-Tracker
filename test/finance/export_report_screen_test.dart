import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:money_tracker_app/core/errors/business_exception.dart';
import 'package:money_tracker_app/core/session/session_manager.dart';
import 'package:money_tracker_app/core/theme/app_theme.dart';
import 'package:money_tracker_app/data/repositories/budget_repository.dart';
import 'package:money_tracker_app/data/repositories/goal_repository.dart';
import 'package:money_tracker_app/data/repositories/transaction_repository.dart';
import 'package:money_tracker_app/data/repositories/wallet_repository.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/modules/home/export_report_screen.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';
import 'package:money_tracker_app/services/financial_report_loader.dart';
import 'package:money_tracker_app/services/language_service.dart';
import 'package:money_tracker_app/services/report_export_service.dart';
import 'package:money_tracker_app/widgets/mono_bottom_sheet.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';

class _BlockingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Export UI canonical PDF flow must not touch network.');
  }
}

class _FakeReportLoader implements FinancialReportLoader {
  final Future<FinancialReport> Function(
    DateTime start,
    DateTime end,
    DateTime? now,
  ) onLoadRange;

  int loadRangeCalls = 0;
  DateTime? lastStart;
  DateTime? lastEnd;
  DateTime? lastNow;

  _FakeReportLoader(this.onLoadRange);

  @override
  Future<FinancialReport> loadRange({
    required DateTime start,
    required DateTime end,
    DateTime? now,
  }) {
    loadRangeCalls++;
    lastStart = start;
    lastEnd = end;
    lastNow = now;
    return onLoadRange(start, end, now);
  }

  @override
  Future<FinancialReport> loadMonth({int? year, int? month}) {
    throw UnimplementedError('UI should call loadRange for selected period.');
  }
}

class _SpyReportExportService extends ReportExportService {
  int legacyFetchCalls = 0;
  int legacyPdfCalls = 0;
  int legacyExcelCalls = 0;
  int canonicalPdfCalls = 0;
  int canonicalExcelCalls = 0;
  int canonicalCsvCalls = 0;
  int canonicalJsonCalls = 0;
  final List<FinancialReport> seenReports = [];
  Object? pdfError;
  Uint8List? prebuiltPdfBytes;

  @override
  Future<List<TransactionModel>> fetchTransactions({
    required DateTimeRange range,
  }) {
    legacyFetchCalls++;
    throw StateError('Legacy fetchTransactions must not be called.');
  }

  @override
  Future<Uint8List> buildPdfBytes({
    required List<TransactionModel> transactions,
    required DateTimeRange range,
  }) {
    legacyPdfCalls++;
    throw StateError('Legacy buildPdfBytes must not be called.');
  }

  @override
  Future<Uint8List> buildExcelBytes({
    required List<TransactionModel> transactions,
    required DateTimeRange range,
  }) {
    legacyExcelCalls++;
    throw StateError('Legacy buildExcelBytes must not be called.');
  }

  @override
  Future<Uint8List> buildReportPdfBytes(
    FinancialReport report, {
    String? locale,
    AssetBundle? assetBundle,
  }) {
    canonicalPdfCalls++;
    seenReports.add(report);
    if (pdfError != null) {
      return Future<Uint8List>.error(pdfError!);
    }
    if (prebuiltPdfBytes != null) {
      return Future<Uint8List>.value(prebuiltPdfBytes!);
    }
    return super.buildReportPdfBytes(
      report,
      locale: locale,
      assetBundle: assetBundle,
    );
  }

  @override
  Uint8List buildReportExcelBytes(FinancialReport report) {
    canonicalExcelCalls++;
    seenReports.add(report);
    return super.buildReportExcelBytes(report);
  }

  @override
  Uint8List buildCsvBytes(FinancialReport report) {
    canonicalCsvCalls++;
    seenReports.add(report);
    return super.buildCsvBytes(report);
  }

  @override
  Uint8List buildJsonBytes(FinancialReport report) {
    canonicalJsonCalls++;
    seenReports.add(report);
    return super.buildJsonBytes(report);
  }
}

class _FakeTableDb implements DatabaseExecutor {
  final Map<String, List<Map<String, Object?>>> tables;
  int budgetQueryCount = 0;

  _FakeTableDb(this.tables);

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
    if (table == 'budgets') budgetQueryCount++;
    final rows = tables[table] ?? const [];
    final uid = whereArgs?.first?.toString();
    final filterDeleted = where != null && where.contains('isDeleted = 0');
    return rows.where((r) {
      if (uid != null && r['uid'] != uid) return false;
      if (filterDeleted && (r['isDeleted'] as int? ?? 0) == 1) return false;
      if (table == 'budgets' && whereArgs != null && whereArgs.length >= 3) {
        return r['month'] == whereArgs[1] && r['year'] == whereArgs[2];
      }
      return true;
    }).toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTxRepo implements TransactionRepository {
  final List<TransactionModel> items;
  DateTime? lastStart;
  DateTime? lastEnd;

  _FakeTxRepo(this.items);

  @override
  Future<List<TransactionModel>> getTransactionsByDateRange({
    required DateTime startDate,
    required DateTime endDate,
    String? type,
    bool includeDeleted = false,
  }) async {
    lastStart = startDate;
    lastEnd = endDate;
    return items
        .where((t) => !t.date.isBefore(startDate) && !t.date.isAfter(endDate))
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeGoalRepo implements GoalRepository {
  @override
  Future<List<GoalModel>> getAllGoals() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

FinancialReport _sampleReport({
  required DateTime start,
  required DateTime end,
  required DateTime now,
  bool empty = false,
}) {
  final txs = empty
      ? const <TransactionModel>[]
      : [
          TransactionModel(
            id: 'inc_1',
            uid: 'u_test',
            type: 'income',
            category: 'Tiền lương',
            categoryIconCode: 0,
            amount: 15000000,
            date: DateTime(start.year, start.month, start.day, 9, 0),
            walletId: 'w_vnd',
          ),
          TransactionModel(
            id: 'exp_1',
            uid: 'u_test',
            type: 'expense',
            category: 'Ăn uống',
            categoryIconCode: 0,
            amount: 250000,
            date: DateTime(start.year, start.month, start.day, 12, 0),
            walletId: 'w_vnd',
          ),
          // Giao dịch quỹ nhóm được giữ theo đúng hành vi StatisticsScreen.
          TransactionModel(
            id: 'grp_1',
            uid: 'u_test',
            type: 'expense',
            category: 'Quỹ nhóm',
            categoryIconCode: 0,
            amount: 350000,
            date: DateTime(start.year, start.month, start.day, 18, 0),
            source: 'fund',
            groupId: 'grp_alpha',
            walletId: 'w_vnd',
          ),
        ];

  return FinancialReportBuilder.build(
    transactions: txs,
    start: DateTime(start.year, start.month, start.day),
    end: DateTime(end.year, end.month, end.day, 23, 59, 59, 999),
    budgets: empty
        ? const []
        : [
            BudgetModel(
              id: 'b_food',
              uid: 'u_test',
              category: 'Ăn uống',
              limitAmount: 500000,
              month: start.month,
              year: start.year,
            ),
          ],
    walletCurrencies: const {'w_vnd': 'VND'},
    now: now,
  );
}

Widget _wrapScreen(Widget child, {ThemeData? theme}) {
  return LanguageScope(
    service: LanguageService.instance,
    child: MaterialApp(
      theme: theme ?? AppTheme.lightTheme,
      home: child,
    ),
  );
}

void _expectSingleBottomSheetWithSingleHandle(WidgetTester tester) {
  final sheetFinder = find.byType(BottomSheet);
  expect(sheetFinder, findsOneWidget);
  final sheetWidget = tester.widget<BottomSheet>(sheetFinder);
  expect(sheetWidget.showDragHandle, isFalse);

  expect(find.byKey(const Key('mono_bottom_sheet_drag_handle')), findsOneWidget);

  // Đếm mọi widget drag handle dạng viên thuốc kích thước 38x4.5 đang render trong cây.
  final pillHandles = find.byWidgetPredicate((widget) {
    if (widget is Container) {
      final constraints = widget.constraints;
      return constraints != null &&
          constraints.minWidth == 38 &&
          constraints.maxWidth == 38 &&
          constraints.minHeight == 4.5 &&
          constraints.maxHeight == 4.5;
    }
    return false;
  });
  expect(pillHandles, findsOneWidget);

  // Đảm bảo vẫn giữ SafeArea bên trong MonoBottomSheetContainer.
  expect(
    find.descendant(
      of: find.byType(MonoBottomSheetContainer),
      matching: find.byType(SafeArea),
    ),
    findsOneWidget,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fixedNow = DateTime(2026, 5, 15, 10, 30);

  group('Phase 3.5 - FinancialReportLoader.loadRange & ReportExportService canonical orchestration', () {
    setUp(() {
      SessionManager.instance.activate('u_range_test');
    });

    tearDown(() {
      SessionManager.instance.end();
    });

    test('loadRange hỗ trợ tháng trọn vẹn, tháng chưa kết thúc và khoảng nhiều tháng', () async {
      final db = _FakeTableDb({
        'wallets': [
          {
            'id': 'w_vnd',
            'uid': 'u_range_test',
            'name': 'Tiền mặt',
            'type': 'cash',
            'balance': 1000000,
            'initialBalance': 1000000,
            'currency': 'VND',
            'iconCode': 0,
            'colorValue': 0xFF438883,
            'isDefault': 1,
            'createdAt': 1700000000000,
            'updatedAt': 1700000000000,
            'syncStatus': 'synced',
            'isDeleted': 0,
          },
        ],
        'budgets': [
          {
            'id': 'b1',
            'uid': 'u_range_test',
            'category': 'Ăn uống',
            'categoryIconCode': 0,
            'limitAmount': 1000000,
            'period': 'monthly',
            'month': 5,
            'year': 2026,
            'createdAt': 1700000000000,
            'updatedAt': 1700000000000,
            'syncStatus': 'synced',
            'isDeleted': 0,
          },
        ],
      });
      final txRepo = _FakeTxRepo([
        TransactionModel(
          id: 'tx_apr',
          uid: 'u_range_test',
          type: 'expense',
          category: 'Ăn uống',
          categoryIconCode: 0,
          amount: 100000,
          date: DateTime(2026, 4, 20, 12, 0),
          walletId: 'w_vnd',
        ),
        TransactionModel(
          id: 'tx_may',
          uid: 'u_range_test',
          type: 'expense',
          category: 'Ăn uống',
          categoryIconCode: 0,
          amount: 200000,
          date: DateTime(2026, 5, 10, 12, 0),
          walletId: 'w_vnd',
        ),
      ]);
      final loader = FinancialReportLoader(
        transactions: txRepo,
        budgets: BudgetRepository.forTesting(dbProvider: () async => db),
        goals: _FakeGoalRepo(),
        wallets: WalletRepository.forTesting(dbProvider: () async => db),
      );

      // 1. Tháng trọn vẹn (so với tháng 4 trọn vẹn)
      final fullMonth = await loader.loadRange(
        start: DateTime(2026, 5, 1),
        end: DateTime(2026, 5, 31),
        now: DateTime(2026, 6, 1),
      );
      expect(txRepo.lastStart, DateTime(2026, 4, 1));
      expect(fullMonth.summary.totalExpense, 200000);
      expect(fullMonth.summary.expenseChangePct, closeTo(100.0, 1e-6));
      expect(fullMonth.budgets.items, hasLength(1));

      // 2. Tháng chưa kết thúc (vd "Tháng này"): giữ budgets tháng 5
      final partialMonth = await loader.loadRange(
        start: DateTime(2026, 5, 1),
        end: fixedNow,
        now: fixedNow,
      );
      expect(partialMonth.metadata.periodStart, DateTime(2026, 5, 1));
      expect(partialMonth.metadata.periodEnd.day, 15);
      expect(partialMonth.budgets.items, hasLength(1));

      // 3. Khoảng nhiều tháng (vd "3 tháng qua"): không ép về 1 tháng, không query budgets tháng đơn lẻ
      final beforeMulti = db.budgetQueryCount;
      final multiMonth = await loader.loadRange(
        start: DateTime(2026, 3, 1),
        end: DateTime(2026, 5, 15),
        now: fixedNow,
      );
      expect(db.budgetQueryCount, equals(beforeMulti));
      expect(multiMonth.summary.totalExpense, 300000);
      expect(multiMonth.budgets.items, isEmpty);
    });

    test('buildReportBytes xuất cả 4 định dạng từ CÙNG một FinancialReport với đúng extension và MIME type', () async {
      final service = ReportExportService();
      final report = _sampleReport(
        start: DateTime(2026, 5, 1),
        end: DateTime(2026, 5, 15),
        now: fixedNow,
      );

      final pdfBytes = await HttpOverrides.runZoned(
        () => service.buildReportBytes(
          report,
          format: ReportExportFormat.pdf,
          locale: 'vi',
        ),
        createHttpClient: (ctx) => _BlockingHttpOverrides().createHttpClient(ctx),
      );
      final excelBytes = await service.buildReportBytes(
        report,
        format: ReportExportFormat.excel,
      );
      final csvBytes = await service.buildReportBytes(
        report,
        format: ReportExportFormat.csv,
      );
      final jsonBytes = await service.buildReportBytes(
        report,
        format: ReportExportFormat.json,
      );

      // PDF signature
      expect(ascii.decode(pdfBytes.sublist(0, 5)), '%PDF-');
      // XLSX zip signature
      expect(excelBytes.take(4).toList(), [0x50, 0x4B, 0x03, 0x04]);
      // CSV UTF-8 BOM + matches canonical string
      expect(csvBytes.take(3).toList(), ReportExportService.utf8Bom);
      expect(csvBytes, equals(service.buildCsvBytes(report)));
      // JSON matches canonical schema & dataVersion
      final parsedJson = jsonDecode(utf8.decode(jsonBytes)) as Map<String, dynamic>;
      expect(parsedJson['metadata']['schemaVersion'], kFinancialReportSchemaVersion);
      expect(parsedJson['metadata']['dataVersion'], report.metadata.dataVersion);
      expect(parsedJson['summary']['totalExpense'], 600000);

      // Filenames & MIME types
      final names = ReportExportFormat.values
          .map(
            (f) => service.buildCanonicalFileName(
              format: f,
              start: report.metadata.periodStart,
              end: report.metadata.periodEnd,
            ),
          )
          .toList();
      expect(names, [
        'report_01_05_2026_to_15_05_2026.pdf',
        'report_01_05_2026_to_15_05_2026.xlsx',
        'report_01_05_2026_to_15_05_2026.csv',
        'report_01_05_2026_to_15_05_2026.json',
      ]);
      expect(ReportExportFormat.pdf.mimeTypeString, 'application/pdf');
      expect(
        ReportExportFormat.excel.mimeTypeString,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
      expect(ReportExportFormat.csv.mimeTypeString, 'text/csv');
      expect(ReportExportFormat.json.mimeTypeString, 'application/json');
    });
  });

  group('Phase 3.5 - ExportReportScreen widget tests', () {
    testWidgets('hiển thị đủ 4 định dạng, vừa màn hình nhỏ và cập nhật tên file theo kỳ chọn', (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final loader = _FakeReportLoader(
        (start, end, now) async => _sampleReport(
          start: start,
          end: end,
          now: now ?? fixedNow,
        ),
      );

      await tester.pumpWidget(
        _wrapScreen(
          ExportReportScreen(
            reportLoader: loader,
            exportService: _SpyReportExportService(),
            nowProvider: () => fixedNow,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('export_format_pdf')), findsOneWidget);
      expect(find.byKey(const Key('export_format_xlsx')), findsOneWidget);
      expect(find.byKey(const Key('export_format_csv')), findsOneWidget);
      expect(find.byKey(const Key('export_format_json')), findsOneWidget);
      expect(find.textContaining('01/05/2026 - 15/05/2026'), findsOneWidget);
      expect(find.textContaining('report_01_05_2026_to_15_05_2026.pdf'), findsOneWidget);

      // Chuyển sang CSV cập nhật ngay tên file dự kiến.
      await tester.tap(find.byKey(const Key('export_format_csv')));
      await tester.pumpAndSettle();
      expect(find.textContaining('report_01_05_2026_to_15_05_2026.csv'), findsOneWidget);

      // Đổi kỳ sang "Tháng trước" cập nhật đúng ngày & tên file.
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tháng trước').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('01/04/2026 - 30/04/2026'), findsOneWidget);
      expect(find.textContaining('report_01_04_2026_to_30_04_2026.csv'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('xuất PDF/Excel/CSV/JSON chỉ load FinancialReport 1 lần mỗi lượt và gọi đúng canonical API', (tester) async {
      final spy = _SpyReportExportService();
      final savedRecords = <({String fileName, ReportExportFormat format, Uint8List bytes})>[];
      final sharedRecords = <({String? mimeType, String? name})>[];
      final loader = _FakeReportLoader(
        (start, end, now) async => _sampleReport(
          start: start,
          end: end,
          now: now ?? fixedNow,
        ),
      );

      await tester.pumpWidget(
        _wrapScreen(
          ExportReportScreen(
            reportLoader: loader,
            exportService: spy,
            nowProvider: () => fixedNow,
            saveFileHandler: ({required bytes, required fileName, required format}) async {
              savedRecords.add((fileName: fileName, format: format, bytes: bytes));
              return '/mock/Download/$fileName';
            },
            saveTempFileHandler: ({required bytes, required fileName}) async {
              return File('/tmp/$fileName');
            },
            shareFileHandler: ({required file, required text}) async {
              sharedRecords.add((mimeType: file.mimeType, name: file.name));
              return const ShareResult('', ShareResultStatus.dismissed);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Sinh bytes PDF thật (offline Noto Sans) trong runAsync để tránh deadlock giữa
      // FakeAsync của testWidgets và I/O asset bundle / nén PDF của package:pdf.
      final realReport = _sampleReport(
        start: DateTime(2026, 5, 1),
        end: fixedNow,
        now: fixedNow,
      );
      spy.prebuiltPdfBytes = await tester.runAsync(
        () => HttpOverrides.runZoned(
          () => ReportExportService().buildReportPdfBytes(
            realReport,
            locale: 'vi',
          ),
          createHttpClient: (ctx) =>
              _BlockingHttpOverrides().createHttpClient(ctx),
        ),
      );

      // 1. Export PDF (không gọi legacy buildPdfBytes, không chạm mạng)
      await tester.ensureVisible(
        find.byKey(const Key('export_report_submit_button')),
      );
      await tester.tap(find.byKey(const Key('export_report_submit_button')));
      await tester.pumpAndSettle();

      expect(loader.loadRangeCalls, 1);
      expect(loader.lastStart, DateTime(2026, 5, 1));
      expect(loader.lastEnd, fixedNow);
      expect(spy.canonicalPdfCalls, 1);
      expect(spy.legacyPdfCalls, 0);
      expect(spy.legacyFetchCalls, 0);
      expect(savedRecords.last.fileName, 'report_01_05_2026_to_15_05_2026.pdf');
      expect(savedRecords.last.format, ReportExportFormat.pdf);
      expect(ascii.decode(savedRecords.last.bytes.sublist(0, 5)), '%PDF-');
      expect(find.text('Mở/Xem trước PDF'), findsOneWidget);
      _expectSingleBottomSheetWithSingleHandle(tester);

      // Tap chia sẻ bị hủy -> hiện thông báo info hủy, truyền đúng MIME type
      await tester.tap(find.text('Chia sẻ file'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(sharedRecords.last.mimeType, 'application/pdf');
      expect(
        sharedRecords.last.name,
        endsWith('report_01_05_2026_to_15_05_2026.pdf'),
      );
      expect(find.text('Đã hủy chia sẻ tệp.'), findsOneWidget);

      // Đóng bottom sheet bằng Back button (maybePop)
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);

      // 2. Export Excel, CSV, JSON lần lượt (repeated export flows)
      for (final fmt in [
        ReportExportFormat.excel,
        ReportExportFormat.csv,
        ReportExportFormat.json,
      ]) {
        await tester.ensureVisible(find.byKey(Key('export_format_${fmt.extension}')));
        await tester.tap(find.byKey(Key('export_format_${fmt.extension}')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('export_report_submit_button')));
        await tester.tap(find.byKey(const Key('export_report_submit_button')));
        await tester.pumpAndSettle();

        expect(savedRecords.last.format, fmt);
        expect(savedRecords.last.fileName, 'report_01_05_2026_to_15_05_2026.${fmt.extension}');
        // Nút xem trước PDF chỉ hiển thị cho PDF
        expect(find.text('Mở/Xem trước PDF'), findsNothing);
        _expectSingleBottomSheetWithSingleHandle(tester);

        // Đóng bottom sheet bằng vuốt xuống (swipe-to-dismiss)
        await tester.drag(
          find.byKey(const Key('mono_bottom_sheet_drag_handle')),
          const Offset(0, 300),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
      }

      expect(loader.loadRangeCalls, 4);
      expect(spy.canonicalExcelCalls, 1);
      expect(spy.canonicalCsvCalls, 1);
      expect(spy.canonicalJsonCalls, 1);
      expect(spy.legacyExcelCalls, 0);
      expect(spy.legacyPdfCalls, 0);
      expect(spy.legacyFetchCalls, 0);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('hiện loading, vô hiệu hóa nút và chặn double tap khi đang export', (tester) async {
      final completer = Completer<FinancialReport>();
      var saveCalls = 0;
      final loader = _FakeReportLoader((_, _, _) => completer.future);

      await tester.pumpWidget(
        _wrapScreen(
          ExportReportScreen(
            reportLoader: loader,
            exportService: _SpyReportExportService(),
            nowProvider: () => fixedNow,
            saveFileHandler: ({required bytes, required fileName, required format}) async {
              saveCalls++;
              return '/mock/$fileName';
            },
            saveTempFileHandler: ({required bytes, required fileName}) async =>
                File('/tmp/$fileName'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('export_format_json')));
      await tester.pumpAndSettle();

      final submitFinder = find.byKey(const Key('export_report_submit_button'));
      await tester.ensureVisible(submitFinder);
      await tester.tap(submitFinder);
      await tester.pump();

      expect(find.text('Đang tạo báo cáo...'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // Double tap khi đang loading và thử đổi định dạng -> đều bị chặn
      await tester.tap(submitFinder, warnIfMissed: false);
      await tester.tap(find.byKey(const Key('export_format_csv')), warnIfMissed: false);
      await tester.pump();
      expect(loader.loadRangeCalls, 1);

      completer.complete(
        _sampleReport(
          start: DateTime(2026, 5, 1),
          end: fixedNow,
          now: fixedNow,
        ),
      );
      await tester.pumpAndSettle();

      expect(saveCalls, 1);
      expect(find.textContaining('Đã lưu tệp JSON thành công'), findsOneWidget);
      expect(find.text('Đang tạo báo cáo...'), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('xử lý riêng lỗi session, currency, budget, PDF font, save cancel và permission error', (tester) async {
      final scenarios = <({Object error, String expectedSnippet, bool expectBottomSheet})>[
        (
          error: const BusinessException(BusinessErrorCode.unauthenticated, 'no uid'),
          expectedSnippet: 'Vui lòng đăng nhập',
          expectBottomSheet: false,
        ),
        (
          error: ReportCurrencyValidationException(
            transactionId: 'tx_secret_id',
            walletId: 'w_secret_id',
            message: 'missing wallet currency',
          ),
          expectedSnippet: 'Không thể xác minh tiền tệ',
          expectBottomSheet: false,
        ),
        (
          error: UnsupportedError('USD not supported'),
          expectedSnippet: 'chỉ hỗ trợ tiền tệ VND',
          expectBottomSheet: false,
        ),
        (
          error: BudgetLoadException('db error', cause: StateError('locked')),
          expectedSnippet: 'Không thể tải dữ liệu ngân sách',
          expectBottomSheet: false,
        ),
        (
          error: const ReportExportCancelledException(),
          expectedSnippet: 'Bạn đã hủy thao tác lưu file.',
          expectBottomSheet: false,
        ),
        (
          error: Exception('Chưa có quyền lưu vào bộ nhớ máy.'),
          expectedSnippet: 'Chưa có quyền lưu tệp',
          expectBottomSheet: false,
        ),
      ];

      for (final s in scenarios) {
        final loader = _FakeReportLoader((start, end, now) async {
          if (s.error is ReportExportCancelledException ||
              s.error.toString().contains('quyền lưu')) {
            return _sampleReport(
              start: start,
              end: end,
              now: now ?? fixedNow,
            );
          }
          throw s.error;
        });

        await tester.pumpWidget(
          _wrapScreen(
            ExportReportScreen(
              key: ValueKey(s.expectedSnippet),
              reportLoader: loader,
              exportService: _SpyReportExportService(),
              nowProvider: () => fixedNow,
              saveFileHandler: ({required bytes, required fileName, required format}) async {
                throw s.error;
              },
              saveTempFileHandler: ({required bytes, required fileName}) async =>
                  File('/tmp/$fileName'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('export_format_json')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('export_report_submit_button')));
        await tester.tap(find.byKey(const Key('export_report_submit_button')));
        await tester.pumpAndSettle();

        expect(find.textContaining(s.expectedSnippet), findsOneWidget);
        expect(find.textContaining('w_secret_id'), findsNothing);
        expect(find.textContaining('tx_secret_id'), findsNothing);
        expect(find.text('Đang tạo báo cáo...'), findsNothing);
        expect(find.text('Chia sẻ file'), findsNothing);
      }

      // Lỗi tạo PDF (VD thiếu asset font) cũng reset loading an toàn
      final spyFailPdf = _SpyReportExportService()
        ..pdfError = StateError('Failed to load bundled Noto Sans PDF fonts.');
      await tester.pumpWidget(
        _wrapScreen(
          ExportReportScreen(
            key: const ValueKey('pdf_font_error'),
            reportLoader: _FakeReportLoader(
              (start, end, now) async => _sampleReport(
                start: start,
                end: end,
                now: now ?? fixedNow,
              ),
            ),
            exportService: spyFailPdf,
            nowProvider: () => fixedNow,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('export_report_submit_button')));
      await tester.tap(find.byKey(const Key('export_report_submit_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Không thể tạo tệp báo cáo'), findsOneWidget);
      expect(find.text('Đang tạo báo cáo...'), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('báo cáo rỗng hợp lệ vẫn xuất được và không crash khi widget bị dispose giữa chừng', (tester) async {
      // 1. Báo cáo rỗng hợp lệ vẫn export thành công
      await tester.pumpWidget(
        _wrapScreen(
          ExportReportScreen(
            reportLoader: _FakeReportLoader(
              (start, end, now) async => _sampleReport(
                start: start,
                end: end,
                now: now ?? fixedNow,
                empty: true,
              ),
            ),
            exportService: _SpyReportExportService(),
            nowProvider: () => fixedNow,
            saveFileHandler: ({required bytes, required fileName, required format}) async =>
                '/mock/$fileName',
            saveTempFileHandler: ({required bytes, required fileName}) async =>
                File('/tmp/$fileName'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export_format_csv')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('export_report_submit_button')));
      await tester.tap(find.byKey(const Key('export_report_submit_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Đã lưu tệp CSV thành công'), findsOneWidget);
      expect(find.textContaining('Không có giao dịch phát sinh'), findsOneWidget);

      // Đóng bottom sheet và xả timer toast trước khi chuyển sang kiểm thử dispose
      Navigator.of(tester.element(find.text('Chia sẻ file'))).pop();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      // 2. Dispose trước khi async hoàn tất không ném setState-after-dispose
      final completer = Completer<FinancialReport>();
      await tester.pumpWidget(
        _wrapScreen(
          ExportReportScreen(
            key: const ValueKey('dispose_test'),
            reportLoader: _FakeReportLoader((_, _, _) => completer.future),
            exportService: _SpyReportExportService(),
            nowProvider: () => fixedNow,
            saveFileHandler: ({required bytes, required fileName, required format}) async =>
                '/mock/$fileName',
            saveTempFileHandler: ({required bytes, required fileName}) async =>
                File('/tmp/$fileName'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('export_format_json')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('export_report_submit_button')));
      await tester.tap(find.byKey(const Key('export_report_submit_button')));
      await tester.pump();

      // Unmount trước khi loader trả về
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      completer.complete(
        _sampleReport(
          start: DateTime(2026, 5, 1),
          end: fixedNow,
          now: fixedNow,
        ),
      );
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('Dark theme cũng chỉ hiển thị đúng 1 BottomSheet drag handle sau khi xuất thành công', (tester) async {
      await tester.pumpWidget(
        _wrapScreen(
          ExportReportScreen(
            reportLoader: _FakeReportLoader(
              (start, end, now) async => _sampleReport(
                start: start,
                end: end,
                now: now ?? fixedNow,
              ),
            ),
            exportService: _SpyReportExportService(),
            nowProvider: () => fixedNow,
            saveFileHandler: ({required bytes, required fileName, required format}) async =>
                '/mock/Download/$fileName',
            saveTempFileHandler: ({required bytes, required fileName}) async =>
                File('/tmp/$fileName'),
          ),
          theme: AppTheme.darkTheme,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('export_format_xlsx')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('export_report_submit_button')));
      await tester.tap(find.byKey(const Key('export_report_submit_button')));
      await tester.pumpAndSettle();

      _expectSingleBottomSheetWithSingleHandle(tester);
      expect(find.text('Chia sẻ file'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    });
  });
}
