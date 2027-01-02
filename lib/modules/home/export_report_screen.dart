import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/errors/business_exception.dart';
import '../../core/theme/app_theme.dart';
import '../../data/repositories/budget_repository.dart';
import '../../services/financial_report_builder.dart';
import '../../services/financial_report_loader.dart';
import '../../services/language_service.dart';
import '../../services/report_export_service.dart';
import '../../widgets/animated_scale_button.dart';
import '../../widgets/mono_bottom_sheet.dart';
import '../../widgets/top_toast.dart';

typedef SaveReportFileCallback = Future<String> Function({
  required Uint8List bytes,
  required String fileName,
  required ReportExportFormat format,
});

typedef SaveTempReportFileCallback = Future<File> Function({
  required Uint8List bytes,
  required String fileName,
});

typedef ShareReportFileCallback = Future<ShareResult> Function({
  required XFile file,
  required String text,
});

typedef PreviewPdfCallback = Future<void> Function(Uint8List bytes);

class ExportReportScreen extends StatefulWidget {
  const ExportReportScreen({
    super.key,
    this.reportLoader,
    this.exportService,
    this.saveFileHandler,
    this.saveTempFileHandler,
    this.shareFileHandler,
    this.previewPdfHandler,
    this.nowProvider,
    this.initialCustomRange,
    this.initialFormat,
  });

  final FinancialReportLoader? reportLoader;
  final ReportExportService? exportService;
  final SaveReportFileCallback? saveFileHandler;
  final SaveTempReportFileCallback? saveTempFileHandler;
  final ShareReportFileCallback? shareFileHandler;
  final PreviewPdfCallback? previewPdfHandler;
  final DateTime Function()? nowProvider;
  final DateTimeRange? initialCustomRange;
  final ReportExportFormat? initialFormat;

  @override
  State<ExportReportScreen> createState() => _ExportReportScreenState();
}

class _ExportReportScreenState extends State<ExportReportScreen> {
  late final ReportExportService _reportExportService =
      widget.exportService ?? ReportExportService();
  late final FinancialReportLoader _reportLoader =
      widget.reportLoader ?? FinancialReportLoader();

  String _selectedDateRange = 'Tháng này';
  final List<String> _dateRanges = const [
    'Tháng này',
    'Tháng trước',
    '3 tháng qua',
    'Năm nay',
    'Tùy chỉnh',
  ];

  String _getDateRangeLabel(String range, bool isVi) {
    if (isVi) return range;
    switch (range) {
      case 'Tháng này':
        return 'This month';
      case 'Tháng trước':
        return 'Last month';
      case '3 tháng qua':
        return 'Last 3 months';
      case 'Năm nay':
        return 'This year';
      case 'Tùy chỉnh':
        return 'Custom';
      default:
        return range;
    }
  }

  ReportExportFormat _selectedFormat = ReportExportFormat.pdf;
  DateTimeRange? _customDateRange;
  bool _isLoading = false;
  bool _isExportSheetOpen = false;

  @override
  void initState() {
    super.initState();
    if (widget.initialCustomRange != null) {
      _selectedDateRange = 'Tùy chỉnh';
      _customDateRange = widget.initialCustomRange;
    }
    if (widget.initialFormat != null) {
      _selectedFormat = widget.initialFormat!;
    }
  }

  String _fmtDate(DateTime date) {
    final d = date.day.toString().padLeft(2, '0');
    final m = date.month.toString().padLeft(2, '0');
    return '$d/$m/${date.year}';
  }

  DateTime _now() => widget.nowProvider?.call() ?? DateTime.now();

  DateTimeRange? _previewDateRange() {
    if (_selectedDateRange == 'Tùy chỉnh' && _customDateRange == null) {
      return null;
    }
    return _reportExportService.resolveDateRange(
      selectedOption: _selectedDateRange,
      customDateRange: _customDateRange,
      now: _now(),
    );
  }

