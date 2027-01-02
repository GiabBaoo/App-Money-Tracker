import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/financial_report.dart';
import '../utils/currency_format_utils.dart';
import 'financial_calculation_service.dart' show DailyTotal;
import 'language_service.dart';

/// Xuất [FinancialReport] chuẩn hóa sang tài liệu PDF (.pdf) chạy hoàn toàn offline.
///
/// - Chỉ đọc các trường đã tính sẵn trong [FinancialReport] (không query DB/Firestore,
///   không tính lại tổng tiền, tỷ lệ hay ngân sách).
/// - Nhúng font tĩnh Noto Sans Regular & Bold từ `assets/fonts/` qua Flutter [AssetBundle]
///   (không gọi `PdfGoogleFonts` hay tải font từ Internet).
class ReportPdfExporter {
  const ReportPdfExporter._();

  static const String regularFontAsset = 'assets/fonts/NotoSans-Regular.ttf';
  static const String boldFontAsset = 'assets/fonts/NotoSans-Bold.ttf';

  static final Expando<Future<({pw.Font regular, pw.Font bold})>> _fontCache =
      Expando<Future<({pw.Font regular, pw.Font bold})>>('reportPdfFontCache');

  static const PdfColor _primary = PdfColor.fromInt(0xFF0F766E);
  static const PdfColor _primarySoft = PdfColor.fromInt(0xFFF0FDFA);
  static const PdfColor _surface = PdfColor.fromInt(0xFFF8FAFC);
  static const PdfColor _border = PdfColor.fromInt(0xFFCBD5E1);
  static const PdfColor _borderLight = PdfColor.fromInt(0xFFE2E8F0);
  static const PdfColor _textPrimary = PdfColor.fromInt(0xFF0F172A);
  static const PdfColor _textMuted = PdfColor.fromInt(0xFF475569);
  static const PdfColor _incomeGreen = PdfColor.fromInt(0xFF15803D);
  static const PdfColor _expenseRed = PdfColor.fromInt(0xFFB91C1C);
  static const PdfColor _warningAmber = PdfColor.fromInt(0xFFB45309);

  /// Nạp cặp font Noto Sans (Regular & Bold) từ [AssetBundle] cục bộ và lưu cache theo bundle.
  static Future<({pw.Font regular, pw.Font bold})> loadFonts({
    AssetBundle? assetBundle,
  }) {
    final bundle = assetBundle ?? rootBundle;
    final cached = _fontCache[bundle];
    if (cached != null) return cached;

    final future = () async {
      final regularData = await bundle.load(regularFontAsset);
      final boldData = await bundle.load(boldFontAsset);
      return (
        regular: pw.Font.ttf(regularData),
        bold: pw.Font.ttf(boldData),
      );
    }();

    _fontCache[bundle] = future;
    future.catchError((Object _) {
      _fontCache[bundle] = null;
      throw StateError('Failed to load bundled Noto Sans PDF fonts.');
    });
    return future;
  }

