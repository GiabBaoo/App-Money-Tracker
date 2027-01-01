import 'dart:convert';

import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:money_tracker_app/models/budget_model.dart';
import 'package:money_tracker_app/models/financial_report.dart';
import 'package:money_tracker_app/models/goal_model.dart';
import 'package:money_tracker_app/models/transaction_model.dart';
import 'package:money_tracker_app/services/financial_report_builder.dart';
import 'package:money_tracker_app/services/report_export_service.dart';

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
  String walletId = 'w_vnd',
}) => TransactionModel(
  id: id,
  uid: 'u1',
  type: type,
  category: category,
  categoryIconCode: 0,
  amount: amount,
  date: date,
  time: time,
  description: description,
  transferId: transferId,
  goalId: goalId,
  walletId: walletId,
);

num? _readNum(CellValue? value) => switch (value) {
  IntCellValue(:final value) => value,
  DoubleCellValue(:final value) => value,
  _ => null,
};

String? _readText(CellValue? value) => switch (value) {
  TextCellValue(:final value) => value.toString(),
  _ => null,
};

Map<String, dynamic> _summaryMapFromSheet(Sheet sheet) {
  final result = <String, dynamic>{};
  for (var r = 0; r < sheet.maxRows; r++) {
    final row = sheet.row(r);
    if (row.length < 3) continue;
    final key = _readText(row[1]?.value);
    if (key == null || key == 'Mã trường') continue;
    result[key] = row[2];
  }
  return result;
}

Map<String, String> _csvSummary(String csvWithBom) {
  final content = csvWithBom.startsWith('\uFEFF')
      ? csvWithBom.substring(1)
      : csvWithBom;
  final rows = const CsvToListConverter(
    eol: '\r\n',
    shouldParseNumbers: false,
  ).convert(content);
  final map = <String, String>{};
  var inSummary = false;
  var skippedHeader = false;
  for (final row in rows) {
    final isBlank =
        row.isEmpty || (row.length == 1 && row.first.toString().isEmpty);
    if (isBlank) {
      if (inSummary) break;
      continue;
    }
    if (!inSummary) {
      if (row.first.toString() == 'SUMMARY') inSummary = true;
      continue;
    }
    if (!skippedHeader) {
      skippedHeader = true;
      continue;
    }
    map[row[0].toString()] = row[1].toString();
  }
  return map;
}

