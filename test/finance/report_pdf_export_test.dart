import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/services/financial_calculation_service.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';
import 'package:money_tracker_app/services/report_export_service.dart';
import 'package:money_tracker_app/services/report_pdf_exporter.dart';

class _BlockingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError(
      'Canonical PDF export must work offline and must never open network sockets.',
    );
  }
}

TransactionModel _tx(
  String id,
  String type,
  double amount,
  DateTime date, {
  String category = 'Ăn uống',
  String time = '',
  String description = '',
  String? transferId,
  String? goalId,
  String? groupId,
  String source = 'personal',
  String walletId = 'w_vnd',
  bool deleted = false,
  String? location,
  double? latitude,
  double? longitude,
  String photoUrl = '',
}) => TransactionModel(
  id: id,
  uid: 'uid_secret_12345',
  type: type,
  category: category,
  categoryIconCode: 0,
  amount: amount,
  date: date,
  time: time,
  description: description,
  transferId: transferId,
  goalId: goalId,
  groupId: groupId,
  source: source,
  walletId: walletId,
  isDeleted: deleted,
  location: location,
  latitude: latitude,
  longitude: longitude,
  photoUrl: photoUrl,
);

/// Đếm số trang trong file PDF sinh bởi `package:pdf` qua object `/Type /Page`.
int _countPdfPages(Uint8List pdfBytes) {
  final raw = latin1.decode(pdfBytes, allowInvalid: true);
  return RegExp(r'/Type\s*/Page\b(?!s)').allMatches(raw).length;
}

/// Kiểm tra chữ ký đầu `%PDF-` và kết thúc `%%EOF` của file PDF hợp lệ.
void _expectValidPdfBytes(Uint8List bytes) {
  expect(bytes, isNotEmpty);
  final header = ascii.decode(bytes.sublist(0, 5));
  expect(header, '%PDF-');
  final tailLen = bytes.length > 64 ? 64 : bytes.length;
  final tail = latin1.decode(
    bytes.sublist(bytes.length - tailLen),
    allowInvalid: true,
  );
  expect(tail, contains('%%EOF'));
}

