import '../financial_report_builder.dart';
import '../report_export_service.dart';
import 'vn_normalizer.dart';

/// Trạng thái phân tích kỳ báo cáo từ ngôn ngữ tự nhiên tiếng Việt.
enum ReportPeriodParseStatus { resolved, unsupported, notSpecified }

/// Loại kỳ báo cáo được hỗ trợ.
enum ReportPeriodKind { month, quarter, year, day, week, rollingDays }

/// Kết quả phân tích kỳ báo cáo tất định (thuần Dart, không phụ thuộc LLM).
class ParsedReportPeriod {
  final ReportPeriodParseStatus status;
  final ReportPeriodKind? kind;
  final DateTime? start;
  final DateTime? end;
  final String label;
  final String rangeDisplay;
  final String canonicalPeriodKey;
  final int? rollingDays;
  final String? clarifyMessage;

  const ParsedReportPeriod._({
    required this.status,
    this.kind,
    this.start,
    this.end,
    this.label = '',
    this.rangeDisplay = '',
    this.canonicalPeriodKey = '',
    this.rollingDays,
    this.clarifyMessage,
  });

  bool get isResolved =>
      status == ReportPeriodParseStatus.resolved &&
      start != null &&
      end != null;
  bool get isUnsupported => status == ReportPeriodParseStatus.unsupported;
  bool get isNotSpecified => status == ReportPeriodParseStatus.notSpecified;

  factory ParsedReportPeriod.resolved({
    required ReportPeriodKind kind,
    required DateTime start,
    required DateTime end,
    required String label,
    required String canonicalPeriodKey,
    int? rollingDays,
  }) {
    return ParsedReportPeriod._(
      status: ReportPeriodParseStatus.resolved,
      kind: kind,
      start: start,
      end: end,
      label: label,
      rangeDisplay: formatRange(start, end),
      canonicalPeriodKey: canonicalPeriodKey,
      rollingDays: rollingDays,
    );
  }

  factory ParsedReportPeriod.unsupported(String clarifyMessage) {
    return ParsedReportPeriod._(
      status: ReportPeriodParseStatus.unsupported,
      clarifyMessage: clarifyMessage,
    );
  }

  static const ParsedReportPeriod notSpecified = ParsedReportPeriod._(
    status: ReportPeriodParseStatus.notSpecified,
  );

  static String formatDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/'
      '${d.month.toString().padLeft(2, '0')}/'
      '${d.year.toString().padLeft(4, '0')}';

  static String formatRange(DateTime start, DateTime end) =>
      '${formatDate(start)} – ${formatDate(end)}';
}

/// Bộ phân tích kỳ báo cáo tất định bằng code cục bộ (không để LLM đoán).
///
/// Hỗ trợ các mẫu chuẩn:
/// - `"tháng 12 năm 2026"`, `"tháng 12/2026"`, `"12/2026"`, `"2026-12"`
/// - `"tháng 12"` (không kèm năm -> tháng 12 gần nhất đã qua hoặc đang diễn ra)
/// - `"tháng trước"`, `"tháng này"`
/// - `"quý 4"`, `"quý IV"`, `"quý tư"`, `"quý 4 năm 2026"`, `"quý 4/2026"`,
///   `"Q4/2026"`, `"2026-Q4"`, `"quý này"`, `"quý trước"` (có dấu & không dấu)
/// - `"năm 2026"`, `"năm trước"`, `"năm nay"`
/// - `"tuần trước"`, `"tuần này"`, `"hôm nay"`, `"hôm qua"`, `"hôm kia"`, `"N ngày qua"`
///
/// Trả [ReportPeriodParseStatus.unsupported] (hỏi lại người dùng, không tự thay
/// bằng tháng hiện tại) với các kỳ chưa hỗ trợ hoặc không hợp lệ (VD: quý 5,
/// nửa năm, nhiều tháng, khoảng ngày tùy ý hoặc kỳ ở tương lai).
class ReportPeriodParser {
  const ReportPeriodParser._();

  static const String _supportedHint =
      'Bạn vui lòng chọn kỳ được hỗ trợ như: "tháng 12 năm 2026", "tháng 12/2026", "tháng 12", "tháng trước", "tháng này", "quý 4 năm 2026", "quý 4", "quý trước", "quý này" hoặc "năm 2026".';