  /// Tạo bytes PDF A4 từ [FinancialReport] chuẩn hóa.
  ///
  /// [locale]: `'vi'` hoặc `'en'` (mặc định đọc theo [LanguageService.instance.currentLanguage],
  /// fallback `'vi'`).
  /// [assetBundle]: tùy chọn để kiểm thử hoặc cung cấp bundle tùy biến (mặc định [rootBundle]).
  static Future<Uint8List> buildReportPdfBytes(
    FinancialReport report, {
    String? locale,
    AssetBundle? assetBundle,
  }) async {
    final normalizedCurrency = report.metadata.currency.trim().toUpperCase();
    if (normalizedCurrency != 'VND') {
      throw UnsupportedError(
        'MVP chỉ hỗ trợ xuất PDF tiền tệ VND, không hỗ trợ: ${report.metadata.currency}',
      );
    }

    final isEn = _resolveIsEnglish(locale);
    final fonts = await loadFonts(assetBundle: assetBundle);
    final t = _PdfLabels(isEn: isEn);

    final pdf = pw.Document(
      title: t.reportTitle,
      author: 'Mono App',
      subject:
          '${t.periodLabel}: ${_fmtDate(report.metadata.periodStart, isEn)} - ${_fmtDate(report.metadata.periodEnd, isEn)}',
    );

    final baseStyle = pw.TextStyle(
      font: fonts.regular,
      fontSize: 9.5,
      color: _textPrimary,
      lineSpacing: 1.8,
    );
    final boldStyle = pw.TextStyle(
      font: fonts.bold,
      fontSize: 9.5,
      color: _textPrimary,
      lineSpacing: 1.8,
    );
    final mutedStyle = pw.TextStyle(
      font: fonts.regular,
      fontSize: 8.5,
      color: _textMuted,
      lineSpacing: 1.6,
    );

    final periodText =
        '${_fmtDate(report.metadata.periodStart, isEn)} - ${_fmtDate(report.metadata.periodEnd, isEn)}';
    final generatedText = _fmtDateTime(report.metadata.generatedAt, isEn);

    final isCompletelyEmpty =
        report.metadata.totalTransactionsInPeriod == 0 &&
        report.summary.totalIncome == 0 &&
        report.summary.totalExpense == 0 &&
        report.categories.expenseCategories.isEmpty &&
        report.categories.incomeCategories.isEmpty &&
        report.behavior.dailyTotals.isEmpty;

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(32, 30, 32, 38),
        theme: pw.ThemeData.withFont(
          base: fonts.regular,
          bold: fonts.bold,
        ),
        header: (context) {
          if (context.pageNumber == 1) return pw.SizedBox();
          return pw.Container(
            margin: const pw.EdgeInsets.only(bottom: 12),
            padding: const pw.EdgeInsets.only(bottom: 6),
            decoration: const pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: _borderLight, width: 0.7),
              ),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  t.reportTitle,
                  style: pw.TextStyle(
                    font: fonts.bold,
                    fontSize: 9,
                    color: _primary,
                  ),
                ),
                pw.Text(
                  '$periodText  •  $normalizedCurrency',
                  style: mutedStyle,
                ),
              ],
            ),
          );
        },
        footer: (context) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 10),
          padding: const pw.EdgeInsets.only(top: 6),
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              top: pw.BorderSide(color: _borderLight, width: 0.7),
            ),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                '${t.footerSource}  •  ${t.generatedAtLabel}: $generatedText',
                style: pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 8,
                  color: _textMuted,
                ),
              ),
              pw.Text(
                t.pageOf(context.pageNumber, context.pagesCount),
                style: pw.TextStyle(
                  font: fonts.bold,
                  fontSize: 8,
                  color: _textMuted,
                ),
              ),
            ],
          ),
        ),
        build: (context) => [
          _buildReportBanner(
            report: report,
            periodText: periodText,
            generatedText: generatedText,
            currency: normalizedCurrency,
            t: t,
            fonts: fonts,
          ),
          pw.SizedBox(height: 14),

          // ── 1. TỔNG QUAN TÀI CHÍNH ──
          _buildSectionHeading(t.sectionSummary, fonts),
          if (isCompletelyEmpty) ...[
            _buildEmptyCallout(t.emptyPeriodMessage, fonts),
            pw.SizedBox(height: 10),
          ],
          _buildSummaryKpiCards(report.summary, t, fonts),
          pw.SizedBox(height: 10),
          _buildSummaryDetailTable(
            report: report,
            t: t,
            baseStyle: baseStyle,
            boldStyle: boldStyle,
          ),

          // ── 2. HÀNH VI CHI TIÊU ──
          pw.SizedBox(height: 16),
          _buildSectionHeading(t.sectionBehavior, fonts),
          _buildBehaviorSection(
            report.behavior,
            isEn: isEn,
            t: t,
            baseStyle: baseStyle,
            boldStyle: boldStyle,
            mutedStyle: mutedStyle,
            fonts: fonts,
          ),

          // ── 3. PHÂN TÍCH DANH MỤC ──
          pw.SizedBox(height: 16),
          _buildSectionHeading(t.sectionExpenseCategories, fonts),
          if (report.categories.expenseCategories.isEmpty)
            _buildEmptyCallout(t.emptyExpenseCategories, fonts)
          else
            _buildCategoryTable(
              items: report.categories.expenseCategories,
              t: t,
              fonts: fonts,
            ),

          if (report.categories.incomeCategories.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            _buildSectionHeading(t.sectionIncomeCategories, fonts),
            _buildCategoryTable(
              items: report.categories.incomeCategories,
              t: t,
              fonts: fonts,
            ),
          ],

          // ── 4. BIẾN ĐỘNG THEO NGÀY ──
          pw.SizedBox(height: 16),
          _buildSectionHeading(t.sectionDailyBreakdown, fonts),
          if (report.behavior.dailyTotals.isEmpty)
            _buildEmptyCallout(t.emptyDailyBreakdown, fonts)
          else
            _buildDailyTable(
              days: report.behavior.dailyTotals,
              isEn: isEn,
              t: t,
              fonts: fonts,
            ),

          // ── 5. NGÂN SÁCH (chỉ hiển thị khi có dữ liệu ngân sách) ──
          if (report.budgets.items.isNotEmpty) ...[
            pw.SizedBox(height: 16),
            _buildSectionHeading(t.sectionBudgets, fonts),
            _buildBudgetSummaryBar(report.budgets, t, fonts),
            pw.SizedBox(height: 8),
            _buildBudgetTable(
              items: report.budgets.items,
              t: t,
              fonts: fonts,
            ),
          ] else if (report.metadata.periodStart.year !=
                  report.metadata.periodEnd.year ||
              report.metadata.periodStart.month !=
                  report.metadata.periodEnd.month) ...[
            pw.SizedBox(height: 12),
            _buildEmptyCallout(
              isEn
                  ? 'Note: Monthly budgets are omitted for multi-month periods and are not compared against multi-month totals.'
                  : 'Lưu ý: Ngân sách tháng không áp dụng cho kỳ nhiều tháng và đã được bỏ qua trong báo cáo này.',
              fonts,
            ),
          ],

          // ── 6. MỤC TIÊU TÀI CHÍNH (chỉ hiển thị khi có mục tiêu) ──
          if (report.goals.items.isNotEmpty) ...[
            pw.SizedBox(height: 16),
            _buildSectionHeading(t.sectionGoals, fonts),
            pw.Container(
              width: double.infinity,
              margin: const pw.EdgeInsets.only(bottom: 8),
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 6,
              ),
              decoration: pw.BoxDecoration(
                color: _surface,
                borderRadius: pw.BorderRadius.circular(4),
                border: pw.Border.all(color: _borderLight, width: 0.6),
              ),
              child: pw.Text(
                '${t.totalGoalNetContribution}: ${_fmtVnd(report.goals.totalNetContribution)}',
                style: boldStyle,
              ),
            ),
            _buildGoalTable(
              items: report.goals.items,
              isEn: isEn,
              t: t,
              fonts: fonts,
            ),
          ],
        ],
      ),
    );

    return pdf.save();
  }

  static pw.Widget _buildReportBanner({
    required FinancialReport report,
    required String periodText,
    required String generatedText,
    required String currency,
    required _PdfLabels t,
    required ({pw.Font regular, pw.Font bold}) fonts,
  }) {
    final meta = report.metadata;
    final exclusionParts = <String>[
      if (meta.excludedTransfers > 0)
        '${t.excludedTransfers}: ${meta.excludedTransfers}',
      if (meta.excludedSavingsGoal > 0)
        '${t.excludedSavingsGoal}: ${meta.excludedSavingsGoal}',
      if (meta.excludedDeleted > 0)
        '${t.excludedDeleted}: ${meta.excludedDeleted}',
    ];

    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.all(14),
      decoration: pw.BoxDecoration(
        color: _primarySoft,
        borderRadius: pw.BorderRadius.circular(6),
        border: pw.Border.all(color: _primary, width: 0.9),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      t.reportTitle,
                      style: pw.TextStyle(
                        font: fonts.bold,
                        fontSize: 17,
                        color: _primary,
                      ),
                    ),
                    pw.SizedBox(height: 3),
                    pw.Text(
                      '${t.periodLabel}: $periodText',
                      style: pw.TextStyle(
                        font: fonts.bold,
                        fontSize: 10,
                        color: _textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 4,
                ),
                decoration: pw.BoxDecoration(
                  color: _primary,
                  borderRadius: pw.BorderRadius.circular(4),
                ),
                child: pw.Text(
                  currency,
                  style: pw.TextStyle(
                    font: fonts.bold,
                    fontSize: 9,
                    color: PdfColors.white,
                  ),
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 8),
          pw.Divider(color: _border, height: 1, thickness: 0.6),
          pw.SizedBox(height: 6),
          pw.Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              pw.Text(
                '${t.generatedAtLabel}: $generatedText',
                style: pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 8.5,
                  color: _textMuted,
                ),
              ),
              pw.Text(
                '${t.totalTransactionsInPeriod}: ${meta.totalTransactionsInPeriod}',
                style: pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 8.5,
                  color: _textMuted,
                ),
              ),
              if (exclusionParts.isNotEmpty)
                pw.Text(
                  exclusionParts.join('  •  '),
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 8.5,
                    color: _textMuted,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildSectionHeading(
    String title,
    ({pw.Font regular, pw.Font bold}) fonts,
  ) {
    return pw.Header(
      level: 1,
      margin: const pw.EdgeInsets.only(bottom: 8),
      padding: const pw.EdgeInsets.only(bottom: 4),
      decoration: const pw.BoxDecoration(
        border: pw.Border(
          bottom: pw.BorderSide(color: _primary, width: 1.1),
        ),
      ),
      child: pw.Text(
        title,
        style: pw.TextStyle(
          font: fonts.bold,
          fontSize: 11.5,
          color: _primary,
        ),
      ),
    );
  }

  static pw.Widget _buildEmptyCallout(
    String message,
    ({pw.Font regular, pw.Font bold}) fonts,
  ) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: pw.BoxDecoration(
        color: _surface,
        borderRadius: pw.BorderRadius.circular(5),
        border: pw.Border.all(color: _borderLight, width: 0.7),
      ),
      child: pw.Text(
        message,
        style: pw.TextStyle(
          font: fonts.regular,
          fontSize: 9.2,
          color: _textMuted,
        ),
      ),
    );
  }

  static pw.Widget _buildSummaryKpiCards(
    FinancialSummary s,
    _PdfLabels t,
    ({pw.Font regular, pw.Font bold}) fonts,
  ) {
    pw.Widget card({
      required String label,
      required String value,
      required PdfColor accent,
      String? subtext,
    }) {
      return pw.Expanded(
        child: pw.Container(
          constraints: const pw.BoxConstraints(minHeight: 62),
          padding: const pw.EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          decoration: pw.BoxDecoration(
            color: PdfColors.white,
            borderRadius: pw.BorderRadius.circular(5),
            border: pw.Border.all(color: _border, width: 0.6),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                label,
                style: pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 8.2,
                  color: _textMuted,
                ),
              ),
              pw.SizedBox(height: 4),
              pw.Text(
                value,
                style: pw.TextStyle(
                  font: fonts.bold,
                  fontSize: 11.5,
                  color: accent,
                ),
              ),
              if (subtext != null && subtext.isNotEmpty) ...[
                pw.SizedBox(height: 3),
                pw.Text(
                  subtext,
                  style: pw.TextStyle(
                    font: fonts.regular,
                    fontSize: 7.8,
                    color: _textMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final expenseSubParts = <String>[
      if (s.expenseChangePct != null)
        '${t.vsPrevPeriod}: ${_fmtSignedPct(s.expenseChangePct!)}',
      if (s.transferFeeTotal > 0)
        '${t.includesTransferFee}: ${_fmtVnd(s.transferFeeTotal)}',
    ];
    final incomeSub = s.incomeChangePct != null
        ? '${t.vsPrevPeriod}: ${_fmtSignedPct(s.incomeChangePct!)}'
        : '${s.incomeCount} ${t.transactionsUnit}';

    return pw.Column(
      children: [
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            card(
              label: t.totalIncome,
              value: _fmtVnd(s.totalIncome),
              accent: _incomeGreen,
              subtext: incomeSub,
            ),
            pw.SizedBox(width: 8),
            card(
              label: t.totalExpense,
              value: _fmtVnd(s.totalExpense),
              accent: _expenseRed,
              subtext: expenseSubParts.isEmpty
                  ? '${s.expenseCount} ${t.transactionsUnit}'
                  : expenseSubParts.join('\n'),
            ),
          ],
        ),
        pw.SizedBox(height: 8),
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            card(
              label: t.netCashFlow,
              value: _fmtVnd(s.netCashFlow),
              accent: s.netCashFlow >= 0 ? _incomeGreen : _expenseRed,
              subtext:
                  '${s.operatingTransactionCount} ${t.operatingTransactionsUnit}',
            ),
            pw.SizedBox(width: 8),
            card(
              label: t.savingsRate,
              value: s.savingsRate == null
                  ? t.notAvailable
                  : _fmtPct(s.savingsRate!),
              accent: _primary,
              subtext: s.savingsRate == null
                  ? t.noIncomeForSavingsRate
                  : t.savingsRateHint,
            ),
          ],
        ),
      ],
    );
  }

  static pw.Widget _buildSummaryDetailTable({
    required FinancialReport report,
    required _PdfLabels t,
    required pw.TextStyle baseStyle,
    required pw.TextStyle boldStyle,
  }) {
    final s = report.summary;
    final rows = <(String, String)>[
      (t.expenseCategorizedTotal, _fmtVnd(report.categories.expenseCategorizedTotal)),
      (t.transferFeeTotal, _fmtVnd(s.transferFeeTotal)),
      (
        t.operatingCounts,
        '${s.operatingTransactionCount} (${s.incomeCount} ${t.incomeShort} / ${s.expenseCount} ${t.expenseShort})',
      ),
      (
        t.expenseChangeVsPrev,
        s.expenseChangePct == null
            ? t.notAvailable
            : _fmtSignedPct(s.expenseChangePct!),
      ),
      (
        t.incomeChangeVsPrev,
        s.incomeChangePct == null
            ? t.notAvailable
            : _fmtSignedPct(s.incomeChangePct!),
      ),
    ];

    return pw.Table(
      border: pw.TableBorder.all(color: _borderLight, width: 0.6),
      columnWidths: const {
        0: pw.FlexColumnWidth(3),
        1: pw.FlexColumnWidth(2),
      },
      children: [
        for (var i = 0; i < rows.length; i++)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: i.isOdd ? _surface : PdfColors.white,
            ),
            children: [
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 5,
                ),
                child: pw.Text(rows[i].$1, style: baseStyle),
              ),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 5,
                ),
                child: pw.Align(
                  alignment: pw.Alignment.centerRight,
                  child: pw.Text(rows[i].$2, style: boldStyle),
                ),
              ),
            ],
          ),
      ],
    );
  }

  static pw.Widget _buildBehaviorSection(
    SpendingBehavior b, {
    required bool isEn,
    required _PdfLabels t,
    required pw.TextStyle baseStyle,
    required pw.TextStyle boldStyle,
    required pw.TextStyle mutedStyle,
    required ({pw.Font regular, pw.Font bold}) fonts,
  }) {
    final peakText = b.peakExpenseDay == null
        ? t.notAvailable
        : '${_fmtDate(b.peakExpenseDay!, isEn)} (${_fmtVnd(b.peakExpenseAmount)})';

    final rows = <(String, String)>[
      (
        t.dailyAverageExpense(b.elapsedDays),
        _fmtVnd(b.dailyAverageExpense),
      ),
      (t.noSpendDays, '${b.noSpendDays} / ${b.elapsedDays} ${t.daysUnit}'),
      (t.averageExpenseTransaction, _fmtVnd(b.averageExpenseTransaction)),
      (t.peakExpenseDay, peakText),
      (t.weekendExpenseShare, _fmtPct(b.weekendExpenseSharePct)),
    ];

    final todEntries = <(String, double)>[
      (t.todMorning, b.expenseByTimeOfDay['morning'] ?? 0),
      (t.todAfternoon, b.expenseByTimeOfDay['afternoon'] ?? 0),
      (t.todEvening, b.expenseByTimeOfDay['evening'] ?? 0),
      (t.todNight, b.expenseByTimeOfDay['night'] ?? 0),
      if ((b.expenseByTimeOfDay['unknown'] ?? 0) > 0)
        (t.todUnknown, b.expenseByTimeOfDay['unknown'] ?? 0),
    ];
    final hasTodSpending = todEntries.any((e) => e.$2 > 0);

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Table(
          border: pw.TableBorder.all(color: _borderLight, width: 0.6),
          columnWidths: const {
            0: pw.FlexColumnWidth(3),
            1: pw.FlexColumnWidth(2),
          },
          children: [
            for (var i = 0; i < rows.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: i.isOdd ? _surface : PdfColors.white,
                ),
                children: [
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: pw.Text(rows[i].$1, style: baseStyle),
                  ),
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    child: pw.Align(
                      alignment: pw.Alignment.centerRight,
                      child: pw.Text(rows[i].$2, style: boldStyle),
                    ),
                  ),
                ],
              ),
          ],
        ),
        if (hasTodSpending) ...[
          pw.SizedBox(height: 8),
          pw.Text(t.timeOfDayTitle, style: mutedStyle),
          pw.SizedBox(height: 4),
          pw.Table(
            border: pw.TableBorder.all(color: _borderLight, width: 0.6),
            children: [
              pw.TableRow(
                decoration: const pw.BoxDecoration(color: _surface),
                children: [
                  for (final entry in todEntries)
                    pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: pw.Center(
                        child: pw.Text(
                          entry.$1,
                          style: pw.TextStyle(
                            font: fonts.bold,
                            fontSize: 8.2,
                            color: _textMuted,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              pw.TableRow(
                children: [
                  for (final entry in todEntries)
                    pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 5,
                      ),
                      child: pw.Center(
                        child: pw.Text(
                          _fmtVnd(entry.$2),
                          style: pw.TextStyle(
                            font: fonts.regular,
                            fontSize: 8.5,
                            color: _textPrimary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ],
      ],
    );
  }

  static pw.Widget _buildCategoryTable({
    required List<CategoryBreakdownItem> items,
    required _PdfLabels t,
    required ({pw.Font regular, pw.Font bold}) fonts,
  }) {
    final headerStyle = pw.TextStyle(
      font: fonts.bold,
      fontSize: 8.5,
      color: PdfColors.white,
    );
    final cellStyle = pw.TextStyle(
      font: fonts.regular,
      fontSize: 8.5,
      color: _textPrimary,
    );
    final cellBold = pw.TextStyle(
      font: fonts.bold,
      fontSize: 8.5,
      color: _textPrimary,
    );

    return pw.Table(
      border: pw.TableBorder.all(color: _borderLight, width: 0.6),
      columnWidths: const {
        0: pw.FlexColumnWidth(2.8),
        1: pw.FlexColumnWidth(1.8),
        2: pw.FlexColumnWidth(1.1),
        3: pw.FlexColumnWidth(0.8),
        4: pw.FlexColumnWidth(1.7),
        5: pw.FlexColumnWidth(1.7),
      },
      children: [
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: _primary),
          children: [
            _headerCell(t.colCategory, headerStyle, pw.Alignment.centerLeft),
            _headerCell(t.colAmount, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colShare, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colCount, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colAverage, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colMax, headerStyle, pw.Alignment.centerRight),
          ],
        ),
        for (var i = 0; i < items.length; i++)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: i.isOdd ? _surface : PdfColors.white,
            ),
            children: [
              _dataCell(items[i].category, cellStyle, pw.Alignment.centerLeft),
              _dataCell(
                _fmtVnd(items[i].amount),
                cellBold,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtPct(items[i].sharePct),
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                '${items[i].count}',
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtVnd(items[i].averageAmount),
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtVnd(items[i].maxAmount),
                cellStyle,
                pw.Alignment.centerRight,
              ),
            ],
          ),
      ],
    );
  }

  static pw.Widget _buildDailyTable({
    required List<DailyTotal> days,
    required bool isEn,
    required _PdfLabels t,
    required ({pw.Font regular, pw.Font bold}) fonts,
  }) {
    final headerStyle = pw.TextStyle(
      font: fonts.bold,
      fontSize: 8.5,
      color: PdfColors.white,
    );
    final cellStyle = pw.TextStyle(
      font: fonts.regular,
      fontSize: 8.5,
      color: _textPrimary,
    );

    return pw.Table(
      border: pw.TableBorder.all(color: _borderLight, width: 0.6),
      columnWidths: const {
        0: pw.FlexColumnWidth(1.6),
        1: pw.FlexColumnWidth(2.2),
        2: pw.FlexColumnWidth(2.2),
      },
      children: [
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: _primary),
          children: [
            _headerCell(t.colDate, headerStyle, pw.Alignment.centerLeft),
            _headerCell(t.colIncome, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colExpense, headerStyle, pw.Alignment.centerRight),
          ],
        ),
        for (var i = 0; i < days.length; i++)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: i.isOdd ? _surface : PdfColors.white,
            ),
            children: [
              _dataCell(
                _fmtDate(days[i].date, isEn),
                cellStyle,
                pw.Alignment.centerLeft,
              ),
              _dataCell(
                _fmtVnd(days[i].income),
                pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 8.5,
                  color: days[i].income > 0 ? _incomeGreen : _textMuted,
                ),
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtVnd(days[i].expense),
                pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 8.5,
                  color: days[i].expense > 0 ? _expenseRed : _textMuted,
                ),
                pw.Alignment.centerRight,
              ),
            ],
          ),
      ],
    );
  }

  static pw.Widget _buildBudgetSummaryBar(
    BudgetAnalysis budgets,
    _PdfLabels t,
    ({pw.Font regular, pw.Font bold}) fonts,
  ) {
    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: pw.BoxDecoration(
        color: _surface,
        borderRadius: pw.BorderRadius.circular(4),
        border: pw.Border.all(color: _borderLight, width: 0.6),
      ),
      child: pw.Row(
        children: [
          pw.Text(
            '${t.overBudgetCount}: ${budgets.overBudgetCount}',
            style: pw.TextStyle(
              font: fonts.bold,
              fontSize: 8.8,
              color: budgets.overBudgetCount > 0 ? _expenseRed : _textPrimary,
            ),
          ),
          pw.SizedBox(width: 20),
          pw.Text(
            '${t.nearLimitCount}: ${budgets.nearLimitCount}',
            style: pw.TextStyle(
              font: fonts.bold,
              fontSize: 8.8,
              color: budgets.nearLimitCount > 0 ? _warningAmber : _textPrimary,
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildBudgetTable({
    required List<BudgetAnalysisItem> items,
    required _PdfLabels t,
    required ({pw.Font regular, pw.Font bold}) fonts,
  }) {
    final headerStyle = pw.TextStyle(
      font: fonts.bold,
      fontSize: 8.5,
      color: PdfColors.white,
    );
    final cellStyle = pw.TextStyle(
      font: fonts.regular,
      fontSize: 8.5,
      color: _textPrimary,
    );

    return pw.Table(
      border: pw.TableBorder.all(color: _borderLight, width: 0.6),
      columnWidths: const {
        0: pw.FlexColumnWidth(2.4),
        1: pw.FlexColumnWidth(1.7),
        2: pw.FlexColumnWidth(1.7),
        3: pw.FlexColumnWidth(1.7),
        4: pw.FlexColumnWidth(1.1),
        5: pw.FlexColumnWidth(1.3),
      },
      children: [
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: _primary),
          children: [
            _headerCell(t.colCategory, headerStyle, pw.Alignment.centerLeft),
            _headerCell(t.colBudgetLimit, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colBudgetSpent, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colRemaining, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colUsage, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colStatus, headerStyle, pw.Alignment.center),
          ],
        ),
        for (var i = 0; i < items.length; i++)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: i.isOdd ? _surface : PdfColors.white,
            ),
            children: [
              _dataCell(items[i].category, cellStyle, pw.Alignment.centerLeft),
              _dataCell(
                _fmtVnd(items[i].limit),
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtVnd(items[i].spent),
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtVnd(items[i].remaining),
                pw.TextStyle(
                  font: fonts.regular,
                  fontSize: 8.5,
                  color: items[i].remaining < 0 ? _expenseRed : _textPrimary,
                ),
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtPct(items[i].usagePct),
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                t.budgetStatus(items[i].status),
                pw.TextStyle(
                  font: fonts.bold,
                  fontSize: 8.2,
                  color: _budgetStatusColor(items[i].status),
                ),
                pw.Alignment.center,
              ),
            ],
          ),
      ],
    );
  }

  static pw.Widget _buildGoalTable({
    required List<GoalAnalysisItem> items,
    required bool isEn,
    required _PdfLabels t,
    required ({pw.Font regular, pw.Font bold}) fonts,
  }) {
    final headerStyle = pw.TextStyle(
      font: fonts.bold,
      fontSize: 8.5,
      color: PdfColors.white,
    );
    final cellStyle = pw.TextStyle(
      font: fonts.regular,
      fontSize: 8.5,
      color: _textPrimary,
    );

    return pw.Table(
      border: pw.TableBorder.all(color: _borderLight, width: 0.6),
      columnWidths: const {
        0: pw.FlexColumnWidth(2.3),
        1: pw.FlexColumnWidth(2.0),
        2: pw.FlexColumnWidth(1.0),
        3: pw.FlexColumnWidth(1.8),
        4: pw.FlexColumnWidth(1.4),
        5: pw.FlexColumnWidth(1.4),
      },
      children: [
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: _primary),
          children: [
            _headerCell(t.colGoalTitle, headerStyle, pw.Alignment.centerLeft),
            _headerCell(t.colGoalProgressAmount, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colProgress, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colGoalNetPeriod, headerStyle, pw.Alignment.centerRight),
            _headerCell(t.colDeadline, headerStyle, pw.Alignment.center),
            _headerCell(t.colStatus, headerStyle, pw.Alignment.center),
          ],
        ),
        for (var i = 0; i < items.length; i++)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: i.isOdd ? _surface : PdfColors.white,
            ),
            children: [
              _dataCell(items[i].title, cellStyle, pw.Alignment.centerLeft),
              _dataCell(
                '${_fmtVnd(items[i].current)}\n/ ${_fmtVnd(items[i].target)}',
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtPct(items[i].progressPct),
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtVnd(items[i].netContributionInPeriod),
                cellStyle,
                pw.Alignment.centerRight,
              ),
              _dataCell(
                _fmtDate(items[i].deadline, isEn),
                cellStyle,
                pw.Alignment.center,
              ),
              _dataCell(
                t.goalStatus(items[i].status),
                pw.TextStyle(
                  font: fonts.bold,
                  fontSize: 8.2,
                  color: _goalStatusColor(items[i].status),
                ),
                pw.Alignment.center,
              ),
            ],
          ),
      ],
    );
  }

  static pw.TextAlign _textAlignFor(pw.Alignment alignment) {
    if (alignment == pw.Alignment.centerRight) return pw.TextAlign.right;
    if (alignment == pw.Alignment.center) return pw.TextAlign.center;
    return pw.TextAlign.left;
  }

  static pw.Widget _headerCell(
    String text,
    pw.TextStyle style,
    pw.Alignment alignment,
  ) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: pw.Align(
        alignment: alignment,
        child: pw.Text(
          text,
          style: style,
          textAlign: _textAlignFor(alignment),
        ),
      ),
    );
  }

  static pw.Widget _dataCell(
    String text,
    pw.TextStyle style,
    pw.Alignment alignment,
  ) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      child: pw.Align(
        alignment: alignment,
        child: pw.Text(
          text,
          style: style,
          textAlign: _textAlignFor(alignment),
        ),
      ),
    );
  }

  static PdfColor _budgetStatusColor(String status) {
    switch (status) {
      case 'over':
        return _expenseRed;
      case 'near':
        return _warningAmber;
      default:
        return _incomeGreen;
    }
  }

  static PdfColor _goalStatusColor(String status) {
    switch (status) {
      case 'completed':
      case 'on_track':
        return _incomeGreen;
      case 'overdue':
        return _expenseRed;
      default:
        return _warningAmber;
    }
  }

  static bool _resolveIsEnglish(String? locale) {
    final raw = (locale ?? LanguageService.instance.currentLanguage)
        .trim()
        .toLowerCase();
    return raw.startsWith('en');
  }

  static String _fmtVnd(double amount) {
    if (!amount.isFinite) return '—';
    final rounded = amount.roundToDouble();
    final normalized = rounded == 0 ? 0.0 : rounded;
    return '${CurrencyUtils.formatNumberOnly(normalized)} VND';
  }

  static String _fmtPct(double value) {
    if (!value.isFinite) return '—';
    final rounded = (value * 100).roundToDouble() / 100;
    final normalized = rounded == 0 ? 0.0 : rounded;
    return '${normalized.toStringAsFixed(2)}%';
  }

  static String _fmtSignedPct(double value) {
    if (!value.isFinite) return '—';
    final rounded = (value * 100).roundToDouble() / 100;
    if (rounded > 0) return '+${rounded.toStringAsFixed(2)}%';
    if (rounded == 0) return '0.00%';
    return '${rounded.toStringAsFixed(2)}%';
  }

  static String _fmtDate(DateTime dt, bool isEn) {
    return isEn
        ? DateFormat('yyyy-MM-dd').format(dt)
        : DateFormat('dd/MM/yyyy').format(dt);
  }

  static String _fmtDateTime(DateTime dt, bool isEn) {
    return isEn
        ? DateFormat('yyyy-MM-dd HH:mm').format(dt)
        : DateFormat('dd/MM/yyyy HH:mm').format(dt);
  }
}

