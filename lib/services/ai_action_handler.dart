import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../core/session/session_manager.dart';
import '../../data/repositories/transaction_repository.dart';
import '../../models/financial_report.dart';
import '../../utils/currency_format_utils.dart';
import '../../utils/page_transitions.dart';
import '../../modules/transaction/add_transaction_screen.dart';
import '../../modules/transaction/all_transactions_screen.dart';
import '../../modules/transaction/category_screen.dart';
import '../../modules/transaction/transaction_gallery_screen.dart';
import '../../modules/home/statistics_screen.dart';
import '../../modules/home/wallet_screen.dart';
import '../../modules/home/export_report_screen.dart';
import '../../modules/home/notification_screen.dart';
import '../../modules/calendar/calendar_tracking_screen.dart';
import '../../modules/budget/budget_and_goals_screen.dart';
import '../../modules/settings/ai_settings_screen.dart';
import '../../modules/settings/appearance_screen.dart';
import '../../modules/settings/language_screen.dart';
import '../../modules/settings/account_info_screen.dart';
import '../../modules/settings/about_app_screen.dart';
import '../../modules/settings/support_request_screen.dart';
import '../../features/group_expense/presentation/screens/group_list_screen.dart';
import 'theme_service.dart';
import 'language_service.dart';
import 'ai_financial_context_service.dart';
import 'ai_nlu/report_period_parser.dart';
import 'financial_report_builder.dart';
import 'financial_report_loader.dart';
import 'report_export_service.dart';

class SpendingReportResult {
  final String periodText;
  final double totalExpense;
  final double totalIncome;
  final int transactionCount;
  final Map<String, double> topCategories;
  final String summaryText;
  final DateTime? periodStart;
  final DateTime? periodEnd;
  final String? rangeDisplay;
  final bool isEmptyPeriod;
  final FinancialReport? canonicalReport;
  final ReportExportFormat? requestedExportFormat;

  SpendingReportResult({
    required this.periodText,
    required this.totalExpense,
    required this.totalIncome,
    required this.transactionCount,
    required this.topCategories,
    required this.summaryText,
    this.periodStart,
    this.periodEnd,
    this.rangeDisplay,
    this.isEmptyPeriod = false,
    this.canonicalReport,
    this.requestedExportFormat,
  });

  double get netBalance => totalIncome - totalExpense;
  double get savingsRate => totalIncome > 0
      ? (((totalIncome - totalExpense) / totalIncome) * 100).clamp(0.0, 100.0)
      : 0.0;
  double get expenseRatio => totalIncome > 0
      ? (totalExpense / totalIncome).clamp(0.0, 1.0) * 100
      : (totalExpense > 0 ? 100.0 : 0.0);
  bool get isDeficit => totalExpense > totalIncome;
}

class FinancialAdviceResult {
  final String title;
  final String summaryText;
  final double totalBalance;
  final double needs50;
  final double wants30;
  final double savings20;
  final List<String> actionableTips;
  final String? targetNavigation;

  FinancialAdviceResult({
    required this.title,
    required this.summaryText,
    required this.totalBalance,
    required this.needs50,
    required this.wants30,
    required this.savings20,
    required this.actionableTips,
    this.targetNavigation,
  });
}

class AiActionHandler {
  static final AiActionHandler _instance = AiActionHandler._internal();
  factory AiActionHandler() => _instance;
  AiActionHandler._internal();

  /// Điều hướng trực tiếp đến bất kỳ màn hình nào trong ứng dụng theo lệnh của người dùng
  Future<void> navigateToScreen(
    BuildContext context,
    String target, {
    DateTimeRange? exportDateRange,
    ReportExportFormat? exportFormat,
  }) async {
    Widget? screen;
    switch (target) {
      case 'addTransaction':
        screen = const AddTransactionScreen();
        break;
      case 'allTransactions':
        screen = const AllTransactionsScreen();
        break;
      case 'statistics':
        screen = const StatisticsScreen();
        break;
      case 'calendar':
        screen = const CalendarTrackingScreen();
        break;
      case 'category':
        screen = const CategoryScreen(isIncome: false);
        break;
      case 'wallets':
        screen = const WalletScreen();
        break;
      case 'groupExpense':
        screen = const GroupListScreen();
        break;
      case 'budget':
      case 'budgetLimit':
        screen = const BudgetAndGoalsScreen();
        break;
      case 'exportReport':
        screen = ExportReportScreen(
          initialCustomRange: exportDateRange,
          initialFormat: exportFormat,
        );
        break;
      case 'receiptGallery':
        screen = const TransactionGalleryScreen();
        break;
      case 'notifications':
        screen = const NotificationScreen();
        break;
      case 'aiSettings':
        screen = const AiSettingsScreen();
        break;
      case 'appearance':
        screen = const AppearanceScreen();
        break;
      case 'language':
        screen = const LanguageScreen();
        break;
      case 'accountInfo':
        screen = const AccountInfoScreen();
        break;
      case 'aboutApp':
        screen = const AboutAppScreen();
        break;
      case 'support':
        screen = const SupportRequestScreen();
        break;
    }

    if (screen != null && context.mounted) {
      await Navigator.push(context, PageTransitions.slideRight(screen));
    }
  }

