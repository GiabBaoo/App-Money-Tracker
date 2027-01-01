import 'dart:convert';
import 'dart:io';

import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:permission_handler/permission_handler.dart';
import 'package:printing/printing.dart';

import '../models/financial_report.dart';
import '../models/transaction_model.dart';
import 'firestore_service.dart';
import 'report_pdf_exporter.dart';

/// 4 định dạng xuất báo cáo tài chính chuẩn hóa từ [FinancialReport].
enum ReportExportFormat {
  pdf(
    label: 'PDF',
    extension: 'pdf',
    mimeTypeString: 'application/pdf',
    fileSaverMimeType: MimeType.pdf,
  ),
  excel(
    label: 'Excel',
    extension: 'xlsx',
    mimeTypeString:
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    fileSaverMimeType: MimeType.microsoftExcel,
  ),
  csv(
    label: 'CSV',
    extension: 'csv',
    mimeTypeString: 'text/csv',
    fileSaverMimeType: MimeType.csv,
  ),
  json(
    label: 'JSON',
    extension: 'json',
    mimeTypeString: 'application/json',
    fileSaverMimeType: MimeType.json,
  );

  const ReportExportFormat({
    required this.label,
    required this.extension,
    required this.mimeTypeString,
    required this.fileSaverMimeType,
  });

  final String label;
  final String extension;
  final String mimeTypeString;
  final MimeType fileSaverMimeType;

  /// Ánh xạ linh hoạt từ chuỗi định dạng (VD: `'PDF'`, `'Excel'`, `'xlsx'`, `'CSV'`, `'JSON'`).
  static ReportExportFormat fromString(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'pdf':
        return ReportExportFormat.pdf;
      case 'excel':
      case 'xlsx':
        return ReportExportFormat.excel;
      case 'csv':
        return ReportExportFormat.csv;
      case 'json':
        return ReportExportFormat.json;
      default:
        throw UnsupportedError('Định dạng xuất báo cáo không được hỗ trợ: $raw');
    }
  }
}

/// Người dùng đã chủ động hủy hộp thoại lưu tệp.
class ReportExportCancelledException implements Exception {
  final String message;
  const ReportExportCancelledException([
    this.message = 'Bạn đã hủy chọn thư mục lưu file.',
  ]);

  @override
  String toString() => message;
}

class ReportExportService {
  static const List<int> utf8Bom = [0xEF, 0xBB, 0xBF];
  static const JsonEncoder _jsonPrettyEncoder = JsonEncoder.withIndent('  ');
  static const ListToCsvConverter _csvConverter = ListToCsvConverter(
    eol: '\r\n',
  );

  FirestoreService? _firestoreService;

  ReportExportService({FirestoreService? firestoreService})
    : _firestoreService = firestoreService;

  FirestoreService get _resolvedFirestoreService =>
      _firestoreService ??= FirestoreService();