  static DateTime _dayStart(DateTime d) => DateTime(d.year, d.month, d.day);

  static DateTime _dayEnd(DateTime d) =>
      DateTime(d.year, d.month, d.day, 23, 59, 59, 999);

  static ParsedReportPeriod _monthPeriod(
    int year,
    int month, {
    String? canonicalKeyOverride,
  }) {
    final range = FinancialReportBuilder.monthRange(year, month);
    final mm = month.toString().padLeft(2, '0');
    return ParsedReportPeriod.resolved(
      kind: ReportPeriodKind.month,
      start: range.start,
      end: range.end,
      label: 'Tháng $mm/$year',
      canonicalPeriodKey: canonicalKeyOverride ?? '$year-$mm',
    );
  }

  /// Trích xuất định dạng xuất file nếu người dùng nêu rõ (PDF/Excel/CSV/JSON).
  static ReportExportFormat? parseRequestedExportFormat(String text) {
    final f = VnText.fold(text);
    if (RegExp(r'\bpdf\b').hasMatch(f)) return ReportExportFormat.pdf;
    if (RegExp(r'\b(excel|xlsx)\b').hasMatch(f)) {
      return ReportExportFormat.excel;
    }
    if (RegExp(r'\bcsv\b').hasMatch(f)) return ReportExportFormat.csv;
    if (RegExp(r'\bjson\b').hasMatch(f)) return ReportExportFormat.json;
    return null;
  }