class _PdfLabels {
  final bool isEn;
  const _PdfLabels({required this.isEn});

  String get reportTitle =>
      isEn ? 'FINANCIAL REPORT' : 'BÁO CÁO TÀI CHÍNH';
  String get periodLabel => isEn ? 'Reporting period' : 'Kỳ báo cáo';
  String get generatedAtLabel => isEn ? 'Generated' : 'Thời điểm xuất';
  String get footerSource =>
      isEn ? 'Mono Financial Report (VND)' : 'Mono • Báo cáo tài chính (VND)';
  String pageOf(int page, int total) =>
      isEn ? 'Page $page / $total' : 'Trang $page / $total';

  String get totalTransactionsInPeriod =>
      isEn ? 'Records in period' : 'Giao dịch trong kỳ';
  String get excludedTransfers => isEn ? 'Transfers excluded' : 'Chuyển ví loại trừ';
  String get excludedSavingsGoal =>
      isEn ? 'Goal transfers excluded' : 'Tiết kiệm loại trừ';
  String get excludedDeleted => isEn ? 'Deleted excluded' : 'Đã xóa loại trừ';

  String get sectionSummary =>
      isEn ? '1. Financial Summary' : '1. Tổng quan tài chính';
  String get sectionBehavior =>
      isEn ? '2. Spending Behavior' : '2. Hành vi chi tiêu';
  String get sectionExpenseCategories =>
      isEn ? '3. Expense Categories' : '3. Phân tích chi tiêu theo danh mục';
  String get sectionIncomeCategories =>
      isEn ? 'Income Categories' : 'Phân tích thu nhập theo danh mục';
  String get sectionDailyBreakdown =>
      isEn ? '4. Daily Breakdown' : '4. Biến động thu chi theo ngày';
  String get sectionBudgets =>
      isEn ? '5. Budget Status' : '5. Trạng thái ngân sách';
  String get sectionGoals =>
      isEn ? '6. Savings Goals' : '6. Mục tiêu tài chính';

