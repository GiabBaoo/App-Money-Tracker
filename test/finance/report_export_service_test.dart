import 'dart:convert';

import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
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

Map<String, List<List<dynamic>>> _parseSections(String csvWithBom) {
  final content = csvWithBom.startsWith('\uFEFF')
      ? csvWithBom.substring(1)
      : csvWithBom;
  final rows = const CsvToListConverter(
    eol: '\r\n',
    shouldParseNumbers: false,
  ).convert(content);

  final sections = <String, List<List<dynamic>>>{};
  String? current;
  for (final row in rows) {
    final isBlank =
        row.isEmpty || (row.length == 1 && row.first.toString().isEmpty);
    if (isBlank) {
      current = null;
      continue;
    }
    if (current == null) {
      current = row.first.toString();
      sections[current] = [];
      continue;
    }
    sections[current]!.add(row);
  }
  return sections;
}

Map<String, String> _keyValueSection(List<List<dynamic>> rows) {
  return {
    for (final row in rows.skip(1)) row[0].toString(): row[1].toString(),
  };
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
          _tx(
            'i1',
            'income',
            20000000,
            DateTime(2026, 5, 1),
            category: 'Lương tháng 5',
          ),
          _tx(
            'e1',
            'expense',
            150000,
            DateTime(2026, 5, 2),
            category: 'Ăn uống',
            time: '12:00',
          ),
          _tx(
            'e2',
            'expense',
            350000,
            DateTime(2026, 5, 5),
            category: 'Mua sắm',
            time: '19:30',
          ),
          _tx(
            't1',
            'expense',
            505000,
            DateTime(2026, 5, 6),
            category: 'Chuyển tiền',
            transferId: 'T1',
          ),
          _tx(
            't2',
            'income',
            500000,
            DateTime(2026, 5, 6),
            category: 'Nhận chuyển tiền',
            transferId: 'T1',
          ),
          _tx(
            'g1',
            'expense',
            1000000,
            DateTime(2026, 5, 7),
            category: 'Tiết kiệm',
            goalId: 'G1',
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
              limitAmount: 100000,
              month: 5,
              year: 2026,
            ),
            BudgetModel(
              id: 'b2',
              uid: 'u1',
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
              uid: 'u1',
              title: 'Quỹ dự phòng',
              targetAmount: 10000000,
              currentAmount: 3000000,
              deadline: DateTime(2026, 12, 31),
            ),
          ],
      previousTransactions:
          previousTransactions ??
          [
            _tx(
              'p1',
              'expense',
              250000,
              DateTime(2026, 4, 10),
              category: 'Ăn uống',
            ),
          ],
      previousRange: prevRange,
      walletCurrencies: const {'w_vnd': 'VND'},
      now: now,
    );
  }

  group('ReportExportService JSON export', () {
    test('pretty print UTF-8 và round-trip bằng FinancialReport.fromJson()', () {
      final report = buildSampleReport();
      final jsonStr = service.buildJsonString(report);
      final bytes = service.buildJsonBytes(report);

      // Pretty print có indent 2 khoảng trắng và xuống dòng.
      expect(jsonStr, contains('\n  "metadata": {'));
      expect(jsonStr, contains('\n  "summary": {'));
      // UTF-8 bytes khớp chính xác chuỗi JSON và không có BOM.
      expect(bytes.take(3).toList(), isNot(ReportExportService.utf8Bom));
      expect(utf8.decode(bytes), jsonStr);

      // Giữ schemaVersion và dataVersion.
      final decodedMap = jsonDecode(jsonStr) as Map<String, dynamic>;
      expect(decodedMap['metadata']['schemaVersion'], kFinancialReportSchemaVersion);
      expect(decodedMap['metadata']['dataVersion'], report.metadata.dataVersion);

      // Round-trip giữ nguyên cấu trúc JSON.
      final restored = FinancialReport.fromJson(decodedMap);
      expect(restored.metadata.schemaVersion, report.metadata.schemaVersion);
      expect(restored.metadata.dataVersion, report.metadata.dataVersion);
      expect(restored.metadata.currency, report.metadata.currency);
      expect(restored.metadata.periodStart, report.metadata.periodStart);
      expect(restored.metadata.periodEnd, report.metadata.periodEnd);
      expect(restored.toJson(), equals(report.toJson()));
    });

    test('bảo toàn dữ liệu tiếng Việt trong JSON UTF-8', () {
      final report = buildSampleReport(
        transactions: [
          _tx(
            'vn1',
            'expense',
            95000,
            DateTime(2026, 5, 3),
            category: 'Cà phê & Trà sữa',
            description: 'Gặp bạn ở Quận 1, TP. Hồ Chí Minh',
          ),
        ],
      );
      final decoded = utf8.decode(service.buildJsonBytes(report));
      expect(decoded, contains('Cà phê & Trà sữa'));
      expect(decoded, contains('Gặp bạn ở Quận 1, TP. Hồ Chí Minh'));
      final restored = FinancialReport.fromJson(
        jsonDecode(decoded) as Map<String, dynamic>,
      );
      expect(restored.categories.expenseCategories.single.category, 'Cà phê & Trà sữa');
      expect(
        restored.transactions.single.description,
        'Gặp bạn ở Quận 1, TP. Hồ Chí Minh',
      );
    });
  });

  group('ReportExportService CSV export', () {
    test('có UTF-8 BOM để Excel đọc tiếng Việt', () {
      final report = buildSampleReport();
      final bytes = service.buildCsvBytes(report);
      final csvStr = service.buildCsvString(report);

      expect(bytes.take(3).toList(), [0xEF, 0xBB, 0xBF]);
      expect(csvStr.startsWith('\uFEFF'), isTrue);
      // dart:convert's utf8.decode strips leading BOM, so compare payload after the 3 BOM bytes.
      expect(utf8.decode(bytes.sublist(3)), csvStr.substring(1));
      // Không bị double BOM.
      expect(csvStr.substring(1).startsWith('\uFEFF'), isFalse);
      expect(csvStr, contains('Ăn uống'));
      expect(csvStr, contains('Lương tháng 5'));
      expect(csvStr, contains('Tất cả'));
    });

    test('escape comma, quote và newline đúng chuẩn RFC 4180', () {
      const trickyCategory = 'Ăn uống, "Nhà hàng"\nTầng 2';
      final report = buildSampleReport(
        transactions: [
          _tx(
            'esc1',
            'expense',
            250000,
            DateTime(2026, 5, 4),
            category: trickyCategory,
          ),
        ],
        budgets: [
          BudgetModel(
            id: 'b_esc',
            uid: 'u1',
            category: trickyCategory,
            limitAmount: 500000,
            month: 5,
            year: 2026,
          ),
        ],
      );

      final csvStr = service.buildCsvString(report);
      expect(
        csvStr,
        contains('"Ăn uống, ""Nhà hàng""\nTầng 2"'),
      );

      final sections = _parseSections(csvStr);
      expect(sections['EXPENSE_CATEGORIES']![1][0], trickyCategory);
      expect(sections['BUDGETS']![1][0], trickyCategory);
    });

    test('nhất quán dữ liệu giữa JSON và CSV (bao gồm số thập phân và phần trăm)', () {
      final report = buildSampleReport(
        transactions: [
          _tx('inc1', 'income', 20000000, DateTime(2026, 5, 1), category: 'Lương'),
          _tx('inc2', 'income', 1000000, DateTime(2026, 5, 2), category: 'Thưởng'),
          _tx('exp1', 'expense', 100000, DateTime(2026, 5, 3), category: 'Ăn uống'),
          _tx('exp2', 'expense', 100000, DateTime(2026, 5, 4), category: 'Di chuyển'),
          _tx('exp3', 'expense', 100000, DateTime(2026, 5, 5), category: 'Mua sắm'),
          _tx('exp4', 'expense', 50000, DateTime(2026, 5, 6), category: 'Ăn uống'),
          _tx('exp5', 'expense', 25000, DateTime(2026, 5, 7), category: 'Ăn uống'),
          // transfer có phí 5.000
          _tx('tr1', 'expense', 505000, DateTime(2026, 5, 8), category: 'Chuyển tiền', transferId: 'T1'),
          _tx('tr2', 'income', 500000, DateTime(2026, 5, 8), category: 'Nhận chuyển tiền', transferId: 'T1'),
        ],
        budgets: [
          BudgetModel(
            id: 'b_dec',
            uid: 'u1',
            category: 'Ăn uống',
            limitAmount: 300000,
            month: 5,
            year: 2026,
          ),
        ],
        previousTransactions: [
          _tx('pi1', 'income', 7000000, DateTime(2026, 4, 1), category: 'Lương'),
          _tx('pe1', 'expense', 300000, DateTime(2026, 4, 2), category: 'Ăn uống'),
        ],
      );

      final jsonMap = jsonDecode(service.buildJsonString(report)) as Map<String, dynamic>;
      final jsonMeta = jsonMap['metadata'] as Map<String, dynamic>;
      final jsonSummary = jsonMap['summary'] as Map<String, dynamic>;
      final jsonCats = jsonMap['categories'] as Map<String, dynamic>;
      final jsonExpCats = jsonCats['expenseCategories'] as List<dynamic>;
      final jsonIncCats = jsonCats['incomeCategories'] as List<dynamic>;
      final jsonDaily = (jsonMap['behavior'] as Map<String, dynamic>)['dailyTotals'] as List<dynamic>;
      final jsonBudgets = jsonMap['budgets'] as Map<String, dynamic>;
      final jsonBudgetItems = jsonBudgets['items'] as List<dynamic>;

      final sections = _parseSections(service.buildCsvString(report));

      // Xác nhận input thực sự có phần thập phân chưa làm tròn trong bộ nhớ.
      expect(report.summary.savingsRate, isNot(jsonSummary['savingsRate']));
      expect(report.summary.expenseChangePct, isNot(jsonSummary['expenseChangePct']));
      expect(report.categories.expenseCategories.first.sharePct, isNot(jsonExpCats.first['sharePct']));
      expect(report.categories.expenseCategories.first.averageAmount, isNot(jsonExpCats.first['averageAmount']));
      expect(report.budgets.items.first.usagePct, isNot(jsonBudgetItems.first['usagePct']));

      // Metadata & Summary khớp 100% với JSON canonical.
      final metadata = _keyValueSection(sections['METADATA']!);
      expect(metadata['schemaVersion'], '${jsonMeta['schemaVersion']}');
      expect(metadata['dataVersion'], jsonMeta['dataVersion']);
      expect(metadata['currency'], jsonMeta['currency']);
      expect(metadata['periodStart'], jsonMeta['periodStart']);
      expect(metadata['periodEnd'], jsonMeta['periodEnd']);
      expect(metadata['excludedTransfers'], '${jsonMeta['excludedTransfers']}');
      expect(metadata['excludedSavingsGoal'], '${jsonMeta['excludedSavingsGoal']}');

      final summary = _keyValueSection(sections['SUMMARY']!);
      expect(num.parse(summary['totalIncome']!), jsonSummary['totalIncome']);
      expect(num.parse(summary['totalExpense']!), jsonSummary['totalExpense']);
      expect(num.parse(summary['netCashFlow']!), jsonSummary['netCashFlow']);
      expect(num.parse(summary['transferFeeTotal']!), jsonSummary['transferFeeTotal']);
      expect(num.parse(summary['savingsRate']!), jsonSummary['savingsRate']);
      expect(num.parse(summary['expenseChangePct']!), jsonSummary['expenseChangePct']);
      expect(num.parse(summary['incomeChangePct']!), jsonSummary['incomeChangePct']);
      expect(summary['totalExpense'], '380000'); // Dạng số thuần, không 'đ' hay dấu phân cách.

      // Category totals & breakdown khớp 100% với JSON canonical.
      final catTotals = _keyValueSection(sections['CATEGORY_TOTALS']!);
      expect(
        num.parse(catTotals['expenseCategorizedTotal']!),
        jsonCats['expenseCategorizedTotal'],
      );

      final expRows = sections['EXPENSE_CATEGORIES']!.skip(1).toList();
      expect(expRows.length, jsonExpCats.length);
      for (var i = 0; i < expRows.length; i++) {
        final expected = jsonExpCats[i] as Map<String, dynamic>;
        expect(expRows[i][0], expected['category']);
        expect(num.parse(expRows[i][1].toString()), expected['amount']);
        expect(num.parse(expRows[i][2].toString()), expected['sharePct']);
        expect(int.parse(expRows[i][3].toString()), expected['count']);
        expect(num.parse(expRows[i][4].toString()), expected['averageAmount']);
        expect(num.parse(expRows[i][5].toString()), expected['maxAmount']);
      }

      final incRows = sections['INCOME_CATEGORIES']!.skip(1).toList();
      expect(incRows.length, jsonIncCats.length);
      for (var i = 0; i < incRows.length; i++) {
        final expected = jsonIncCats[i] as Map<String, dynamic>;
        expect(incRows[i][0], expected['category']);
        expect(num.parse(incRows[i][1].toString()), expected['amount']);
        expect(num.parse(incRows[i][2].toString()), expected['sharePct']);
      }

      // Daily breakdown khớp 100% với JSON canonical.
      final dailyRows = sections['DAILY_BREAKDOWN']!.skip(1).toList();
      expect(dailyRows.length, jsonDaily.length);
      for (var i = 0; i < dailyRows.length; i++) {
        final expected = jsonDaily[i] as Map<String, dynamic>;
        expect(dailyRows[i][0], expected['date']);
        expect(num.parse(dailyRows[i][1].toString()), expected['income']);
        expect(num.parse(dailyRows[i][2].toString()), expected['expense']);
      }

      // Budgets khớp 100% với JSON canonical.
      expect(sections.containsKey('BUDGET_SUMMARY'), isTrue);
      expect(sections.containsKey('BUDGETS'), isTrue);
      final budgetSummary = _keyValueSection(sections['BUDGET_SUMMARY']!);
      expect(budgetSummary['overBudgetCount'], '${jsonBudgets['overBudgetCount']}');
      expect(budgetSummary['nearLimitCount'], '${jsonBudgets['nearLimitCount']}');

      final budgetRows = sections['BUDGETS']!.skip(1).toList();
      expect(budgetRows.length, jsonBudgetItems.length);
      for (var i = 0; i < budgetRows.length; i++) {
        final expected = jsonBudgetItems[i] as Map<String, dynamic>;
        expect(budgetRows[i][0], expected['category']);
        expect(num.parse(budgetRows[i][1].toString()), expected['limit']);
        expect(num.parse(budgetRows[i][2].toString()), expected['spent']);
        expect(num.parse(budgetRows[i][3].toString()), expected['remaining']);
        expect(num.parse(budgetRows[i][4].toString()), expected['usagePct']);
        expect(budgetRows[i][5], expected['status']);
      }
    });

    test('savingsRate = 97.475 (sample report) được làm tròn đồng bộ JSON/CSV và null giữ rỗng', () {
      final report = buildSampleReport();
      final jsonSummary = (jsonDecode(service.buildJsonString(report))
          as Map<String, dynamic>)['summary'] as Map<String, dynamic>;
      final summary = _keyValueSection(
        _parseSections(service.buildCsvString(report))['SUMMARY']!,
      );
      expect(jsonSummary['savingsRate'], 97.48);
      expect(num.parse(summary['savingsRate']!), 97.48);
      expect(jsonSummary['incomeChangePct'], isNull);
      expect(summary['incomeChangePct'], '');
    });

    test('empty report xuất đầy đủ section rỗng và bỏ section budgets khi không có ngân sách', () {
      final emptyReport = FinancialReportBuilder.build(
        transactions: const [],
        start: range.start,
        end: range.end,
        budgets: const [],
        goals: const [],
        now: now,
      );

      // JSON round-trip trên empty report.
      final restored = FinancialReport.fromJson(
        jsonDecode(service.buildJsonString(emptyReport)) as Map<String, dynamic>,
      );
      expect(restored.toJson(), equals(emptyReport.toJson()));

      // CSV trên empty report.
      final csvStr = service.buildCsvString(emptyReport);
      final sections = _parseSections(csvStr);
      final summary = _keyValueSection(sections['SUMMARY']!);
      expect(summary['totalIncome'], '0');
      expect(summary['totalExpense'], '0');
      expect(summary['netCashFlow'], '0');
      expect(summary['transferFeeTotal'], '0');
      expect(summary['savingsRate'], '');
      expect(summary['operatingTransactionCount'], '0');
      expect(sections['EXPENSE_CATEGORIES']!.length, 1); // Chỉ header.
      expect(sections['INCOME_CATEGORIES']!.length, 1); // Chỉ header.
      expect(sections['DAILY_BREAKDOWN']!.length, 1); // Chỉ header.
      expect(sections.containsKey('BUDGETS'), isFalse);
      expect(sections.containsKey('BUDGET_SUMMARY'), isFalse);
    });
  });

  group('ReportExportService legacy compatibility', () {
    test('resolveDateRange và buildFileName giữ nguyên hành vi cũ', () {
      final refNow = DateTime(2026, 5, 15, 10, 0);
      final thisMonth = service.resolveDateRange(
        selectedOption: 'Tháng này',
        now: refNow,
      );
      expect(thisMonth.start, DateTime(2026, 5, 1));
      expect(thisMonth.end, refNow);

      final lastMonth = service.resolveDateRange(
        selectedOption: 'Tháng trước',
        now: refNow,
      );
      expect(lastMonth.start, DateTime(2026, 4, 1));
      expect(lastMonth.end, DateTime(2026, 4, 30));

      final custom = DateTimeRange(
        start: DateTime(2026, 1, 10),
        end: DateTime(2026, 1, 20),
      );
      expect(
        service.resolveDateRange(selectedOption: 'Tùy chỉnh', customDateRange: custom),
        custom,
      );
      expect(
        () => service.resolveDateRange(selectedOption: 'Tùy chỉnh'),
        throwsException,
      );

      expect(
        service.buildFileName(format: 'PDF', range: custom),
        'report_10_01_2026_to_20_01_2026.pdf',
      );
      expect(
        service.buildFileName(format: 'Excel', range: custom),
        'report_10_01_2026_to_20_01_2026.xlsx',
      );
    });

    test('buildExcelBytes vẫn tạo file .xlsx hợp lệ mà không cần Firebase', () async {
      final bytes = await service.buildExcelBytes(
        transactions: [
          _tx('x1', 'expense', 120000, DateTime(2026, 5, 2), category: 'Ăn uống'),
        ],
        range: DateTimeRange(
          start: DateTime(2026, 5, 1),
          end: DateTime(2026, 5, 31),
        ),
      );
      expect(bytes, isNotEmpty);
      // XLSX là ZIP container (magic bytes PK\x03\x04).
      expect(bytes.take(4).toList(), [0x50, 0x4B, 0x03, 0x04]);
    });
  });
}