void main() {
  final service = ReportExportService();
  final range = FinancialReportBuilder.monthRange(2026, 5);
  final prevRange = FinancialReportBuilder.monthRange(2026, 4);
  final now = DateTime(2026, 6, 10, 9, 30);

  FinancialReport buildSampleReport({
    List<TransactionModel>? transactions,
    List<BudgetModel>? budgets,
    List<GoalModel>? goals,
    List<TransactionModel>? previousTransactions,
  }) {
    final sampleTxs =
        transactions ??
        [
          _tx('inc1', 'income', 20000000, DateTime(2026, 5, 1), category: 'Lương'),
          _tx('inc2', 'income', 1000000, DateTime(2026, 5, 2), category: 'Thưởng'),
          _tx('exp1', 'expense', 100000, DateTime(2026, 5, 3), category: 'Ăn uống'),
          _tx('exp2', 'expense', 100000, DateTime(2026, 5, 4), category: 'Di chuyển'),
          _tx('exp3', 'expense', 100000, DateTime(2026, 5, 5), category: 'Mua sắm'),
          _tx('exp4', 'expense', 50000, DateTime(2026, 5, 6), category: 'Ăn uống'),
          _tx('exp5', 'expense', 25000, DateTime(2026, 5, 7), category: 'Ăn uống'),
          _tx(
            'tr1',
            'expense',
            505000,
            DateTime(2026, 5, 8),
            category: 'Chuyển tiền',
            transferId: 'T1',
          ),
          _tx(
            'tr2',
            'income',
            500000,
            DateTime(2026, 5, 8),
            category: 'Nhận chuyển tiền',
            transferId: 'T1',
          ),
        ];

    return FinancialReportBuilder.build(
      transactions: sampleTxs,
      start: range.start,
      end: range.end,
      budgets:
          budgets ??
          [
            BudgetModel(
              id: 'b1',
              uid: 'u1',
              category: 'Ăn uống',
              limitAmount: 150000,
              month: 5,
              year: 2026,
            ),
            BudgetModel(
              id: 'b2',
              uid: 'u1',
              category: 'Tất cả',
              limitAmount: 3000000,
              month: 5,
              year: 2026,
            ),
          ],
      goals: goals ?? const [],
      previousTransactions:
          previousTransactions ??
          [
            _tx('pi1', 'income', 7000000, DateTime(2026, 4, 1), category: 'Lương'),
            _tx('pe1', 'expense', 300000, DateTime(2026, 4, 2), category: 'Ăn uống'),
          ],
      previousRange: prevRange,
      walletCurrencies: const {'w_vnd': 'VND'},
      now: now,
    );
  }

  group('ReportExportService canonical Excel export', () {
    test('tạo XLSX hợp lệ, đúng tên sheet và không còn Sheet1 mặc định', () {
      final report = buildSampleReport();
      final bytes = service.buildReportExcelBytes(report);

      // Chữ ký ZIP/XLSX.
      expect(bytes, isNotEmpty);
      expect(bytes.take(4).toList(), [0x50, 0x4B, 0x03, 0x04]);

      final workbook = Excel.decodeBytes(bytes);
      expect(workbook.getDefaultSheet(), 'Summary');
      expect(
        workbook.tables.keys.toList(),
        ['Summary', 'Categories', 'Daily Breakdown', 'Budget'],
      );
    });

    test('đồng bộ JSON/CSV/Excel, giữ số tiền numeric và format phần trăm đúng', () {
      final report = buildSampleReport();
      final jsonMap = jsonDecode(service.buildJsonString(report)) as Map<String, dynamic>;
      final jsonMeta = jsonMap['metadata'] as Map<String, dynamic>;
      final jsonSummary = jsonMap['summary'] as Map<String, dynamic>;
      final jsonCats = jsonMap['categories'] as Map<String, dynamic>;
      final jsonExpCats = jsonCats['expenseCategories'] as List<dynamic>;
      final jsonIncCats = jsonCats['incomeCategories'] as List<dynamic>;
      final jsonDaily =
          (jsonMap['behavior'] as Map<String, dynamic>)['dailyTotals'] as List<dynamic>;
      final jsonBudgets = jsonMap['budgets'] as Map<String, dynamic>;
      final jsonBudgetItems = jsonBudgets['items'] as List<dynamic>;
      final csvSummary = _csvSummary(service.buildCsvString(report));

      final workbook = Excel.decodeBytes(service.buildReportExcelBytes(report));

      // ── Summary ──
      final summarySheet = workbook.tables['Summary']!;
      expect(_readText(summarySheet.cell(CellIndex.indexByString('A1')).value), 'Báo cáo tài chính');
      final summaryCells = _summaryMapFromSheet(summarySheet);

      expect(_readNum(summaryCells['schemaVersion']?.value), jsonMeta['schemaVersion']);
      expect(_readText(summaryCells['dataVersion']?.value), jsonMeta['dataVersion']);
      expect(_readText(summaryCells['currency']?.value), jsonMeta['currency']);
      expect(summaryCells['periodStart']?.value, const DateCellValue(year: 2026, month: 5, day: 1));
      expect(summaryCells['periodEnd']?.value, const DateCellValue(year: 2026, month: 5, day: 31));

      for (final key in [
        'totalIncome',
        'totalExpense',
        'netCashFlow',
        'transferFeeTotal',
        'savingsRate',
        'expenseChangePct',
        'incomeChangePct',
      ]) {
        final data = summaryCells[key] as Data;
        // Giữ dạng numeric, không phải TextCellValue.
        expect(data.value, anyOf(isA<IntCellValue>(), isA<DoubleCellValue>()), reason: key);
        expect(_readNum(data.value), jsonSummary[key], reason: key);
        expect(num.parse(csvSummary[key]!), jsonSummary[key], reason: key);
      }
      expect(
        _readNum((summaryCells['expenseCategorizedTotal'] as Data).value),
        jsonCats['expenseCategorizedTotal'],
      );

      // Xác nhận format tiền VND và format phần trăm không nhân 100.
      final totalExpenseStyle = (summaryCells['totalExpense'] as Data).cellStyle;
      expect(totalExpenseStyle?.numberFormat.formatCode, '#,##0" VND"');
      final savingsRateData = summaryCells['savingsRate'] as Data;
      expect(savingsRateData.cellStyle?.numberFormat.formatCode, '0.00"%"');
      // Giá trị lưu trữ vẫn là thang 0-100 (vd ~98.19), KHÔNG bị đổi sang 0.9819 hay nhân 100.
      expect(_readNum(savingsRateData.value), jsonSummary['savingsRate']);
      expect(_readNum(savingsRateData.value), greaterThan(1));

      // Không rò rỉ PII (uid, latitude, longitude, photoUrl).
      for (var r = 0; r < summarySheet.maxRows; r++) {
        for (final cell in summarySheet.row(r)) {
          final text = _readText(cell?.value);
          if (text == null) continue;
          expect(text, isNot(anyOf('uid', 'latitude', 'longitude', 'photoUrl')));
        }
      }

      // ── Categories ──
      final catSheet = workbook.tables['Categories']!;
      final catHeaders = catSheet.row(2).map((c) => _readText(c?.value)).toList();
      expect(
        catHeaders,
        [
          'Loại',
          'Danh mục',
          'Số tiền (VND)',
          'Tỷ trọng (%)',
          'Số giao dịch',
          'Trung bình (VND)',
          'Lớn nhất (VND)',
        ],
      );
      expect(catSheet.maxRows, 3 + jsonExpCats.length + jsonIncCats.length);
      for (var i = 0; i < jsonExpCats.length; i++) {
        final expected = jsonExpCats[i] as Map<String, dynamic>;
        final row = catSheet.row(3 + i);
        expect(_readText(row[0]?.value), 'Chi tiêu');
        expect(_readText(row[1]?.value), expected['category']);
        expect(_readNum(row[2]?.value), expected['amount']);
        expect(_readNum(row[3]?.value), expected['sharePct']);
        expect(row[3]?.cellStyle?.numberFormat.formatCode, '0.00"%"');
        expect(_readNum(row[4]?.value), expected['count']);
        expect(_readNum(row[5]?.value), expected['averageAmount']);
        expect(_readNum(row[6]?.value), expected['maxAmount']);
      }
      for (var i = 0; i < jsonIncCats.length; i++) {
        final expected = jsonIncCats[i] as Map<String, dynamic>;
        final row = catSheet.row(3 + jsonExpCats.length + i);
        expect(_readText(row[0]?.value), 'Thu nhập');
        expect(_readText(row[1]?.value), expected['category']);
        expect(_readNum(row[2]?.value), expected['amount']);
        expect(_readNum(row[3]?.value), expected['sharePct']);
      }

      // ── Daily Breakdown ──
      final dailySheet = workbook.tables['Daily Breakdown']!;
      final dailyHeaders = dailySheet.row(2).map((c) => _readText(c?.value)).toList();
      expect(dailyHeaders, ['Ngày', 'Thu nhập (VND)', 'Chi tiêu (VND)']);
      expect(dailySheet.maxRows, 3 + jsonDaily.length);
      for (var i = 0; i < jsonDaily.length; i++) {
        final expected = jsonDaily[i] as Map<String, dynamic>;
        final row = dailySheet.row(3 + i);
        final parsed = DateTime.parse(expected['date'].toString());
        expect(
          row[0]?.value,
          DateCellValue(year: parsed.year, month: parsed.month, day: parsed.day),
        );
        expect(_readNum(row[1]?.value), expected['income']);
        expect(_readNum(row[2]?.value), expected['expense']);
      }

      // ── Budget ──
      final budgetSheet = workbook.tables['Budget']!;
      expect(_readNum(budgetSheet.row(4)[1]?.value), jsonBudgets['overBudgetCount']);
      expect(_readNum(budgetSheet.row(5)[1]?.value), jsonBudgets['nearLimitCount']);
      expect(budgetSheet.maxRows, 8 + jsonBudgetItems.length);
      for (var i = 0; i < jsonBudgetItems.length; i++) {
        final expected = jsonBudgetItems[i] as Map<String, dynamic>;
        final row = budgetSheet.row(8 + i);
        expect(_readText(row[0]?.value), expected['category']);
        expect(_readNum(row[1]?.value), expected['limit']);
        expect(_readNum(row[2]?.value), expected['spent']);
        expect(_readNum(row[3]?.value), expected['remaining']);
        expect(_readNum(row[4]?.value), expected['usagePct']);
        expect(row[4]?.cellStyle?.numberFormat.formatCode, '0.00"%"');
        expect(_readText(row[5]?.value), expected['status']);
      }
    });

    test('xử lý null, empty report và ẩn sheet Budget khi không có ngân sách', () {
      final emptyReport = FinancialReportBuilder.build(
        transactions: const [],
        start: range.start,
        end: range.end,
        budgets: const [],
        goals: const [],
        now: now,
      );

      final workbook = Excel.decodeBytes(service.buildReportExcelBytes(emptyReport));
      expect(
        workbook.tables.keys.toList(),
        ['Summary', 'Categories', 'Daily Breakdown'],
      );
      expect(workbook.tables.containsKey('Budget'), isFalse);

      final summaryCells = _summaryMapFromSheet(workbook.tables['Summary']!);
      expect(_readNum(summaryCells['totalIncome']?.value), 0);
      expect(_readNum(summaryCells['totalExpense']?.value), 0);
      expect(_readNum(summaryCells['netCashFlow']?.value), 0);
      expect(summaryCells['savingsRate']?.value, isNull);
      expect(summaryCells['expenseChangePct']?.value, isNull);
      expect(summaryCells['incomeChangePct']?.value, isNull);

      expect(workbook.tables['Categories']!.maxRows, 3); // title + subtitle + header
      expect(workbook.tables['Daily Breakdown']!.maxRows, 3); // title + subtitle + header
    });

    test('bảo toàn tiếng Việt và xuất báo cáo lớn không mất dòng', () {
      final txs = <TransactionModel>[];
      final budgets = <BudgetModel>[];
      for (var i = 0; i < 60; i++) {
        final day = (i % 31) + 1;
        final category = 'Danh mục tiếng Việt số ${i + 1} - Ăn uống & Mua sắm';
        txs.add(
          _tx(
            'big_$i',
            i.isEven ? 'expense' : 'income',
            (i + 1) * 10000.0,
            DateTime(2026, 5, day),
            category: category,
          ),
        );
        if (i < 20) {
          budgets.add(
            BudgetModel(
              id: 'bb_$i',
              uid: 'u1',
              category: category,
              limitAmount: 500000,
              month: 5,
              year: 2026,
            ),
          );
        }
      }

      final report = FinancialReportBuilder.build(
        transactions: txs,
        start: range.start,
        end: range.end,
        budgets: budgets,
        walletCurrencies: const {'w_vnd': 'VND'},
        now: now,
      );
      final jsonMap = jsonDecode(service.buildJsonString(report)) as Map<String, dynamic>;
      final expCount =
          ((jsonMap['categories'] as Map<String, dynamic>)['expenseCategories'] as List).length;
      final incCount =
          ((jsonMap['categories'] as Map<String, dynamic>)['incomeCategories'] as List).length;
      final dailyCount =
          ((jsonMap['behavior'] as Map<String, dynamic>)['dailyTotals'] as List).length;

      final workbook = Excel.decodeBytes(service.buildReportExcelBytes(report));
      final catSheet = workbook.tables['Categories']!;
      expect(catSheet.maxRows, 3 + expCount + incCount);
      expect(
        _readText(catSheet.row(3)[1]?.value),
        contains('Danh mục tiếng Việt số'),
      );
      expect(workbook.tables['Daily Breakdown']!.maxRows, 3 + dailyCount);
      expect(workbook.tables['Budget']!.maxRows, 8 + budgets.length);
    });
  });
}