  Future<void> _pickDateRange() async {
    if (_isLoading) return;
    final isDark = context.isDark;
    final isVi = LanguageScope.of(context).isVietnamese;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: _now(),
      helpText: isVi ? 'Chọn khoảng thời gian' : 'Select date range',
      cancelText: isVi ? 'HỦY' : 'CANCEL',
      confirmText: isVi ? 'CHỌN' : 'SELECT',
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: isDark
                ? ColorScheme.dark(
                    primary: context.colors.primary,
                    onPrimary: Colors.white,
                    surface: AppColors.surfaceElevatedDark,
                    onSurface: AppColors.textPrimaryDark,
                  )
                : ColorScheme.light(
                    primary: context.colors.primary,
                    onPrimary: Colors.white,
                    surface: Colors.white,
                    onSurface: AppColors.textPrimaryLight,
                  ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null && mounted) {
      setState(() {
        _customDateRange = picked;
      });
    }
  }

  Future<void> _handleDownload() async {
    if (_isLoading) return;
    final isVi = LanguageScope.of(context).isVietnamese;
    final format = _selectedFormat;

    if (_selectedDateRange == 'Tùy chỉnh' && _customDateRange == null) {
      _showToast(
        isVi
            ? 'Vui lòng chọn khoảng thời gian!'
            : 'Please select a date range!',
        isError: true,
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final now = _now();
      final range = _reportExportService.resolveDateRange(
        selectedOption: _selectedDateRange,
        customDateRange: _customDateRange,
        now: now,
      );

      // Mỗi thao tác export chỉ load FinancialReport đúng 1 lần cho kỳ đang chọn.
      final report = await _reportLoader.loadRange(
        start: range.start,
        end: range.end,
        now: now,
      );

      final bytes = await _reportExportService.buildReportBytes(
        report,
        format: format,
        locale: isVi ? 'vi' : 'en',
      );

      final fileName = _reportExportService.buildCanonicalFileName(
        format: format,
        start: report.metadata.periodStart,
        end: report.metadata.periodEnd,
      );

      final saveFile = widget.saveFileHandler ??
          ({
            required Uint8List bytes,
            required String fileName,
            required ReportExportFormat format,
          }) => _reportExportService.saveReportFile(
            bytes: bytes,
            fileName: fileName,
            format: format,
          );
      final savedPath = await saveFile(
        bytes: bytes,
        fileName: fileName,
        format: format,
      );

      final saveTempFile = widget.saveTempFileHandler ??
          ({
            required Uint8List bytes,
            required String fileName,
          }) => _reportExportService.saveToTempFile(
            bytes: bytes,
            fileName: fileName,
          );
      final file = await saveTempFile(
        bytes: bytes,
        fileName: fileName,
      );

      if (!mounted) return;
      setState(() => _isLoading = false);
      final isEmptyPeriod = report.metadata.totalTransactionsInPeriod == 0;
      _showToast(
        isVi
            ? (isEmptyPeriod
                  ? 'Đã lưu báo cáo trống (${format.label}): $savedPath'
                  : 'Đã lưu file (${format.label}): $savedPath')
            : (isEmptyPeriod
                  ? 'Empty report saved (${format.label}): $savedPath'
                  : 'File saved (${format.label}): $savedPath'),
      );
      await _showExportDoneSheet(
        file: file,
        fileName: fileName,
        bytes: bytes,
        format: format,
        savedPath: savedPath,
        isEmptyPeriod: isEmptyPeriod,
      );
    } catch (e) {
      if (!mounted) return;
      final mapped = _mapExportError(e, isVi);
      if (mapped.isInfo) {
        TopToast.info(context, mapped.message);
      } else {
        _showToast(mapped.message, isError: true);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  ({String message, bool isInfo}) _mapExportError(Object error, bool isVi) {
    if (error is ReportExportCancelledException) {
      return (
        message: isVi
            ? 'Bạn đã hủy thao tác lưu file.'
            : 'File save was cancelled.',
        isInfo: true,
      );
    }
    if (error is BusinessException &&
        error.code == BusinessErrorCode.unauthenticated) {
      return (
        message: isVi
            ? 'Vui lòng đăng nhập để xuất báo cáo tài chính.'
            : 'Please sign in to export your financial report.',
        isInfo: false,
      );
    }
    if (error is ReportCurrencyValidationException) {
      return (
        message: isVi
            ? 'Không thể xác minh tiền tệ cho một số giao dịch lịch sử nên chưa thể xuất báo cáo VND an toàn. Vui lòng kiểm tra lại ví của các giao dịch cũ.'
            : 'Unable to verify wallet currency for some historical transactions. Cannot safely export a VND report.',
        isInfo: false,
      );
    }
    if (error is UnsupportedError) {
      return (
        message: isVi
            ? 'Báo cáo MVP hiện chỉ hỗ trợ tiền tệ VND và không trộn hoặc quy đổi nhiều loại tiền.'
            : 'This report currently supports VND only and cannot mix or convert multiple currencies.',
        isInfo: false,
      );
    }
    if (error is BudgetLoadException) {
      return (
        message: isVi
            ? 'Không thể tải dữ liệu ngân sách. Vui lòng thử lại để tránh xuất báo cáo thiếu dữ liệu.'
            : 'Failed to load budget data. Please try again to avoid exporting an incomplete report.',
        isInfo: false,
      );
    }
    if (error is ArgumentError) {
      return (
        message: isVi
            ? 'Khoảng thời gian báo cáo không hợp lệ. Vui lòng chọn lại.'
            : 'Invalid report date range. Please select again.',
        isInfo: false,
      );
    }
    if (error is StateError) {
      return (
        message: isVi
            ? 'Không thể tạo tệp báo cáo lúc này (lỗi tài nguyên hoặc font PDF). Vui lòng thử lại.'
            : 'Unable to generate the report file right now (missing asset or PDF font error). Please try again.',
        isInfo: false,
      );
    }
    final raw = error.toString();
    if (raw.contains('quyền lưu') ||
        raw.contains('permission') ||
        raw.contains('Permission')) {
      return (
        message: isVi
            ? 'Chưa có quyền lưu tệp vào bộ nhớ máy. Vui lòng cấp quyền lưu trữ và thử lại.'
            : 'Storage permission is required to save the file. Please grant permission and try again.',
        isInfo: false,
      );
    }
    return (
      message: isVi
          ? 'Xuất báo cáo thất bại. Vui lòng thử lại sau.'
          : 'Failed to export report. Please try again later.',
      isInfo: false,
    );
  }

  Future<void> _showExportDoneSheet({
    required File file,
    required String fileName,
    required Uint8List bytes,
    required ReportExportFormat format,
    required String savedPath,
    required bool isEmptyPeriod,
  }) async {
    if (_isExportSheetOpen || !mounted) return;
    _isExportSheetOpen = true;
    final isVi = LanguageScope.of(context).isVietnamese;
    try {
      await MonoBottomSheet.show(
        context: context,
        builder: (sheetContext) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isVi
                    ? 'Đã lưu tệp ${format.label} thành công'
                    : '${format.label} file saved successfully',
                style: sheetContext.textTheme.titleMedium?.copyWith(
                  color: sheetContext.textPrimaryColor,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (isEmptyPeriod) ...[
                const SizedBox(height: 6),
                Text(
                  isVi
                      ? 'Lưu ý: Không có giao dịch phát sinh trong kỳ báo cáo này.'
                      : 'Note: No transactions were recorded in this period.',
                  style: sheetContext.textTheme.bodySmall?.copyWith(
                    color: AppColors.warningAmber,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                savedPath,
                style: sheetContext.textTheme.bodySmall?.copyWith(
                  color: sheetContext.textSecondaryColor,
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () async {
                  final xFile = XFile(
                    file.path,
                    mimeType: format.mimeTypeString,
                    name: fileName,
                  );
                  final text = isVi ? 'Báo cáo tài chính' : 'Financial Report';
                  try {
                    final shareHandler = widget.shareFileHandler;
                    final result = shareHandler != null
                        ? await shareHandler(file: xFile, text: text)
                        : await SharePlus.instance.share(
                            ShareParams(files: [xFile], text: text),
                          );
                    if (!mounted) return;
                    if (result.status == ShareResultStatus.dismissed) {
                      TopToast.info(
                        context,
                        isVi
                            ? 'Đã hủy chia sẻ tệp.'
                            : 'File sharing cancelled.',
                      );
                    } else if (result.status == ShareResultStatus.success) {
                      _showToast(
                        isVi
                            ? 'Đã chia sẻ tệp thành công.'
                            : 'File shared successfully.',
                      );
                    }
                  } catch (_) {
                    if (!mounted) return;
                    _showToast(
                      isVi
                          ? 'Không thể mở hộp thoại chia sẻ tệp.'
                          : 'Unable to open the share sheet.',
                      isError: true,
                    );
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: sheetContext.colors.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: AppRadius.button),
                ),
                icon: const Icon(Icons.share),
                label: Text(
                  isVi ? 'Chia sẻ file' : 'Share file',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (format == ReportExportFormat.pdf) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    try {
                      final previewHandler = widget.previewPdfHandler;
                      if (previewHandler != null) {
                        await previewHandler(bytes);
                      } else {
                        await Printing.layoutPdf(onLayout: (_) async => bytes);
                      }
                    } catch (_) {
                      if (!mounted) return;
                      _showToast(
                        isVi
                            ? 'Không thể mở xem trước PDF.'
                            : 'Unable to open PDF preview.',
                        isError: true,
                      );
                    }
                  },
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.button,
                    ),
                    side: BorderSide(color: sheetContext.colors.primary),
                  ),
                  icon: Icon(
                    Icons.picture_as_pdf_outlined,
                    color: sheetContext.colors.primary,
                  ),
                  label: Text(
                    isVi ? 'Mở/Xem trước PDF' : 'Open/Preview PDF',
                    style: TextStyle(
                      color: sheetContext.colors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
      );
    } finally {
      _isExportSheetOpen = false;
    }
  }

  void _showToast(String message, {bool isError = false}) {
    TopToast.show(context, message, isError: isError);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final cardBg = context.cardBg;
    final textPrimary = context.textPrimaryColor;
    final textSecondary = context.textSecondaryColor;
    final inputBg = context.inputBgColor;
    final isVi = LanguageScope.of(context).isVietnamese;
    final previewRange = _previewDateRange();
    final previewFileName = previewRange == null
        ? null
        : _reportExportService.buildCanonicalFileName(
            format: _selectedFormat,
            start: previewRange.start,
            end: previewRange.end,
          );

    return Scaffold(
      backgroundColor: isDark
          ? AppColors.primaryTealDark
          : AppColors.primaryTeal,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // 1. FINTECH GLASSMORPHISM APP BAR
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  AnimatedScaleButton(
                    onTap: () {
                      HapticFeedback.lightImpact();
                      Navigator.pop(context);
                    },
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white24, width: 0.8),
                      ),
                      child: const Icon(
                        Icons.arrow_back_ios_new_rounded,
                        size: 18,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      isVi ? 'Tải Báo Cáo Tài Chính' : 'Download Financial Report',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          context.textTheme.titleMedium?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.3,
                          ) ??
                          const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.3,
                          ),
                    ),
                  ),
                  const SizedBox(width: 42),
                ],
              ),
            ),

            const SizedBox(height: 10),

            // 2. KHUNG NỘI DUNG BO GÓC
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(30),
                  ),
                  boxShadow: AppShadows.card(isDark),
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isVi ? 'Tùy chọn xuất báo cáo' : 'Export options',
                        style: context.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        isVi
                            ? 'Chọn thời gian và định dạng tệp. Cả 4 định dạng đều xuất từ cùng một báo cáo tài chính chuẩn.'
                            : 'Select the period and file format. All 4 formats are generated from the same canonical financial report.',
                        style: context.textTheme.bodyMedium?.copyWith(
                          color: textSecondary,
                          height: 1.5,
                        ),
                      ),

                      const SizedBox(height: 24),

                      // CHỌN THỜI GIAN (Dropdown)
                      _buildLabel(
                        isVi ? 'Thời gian xuất báo cáo' : 'Report time range',
                        isDark,
                      ),
                      DropdownButtonFormField<String>(
                        initialValue: _selectedDateRange,
                        dropdownColor: cardBg,
                        style: context.textTheme.bodyMedium?.copyWith(
                          color: textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                        icon: Icon(
                          Icons.keyboard_arrow_down,
                          color: context.colors.primary,
                        ),
                        decoration: _buildInputDecoration(isDark),
                        items: _dateRanges.map((String value) {
                          return DropdownMenuItem<String>(
                            value: value,
                            child: Text(
                              _getDateRangeLabel(value, isVi),
                              style: context.textTheme.bodyMedium?.copyWith(
                                color: textPrimary,
                              ),
                            ),
                          );
                        }).toList(),
                        onChanged: _isLoading
                            ? null
                            : (newValue) {
                                if (newValue == null) return;
                                setState(() {
                                  _selectedDateRange = newValue;
                                });
                                if (newValue == 'Tùy chỉnh') {
                                  _pickDateRange();
                                }
                              },
                      ),

                      // Hiện ô chọn ngày nếu người dùng đang ở chế độ "Tùy chỉnh"
                      if (_selectedDateRange == 'Tùy chỉnh') ...[
                        const SizedBox(height: 14),
                        InkWell(
                          onTap: _isLoading ? null : _pickDateRange,
                          borderRadius: AppRadius.input,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 16,
                            ),
                            decoration: BoxDecoration(
                              color: inputBg,
                              border: Border.all(
                                color: context.colors.primary,
                                width: 1.2,
                              ),
                              borderRadius: AppRadius.input,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    _customDateRange == null
                                        ? (isVi
                                              ? 'Bấm để chọn ngày...'
                                              : 'Tap to select date range...')
                                        : '${_fmtDate(_customDateRange!.start)}  -  ${_fmtDate(_customDateRange!.end)}',
                                    overflow: TextOverflow.ellipsis,
                                    style: context.textTheme.bodyMedium
                                        ?.copyWith(
                                          color: _customDateRange == null
                                              ? context.textMutedColor
                                              : textPrimary,
                                          fontWeight: _customDateRange == null
                                              ? FontWeight.normal
                                              : FontWeight.w600,
                                        ),
                                  ),
                                ),
                                Icon(
                                  Icons.calendar_month,
                                  color: context.colors.primary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],

                      if (previewRange != null && previewFileName != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: inputBg,
                            borderRadius: AppRadius.input,
                            border: Border.all(color: context.borderColor),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isVi
                                    ? 'Kỳ dữ liệu: ${_fmtDate(previewRange.start)} - ${_fmtDate(previewRange.end)}'
                                    : 'Period: ${_fmtDate(previewRange.start)} - ${_fmtDate(previewRange.end)}',
                                style: context.textTheme.bodySmall?.copyWith(
                                  color: textPrimary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                isVi
                                    ? 'Tên tệp: $previewFileName'
                                    : 'File name: $previewFileName',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: context.textTheme.bodySmall?.copyWith(
                                  color: textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],

                      const SizedBox(height: 26),

                      // CHỌN ĐỊNH DẠNG FILE (2x2 Grid responsive)
                      _buildLabel(
                        isVi ? 'Định dạng tệp' : 'File format',
                        isDark,
                      ),
                      Row(
                        children: [
                          _buildFormatCard(
                            format: ReportExportFormat.pdf,
                            subtitle: '.pdf',
                            icon: Icons.picture_as_pdf,
                            color: AppColors.expenseRose,
                            isDark: isDark,
                          ),
                          const SizedBox(width: 12),
                          _buildFormatCard(
                            format: ReportExportFormat.excel,
                            subtitle: '.xlsx',
                            icon: Icons.table_chart,
                            color: AppColors.incomeEmerald,
                            isDark: isDark,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          _buildFormatCard(
                            format: ReportExportFormat.csv,
                            subtitle: '.csv',
                            icon: Icons.grid_on_rounded,
                            color: AppColors.transferIndigo,
                            isDark: isDark,
                          ),
                          const SizedBox(width: 12),
                          _buildFormatCard(
                            format: ReportExportFormat.json,
                            subtitle: '.json',
                            icon: Icons.data_object_rounded,
                            color: AppColors.warningAmber,
                            isDark: isDark,
                          ),
                        ],
                      ),

                      const SizedBox(height: 36),

                      // NÚT XUẤT BÁO CÁO
                      Semantics(
                        button: true,
                        enabled: !_isLoading,
                        label: _isLoading
                            ? (isVi
                                  ? 'Đang tạo báo cáo'
                                  : 'Generating report')
                            : (isVi
                                  ? 'Xuất báo cáo ${_selectedFormat.label}'
                                  : 'Export ${_selectedFormat.label} report'),
                        child: AbsorbPointer(
                          absorbing: _isLoading,
                          child: AnimatedScaleButton(
                            key: const Key('export_report_submit_button'),
                            onTap: _isLoading ? () {} : _handleDownload,
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              decoration: BoxDecoration(
                                color: _isLoading
                                    ? Colors.grey
                                    : context.colors.primary,
                                borderRadius: AppRadius.button,
                                boxShadow: [
                                  BoxShadow(
                                    color: context.colors.primary.withValues(
                                      alpha: 0.35,
                                    ),
                                    blurRadius: 10,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: _isLoading
                                    ? [
                                        const SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: CircularProgressIndicator(
                                            color: Colors.white,
                                            strokeWidth: 2.4,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          isVi
                                              ? 'Đang tạo báo cáo...'
                                              : 'Generating report...',
                                          style: context.textTheme.labelLarge
                                              ?.copyWith(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                      ]
                                    : [
                                        const Icon(
                                          Icons.download,
                                          color: Colors.white,
                                          size: 20,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          isVi
                                              ? 'Xuất ${_selectedFormat.label} ngay'
                                              : 'Export ${_selectedFormat.label} now',
                                          style: context.textTheme.labelLarge
                                              ?.copyWith(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w600,
                                                fontSize: 16,
                                              ),
                                        ),
                                      ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFormatCard({
    required ReportExportFormat format,
    required String subtitle,
    required IconData icon,
    required Color color,
    required bool isDark,
  }) {
    final isSelected = _selectedFormat == format;
    final effectiveColor = _isLoading ? context.textMutedColor : color;

    return Expanded(
      child: Semantics(
        button: true,
        selected: isSelected,
        enabled: !_isLoading,
        label: '${format.label} ($subtitle)',
        child: AbsorbPointer(
          absorbing: _isLoading,
          child: AnimatedScaleButton(
            key: Key('export_format_${format.extension}'),
            onTap: _isLoading
                ? () {}
                : () {
                    HapticFeedback.selectionClick();
                    setState(() => _selectedFormat = format);
                  },
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
              decoration: BoxDecoration(
                color: isSelected
                    ? effectiveColor.withValues(alpha: isDark ? 0.2 : 0.1)
                    : (isDark ? AppColors.inputBgDark : AppColors.inputBgLight),
                border: Border.all(
                  color: isSelected ? effectiveColor : context.borderColor,
                  width: isSelected ? 2 : 1,
                ),
                borderRadius: AppRadius.card,
              ),
              child: Column(
                children: [
                  Icon(
                    icon,
                    color: isSelected ? effectiveColor : context.textMutedColor,
                    size: 32,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    format.label,
                    style: context.textTheme.titleSmall?.copyWith(
                      color: isSelected
                          ? effectiveColor
                          : context.textSecondaryColor,
                      fontWeight: isSelected
                          ? FontWeight.bold
                          : FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: context.textTheme.bodySmall?.copyWith(
                      color: context.textMutedColor,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLabel(String text, bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        text,
        style: context.textTheme.labelMedium?.copyWith(
          color: context.textSecondaryColor,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  InputDecoration _buildInputDecoration(bool isDark) {
    return InputDecoration(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      filled: true,
      fillColor: isDark ? AppColors.inputBgDark : AppColors.inputBgLight,
      enabledBorder: OutlineInputBorder(
        borderRadius: AppRadius.input,
        borderSide: BorderSide(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: AppRadius.input,
        borderSide: BorderSide(color: context.colors.primary, width: 1.5),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: AppRadius.input,
        borderSide: BorderSide(
          color: isDark
              ? AppColors.borderDarkSubtle
              : AppColors.borderLightSubtle,
        ),
      ),
    );
  }
}