  String get emptyPeriodMessage => isEn
      ? 'No financial transactions were recorded during this reporting period.'
      : 'Không có giao dịch tài chính nào được ghi nhận trong kỳ báo cáo này.';
  String get emptyExpenseCategories => isEn
      ? 'No categorized expenses in this period.'
      : 'Chưa có khoản chi tiêu theo danh mục trong kỳ.';
  String get emptyDailyBreakdown => isEn
      ? 'No daily cashflow activity in this period.'
      : 'Chưa có phát sinh thu chi theo ngày trong kỳ.';

  String get totalIncome => isEn ? 'Total Income' : 'Tổng thu nhập';
  String get totalExpense => isEn ? 'Total Expense' : 'Tổng chi tiêu';
  String get netCashFlow => isEn ? 'Net Cash Flow' : 'Dòng tiền ròng';
  String get savingsRate => isEn ? 'Savings Rate' : 'Tỷ lệ tiết kiệm';
  String get notAvailable => '—';
  String get noIncomeForSavingsRate =>
      isEn ? 'Undefined (no income)' : 'Không xác định (chưa có thu nhập)';
  String get savingsRateHint =>
      isEn ? 'Share of income retained' : 'Tỷ lệ giữ lại trên tổng thu';
  String get vsPrevPeriod => isEn ? 'vs prev period' : 'so với kỳ trước';
  String get includesTransferFee =>
      isEn ? 'Includes transfer fees' : 'Đã gồm phí chuyển khoản';
  String get transactionsUnit => isEn ? 'transactions' : 'giao dịch';
  String get operatingTransactionsUnit =>
      isEn ? 'operating transactions' : 'giao dịch hoạt động';