  /// Lấy tiêu đề thân thiện của màn hình
  String getScreenTitle(String target) {
    switch (target) {
      case 'addTransaction':
        return 'Thêm giao dịch mới';
      case 'allTransactions':
        return 'Tất cả giao dịch';
      case 'statistics':
        return 'Thống kê & Biểu đồ';
      case 'calendar':
        return 'Lịch theo dõi chi tiêu';
      case 'category':
        return 'Danh mục thu chi';
      case 'wallets':
        return 'Quản lý ví tiền';
      case 'groupExpense':
        return 'Chi tiêu nhóm';
      case 'budget':
      case 'budgetLimit':
        return 'Ngân sách & Mục tiêu';
      case 'exportReport':
        return 'Xuất báo cáo (Excel/PDF)';
      case 'receiptGallery':
        return 'Thư viện hóa đơn';
      case 'notifications':
        return 'Thông báo';
      case 'aiSettings':
        return 'Cài đặt Trợ lý Mono';
      case 'appearance':
        return 'Giao diện & Chủ đề';
      case 'language':
        return 'Ngôn ngữ ứng dụng';
      case 'accountInfo':
        return 'Thông tin tài khoản';
      case 'aboutApp':
        return 'Giới thiệu Mono';
      case 'support':
        return 'Trung tâm hỗ trợ';
      default:
        return 'Mở tính năng';
    }
  }

  /// Lấy icon đại diện của màn hình
  IconData getScreenIcon(String target) {
    switch (target) {
      case 'addTransaction':
        return Icons.add_circle_outline_rounded;
      case 'allTransactions':
        return Icons.receipt_long_rounded;
      case 'statistics':
        return Icons.bar_chart_rounded;
      case 'calendar':
        return Icons.calendar_month_rounded;
      case 'category':
        return Icons.category_rounded;
      case 'wallets':
        return Icons.account_balance_wallet_rounded;
      case 'groupExpense':
        return Icons.group_rounded;
      case 'budget':
      case 'budgetLimit':
        return Icons.savings_rounded;
      case 'exportReport':
        return Icons.file_download_outlined;
      case 'receiptGallery':
        return Icons.photo_library_rounded;
      case 'notifications':
        return Icons.notifications_outlined;
      case 'aiSettings':
        return Icons.smart_toy_outlined;
      case 'appearance':
        return Icons.palette_outlined;
      case 'language':
        return Icons.language_rounded;
      case 'accountInfo':
        return Icons.person_outline_rounded;
      case 'aboutApp':
        return Icons.info_outline_rounded;
      case 'support':
        return Icons.support_agent_rounded;
      default:
        return Icons.open_in_new_rounded;
    }
  }

  /// Đổi Theme (Sáng / Tối)
  Future<bool> changeTheme(String modeStr) async {
    final themeService = ThemeService();
    final lower = modeStr.toLowerCase().trim();
    if (lower.contains('dark') || lower.contains('tối')) {
      await themeService.setThemeMode(ThemeMode.dark);
      return true;
    } else if (lower.contains('light') || lower.contains('sáng')) {
      await themeService.setThemeMode(ThemeMode.light);
      return true;
    } else {
      await themeService.setThemeMode(ThemeMode.system);
      return true;
    }
  }

  /// Đổi Ngôn ngữ (vi / en)
  Future<bool> changeLanguage(String langStr) async {
    final languageService = LanguageService();
    final lower = langStr.toLowerCase().trim();
    if (lower.contains('en') ||
        lower.contains('tiếng anh') ||
        lower.contains('english')) {
      await languageService.setLanguage('en');
      return true;
    } else {
      await languageService.setLanguage('vi');
      return true;
    }
  }