  /// Phân tích kỳ báo cáo từ [text] tại thời điểm tham chiếu [now].
  static ParsedReportPeriod parse(String text, {DateTime? now}) {
    final current = now ?? DateTime.now();
    final today = _dayStart(current);
    final trimmed = text.trim();
    if (trimmed.isEmpty) return ParsedReportPeriod.notSpecified;

    final f = VnText.fold(trimmed).replaceAll(RegExp(r'\s+'), ' ').trim();

    // 1. Chặn trước các loại kỳ chưa hỗ trợ hoặc không hợp lệ để không rơi nhầm vào tháng hiện tại.
    final invalidQuarterNum = RegExp(
      r'\b(?:quy|quarter)\s*(0|[5-9]|[1-9]\d+)\b|\bq(0|[5-9]|[1-9]\d+)\b',
    ).firstMatch(f);
    if (invalidQuarterNum != null) {
      final rawQ = invalidQuarterNum.group(1) ?? invalidQuarterNum.group(2)!;
      return ParsedReportPeriod.unsupported(
        'Quý "$rawQ" không hợp lệ (chỉ hỗ trợ quý 1 đến quý 4). $_supportedHint',
      );
    }

    if (RegExp(r'\bquy\s*(?:v|vi|vii|viii|ix|x)\b').hasMatch(f)) {
      return ParsedReportPeriod.unsupported(
        'Quý không hợp lệ (chỉ hỗ trợ quý I đến quý IV). $_supportedHint',
      );
    }

    if (RegExp(r'\bquy\s*(?:sau|toi|ke tiep)\b|\bnext quarter\b').hasMatch(f)) {
      return ParsedReportPeriod.unsupported(
        'Kỳ quý tương lai chưa diễn ra nên chưa có dữ liệu báo cáo. $_supportedHint',
      );
    }

    if (RegExp(
      r'\b(?:nua dau|nua cuoi|dau nam|cuoi nam|6 thang|3 thang|2 thang|4 thang|9 thang|nhieu thang)\b',
    ).hasMatch(f)) {
      return ParsedReportPeriod.unsupported(
        'Hiện tại Mono chưa hỗ trợ khoảng kỳ này qua chat. $_supportedHint',
      );
    }

    if (RegExp(
      r'\btu\s+(?:ngay\s*)?\d{1,2}\s*[/\-.]\s*\d{1,2}',
    ).hasMatch(f)) {
      return ParsedReportPeriod.unsupported(
        'Hiện tại Mono chưa hỗ trợ nhập khoảng ngày tự do qua chat. $_supportedHint Hoặc bạn có thể mở màn hình Xuất báo cáo để chọn mục "Tùy chỉnh".',
      );
    }

    final invalidMonth = RegExp(
      r'\bthang\s*(0|1[3-9]|[2-9]\d)\b',
    ).firstMatch(f);
    if (invalidMonth != null) {
      return ParsedReportPeriod.unsupported(
        'Tháng "${invalidMonth.group(1)}" không hợp lệ (chỉ hỗ trợ tháng 1 đến 12). $_supportedHint',
      );
    }

    if (RegExp(
      r'\b[2-9]\s+nam\s+(?:qua|gan day|vua roi|vua qua|nay|truoc)\b',
    ).hasMatch(f)) {
      return ParsedReportPeriod.unsupported(
        'Hiện tại Mono chưa hỗ trợ gộp báo cáo nhiều năm cùng lúc. $_supportedHint',
      );
    }

    // 1b. Báo cáo theo QUÝ (phải chạy trước parse "năm YYYY" để "quý 4 năm 2026" không rơi vào "năm 2026")
    final canonicalQuarter = RegExp(
      r'^((?:19|20)\d{2})-q([1-4])$',
    ).firstMatch(f);
    if (canonicalQuarter != null) {
      final year = int.parse(canonicalQuarter.group(1)!);
      final quarter = int.parse(canonicalQuarter.group(2)!);
      return _validateAndBuildQuarter(year, quarter, current);
    }

    // Quý kèm năm: "quý 4 năm 2026", "quý IV/2026", "quý tư năm 2026", "quý 4 2026", "Q4/2026"
    final quarterWithYear = RegExp(
      r'\b(?:quy|quarter)\s*(iv|iii|ii|i|[1-4]|mot|nhat|hai|nhi|ba|bon|tu)\s*(?:nam\s+|[/\-.]\s*|\s+)((?:19|20)\d{2})\b',
    ).firstMatch(f);
    if (quarterWithYear != null) {
      final quarter = _parseQuarterToken(quarterWithYear.group(1)!);
      final year = int.parse(quarterWithYear.group(2)!);
      if (quarter != null) {
        return _validateAndBuildQuarter(year, quarter, current);
      }
    }

    final shortQWithYear = RegExp(
      r'\bq([1-4])\s*(?:nam\s+|[/\-.]\s*|\s+)((?:19|20)\d{2})\b',
    ).firstMatch(f);
    if (shortQWithYear != null) {
      final quarter = int.parse(shortQWithYear.group(1)!);
      final year = int.parse(shortQWithYear.group(2)!);
      return _validateAndBuildQuarter(year, quarter, current);
    }

    // Quý tương đối: "quý trước", "quý này"
    if (RegExp(
      r'\b(quy truoc|quy vua roi|quy vua qua|last quarter)\b',
    ).hasMatch(f)) {
      final currentQuarter = ((current.month - 1) ~/ 3) + 1;
      final prevQuarter = currentQuarter == 1 ? 4 : currentQuarter - 1;
      final prevYear = currentQuarter == 1 ? current.year - 1 : current.year;
      return _validateAndBuildQuarter(prevYear, prevQuarter, current);
    }

    if (RegExp(r'\b(quy nay|this quarter)\b').hasMatch(f)) {
      final currentQuarter = ((current.month - 1) ~/ 3) + 1;
      return _validateAndBuildQuarter(current.year, currentQuarter, current);
    }

    // Quý không kèm năm: "quý 4", "quý IV", "quý tư", "Q4"
    // -> lấy quý đó gần nhất đã qua hoặc đang diễn ra.
    final quarterOnly = RegExp(
      r'\b(?:quy|quarter)\s*(iv|iii|ii|i|[1-4]|mot|nhat|hai|nhi|ba|bon|tu)\b|\bq([1-4])\b',
    ).firstMatch(f);
    if (quarterOnly != null) {
      final token = quarterOnly.group(1) ?? quarterOnly.group(2)!;
      final quarter = _parseQuarterToken(token);
      if (quarter != null) {
        final currentQuarter = ((current.month - 1) ~/ 3) + 1;
        final targetYear = quarter <= currentQuarter
            ? current.year
            : current.year - 1;
        return _validateAndBuildQuarter(targetYear, quarter, current);
      }
    }

    // 2. Định dạng canonical YYYY-MM (VD: "2026-12")
    final isoMonth = RegExp(r'^((?:19|20)\d{2})-(0[1-9]|1[0-2])$').firstMatch(f);
    if (isoMonth != null) {
      final year = int.parse(isoMonth.group(1)!);
      final month = int.parse(isoMonth.group(2)!);
      return _validateAndBuildMonth(year, month, current);
    }

    // 3. Tháng kèm năm rõ ràng: "tháng 12 năm 2026", "tháng 12/2026", "tháng 12-2026", "t12/2026"
    final monthWithYear = RegExp(
      r'\b(?:thang|t)\s*(0?[1-9]|1[0-2])\s*(?:nam\s+|[/\-.]\s*)((?:19|20)\d{2})\b',
    ).firstMatch(f);
    if (monthWithYear != null) {
      final month = int.parse(monthWithYear.group(1)!);
      final year = int.parse(monthWithYear.group(2)!);
      return _validateAndBuildMonth(year, month, current);
    }

    // "12/2026" hoặc "12-2026" (không có số ngày đi trước như "02/12/2026")
    final slashMonthYear = RegExp(
      r'(?<![\d/\-.])\b(0?[1-9]|1[0-2])\s*[/\-]\s*((?:19|20)\d{2})\b',
    ).firstMatch(f);
    if (slashMonthYear != null) {
      final month = int.parse(slashMonthYear.group(1)!);
      final year = int.parse(slashMonthYear.group(2)!);
      return _validateAndBuildMonth(year, month, current);
    }

    // 4. Tháng không kèm năm: "tháng 12" -> tháng gần nhất đã qua hoặc đang diễn ra
    final monthOnly = RegExp(r'\bthang\s*(0?[1-9]|1[0-2])\b').firstMatch(f);
    if (monthOnly != null) {
      final month = int.parse(monthOnly.group(1)!);
      final targetYear = month <= current.month
          ? current.year
          : current.year - 1;
      return _monthPeriod(targetYear, month);
    }

    // 5. Tháng tương đối: "tháng trước" / "tháng vừa rồi" / "tháng này"
    if (RegExp(
      r'\b(thang truoc|thang vua roi|thang vua qua|last month)\b',
    ).hasMatch(f)) {
      final prev = DateTime(current.year, current.month - 1, 1);
      return _monthPeriod(prev.year, prev.month);
    }

    if (RegExp(r'\b(thang nay|this month)\b').hasMatch(f) || f == 'month') {
      return _monthPeriod(
        current.year,
        current.month,
        canonicalKeyOverride: 'month',
      );
    }

    // 6. Năm rõ ràng hoặc tương đối: "năm 2026", "năm trước", "năm nay"
    final explicitYear = RegExp(
      r'\bnam\s*((?:19|20)\d{2})\b|^((?:19|20)\d{2})$',
    ).firstMatch(f);
    if (explicitYear != null) {
      final year = int.parse(explicitYear.group(1) ?? explicitYear.group(2)!);
      if (year > current.year) {
        return ParsedReportPeriod.unsupported(
          'Năm $year chưa diễn ra nên chưa có dữ liệu báo cáo. $_supportedHint',
        );
      }
      final start = DateTime(year, 1, 1);
      final end = year == current.year
          ? _dayEnd(today)
          : DateTime(year, 12, 31, 23, 59, 59, 999);
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.year,
        start: start,
        end: end,
        label: 'Năm $year',
        canonicalPeriodKey: '$year',
      );
    }