  String get expenseCategorizedTotal => isEn
      ? 'Categorized expenses (excluding transfer fees)'
      : 'Tổng chi theo danh mục (chưa gồm phí chuyển khoản)';
  String get transferFeeTotal => isEn
      ? 'Transfer fees (already included in Total Expense)'
      : 'Phí chuyển khoản (đã tính trong Tổng chi tiêu)';
  String get operatingCounts =>
      isEn ? 'Operating transactions' : 'Số giao dịch hoạt động';
  String get incomeShort => isEn ? 'income' : 'thu';
  String get expenseShort => isEn ? 'expense' : 'chi';
  String get expenseChangeVsPrev =>
      isEn ? 'Expense change vs previous period' : 'Thay đổi chi tiêu so với kỳ trước';
  String get incomeChangeVsPrev =>
      isEn ? 'Income change vs previous period' : 'Thay đổi thu nhập so với kỳ trước';

  String dailyAverageExpense(int elapsedDays) => isEn
      ? 'Calendar-day average expense ($elapsedDays days, incl. no-spend days)'
      : 'Chi tiêu trung bình ngày lịch ($elapsedDays ngày, gồm ngày không chi)';
  String get noSpendDays => isEn ? 'No-spend days' : 'Số ngày không chi tiêu';
  String get daysUnit => isEn ? 'days' : 'ngày';
  String get averageExpenseTransaction =>
      isEn ? 'Average expense per transaction' : 'Trung bình mỗi giao dịch chi';
  String get peakExpenseDay => isEn ? 'Peak expense day' : 'Ngày chi tiêu cao nhất';
  String get weekendExpenseShare =>
      isEn ? 'Weekend expense share' : 'Tỷ trọng chi tiêu cuối tuần';