  /// Tạo báo cáo tài chính chuẩn hóa từ [FinancialReportLoader] / [FinancialReportBuilder]
  /// theo kỳ được parse tất định bằng [ReportPeriodParser] (không để LLM đoán kỳ hay tự tính).
  Future<SpendingReportResult> generateSpendingReport(
    String period, {
    String? rawQuery,
    DateTime? now,
    FinancialReportLoader? reportLoader,
    ReportExportFormat? requestedExportFormat,
    bool isExportRequest = false,
  }) async {
    final current = now ?? DateTime.now();

    var parsed = rawQuery != null
        ? ReportPeriodParser.parse(rawQuery, now: current)
        : ParsedReportPeriod.notSpecified;
    if (parsed.isNotSpecified) {
      parsed = ReportPeriodParser.parse(period, now: current);
    }

    if (parsed.isUnsupported) {
      return SpendingReportResult(
        periodText: 'Kỳ chưa hỗ trợ',
        totalExpense: 0,
        totalIncome: 0,
        transactionCount: 0,
        topCategories: const {},
        summaryText: parsed.clarifyMessage!,
        isEmptyPeriod: true,
        requestedExportFormat: requestedExportFormat,
      );
    }

    if (!parsed.isResolved) {
      // Chỉ mặc định tháng hiện tại khi người dùng hoàn toàn không nêu kỳ nào.
      parsed = ReportPeriodParser.parse('tháng này', now: current);
    }

    final start = parsed.start!;
    final end = parsed.end!;
    final rangeDisplay = parsed.rangeDisplay;

    final FinancialReport report;
    if (reportLoader != null) {
      report = await reportLoader.loadRange(
        start: start,
        end: end,
        now: current,
      );
    } else if (SessionManager.instance.uidOrNull != null) {
      report = await FinancialReportLoader().loadRange(
        start: start,
        end: end,
        now: current,
      );
    } else {
      // Chỉ fallback rỗng trong môi trường unit test chưa kích hoạt phiên (không thay bằng tháng khác).
      report = FinancialReportBuilder.build(
        transactions: const [],
        start: start,
        end: end,
        now: current,
      );
    }

    final expense = report.summary.totalExpense;
    final income = report.summary.totalIncome;
    final txCount = report.summary.operatingTransactionCount;
    final isEmpty = txCount == 0 && expense == 0 && income == 0;

    final top3 = <String, double>{
      for (final item in report.categories.expenseCategories.take(3))
        item.category: item.amount,
    };

    final isMultiMonth =
        start.year != end.year || start.month != end.month;
    final isQuarterlySingleMonthOngoing =
        parsed.kind == ReportPeriodKind.quarter && !isMultiMonth;

    final sb = StringBuffer();
    if (isEmpty) {
      sb.writeln('📊 **Báo cáo tài chính ${parsed.label}** ($rangeDisplay):');
      sb.writeln(
        'Chưa có giao dịch thu/chi nào trong khoảng ngày **$rangeDisplay**.',
      );
      if (isMultiMonth) {
        sb.writeln(
          '• Lưu ý ngân sách: Ngân sách đang thiết lập theo từng tháng nên không so sánh với tổng chi nhiều tháng (phần ngân sách đã được bỏ qua).',
        );
      }
      if (isExportRequest) {
        final fmtLabel = requestedExportFormat?.label ?? 'PDF/Excel/CSV/JSON';
        sb.writeln(
          '• Bạn vẫn có thể xuất file báo cáo trống ($fmtLabel) cho đúng khoảng ngày **$rangeDisplay** ở nút bên dưới.',
        );
      }
    } else {
      sb.writeln('📊 **Báo cáo tài chính ${parsed.label}** ($rangeDisplay):');
      sb.writeln('• Khoảng ngày: **$rangeDisplay**');
      sb.writeln('• Tổng thu: **${CurrencyUtils.formatCurrency(income)}**');
      sb.writeln('• Tổng chi: **${CurrencyUtils.formatCurrency(expense)}**');
      sb.writeln(
        '• Dòng tiền ròng: **${CurrencyUtils.formatCurrency(report.summary.netCashFlow)}** ($txCount giao dịch)',
      );
      if (expense > 0 && top3.isNotEmpty) {
        sb.writeln('• Khoản chi lớn nhất:');
        top3.forEach((cat, amt) {
          sb.writeln('   - $cat: ${CurrencyUtils.formatCurrency(amt)}');
        });
      }
      if (isMultiMonth) {
        sb.writeln(
          '• Lưu ý ngân sách: Ngân sách đang thiết lập theo từng tháng nên không so sánh với tổng chi nhiều tháng (phần ngân sách đã được bỏ qua).',
        );
      } else if (isQuarterlySingleMonthOngoing) {
        sb.writeln(
          '• Lưu ý: ${parsed.label} hiện mới diễn ra trong tháng ${start.month}/${start.year} ($rangeDisplay).',
        );
      }
      if (isExportRequest) {
        final fmtLabel = requestedExportFormat?.label ?? 'PDF/Excel/CSV/JSON';
        sb.writeln(
          '• Bấm nút bên dưới để xuất file ($fmtLabel) cho đúng kỳ **$rangeDisplay**.',
        );
      }
    }

    return SpendingReportResult(
      periodText: parsed.label,
      totalExpense: expense,
      totalIncome: income,
      transactionCount: txCount,
      topCategories: top3,
      summaryText: sb.toString().trim(),
      periodStart: report.metadata.periodStart,
      periodEnd: report.metadata.periodEnd,
      rangeDisplay: rangeDisplay,
      isEmptyPeriod: isEmpty,
      canonicalReport: report,
      requestedExportFormat: requestedExportFormat,
    );
  }