/// Giải nén toàn bộ stream FlateDecode trong PDF để kiểm tra chuỗi text/metadata
/// (lưu ý `package:pdf` dùng CID font cho text Unicode nên các từ ASCII, số, metadata
/// và tên font trong FontDescriptor vẫn kiểm tra trực tiếp được).
String _extractPdfStructureText(Uint8List bytes) {
  final raw = latin1.decode(bytes, allowInvalid: true);
  final buffer = StringBuffer(raw);
  final streamRegex = RegExp(r'stream\r?\n([\s\S]*?)\r?\nendstream');
  for (final m in streamRegex.allMatches(raw)) {
    final chunk = latin1.encode(m.group(1)!);
    try {
      final decoded = zlib.decode(chunk);
      buffer.write('\n');
      buffer.write(latin1.decode(decoded, allowInvalid: true));
    } catch (_) {
      // Bỏ qua stream không nén hoặc nhị phân font.
    }
  }
  return buffer.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final service = ReportExportService();
  final range = FinancialReportBuilder.monthRange(2026, 5);
  final prevRange = FinancialReportBuilder.monthRange(2026, 4);
  final now = DateTime(2026, 6, 10, 9, 30);

  FinancialReport buildSampleReport({
    List<TransactionModel>? transactions,
    List<BudgetModel>? budgets,
    List<GoalModel>? goals,
    List<TransactionModel>? previousTransactions,
    ({DateTime start, DateTime end})? customRange,
    ({DateTime start, DateTime end})? customPrevRange,
  }) {
    final r = customRange ?? range;
    final sampleTxs =
        transactions ??
        [
          _tx(
            'inc_salary_01',
            'income',
            20000000,
            DateTime(2026, 5, 1, 0, 0, 0, 0),
            category: 'Tiền lương tháng 5',
            time: '08:00',
          ),
          _tx(
            'exp_food_01',
            'expense',
            150000,
            DateTime(2026, 5, 2, 12, 15),
            category: 'Ăn uống & Cà phê',
            time: '12:15',
            location: 'Quận 1, TP. Hồ Chí Minh',
            latitude: 10.7769,
            longitude: 106.7009,
            photoUrl: 'https://private.example.com/receipt_secret_99.jpg',
          ),
          _tx(
            'exp_shop_02',
            'expense',
            350000,
            DateTime(2026, 5, 9, 19, 30),
            category: 'Mua sắm đặc biệt',
            time: '19:30',
          ),
          // Chuyển khoản có phí 5.000 VND (phí đã nằm trong totalExpense, không cộng lặp)
          _tx(
            'tr_out_01',
            'expense',
            505000,
            DateTime(2026, 5, 10, 14, 0),
            category: 'Chuyển tiền',
            transferId: 'T_FEE_1',
          ),
          _tx(
            'tr_in_01',
            'income',
            500000,
            DateTime(2026, 5, 10, 14, 0),
            category: 'Nhận chuyển tiền',
            transferId: 'T_FEE_1',
          ),
          // Đóng góp mục tiêu
          _tx(
            'goal_dep_01',
            'expense',
            1000000,
            DateTime(2026, 5, 12, 10, 0),
            category: 'Tiết kiệm',
            goalId: 'G1',
          ),
          // Giao dịch quỹ nhóm (giữ đúng hành vi StatisticsScreen)
          _tx(
            'fund_trip_01',
            'expense',
            400000,
            DateTime(2026, 5, 31, 23, 59, 59, 999),
            category: 'Du lịch nhóm Đà Lạt',
            time: '21:15',
            source: 'fund',
            groupId: 'grp_dalat_2026',
          ),
        ];

    return FinancialReportBuilder.build(
      transactions: sampleTxs,
      start: r.start,
      end: r.end,
      budgets:
          budgets ??
          [
            BudgetModel(
              id: 'b1',
              uid: 'uid_secret_12345',
              category: 'Ăn uống & Cà phê',
              limitAmount: 100000,
              month: 5,
              year: 2026,
            ),
            BudgetModel(
              id: 'b2',
              uid: 'uid_secret_12345',
              category: 'Mua sắm đặc biệt',
              limitAmount: 400000,
              month: 5,
              year: 2026,
            ),
            BudgetModel(
              id: 'b3',
              uid: 'uid_secret_12345',
              category: 'Tất cả',
              limitAmount: 5000000,
              month: 5,
              year: 2026,
            ),
          ],
      goals:
          goals ??
          [
            GoalModel(
              id: 'G1',
              uid: 'uid_secret_12345',
              title: 'Quỹ dự phòng khẩn cấp',
              targetAmount: 10000000,
              currentAmount: 3000000,
              deadline: DateTime(2026, 12, 31),
            ),
          ],
      previousTransactions:
          previousTransactions ??
          [
            _tx(
              'prev_1',
              'expense',
              450000,
              DateTime(2026, 4, 15, 11, 0),
              category: 'Ăn uống & Cà phê',
            ),
          ],
      previousRange: customPrevRange ?? prevRange,
      walletCurrencies: const {'w_vnd': 'VND'},
      now: now,
    );
  }

  group('Phase 3.4 - Canonical PDF export (offline Noto Sans)', () {
    test('asset font Noto Sans Regular & Bold tồn tại, nạp offline và nhúng trong PDF', () async {
      final regularData = await rootBundle.load(
        ReportPdfExporter.regularFontAsset,
      );
      final boldData = await rootBundle.load(ReportPdfExporter.boldFontAsset);
      expect(regularData.lengthInBytes, greaterThan(100000));
      expect(boldData.lengthInBytes, greaterThan(100000));

      final report = buildSampleReport();
      final bytes = await HttpOverrides.runZoned(
        () => service.buildReportPdfBytes(report),
        createHttpClient: (ctx) => _BlockingHttpOverrides().createHttpClient(ctx),
      );

      _expectValidPdfBytes(bytes);
      expect(_countPdfPages(bytes), greaterThanOrEqualTo(1));

      final pdfStructure = _extractPdfStructureText(bytes);
      expect(pdfStructure, contains('NotoSans-Regular'));
      expect(pdfStructure, contains('NotoSans-Bold'));
    });

    test('xuất báo cáo chuẩn không thay đổi số liệu report, không double-count phí chuyển khoản, giữ đúng Group Fund và bảo vệ riêng tư', () async {
      final report = buildSampleReport();
      final snapshotBefore = jsonEncode(report.toJson());

      // Đối chiếu Group Fund theo FinancialCalculationService / StatisticsScreen:
      // Ăn uống (150k) + Mua sắm (350k) + Du lịch nhóm source=fund (400k) = 900k; + phí CK 5k = 905k.
      expect(report.categories.expenseCategorizedTotal, 900000);
      expect(report.summary.transferFeeTotal, 5000);
      expect(report.summary.totalExpense, 905000);
      final statsMetrics = FinancialCalculationService.calculatePeriodMetrics(
        FinancialCalculationService.filterByRange(
          [
            _tx('a', 'income', 20000000, DateTime(2026, 5, 1)),
            _tx('b', 'expense', 150000, DateTime(2026, 5, 2)),
            _tx('c', 'expense', 350000, DateTime(2026, 5, 9)),
            _tx('d', 'expense', 505000, DateTime(2026, 5, 10), category: 'Chuyển tiền', transferId: 'T1'),
            _tx('e', 'income', 500000, DateTime(2026, 5, 10), category: 'Nhận chuyển tiền', transferId: 'T1'),
            _tx('f', 'expense', 400000, DateTime(2026, 5, 31, 23, 59, 59, 999), source: 'fund', groupId: 'grp_dalat_2026'),
          ],
          range.start,
          range.end,
        ),
      );
      expect(report.summary.totalExpense, statsMetrics.totalExpense);

      final bytes = await HttpOverrides.runZoned(
        () => service.buildReportPdfBytes(report, locale: 'vi'),
        createHttpClient: (ctx) => _BlockingHttpOverrides().createHttpClient(ctx),
      );

      _expectValidPdfBytes(bytes);
      // Exporter không được làm biến đổi FinancialReport đầu vào.
      expect(jsonEncode(report.toJson()), equals(snapshotBefore));

      // Không rò rỉ dữ liệu nhạy cảm / internal IDs trong PDF.
      final rawStructure = _extractPdfStructureText(bytes);
      for (final forbidden in [
        'uid_secret_12345',
        'receipt_secret_99.jpg',
        'w_vnd',
        'exp_food_01',
        '10.7769',
        '106.7009',
      ]) {
        expect(rawStructure, isNot(contains(forbidden)));
      }
    });

    test('xử lý báo cáo rỗng, giá trị 0/null theo contract và ẩn mục ngân sách khi không có budget', () async {
      final emptyReport = FinancialReportBuilder.build(
        transactions: const [],
        start: range.start,
        end: range.end,
        budgets: const [],
        goals: const [],
        now: now,
      );
      expect(emptyReport.summary.savingsRate, isNull);
      expect(emptyReport.summary.expenseChangePct, isNull);
      expect(emptyReport.behavior.peakExpenseDay, isNull);
      expect(emptyReport.budgets.items, isEmpty);

      final bytesVi = await service.buildReportPdfBytes(
        emptyReport,
        locale: 'vi',
      );
      _expectValidPdfBytes(bytesVi);
      expect(_countPdfPages(bytesVi), equals(1));

      final bytesEn = await service.buildReportPdfBytes(
        emptyReport,
        locale: 'en',
      );
      _expectValidPdfBytes(bytesEn);
      expect(_countPdfPages(bytesEn), equals(1));
    });

    test('hỗ trợ tiếng Việt đầy đủ dấu, chuỗi danh mục dài, biên kỳ và báo cáo lớn nhiều trang', () async {
      final txs = <TransactionModel>[];
      final budgets = <BudgetModel>[];
      final goals = <GoalModel>[];

      const vietnameseSample =
          'Đồ ăn đường phố & đặc sản vùng miền (ă, â, ê, ô, ơ, ư, đ - '
          'ằắẳẵặ ầấẩẫậ ềếểễệ ồốổỗộ ờớởỡợ ừứửữự ỳýỷỹỵ - 100% chuẩn xác)';

      txs.add(
        _tx(
          'boundary_start',
          'income',
          35000000,
          DateTime(2026, 5, 1, 0, 0, 0, 0),
          category: 'Thu nhập chính thức đầu tháng',
          time: '00:05',
        ),
      );
      txs.add(
        _tx(
          'vi_long_cat',
          'expense',
          275000,
          DateTime(2026, 5, 31, 23, 59, 59, 999),
          category: vietnameseSample,
          time: '23:55',
        ),
      );

      for (var i = 0; i < 45; i++) {
        final day = (i % 31) + 1;
        final cat = 'Danh mục chi tiêu số ${i + 1} — Ăn uống, đi lại & tiện ích gia đình';
        txs.add(
          _tx(
            'big_tx_$i',
            i % 5 == 0 ? 'income' : 'expense',
            (i + 1) * 45000.0,
            DateTime(2026, 5, day, 9 + (i % 12), 15),
            category: cat,
            time: '${(9 + (i % 12)).toString().padLeft(2, '0')}:15',
          ),
        );
        if (i < 18) {
          budgets.add(
            BudgetModel(
              id: 'b_big_$i',
              uid: 'uid_secret_12345',
              category: cat,
              limitAmount: (i + 1) * 40000.0,
              month: 5,
              year: 2026,
            ),
          );
        }
      }

      for (var g = 0; g < 6; g++) {
        goals.add(
          GoalModel(
            id: 'goal_big_$g',
            uid: 'uid_secret_12345',
            title: 'Mục tiêu tích lũy dài hạn số ${g + 1}: Đổi thiết bị & du lịch',
            targetAmount: (g + 1) * 5000000.0,
            currentAmount: (g + 1) * 2000000.0,
            deadline: DateTime(2026, 12, 15),
          ),
        );
      }

      final largeReport = FinancialReportBuilder.build(
        transactions: txs,
        start: range.start,
        end: range.end,
        budgets: budgets,
        goals: goals,
        walletCurrencies: const {'w_vnd': 'VND'},
        now: now,
      );

      final bytes = await HttpOverrides.runZoned(
        () => service.buildReportPdfBytes(largeReport, locale: 'vi'),
        createHttpClient: (ctx) => _BlockingHttpOverrides().createHttpClient(ctx),
      );

      _expectValidPdfBytes(bytes);
      expect(_countPdfPages(bytes), greaterThan(2));
    });

    test('từ chối báo cáo khác tiền tệ VND trong MVP', () async {
      final base = buildSampleReport();
      final usdReport = FinancialReport.fromJson({
        ...base.toJson(),
        'metadata': {
          ...base.metadata.toJson(),
          'currency': 'USD',
        },
      });

      await expectLater(
        () => service.buildReportPdfBytes(usdReport),
        throwsA(isA<UnsupportedError>()),
      );
    });
  });
}