  String get timeOfDayTitle =>
      isEn ? 'Expense distribution by time of day' : 'Phân bổ chi tiêu theo khung giờ';
  String get todMorning => isEn ? 'Morning' : 'Sáng';
  String get todAfternoon => isEn ? 'Afternoon' : 'Chiều';
  String get todEvening => isEn ? 'Evening' : 'Tối';
  String get todNight => isEn ? 'Night' : 'Đêm';
  String get todUnknown => isEn ? 'Unspecified' : 'Không rõ';

  String get colCategory => isEn ? 'Category' : 'Danh mục';
  String get colAmount => isEn ? 'Amount' : 'Số tiền';
  String get colShare => isEn ? 'Share' : 'Tỷ trọng';
  String get colCount => isEn ? 'Count' : 'Số GD';
  String get colAverage => isEn ? 'Average' : 'Trung bình';
  String get colMax => isEn ? 'Max' : 'Lớn nhất';

  String get colDate => isEn ? 'Date' : 'Ngày';
  String get colIncome => isEn ? 'Income' : 'Thu nhập';
  String get colExpense => isEn ? 'Expense' : 'Chi tiêu';

  String get overBudgetCount => isEn ? 'Over budget' : 'Vượt hạn mức';
  String get nearLimitCount => isEn ? 'Near limit (>=80%)' : 'Gần hạn mức (>=80%)';
  String get colBudgetLimit => isEn ? 'Limit' : 'Hạn mức';
  String get colBudgetSpent => isEn ? 'Spent' : 'Đã chi';
  String get colRemaining => isEn ? 'Remaining' : 'Còn lại';
  String get colUsage => isEn ? 'Usage' : 'Sử dụng';
  String get colStatus => isEn ? 'Status' : 'Trạng thái';