  /// Tạo bytes và tên file xuất chuẩn hóa trực tiếp từ [FinancialReportLoader] +
  /// [ReportExportService] cho đúng kỳ được parse từ [query].
  Future<({FinancialReport report, Uint8List bytes, String fileName})>
  exportCanonicalReportForPeriod({
    required String query,
    required ReportExportFormat format,
    DateTime? now,
    FinancialReportLoader? reportLoader,
    ReportExportService? exportService,
    String locale = 'vi',
  }) async {
    final current = now ?? DateTime.now();
    final parsed = ReportPeriodParser.parse(query, now: current);
    if (parsed.isUnsupported) {
      throw UnsupportedError(parsed.clarifyMessage!);
    }
    if (!parsed.isResolved) {
      throw ArgumentError(
        'Không xác định được kỳ báo cáo từ yêu cầu: "$query".',
      );
    }

    final loader = reportLoader ?? FinancialReportLoader();
    final exporter = exportService ?? ReportExportService();

    final report = await loader.loadRange(
      start: parsed.start!,
      end: parsed.end!,
      now: current,
    );
    final bytes = await exporter.buildReportBytes(
      report,
      format: format,
      locale: locale,
    );
    final fileName = exporter.buildCanonicalFileName(
      format: format,
      start: report.metadata.periodStart,
      end: report.metadata.periodEnd,
    );
    return (report: report, bytes: bytes, fileName: fileName);
  }

  /// Kiểm tra các yêu cầu liên quan đến bảo mật / quyền riêng tư nhạy cảm
  /// Trợ lý Mono sẽ từ chối tự động thực hiện và hướng dẫn người dùng tự thao tác
  String? checkSecurityRestriction(String text) {
    final lower = text.toLowerCase();

    // Đổi mật khẩu
    if (lower.contains('đổi mật khẩu') ||
        lower.contains('reset mật khẩu') ||
        lower.contains('thay mật khẩu') ||
        lower.contains('change password')) {
      return 'Vì lý do an toàn và bảo mật tài khoản, Trợ lý Mono không thể trực tiếp thay đổi mật khẩu của bạn. Bạn vui lòng bấm vào nút bên dưới để mở màn hình **Đổi mật khẩu** và xác thực an toàn.';
    }

    // Xóa tài khoản
    if (lower.contains('xóa tài khoản') ||
        lower.contains('xóa nick') ||
        lower.contains('hủy tài khoản') ||
        lower.contains('delete account')) {
      return 'Yêu cầu xóa tài khoản ảnh hưởng trực tiếp tới toàn bộ dữ liệu tài chính của bạn. Trợ lý Mono không được phép tự ý thực hiện thao tác này. Vui lòng vào Cài đặt -> Tài khoản để xác nhận thủ công.';
    }

    // Sinh trắc học
    if (lower.contains('tắt vân tay') ||
        lower.contains('bật vân tay') ||
        lower.contains('face id') ||
        lower.contains('sinh trắc học')) {
      return 'Cài đặt sinh trắc học (Vân tay / FaceID) yêu cầu quyền xác thực phần cứng trực tiếp từ bạn. Bạn có thể cấu hình nhanh trong mục **Đăng nhập sinh trắc học**.';
    }

    // Chuyển tiền / Giao dịch ngân hàng thực tế ra bên ngoài
    if (lower.contains('chuyển tiền cho') ||
        lower.contains('bắn tiền') ||
        lower.contains('rút tiền về ngân hàng')) {
      return 'Ứng dụng Mono là sổ theo dõi quản lý thu chi cá nhân, không có chức năng chuyển tiền ngân hàng thực tế. Trợ lý Mono có thể giúp bạn **ghi nhận lại giao dịch thu/chi** này vào sổ sách!';
    }

    return null;
  }