    if (RegExp(r'\b(nam truoc|nam ngoai|last year)\b').hasMatch(f)) {
      final year = current.year - 1;
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.year,
        start: DateTime(year, 1, 1),
        end: DateTime(year, 12, 31, 23, 59, 59, 999),
        label: 'Năm $year',
        canonicalPeriodKey: '$year',
      );
    }

    if (RegExp(r'\b(nam nay|this year)\b').hasMatch(f) || f == 'year') {
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.year,
        start: DateTime(current.year, 1, 1),
        end: _dayEnd(today),
        label: 'Năm ${current.year}',
        canonicalPeriodKey: 'year',
      );
    }

    // 7. Số ngày gần đây: "3 ngày qua", "7 ngày gần đây", "vài ngày qua"
    final nDaysMatch = RegExp(
      r'\b(\d{1,3})\s+ngay\s+(?:qua|gan day|vua roi|truoc)\b',
    ).firstMatch(f);
    if (nDaysMatch != null) {
      final n = int.parse(nDaysMatch.group(1)!);
      if (n <= 0 || n > 366) {
        return ParsedReportPeriod.unsupported(
          'Số ngày "$n" không hợp lệ. $_supportedHint',
        );
      }
      final start = today.subtract(Duration(days: n - 1));
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.rollingDays,
        start: start,
        end: _dayEnd(today),
        label: '$n ngày qua',
        canonicalPeriodKey: '${n}d',
        rollingDays: n,
      );
    }
    if (RegExp(r'\b(vai ngay qua|may ngay qua|may ngay nay)\b').hasMatch(f)) {
      final start = today.subtract(const Duration(days: 2));
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.rollingDays,
        start: start,
        end: _dayEnd(today),
        label: '3 ngày qua',
        canonicalPeriodKey: '3d',
        rollingDays: 3,
      );
    }

    // 8. Tuần & ngày tương đối
    if (RegExp(r'\b(tuan truoc|last week)\b').hasMatch(f)) {
      final start = VnRelativeDateResolver.mondayOf(
        current,
      ).subtract(const Duration(days: 7));
      final end = _dayEnd(start.add(const Duration(days: 6)));
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.week,
        start: start,
        end: end,
        label: 'Tuần trước',
        canonicalPeriodKey: 'last_week',
      );
    }

    if (RegExp(r'\b(tuan nay|this week)\b').hasMatch(f) || f == 'week') {
      final start = VnRelativeDateResolver.mondayOf(current);
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.week,
        start: start,
        end: _dayEnd(today),
        label: 'Tuần này',
        canonicalPeriodKey: 'week',
      );
    }

    if (RegExp(r'\b(hom|bua) kia\b').hasMatch(f)) {
      final d = today.subtract(const Duration(days: 2));
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.day,
        start: d,
        end: _dayEnd(d),
        label: 'Hôm kia',
        canonicalPeriodKey: 'day_before_yesterday',
      );
    }

    if (RegExp(r'\b(hom|bua) qua\b|\byesterday\b').hasMatch(f)) {
      final d = today.subtract(const Duration(days: 1));
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.day,
        start: d,
        end: _dayEnd(d),
        label: 'Hôm qua',
        canonicalPeriodKey: 'yesterday',
      );
    }

    if (RegExp(r'\b(hom|bua) nay\b|\btoday\b').hasMatch(f)) {
      return ParsedReportPeriod.resolved(
        kind: ReportPeriodKind.day,
        start: today,
        end: _dayEnd(today),
        label: 'Hôm nay',
        canonicalPeriodKey: 'today',
      );
    }

    return ParsedReportPeriod.notSpecified;
  }

  static int? _parseQuarterToken(String raw) {
    switch (raw.trim().toLowerCase()) {
      case '1':
      case 'i':
      case 'mot':
      case 'nhat':
        return 1;
      case '2':
      case 'ii':
      case 'hai':
      case 'nhi':
        return 2;
      case '3':
      case 'iii':
      case 'ba':
        return 3;
      case '4':
      case 'iv':
      case 'bon':
      case 'tu':
        return 4;
      default:
        return null;
    }
  }

  static ParsedReportPeriod _validateAndBuildQuarter(
    int year,
    int quarter,
    DateTime now,
  ) {
    final currentQuarter = ((now.month - 1) ~/ 3) + 1;
    if (year > now.year || (year == now.year && quarter > currentQuarter)) {
      return ParsedReportPeriod.unsupported(
        'Kỳ Quý $quarter/$year chưa diễn ra nên chưa có dữ liệu báo cáo. $_supportedHint',
      );
    }
    final startMonth = (quarter - 1) * 3 + 1;
    final start = DateTime(year, startMonth, 1);
    final isOngoing = year == now.year && quarter == currentQuarter;
    final end = isOngoing
        ? _dayEnd(_dayStart(now))
        : DateTime(year, quarter * 3 + 1, 0, 23, 59, 59, 999);
    return ParsedReportPeriod.resolved(
      kind: ReportPeriodKind.quarter,
      start: start,
      end: end,
      label: 'Quý $quarter/$year',
      canonicalPeriodKey: '$year-Q$quarter',
    );
  }

  static ParsedReportPeriod _validateAndBuildMonth(
    int year,
    int month,
    DateTime now,
  ) {
    if (year > now.year || (year == now.year && month > now.month)) {
      final mm = month.toString().padLeft(2, '0');
      return ParsedReportPeriod.unsupported(
        'Kỳ tháng $mm/$year chưa diễn ra nên chưa có dữ liệu báo cáo. $_supportedHint',
      );
    }
    return _monthPeriod(year, month);
  }
}