  String get totalGoalNetContribution =>
      isEn ? 'Total net goal contribution in period' : 'Tổng đóng góp ròng mục tiêu trong kỳ';
  String get colGoalTitle => isEn ? 'Goal' : 'Mục tiêu';
  String get colGoalProgressAmount => isEn ? 'Current / Target' : 'Hiện tại / Mục tiêu';
  String get colProgress => isEn ? 'Progress' : 'Tiến độ';
  String get colGoalNetPeriod => isEn ? 'Period Net' : 'Đóng góp kỳ';
  String get colDeadline => isEn ? 'Deadline' : 'Hạn chót';

  String budgetStatus(String status) {
    switch (status) {
      case 'over':
        return isEn ? 'Over' : 'Vượt mức';
      case 'near':
        return isEn ? 'Near' : 'Gần ngưỡng';
      default:
        return isEn ? 'On track' : 'Ổn định';
    }
  }

  String goalStatus(String status) {
    switch (status) {
      case 'completed':
        return isEn ? 'Completed' : 'Hoàn thành';
      case 'overdue':
        return isEn ? 'Overdue' : 'Quá hạn';
      case 'on_track':
        return isEn ? 'On track' : 'Đúng tiến độ';
      default:
        return isEn ? 'Behind' : 'Chậm tiến độ';
    }
  }
}