  /// Đề xuất phân bổ tài chính thông minh (quy tắc 50/30/20, gợi ý ngân sách & mục tiêu)
  Future<FinancialAdviceResult> generateFinancialAdvice({
    String? specificQuery,
  }) async {
    final snapshot = await AiFinancialContextService().getFinancialSnapshot();
    final balance = snapshot.totalBalance > 0 ? snapshot.totalBalance : 0.0;

    final lowerQuery = (specificQuery ?? '').toLowerCase();
    final isSalaryQuery =
        lowerQuery.contains('lương') ||
        lowerQuery.contains('nhận lương') ||
        lowerQuery.contains('chia tiền') ||
        lowerQuery.contains('phân bổ') ||
        lowerQuery.contains('50/30/20') ||
        lowerQuery.contains('thu nhập');

    // 1. Trích xuất mức tiền lương nếu có trong câu hỏi (VD: "nhận lương 15tr", "lương 10.000.000")
    double targetAmount = 0.0;
    if (specificQuery != null) {
      final thousandsMatch = RegExp(
        r'(\d{1,3}(?:\.\d{3})+)\s*(?:đ|đồng|vnd)?',
        caseSensitive: false,
      ).firstMatch(specificQuery);
      if (thousandsMatch != null) {
        targetAmount =
            double.tryParse(thousandsMatch.group(1)!.replaceAll('.', '')) ??
            0.0;
      }
      if (targetAmount <= 0) {
        final scaleMatch = RegExp(
          r'(\d+(?:[\.,]\d+)?)\s*(tr|triệu|củ|k|nghìn|ngàn)',
          caseSensitive: false,
        ).firstMatch(specificQuery);
        if (scaleMatch != null) {
          final val =
              double.tryParse(scaleMatch.group(1)!.replaceAll(',', '.')) ?? 0.0;
          final unit = scaleMatch.group(2)!.toLowerCase();
          if (unit == 'tr' || unit == 'triệu' || unit == 'củ') {
            targetAmount = val * 1000000;
          } else {
            targetAmount = val * 1000;
          }
        }
      }
    }

    // Nếu không nói số tiền cụ thể trong câu lệnh, kiểm tra giao dịch tiền lương gần nhất trong sổ
    if (targetAmount <= 0 && isSalaryQuery) {
      final allTxs = await TransactionRepository().getAllTransactions();
      final salaryTxs = allTxs
          .where(
            (tx) =>
                tx.type == 'income' &&
                (tx.category.toLowerCase().contains('lương') ||
                    tx.description.toLowerCase().contains('lương')),
          )
          .toList();
      if (salaryTxs.isNotEmpty) {
        salaryTxs.sort((a, b) => b.date.compareTo(a.date));
        targetAmount = salaryTxs.first.amount;
      }
    }

    if (targetAmount <= 0) {
      targetAmount = balance > 0
          ? balance
          : 10000000.0; // Chuẩn tham chiếu 10tr
    }

    final needs50 = targetAmount * 0.50;
    final wants30 = targetAmount * 0.30;
    final savings20 = targetAmount * 0.20;

    final List<String> tips = [];
    String targetNav = 'budget';

    if (snapshot.topCategories.isNotEmpty) {
      final topEntry = snapshot.topCategories.entries.first;
      tips.add(
        'Danh mục chi nhiều nhất là **${topEntry.key}** (${CurrencyUtils.formatCurrency(topEntry.value)}). Bạn có thể đặt hạn mức chi tiêu để cắt giảm 10-15%.',
      );
    }

    if (snapshot.goals.isNotEmpty) {
      final firstGoal = snapshot.goals.first;
      tips.add(
        'Trích 20% (${CurrencyUtils.formatCurrency(savings20)}) nạp ngay vào mục tiêu "**${firstGoal.title}**" (đã đạt ${CurrencyUtils.formatCurrency(firstGoal.currentAmount)} / ${CurrencyUtils.formatCurrency(firstGoal.targetAmount)}) để sớm về đích!',
      );
    } else {
      tips.add(
        'Bạn chưa có mục tiêu tích lũy. Hãy trích 20% (${CurrencyUtils.formatCurrency(savings20)}) tạo ngay Quỹ khẩn cấp (bằng 3-6 tháng chi tiêu cơ bản).',
      );
    }

    tips.add(
      'Áp dụng quy tắc "Trả cho mình trước (Pay yourself first)": Trích ngay 20% tiết kiệm vào ngày nhận lương, tuyệt đối không đợi cuối tháng mới gom phần thừa.',
    );
    tips.add(
      'Áp dụng nguyên tắc "Chờ 48 giờ" trước các quyết định mua sắm ngẫu hứng trên 500k.',
    );

    final summary = StringBuffer();
    if (isSalaryQuery) {
      summary.writeln(
        '💡 **Kế hoạch phân bổ tiền lương tối ưu theo quy tắc 50/30/20:**\n',
      );
      summary.writeln(
        'Với mức thu nhập **${CurrencyUtils.formatCurrency(targetAmount)}**, Mono đề xuất bạn chia thành 3 phần rõ ràng ngay khi nhận lương:\n',
      );
      summary.writeln(
        '1️⃣ **50% Thiết yếu — ${CurrencyUtils.formatCurrency(needs50)}**',
      );
      summary.writeln(
        '• Chi cho: Tiền trọ/nhà, hóa đơn điện nước, ăn uống cơ bản, xăng xe.',
      );
      summary.writeln(
        '• 🎯 *Mẹo*: Đặt hạn mức chi tiêu hàng tháng cho từng danh mục này để không vượt trần.\n',
      );
      summary.writeln(
        '2️⃣ **30% Linh hoạt — ${CurrencyUtils.formatCurrency(wants30)}**',
      );
      summary.writeln(
        '• Chi cho: Cà phê, ăn ngoài cùng bạn bè, mua sắm giải trí, xem phim.',
      );
      summary.writeln(
        '• 🎯 *Mẹo*: Dùng ví riêng (như MoMo hoặc Tiền mặt) cho khoản này, hết hạn mức thì dừng chi.\n',
      );
      summary.writeln(
        '3️⃣ **20% Tiết kiệm & Tích lũy — ${CurrencyUtils.formatCurrency(savings20)}** (Ưu tiên số 1 ⚡)',
      );
      summary.writeln(
        '• **Trích ngay lập tức khi vừa nhận lương**, chuyển thẳng vào quỹ dự phòng hoặc mục tiêu tiết kiệm.',
      );
    } else {
      summary.writeln(
        '💡 **Đề xuất phân bổ tài chính theo quy tắc 50/30/20:**\n',
      );
      if (balance > 0) {
        summary.writeln(
          'Với số dư khả dụng **${CurrencyUtils.formatCurrency(balance)}**, Mono đề xuất bạn phân bổ như sau:',
        );
        summary.writeln(
          '• **50% Thiết yếu**: ${CurrencyUtils.formatCurrency(needs50)} (Tiền nhà, ăn uống, hóa đơn sinh hoạt)',
        );
        summary.writeln(
          '• **30% Linh hoạt**: ${CurrencyUtils.formatCurrency(wants30)} (Giải trí, mua sắm, giao lưu bạn bè)',
        );
        summary.writeln(
          '• **20% Tiết kiệm & Dự phòng**: ${CurrencyUtils.formatCurrency(savings20)} (Mục tiêu tiết kiệm, quỹ khẩn cấp)',
        );
      } else {
        summary.writeln(
          'Hiện tại số dư của bạn chưa có thặng dư lớn. Hãy ưu tiên ghi chép đầy đủ các khoản chi nhỏ lẻ và tập trung cắt giảm các chi phí không cần thiết!',
        );
      }
    }

    return FinancialAdviceResult(
      title: isSalaryQuery
          ? 'Kế hoạch phân bổ tiền lương (50/30/20)'
          : 'Đề xuất phân bổ & Mẹo tiết kiệm',
      summaryText: summary.toString().trim(),
      totalBalance: targetAmount,
      needs50: needs50,
      wants30: wants30,
      savings20: savings20,
      actionableTips: tips,
      targetNavigation: targetNav,
    );
  }
}