  /// 1) Xử lý khoảng thời gian từ lựa chọn UI
  DateTimeRange resolveDateRange({
    required String selectedOption,
    DateTimeRange? customDateRange,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final today = DateTime(current.year, current.month, current.day);

    switch (selectedOption) {
      case 'Tháng này':
        return DateTimeRange(
          start: DateTime(current.year, current.month, 1),
          end: current,
        );
      case 'Tháng trước':
        final firstDayThisMonth = DateTime(current.year, current.month, 1);
        final lastDayPrevMonth = firstDayThisMonth.subtract(
          const Duration(days: 1),
        );
        final firstDayPrevMonth = DateTime(
          lastDayPrevMonth.year,
          lastDayPrevMonth.month,
          1,
        );
        return DateTimeRange(start: firstDayPrevMonth, end: lastDayPrevMonth);
      case '3 tháng qua':
        return DateTimeRange(
          start: DateTime(current.year, current.month - 3, current.day),
          end: current,
        );
      case 'Năm nay':
        return DateTimeRange(start: DateTime(current.year, 1, 1), end: current);
      case 'Tùy chỉnh':
        if (customDateRange == null) {
          throw Exception('Vui lòng chọn khoảng thời gian tùy chỉnh.');
        }
        return DateTimeRange(
          start: customDateRange.start,
          end: customDateRange.end,
        );
      default:
        // fallback an toàn
        return DateTimeRange(start: today, end: current);
    }
  }

  /// 2) Query Firestore theo khoảng thời gian
  Future<List<TransactionModel>> fetchTransactions({
    required DateTimeRange range,
  }) {
    return _resolvedFirestoreService.getTransactionsByDateRange(
      startDate: range.start,
      endDate: range.end,
    );
  }

  /// Xuất [FinancialReport] ra chuỗi JSON chuẩn UTF-8 (pretty print).
  String buildJsonString(FinancialReport report) {
    return _jsonPrettyEncoder.convert(report.toJson());
  }

  /// Xuất [FinancialReport] ra bytes JSON UTF-8.
  Uint8List buildJsonBytes(FinancialReport report) {
    return Uint8List.fromList(utf8.encode(buildJsonString(report)));
  }

  /// Xuất [FinancialReport] ra chuỗi CSV (kèm UTF-8 BOM để Excel đọc tiếng Việt).
  ///
  /// Đọc trực tiếp từ [FinancialReport.toJson] để giữ đồng bộ chính sách làm tròn
  /// và số liệu giữa JSON và CSV (không tính toán lại, không nhân bản logic rounding).
  ///
  /// Gồm các section:
  /// - `METADATA`
  /// - `SUMMARY`
  /// - `CATEGORY_TOTALS`
  /// - `EXPENSE_CATEGORIES`
  /// - `INCOME_CATEGORIES`
  /// - `DAILY_BREAKDOWN`
  /// - `BUDGET_SUMMARY` & `BUDGETS` (chỉ khi [FinancialReport.budgets] có dữ liệu)
  String buildCsvString(FinancialReport report) {
    final json = report.toJson();
    final metadata = json['metadata'] as Map<String, dynamic>;
    final summary = json['summary'] as Map<String, dynamic>;
    final categories = json['categories'] as Map<String, dynamic>;
    final expenseCategories = categories['expenseCategories'] as List<dynamic>;
    final incomeCategories = categories['incomeCategories'] as List<dynamic>;
    final behavior = json['behavior'] as Map<String, dynamic>;
    final dailyTotals = behavior['dailyTotals'] as List<dynamic>;
    final budgets = json['budgets'] as Map<String, dynamic>;
    final budgetItems = budgets['items'] as List<dynamic>;

    final rows = <List<Object?>>[
      ['METADATA'],
      ['field', 'value'],
      ['schemaVersion', _csvValue(metadata['schemaVersion'])],
      ['dataVersion', _csvValue(metadata['dataVersion'])],
      ['generatedAt', _csvValue(metadata['generatedAt'])],
      ['periodStart', _csvValue(metadata['periodStart'])],
      ['periodEnd', _csvValue(metadata['periodEnd'])],
      ['currency', _csvValue(metadata['currency'])],
      [
        'totalTransactionsInPeriod',
        _csvValue(metadata['totalTransactionsInPeriod']),
      ],
      ['excludedTransfers', _csvValue(metadata['excludedTransfers'])],
      ['excludedSavingsGoal', _csvValue(metadata['excludedSavingsGoal'])],
      ['excludedDeleted', _csvValue(metadata['excludedDeleted'])],
      const <Object?>[],
      ['SUMMARY'],
      ['field', 'value'],
      ['totalIncome', _csvValue(summary['totalIncome'])],
      ['totalExpense', _csvValue(summary['totalExpense'])],
      ['netCashFlow', _csvValue(summary['netCashFlow'])],
      ['transferFeeTotal', _csvValue(summary['transferFeeTotal'])],
      ['savingsRate', _csvValue(summary['savingsRate'])],
      [
        'operatingTransactionCount',
        _csvValue(summary['operatingTransactionCount']),
      ],
      ['incomeCount', _csvValue(summary['incomeCount'])],
      ['expenseCount', _csvValue(summary['expenseCount'])],
      ['expenseChangePct', _csvValue(summary['expenseChangePct'])],
      ['incomeChangePct', _csvValue(summary['incomeChangePct'])],
      const <Object?>[],
      ['CATEGORY_TOTALS'],
      ['field', 'value'],
      [
        'expenseCategorizedTotal',
        _csvValue(categories['expenseCategorizedTotal']),
      ],
      const <Object?>[],
      ['EXPENSE_CATEGORIES'],
      ['category', 'amount', 'sharePct', 'count', 'averageAmount', 'maxAmount'],
      for (final raw in expenseCategories)
        [
          _csvValue((raw as Map<String, dynamic>)['category']),
          _csvValue(raw['amount']),
          _csvValue(raw['sharePct']),
          _csvValue(raw['count']),
          _csvValue(raw['averageAmount']),
          _csvValue(raw['maxAmount']),
        ],
      const <Object?>[],
      ['INCOME_CATEGORIES'],
      ['category', 'amount', 'sharePct', 'count', 'averageAmount', 'maxAmount'],
      for (final raw in incomeCategories)
        [
          _csvValue((raw as Map<String, dynamic>)['category']),
          _csvValue(raw['amount']),
          _csvValue(raw['sharePct']),
          _csvValue(raw['count']),
          _csvValue(raw['averageAmount']),
          _csvValue(raw['maxAmount']),
        ],
      const <Object?>[],
      ['DAILY_BREAKDOWN'],
      ['date', 'income', 'expense'],
      for (final raw in dailyTotals)
        [
          _csvValue((raw as Map<String, dynamic>)['date']),
          _csvValue(raw['income']),
          _csvValue(raw['expense']),
        ],
    ];

    if (budgetItems.isNotEmpty) {
      rows
        ..add(const <Object?>[])
        ..add(['BUDGET_SUMMARY'])
        ..add(['field', 'value'])
        ..add(['overBudgetCount', _csvValue(budgets['overBudgetCount'])])
        ..add(['nearLimitCount', _csvValue(budgets['nearLimitCount'])])
        ..add(const <Object?>[])
        ..add(['BUDGETS'])
        ..add(['category', 'limit', 'spent', 'remaining', 'usagePct', 'status']);
      for (final raw in budgetItems) {
        final budget = raw as Map<String, dynamic>;
        rows.add([
          _csvValue(budget['category']),
          _csvValue(budget['limit']),
          _csvValue(budget['spent']),
          _csvValue(budget['remaining']),
          _csvValue(budget['usagePct']),
          _csvValue(budget['status']),
        ]);
      }
    }

    return '\uFEFF${_csvConverter.convert(rows)}';
  }

  /// Xuất [FinancialReport] ra bytes CSV UTF-8 kèm BOM (`EF BB BF`).
  Uint8List buildCsvBytes(FinancialReport report) {
    return Uint8List.fromList(utf8.encode(buildCsvString(report)));
  }

  /// Xuất [FinancialReport] ra workbook Excel (.xlsx) chuẩn hóa.
  ///
  /// Đọc trực tiếp từ [FinancialReport.toJson] để đồng bộ chính sách làm tròn
  /// và số liệu giữa JSON / CSV / Excel (không truy vấn DB, không tính toán lại).
  ///
  /// Các sheet được tạo:
  /// - `Summary` (metadata + tổng quan thu/chi)
  /// - `Categories` (chi tiêu & thu nhập theo danh mục)
  /// - `Daily Breakdown` (thu/chi theo ngày có sẵn trong model)
  /// - `Budget` (chỉ tạo khi [FinancialReport.budgets] có dữ liệu — đồng bộ CSV)
  ///
  /// Lưu ý: giữ nguyên [buildExcelBytes] cho luồng legacy hiện tại.
  Uint8List buildReportExcelBytes(FinancialReport report) {
    final json = report.toJson();
    final metadata = json['metadata'] as Map<String, dynamic>;
    final summary = json['summary'] as Map<String, dynamic>;
    final categories = json['categories'] as Map<String, dynamic>;
    final expenseCategories = categories['expenseCategories'] as List<dynamic>;
    final incomeCategories = categories['incomeCategories'] as List<dynamic>;
    final behavior = json['behavior'] as Map<String, dynamic>;
    final dailyTotals = behavior['dailyTotals'] as List<dynamic>;
    final budgets = json['budgets'] as Map<String, dynamic>;
    final budgetItems = budgets['items'] as List<dynamic>;

    final excel = Excel.createExcel();
    const defaultSheetName = 'Sheet1';

    final titleStyle = CellStyle(bold: true, fontSize: 14);
    final subtitleStyle = CellStyle(italic: true);
    final sectionStyle = CellStyle(
      bold: true,
      backgroundColorHex: ExcelColor.fromHexString('#E0F2F1'),
    );
    final headerStyle = CellStyle(
      bold: true,
      backgroundColorHex: ExcelColor.fromHexString('#00796B'),
      fontColorHex: ExcelColor.white,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
    );
    final textStyle = CellStyle(horizontalAlign: HorizontalAlign.Left);
    final intStyle = CellStyle(
      horizontalAlign: HorizontalAlign.Right,
      numberFormat: NumFormat.standard_3,
    );
    final currencyStyle = CellStyle(
      horizontalAlign: HorizontalAlign.Right,
      numberFormat: NumFormat.custom(formatCode: '#,##0" VND"'),
    );
    // FinancialReport lưu phần trăm theo thang 0–100 (vd 97.48 = 97.48%).
    // Không dùng NumFormat.standard_10 ('0.00%') vì Excel sẽ nhân thêm 100.
    final percentStyle = CellStyle(
      horizontalAlign: HorizontalAlign.Right,
      numberFormat: NumFormat.custom(formatCode: '0.00"%"'),
    );
    final dateStyle = CellStyle(
      horizontalAlign: HorizontalAlign.Left,
      numberFormat: NumFormat.custom(formatCode: 'dd/mm/yyyy'),
    );

    // ── Sheet 1: Summary ──
    const summarySheetName = 'Summary';
    final summarySheet = excel[summarySheetName];
    _writeTitle(
      summarySheet,
      title: 'Báo cáo tài chính',
      subtitle:
          'Kỳ báo cáo: ${metadata['periodStart']} - ${metadata['periodEnd']} (${metadata['currency']})',
      lastColumnIndex: 2,
      titleStyle: titleStyle,
      subtitleStyle: subtitleStyle,
    );

    var r = 3;
    _writeSectionBanner(summarySheet, r++, 'METADATA', 2, sectionStyle);
    _writeHeaderRow(
      summarySheet,
      r++,
      const ['Chỉ số', 'Mã trường', 'Giá trị'],
      headerStyle,
    );
    final metadataEntries = <(String, String, Object?, CellStyle)>[
      ('Phiên bản schema', 'schemaVersion', metadata['schemaVersion'], intStyle),
      ('Mã phiên bản dữ liệu', 'dataVersion', metadata['dataVersion'], textStyle),
      ('Thời điểm tạo', 'generatedAt', metadata['generatedAt'], textStyle),
      ('Ngày bắt đầu kỳ', 'periodStart', metadata['periodStart'], dateStyle),
      ('Ngày kết thúc kỳ', 'periodEnd', metadata['periodEnd'], dateStyle),
      ('Tiền tệ', 'currency', metadata['currency'], textStyle),
      (
        'Tổng giao dịch trong kỳ',
        'totalTransactionsInPeriod',
        metadata['totalTransactionsInPeriod'],
        intStyle,
      ),
      (
        'Chuyển tiền nội bộ đã loại',
        'excludedTransfers',
        metadata['excludedTransfers'],
        intStyle,
      ),
      (
        'Giao dịch mục tiêu đã loại',
        'excludedSavingsGoal',
        metadata['excludedSavingsGoal'],
        intStyle,
      ),
      ('Giao dịch đã xóa', 'excludedDeleted', metadata['excludedDeleted'], intStyle),
    ];
    for (final (label, key, value, style) in metadataEntries) {
      _setStyledCell(summarySheet, 0, r, TextCellValue(label), textStyle);
      _setStyledCell(summarySheet, 1, r, TextCellValue(key), textStyle);
      _setStyledCell(
        summarySheet,
        2,
        r,
        style == dateStyle ? _toDateOrTextCell(value) : _toCellValue(value),
        style,
      );
      r++;
    }

    r++;
    _writeSectionBanner(summarySheet, r++, 'SUMMARY', 2, sectionStyle);
    _writeHeaderRow(
      summarySheet,
      r++,
      const ['Chỉ số', 'Mã trường', 'Giá trị'],
      headerStyle,
    );
    final summaryEntries = <(String, String, Object?, CellStyle)>[
      ('Tổng thu nhập', 'totalIncome', summary['totalIncome'], currencyStyle),
      ('Tổng chi tiêu', 'totalExpense', summary['totalExpense'], currencyStyle),
      ('Dòng tiền ròng', 'netCashFlow', summary['netCashFlow'], currencyStyle),
      (
        'Tổng phí chuyển khoản',
        'transferFeeTotal',
        summary['transferFeeTotal'],
        currencyStyle,
      ),
      ('Tỷ lệ tiết kiệm (%)', 'savingsRate', summary['savingsRate'], percentStyle),
      (
        'Số giao dịch hoạt động',
        'operatingTransactionCount',
        summary['operatingTransactionCount'],
        intStyle,
      ),
      ('Số giao dịch thu', 'incomeCount', summary['incomeCount'], intStyle),
      ('Số giao dịch chi', 'expenseCount', summary['expenseCount'], intStyle),
      (
        'Thay đổi chi tiêu so với kỳ trước (%)',
        'expenseChangePct',
        summary['expenseChangePct'],
        percentStyle,
      ),
      (
        'Thay đổi thu nhập so với kỳ trước (%)',
        'incomeChangePct',
        summary['incomeChangePct'],
        percentStyle,
      ),
      (
        'Tổng chi theo danh mục (chưa gồm phí)',
        'expenseCategorizedTotal',
        categories['expenseCategorizedTotal'],
        currencyStyle,
      ),
    ];
    for (final (label, key, value, style) in summaryEntries) {
      _setStyledCell(summarySheet, 0, r, TextCellValue(label), textStyle);
      _setStyledCell(summarySheet, 1, r, TextCellValue(key), textStyle);
      _setStyledCell(summarySheet, 2, r, _toCellValue(value), style);
      r++;
    }
    summarySheet.setColumnWidth(0, 36);
    summarySheet.setColumnWidth(1, 28);
    summarySheet.setColumnWidth(2, 44);

    // ── Sheet 2: Categories ──
    const categoriesSheetName = 'Categories';
    final categoriesSheet = excel[categoriesSheetName];
    _writeTitle(
      categoriesSheet,
      title: 'Phân tích theo danh mục',
      subtitle:
          'Kỳ báo cáo: ${metadata['periodStart']} - ${metadata['periodEnd']}',
      lastColumnIndex: 6,
      titleStyle: titleStyle,
      subtitleStyle: subtitleStyle,
    );
    _writeHeaderRow(
      categoriesSheet,
      2,
      const [
        'Loại',
        'Danh mục',
        'Số tiền (VND)',
        'Tỷ trọng (%)',
        'Số giao dịch',
        'Trung bình (VND)',
        'Lớn nhất (VND)',
      ],
      headerStyle,
    );
    var catRow = 3;
    for (final raw in expenseCategories) {
      final item = raw as Map<String, dynamic>;
      _writeCategoryRow(
        categoriesSheet,
        catRow++,
        'Chi tiêu',
        item,
        textStyle,
        currencyStyle,
        percentStyle,
        intStyle,
      );
    }
    for (final raw in incomeCategories) {
      final item = raw as Map<String, dynamic>;
      _writeCategoryRow(
        categoriesSheet,
        catRow++,
        'Thu nhập',
        item,
        textStyle,
        currencyStyle,
        percentStyle,
        intStyle,
      );
    }
    categoriesSheet.setColumnWidth(0, 14);
    categoriesSheet.setColumnWidth(1, 28);
    categoriesSheet.setColumnWidth(2, 20);
    categoriesSheet.setColumnWidth(3, 16);
    categoriesSheet.setColumnWidth(4, 15);
    categoriesSheet.setColumnWidth(5, 20);
    categoriesSheet.setColumnWidth(6, 20);

    // ── Sheet 3: Daily Breakdown ──
    const dailySheetName = 'Daily Breakdown';
    final dailySheet = excel[dailySheetName];
    _writeTitle(
      dailySheet,
      title: 'Biến động thu chi theo ngày',
      subtitle:
          'Kỳ báo cáo: ${metadata['periodStart']} - ${metadata['periodEnd']}',
      lastColumnIndex: 2,
      titleStyle: titleStyle,
      subtitleStyle: subtitleStyle,
    );
    _writeHeaderRow(
      dailySheet,
      2,
      const ['Ngày', 'Thu nhập (VND)', 'Chi tiêu (VND)'],
      headerStyle,
    );
    var dailyRow = 3;
    for (final raw in dailyTotals) {
      final day = raw as Map<String, dynamic>;
      _setStyledCell(
        dailySheet,
        0,
        dailyRow,
        _toDateOrTextCell(day['date']),
        dateStyle,
      );
      _setStyledCell(
        dailySheet,
        1,
        dailyRow,
        _toCellValue(day['income']),
        currencyStyle,
      );
      _setStyledCell(
        dailySheet,
        2,
        dailyRow,
        _toCellValue(day['expense']),
        currencyStyle,
      );
      dailyRow++;
    }
    dailySheet.setColumnWidth(0, 16);
    dailySheet.setColumnWidth(1, 22);
    dailySheet.setColumnWidth(2, 22);

    // ── Sheet 4: Budget (chỉ tạo khi có dữ liệu, đồng bộ hành vi CSV) ──
    if (budgetItems.isNotEmpty) {
      const budgetSheetName = 'Budget';
      final budgetSheet = excel[budgetSheetName];
      _writeTitle(
        budgetSheet,
        title: 'Ngân sách',
        subtitle:
            'Kỳ báo cáo: ${metadata['periodStart']} - ${metadata['periodEnd']}',
        lastColumnIndex: 5,
        titleStyle: titleStyle,
        subtitleStyle: subtitleStyle,
      );
      _writeSectionBanner(budgetSheet, 3, 'BUDGET_SUMMARY', 1, sectionStyle);
      _setStyledCell(
        budgetSheet,
        0,
        4,
        TextCellValue('Số ngân sách vượt hạn mức'),
        textStyle,
      );
      _setStyledCell(
        budgetSheet,
        1,
        4,
        _toCellValue(budgets['overBudgetCount']),
        intStyle,
      );
      _setStyledCell(
        budgetSheet,
        0,
        5,
        TextCellValue('Số ngân sách gần hạn mức'),
        textStyle,
      );
      _setStyledCell(
        budgetSheet,
        1,
        5,
        _toCellValue(budgets['nearLimitCount']),
        intStyle,
      );

      _writeHeaderRow(
        budgetSheet,
        7,
        const [
          'Danh mục',
          'Hạn mức (VND)',
          'Đã chi (VND)',
          'Còn lại (VND)',
          'Tỷ lệ sử dụng (%)',
          'Trạng thái',
        ],
        headerStyle,
      );
      var budgetRow = 8;
      for (final raw in budgetItems) {
        final budget = raw as Map<String, dynamic>;
        _setStyledCell(
          budgetSheet,
          0,
          budgetRow,
          _toCellValue(budget['category']),
          textStyle,
        );
        _setStyledCell(
          budgetSheet,
          1,
          budgetRow,
          _toCellValue(budget['limit']),
          currencyStyle,
        );
        _setStyledCell(
          budgetSheet,
          2,
          budgetRow,
          _toCellValue(budget['spent']),
          currencyStyle,
        );
        _setStyledCell(
          budgetSheet,
          3,
          budgetRow,
          _toCellValue(budget['remaining']),
          currencyStyle,
        );
        _setStyledCell(
          budgetSheet,
          4,
          budgetRow,
          _toCellValue(budget['usagePct']),
          percentStyle,
        );
        _setStyledCell(
          budgetSheet,
          5,
          budgetRow,
          _toCellValue(budget['status']),
          textStyle,
        );
        budgetRow++;
      }
      budgetSheet.setColumnWidth(0, 28);
      budgetSheet.setColumnWidth(1, 20);
      budgetSheet.setColumnWidth(2, 20);
      budgetSheet.setColumnWidth(3, 20);
      budgetSheet.setColumnWidth(4, 18);
      budgetSheet.setColumnWidth(5, 14);
    }

    excel.setDefaultSheet(summarySheetName);
    if (excel.tables.containsKey(defaultSheetName)) {
      excel.delete(defaultSheetName);
    }

    final bytes = excel.encode();
    if (bytes == null) {
      throw Exception('Không thể tạo file Excel.');
    }
    return Uint8List.fromList(bytes);
  }

  /// Xuất [FinancialReport] ra bytes PDF (.pdf) chuẩn hóa, hoạt động hoàn toàn offline
  /// bằng bộ font Noto Sans được bundle trong `assets/fonts/`.
  ///
  /// Trả về `Future<Uint8List>` vì nạp TTF từ Flutter [AssetBundle] và `pw.Document.save()`
  /// đều là tác vụ bất đồng bộ. Giữ nguyên [buildPdfBytes] cho luồng legacy hiện tại.
  Future<Uint8List> buildReportPdfBytes(
    FinancialReport report, {
    String? locale,
    AssetBundle? assetBundle,
  }) {
    return ReportPdfExporter.buildReportPdfBytes(
      report,
      locale: locale,
      assetBundle: assetBundle,
    );
  }

  /// Tạo bytes cho định dạng chuẩn [format] từ CÙNG MỘT instance [FinancialReport].
  Future<Uint8List> buildReportBytes(
    FinancialReport report, {
    required ReportExportFormat format,
    String? locale,
    AssetBundle? assetBundle,
  }) async {
    switch (format) {
      case ReportExportFormat.pdf:
        return buildReportPdfBytes(
          report,
          locale: locale,
          assetBundle: assetBundle,
        );
      case ReportExportFormat.excel:
        return buildReportExcelBytes(report);
      case ReportExportFormat.csv:
        return buildCsvBytes(report);
      case ReportExportFormat.json:
        return buildJsonBytes(report);
    }
  }

  /// Sinh tên tệp an toàn trên Windows/Android/iOS và nhất quán giữa 4 định dạng của cùng kỳ.
  String buildCanonicalFileName({
    required ReportExportFormat format,
    required DateTime start,
    required DateTime end,
  }) {
    final startStr = DateFormat('dd_MM_yyyy').format(start);
    final endStr = DateFormat('dd_MM_yyyy').format(end);
    return 'report_${startStr}_to_$endStr.${format.extension}';
  }

  /// Lưu bytes báo cáo chuẩn với đúng extension và MIME type cho cả 4 định dạng.
  /// Giữ nguyên [saveToDeviceDownloads] cho caller legacy.
  Future<String> saveReportFile({
    required Uint8List bytes,
    required String fileName,
    required ReportExportFormat format,
  }) async {
    final suffix = '.${format.extension}';
    final safeFileName = fileName
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .trim();
    final normalizedName = safeFileName.toLowerCase().endsWith(suffix)
        ? safeFileName
        : '$safeFileName$suffix';

    if (Platform.isAndroid) {
      final hasPermission = await _ensureAndroidDownloadPermission();
      if (!hasPermission) {
        throw Exception(
          'Chưa có quyền lưu vào bộ nhớ máy. '
          'Hãy cấp quyền "Quản lý tất cả tệp" cho ứng dụng rồi thử lại.',
        );
      }

      const downloadPath = '/storage/emulated/0/Download';
      final dir = Directory(downloadPath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }

      final outFile = File('$downloadPath/$normalizedName');
      await outFile.writeAsBytes(bytes, flush: true);
      return outFile.path;
    }

    final baseName = normalizedName.substring(
      0,
      normalizedName.length - suffix.length,
    );
    final result = await FileSaver.instance.saveFile(
      name: baseName,
      bytes: bytes,
      fileExtension: format.extension,
      mimeType: format.fileSaverMimeType,
    );

    if (result.isEmpty) {
      throw const ReportExportCancelledException();
    }
    return result;
  }

  static void _writeTitle(
    Sheet sheet, {
    required String title,
    required String subtitle,
    required int lastColumnIndex,
    required CellStyle titleStyle,
    required CellStyle subtitleStyle,
  }) {
    _setStyledCell(sheet, 0, 0, TextCellValue(title), titleStyle);
    _setStyledCell(sheet, 0, 1, TextCellValue(subtitle), subtitleStyle);
    if (lastColumnIndex > 0) {
      sheet.merge(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0),
        CellIndex.indexByColumnRow(columnIndex: lastColumnIndex, rowIndex: 0),
      );
      sheet.merge(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 1),
        CellIndex.indexByColumnRow(columnIndex: lastColumnIndex, rowIndex: 1),
      );
    }
  }

  static void _writeSectionBanner(
    Sheet sheet,
    int rowIndex,
    String title,
    int lastColumnIndex,
    CellStyle style,
  ) {
    _setStyledCell(sheet, 0, rowIndex, TextCellValue(title), style);
    if (lastColumnIndex > 0) {
      sheet.merge(
        CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: rowIndex),
        CellIndex.indexByColumnRow(
          columnIndex: lastColumnIndex,
          rowIndex: rowIndex,
        ),
      );
    }
  }

  static void _writeHeaderRow(
    Sheet sheet,
    int rowIndex,
    List<String> headers,
    CellStyle headerStyle,
  ) {
    for (var col = 0; col < headers.length; col++) {
      _setStyledCell(
        sheet,
        col,
        rowIndex,
        TextCellValue(headers[col]),
        headerStyle,
      );
    }
  }

  static void _writeCategoryRow(
    Sheet sheet,
    int rowIndex,
    String typeLabel,
    Map<String, dynamic> item,
    CellStyle textStyle,
    CellStyle currencyStyle,
    CellStyle percentStyle,
    CellStyle intStyle,
  ) {
    _setStyledCell(sheet, 0, rowIndex, TextCellValue(typeLabel), textStyle);
    _setStyledCell(sheet, 1, rowIndex, _toCellValue(item['category']), textStyle);
    _setStyledCell(
      sheet,
      2,
      rowIndex,
      _toCellValue(item['amount']),
      currencyStyle,
    );
    _setStyledCell(
      sheet,
      3,
      rowIndex,
      _toCellValue(item['sharePct']),
      percentStyle,
    );
    _setStyledCell(sheet, 4, rowIndex, _toCellValue(item['count']), intStyle);
    _setStyledCell(
      sheet,
      5,
      rowIndex,
      _toCellValue(item['averageAmount']),
      currencyStyle,
    );
    _setStyledCell(
      sheet,
      6,
      rowIndex,
      _toCellValue(item['maxAmount']),
      currencyStyle,
    );
  }

  static void _setStyledCell(
    Sheet sheet,
    int columnIndex,
    int rowIndex,
    CellValue? value,
    CellStyle style,
  ) {
    final cell = sheet.cell(
      CellIndex.indexByColumnRow(columnIndex: columnIndex, rowIndex: rowIndex),
    );
    cell.value = value;
    cell.cellStyle = style;
  }

  static CellValue? _toCellValue(Object? value) {
    if (value == null) return null;
    if (value is int) return IntCellValue(value);
    if (value is double) {
      if (!value.isFinite) return TextCellValue(value.toString());
      if (value == value.truncateToDouble()) return IntCellValue(value.toInt());
      return DoubleCellValue(value);
    }
    if (value is bool) return BoolCellValue(value);
    return TextCellValue(value.toString());
  }

  static CellValue? _toDateOrTextCell(Object? value) {
    if (value == null) return null;
    final parsed = DateTime.tryParse(value.toString());
    if (parsed == null) return TextCellValue(value.toString());
    return DateCellValue(year: parsed.year, month: parsed.month, day: parsed.day);
  }

  static Object _csvValue(Object? value) {
    if (value == null) return '';
    if (value is double && value.isFinite && value == value.truncateToDouble()) {
      return value.toInt();
    }
    return value;
  }

  /// 3) Tạo bytes PDF
  Future<Uint8List> buildPdfBytes({
    required List<TransactionModel> transactions,
    required DateTimeRange range,
  }) async {
    final pdf = pw.Document();
    final regularFont = await PdfGoogleFonts.notoSansRegular();
    final boldFont = await PdfGoogleFonts.notoSansBold();

    final total = transactions.fold<double>(0.0, (sum, tx) => sum + tx.amount);
    final dateFmt = DateFormat('dd/MM/yyyy');

    pdf.addPage(
      pw.MultiPage(
        pageTheme: pw.PageTheme(
          margin: const pw.EdgeInsets.all(24),
          theme: pw.ThemeData.withFont(base: regularFont, bold: boldFont),
        ),
        build: (context) => [
          pw.Text(
            'Báo cáo chi tiêu',
            style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 8),
          pw.Text(
            'Khoảng thời gian: ${dateFmt.format(range.start)} - ${dateFmt.format(range.end)}',
            style: const pw.TextStyle(fontSize: 12),
          ),
          pw.SizedBox(height: 16),
          pw.TableHelper.fromTextArray(
            border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.6),
            headerStyle: pw.TextStyle(
              font: boldFont,
              fontSize: 11,
              color: PdfColors.white,
            ),
            headerDecoration: const pw.BoxDecoration(color: PdfColors.teal700),
            cellStyle: const pw.TextStyle(fontSize: 10),
            cellAlignment: pw.Alignment.centerLeft,
            headerAlignment: pw.Alignment.centerLeft,
            columnWidths: {
              0: const pw.FixedColumnWidth(70),
              1: const pw.FlexColumnWidth(2),
              2: const pw.FixedColumnWidth(90),
              3: const pw.FlexColumnWidth(3),
            },
            headers: const ['Ngày', 'Danh mục', 'Số tiền', 'Ghi chú'],
            data: transactions
                .map(
                  (tx) => [
                    dateFmt.format(tx.date),
                    tx.category,
                    NumberFormat.currency(
                      locale: 'vi_VN',
                      symbol: 'đ',
                      decimalDigits: 0,
                    ).format(tx.amount),
                    tx.description.isEmpty ? '-' : tx.description,
                  ],
                )
                .toList(),
          ),
          pw.SizedBox(height: 14),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Container(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 8,
              ),
              decoration: pw.BoxDecoration(
                color: PdfColors.teal50,
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: pw.Text(
                'Tổng chi tiêu: ${NumberFormat.currency(locale: 'vi_VN', symbol: 'đ', decimalDigits: 0).format(total)}',
                style: pw.TextStyle(
                  fontWeight: pw.FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return pdf.save();
  }

  /// 4) Tạo bytes Excel (.xlsx)
  Future<Uint8List> buildExcelBytes({
    required List<TransactionModel> transactions,
    required DateTimeRange range,
  }) async {
    final excel = Excel.createExcel();
    final sheetName = 'BaoCao';
    final Sheet sheet = excel[sheetName];

    // Header
    sheet.cell(CellIndex.indexByString('A1')).value = TextCellValue(
      'Báo cáo chi tiêu',
    );
    sheet.merge(CellIndex.indexByString('A1'), CellIndex.indexByString('D1'));
    sheet.cell(CellIndex.indexByString('A2')).value = TextCellValue(
      'Khoảng thời gian: ${DateFormat('dd/MM/yyyy').format(range.start)} - ${DateFormat('dd/MM/yyyy').format(range.end)}',
    );
    sheet.merge(CellIndex.indexByString('A2'), CellIndex.indexByString('D2'));

    sheet.cell(CellIndex.indexByString('A4')).value = TextCellValue('Ngày');
    sheet.cell(CellIndex.indexByString('B4')).value = TextCellValue('Danh mục');
    sheet.cell(CellIndex.indexByString('C4')).value = TextCellValue('Số tiền');
    sheet.cell(CellIndex.indexByString('D4')).value = TextCellValue('Ghi chú');

    final headerStyle = CellStyle(
      bold: true,
      horizontalAlign: HorizontalAlign.Center,
      verticalAlign: VerticalAlign.Center,
    );
    for (final col in ['A4', 'B4', 'C4', 'D4']) {
      sheet.cell(CellIndex.indexByString(col)).cellStyle = headerStyle;
    }

    var row = 5;
    double total = 0;
    for (final tx in transactions) {
      total += tx.amount;
      sheet.cell(CellIndex.indexByString('A$row')).value = TextCellValue(
        DateFormat('dd/MM/yyyy').format(tx.date),
      );
      sheet.cell(CellIndex.indexByString('B$row')).value = TextCellValue(
        tx.category,
      );
      sheet.cell(CellIndex.indexByString('C$row')).value = TextCellValue(
        NumberFormat.currency(
          locale: 'vi_VN',
          symbol: 'đ',
          decimalDigits: 0,
        ).format(tx.amount),
      );
      sheet.cell(CellIndex.indexByString('D$row')).value = TextCellValue(
        tx.description.isEmpty ? '-' : tx.description,
      );
      row++;
    }

    sheet.cell(CellIndex.indexByString('A$row')).value = TextCellValue('Tổng');
    sheet.merge(
      CellIndex.indexByString('A$row'),
      CellIndex.indexByString('B$row'),
    );
    sheet.cell(CellIndex.indexByString('C$row')).value = TextCellValue(
      NumberFormat.currency(
        locale: 'vi_VN',
        symbol: 'đ',
        decimalDigits: 0,
      ).format(total),
    );
    sheet.cell(CellIndex.indexByString('A$row')).cellStyle = CellStyle(
      bold: true,
    );
    sheet.cell(CellIndex.indexByString('C$row')).cellStyle = CellStyle(
      bold: true,
    );

    sheet.setColumnWidth(0, 16);
    sheet.setColumnWidth(1, 22);
    sheet.setColumnWidth(2, 18);
    sheet.setColumnWidth(3, 35);

    final bytes = excel.encode();
    if (bytes == null) {
      throw Exception('Không thể tạo file Excel.');
    }
    return Uint8List.fromList(bytes);
  }

  Future<File> saveToTempFile({
    required Uint8List bytes,
    required String fileName,
  }) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<String> saveToDeviceDownloads({
    required Uint8List bytes,
    required String fileName,
    required String format,
  }) async {
    if (Platform.isAndroid) {
      final hasPermission = await _ensureAndroidDownloadPermission();
      if (!hasPermission) {
        throw Exception(
          'Chưa có quyền lưu vào bộ nhớ máy. '
          'Hãy cấp quyền "Quản lý tất cả tệp" cho ứng dụng rồi thử lại.',
        );
      }

      const downloadPath = '/storage/emulated/0/Download';
      final dir = Directory(downloadPath);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }

      final outFile = File('$downloadPath/$fileName');
      await outFile.writeAsBytes(bytes, flush: true);
      return outFile.path;
    }

    final ext = format.toLowerCase() == 'pdf' ? 'pdf' : 'xlsx';
    final mimeType = format.toLowerCase() == 'pdf'
        ? MimeType.pdf
        : MimeType.microsoftExcel;

    final result = await FileSaver.instance.saveFile(
      name: fileName.replaceAll('.$ext', ''),
      bytes: bytes,
      fileExtension: ext,
      mimeType: mimeType,
    );

    if (result.isEmpty) {
      throw Exception('Bạn đã hủy chọn thư mục lưu file.');
    }
    return result;
  }

  Future<bool> _ensureAndroidDownloadPermission() async {
    // Android 11+ thường cần MANAGE_EXTERNAL_STORAGE để ghi trực tiếp
    // vào /storage/emulated/0/Download.
    if (await Permission.manageExternalStorage.isGranted) return true;

    final manageStatus = await Permission.manageExternalStorage.request();
    if (manageStatus.isGranted) return true;

    // Fallback cho một số thiết bị Android cũ hơn
    if (await Permission.storage.isGranted) return true;
    final storageStatus = await Permission.storage.request();
    return storageStatus.isGranted;
  }

  String buildFileName({required String format, required DateTimeRange range}) {
    final start = DateFormat('dd_MM_yyyy').format(range.start);
    final end = DateFormat('dd_MM_yyyy').format(range.end);
    final ext = format.toLowerCase() == 'pdf' ? 'pdf' : 'xlsx';
    return 'report_${start}_to_$end.$ext';
  }
}
