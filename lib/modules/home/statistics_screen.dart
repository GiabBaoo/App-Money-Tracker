import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../core/theme/app_theme.dart';
import '../../utils/page_transitions.dart';
import '../../models/transaction_model.dart';
import '../../utils/currency_format_utils.dart';
import '../calendar/calendar_tracking_screen.dart';
import '../../utils/category_utils.dart';
import '../../data/repositories/transaction_repository.dart';
import '../../data/repositories/wallet_repository.dart';
import '../../services/language_service.dart';
import '../../widgets/animated_scale_button.dart';
import '../../widgets/staggered_list_item.dart';
import '../../widgets/transaction_item.dart';
import '../../services/category_style_service.dart';
import '../../services/financial_calculation_service.dart';
import '../../utils/finance_precision.dart';
import 'financial_insights_screen.dart';
import 'widgets/financial_insights_entry_card.dart';

class StatisticsScreen extends StatefulWidget {
  const StatisticsScreen({
    super.key,
    this.transactionsStream,
    this.financialInsightsBuilder,
  });

  /// Optional test seam for injecting transactions without SQLite.
  final Stream<List<TransactionModel>>? transactionsStream;

  /// Optional test seam for customizing destination Financial Insights screen.
  final WidgetBuilder? financialInsightsBuilder;

  @override
  StatisticsScreenState createState() => StatisticsScreenState();
}

class StatisticsScreenState extends State<StatisticsScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  void setExpenseFilter(bool isExpense) {
    if (mounted && _isExpense != isExpense) {
      setState(() {
        _isExpense = isExpense;
      });
    }
  }

  late Stream<List<TransactionModel>> _transactionStream;

  int _selectedMainTab = 0; // Mặc định là Tuần (0)
  int _selectedMonth = DateTime.now().month;
  int _selectedYear = DateTime.now().year;
  int _selectedWeekOffset = 0; // 0 = Tuần hiện tại, 1 = Tuần trước...

  late final ScrollController _scrollController;
  final ValueNotifier<bool> _isScrolledNotifier = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _scrollController.addListener(_onScroll);
    _transactionStream =
        widget.transactionsStream ??
        TransactionRepository().getTransactionsStream();
    CategoryStyleService.instance.addListener(_onCategoryStyleChanged);
  }

  /// User đổi màu/biểu tượng danh mục → vẽ lại biểu đồ & danh sách
  void _onCategoryStyleChanged() {
    if (mounted) setState(() {});
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final scrolled = _scrollController.offset > 60;
    if (scrolled != _isScrolledNotifier.value) {
      _isScrolledNotifier.value = scrolled;
    }
  }

  @override
  void dispose() {
    CategoryStyleService.instance.removeListener(_onCategoryStyleChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _isScrolledNotifier.dispose();
    super.dispose();
  }

  bool _isExpense = true;
  bool _isDescending = true;
  int _selectedChartType =
      0; // 0: Đường xu hướng, 1: Tròn phân bổ, 2: Cột đôi Thu vs Chi
  int _touchedPieIndex = -1;

  // ════════ ĐIỀU HƯỚNG THỜI GIAN THEO BỘ LỌC ════════

  bool _canGoPrevMonth() {
    return (_selectedYear > 2000) ||
        (_selectedYear == 2000 && _selectedMonth > 1);
  }

  bool _canGoNextMonth() {
    final now = DateTime.now();
    final next = DateTime(_selectedYear, _selectedMonth + 1, 1);
    final maxDate = DateTime(now.year, now.month, 1);
    return !next.isAfter(maxDate);
  }

  void _onPrevMonth() {
    if (!_canGoPrevMonth()) return;
    setState(() {
      if (_selectedMonth == 1) {
        _selectedMonth = 12;
        _selectedYear -= 1;
      } else {
        _selectedMonth -= 1;
      }
    });
  }

  void _onNextMonth() {
    if (!_canGoNextMonth()) return;
    setState(() {
      if (_selectedMonth == 12) {
        _selectedMonth = 1;
        _selectedYear += 1;
      } else {
        _selectedMonth += 1;
      }
    });
  }

  bool _canGoPrevYear() {
    return (_selectedYear - 1) >= 2000;
  }

  bool _canGoNextYear() {
    return (_selectedYear + 1) <= DateTime.now().year;
  }

  void _onPrevYear() {
    if (!_canGoPrevYear()) return;
    setState(() {
      _selectedYear -= 1;
    });
  }

  void _onNextYear() {
    if (!_canGoNextYear()) return;
    setState(() {
      _selectedYear += 1;
    });
  }

  bool _canGoPrevWeek() {
    return _selectedWeekOffset < 500;
  }

  bool _canGoNextWeek() {
    return _selectedWeekOffset > 0;
  }

  void _onPrevWeek() {
    if (!_canGoPrevWeek()) return;
    setState(() {
      _selectedWeekOffset += 1;
    });
  }

  void _onNextWeek() {
    if (!_canGoNextWeek()) return;
    setState(() {
      _selectedWeekOffset -= 1;
    });
  }

  bool get _canGoPrev {
    if (_selectedMainTab == 0) return _canGoPrevWeek();
    if (_selectedMainTab == 1) return _canGoPrevMonth();
    return _canGoPrevYear();
  }

  bool get _canGoNext {
    if (_selectedMainTab == 0) return _canGoNextWeek();
    if (_selectedMainTab == 1) return _canGoNextMonth();
    return _canGoNextYear();
  }

  void _onPrev() {
    if (_selectedMainTab == 0) {
      _onPrevWeek();
    } else if (_selectedMainTab == 1) {
      _onPrevMonth();
    } else {
      _onPrevYear();
    }
  }

  void _onNext() {
    if (_selectedMainTab == 0) {
      _onNextWeek();
    } else if (_selectedMainTab == 1) {
      _onNextMonth();
    } else {
      _onNextYear();
    }
  }

  String _getFilterLabel() {
    if (_selectedMainTab == 0) {
      final range = _getRangeFromFilter();
      final rangeStr =
          '${range.start.day.toString().padLeft(2, '0')}/${range.start.month.toString().padLeft(2, '0')} - ${range.end.day.toString().padLeft(2, '0')}/${range.end.month.toString().padLeft(2, '0')}';
      if (_selectedWeekOffset == 0)
        return '${context.tr('this_week')} ($rangeStr)';
      if (_selectedWeekOffset == 1)
        return '${context.tr('last_week')} ($rangeStr)';
      return '$rangeStr (${range.start.year})';
    } else if (_selectedMainTab == 1) {
      return '${context.tr('month')} $_selectedMonth/$_selectedYear';
    } else {
      return '${context.tr('year')} $_selectedYear';
    }
  }

  ({DateTime start, DateTime end}) _getRangeFromFilter() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (_selectedMainTab == 0) {
      final startOfWeek = today.subtract(
        Duration(days: today.weekday - 1 + _selectedWeekOffset * 7),
      );
      final endOfWeek = startOfWeek.add(
        const Duration(days: 6, hours: 23, minutes: 59, seconds: 59),
      );
      return (start: startOfWeek, end: endOfWeek);
    } else if (_selectedMainTab == 1) {
      final start = DateTime(_selectedYear, _selectedMonth, 1);
      final end = DateTime(_selectedYear, _selectedMonth + 1, 0, 23, 59, 59);
      return (start: start, end: end);
    } else {
      final start = DateTime(_selectedYear, 1, 1);
      final end = DateTime(_selectedYear, 12, 31, 23, 59, 59);
      return (start: start, end: end);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isDark = context.isDark;
    final topPadding = MediaQuery.of(context).padding.top;
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final headerHeight = topPadding + 58.0;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          // 1. NỀN GRADIENT PHÍA TRÊN (CHUYỂN SẮC MỀM MẠI, ĐỒNG BỘ 100% VỚI VÍ TIỀN & TRANG CHỦ)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 330,
            child: RepaintBoundary(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: isDark
                        ? [
                            AppColors.primaryTealDark,
                            AppColors.primaryTealDark,
                            Theme.of(context).scaffoldBackgroundColor,
                          ]
                        : [
                            AppColors.primaryTeal,
                            AppColors.primaryTeal,
                            Theme.of(context).scaffoldBackgroundColor,
                          ],
                    stops: const [0.0, 0.60, 1.0],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
              ),
            ),
          ),

          // 2. NỘI DUNG CUỘN THỐNG NHẤT VỚI STREAMBUILDER
          StreamBuilder<List<TransactionModel>>(
            stream: _transactionStream,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting &&
                  !snapshot.hasData) {
                return Center(
                  child: CircularProgressIndicator(
                    color: context.colors.primary,
                  ),
                );
              }

              final allTx = snapshot.data ?? [];
              final range = _getRangeFromFilter();

              final filteredAll = allTx.where((tx) {
                return !tx.date.isBefore(range.start) &&
                    !tx.date.isAfter(range.end);
              }).toList();

              // Tính toán các chỉ số tài chính thông minh chuẩn mực thông qua FinancialCalculationService
              final periodMetrics =
                  FinancialCalculationService.calculatePeriodMetrics(
                    filteredAll,
                  );
              final totalIncome = periodMetrics.totalIncome;
              final totalExpense = periodMetrics.totalExpense;
              final transferFeeTotal = periodMetrics.transferFeeTotal;
              final savingsRate = periodMetrics.savingsRate;

              // Lọc bỏ các giao dịch chuyển tiền nội bộ và phân lập dòng tiền mục tiêu tiết kiệm
              final actualTx = filteredAll
                  .where((tx) => !tx.isAssetReallocation)
                  .toList();

              final filtered = actualTx
                  .where((tx) => _isExpense ? !tx.isIncome : tx.isIncome)
                  .toList();
              final chartPoints = _buildChartData(filtered, range);
              final total = _isExpense ? totalExpense : totalIncome;
              final transferFeeEntries = _isExpense && transferFeeTotal > 0
                  ? _extractTransferFeeEntries(filteredAll)
                  : const <TransactionModel>[];
              final categoryGroups = _getCategoryGroups(
                filtered,
                transferFeeTotal: _isExpense ? transferFeeTotal : 0.0,
                transferFeeEntries: transferFeeEntries,
              );

              return SingleChildScrollView(
                controller: _scrollController,
                key: const PageStorageKey('stats_unified_scroll'),
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.only(
                  top: headerHeight + 6,
                  bottom: (bottomInset > 0 ? bottomInset : 12) + 74,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 2.1 THẺ HERO STATS SUMMARY CARD ĐẲNG CẤP FINTECH
                    _buildHeroStatsCard(
                      context,
                      total: total,
                      totalExpense: totalExpense,
                      totalIncome: totalIncome,
                      transactionCount: filtered.length,
                      isDark: isDark,
                    ),

                    const SizedBox(height: 14),

                    // 2.2 BỘ CHUYỂN ĐỔI LOẠI BIỂU ĐỒ TRỰC QUAN (TABS XU HƯỚNG / PHÂN BỔ / THU-CHI)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _buildChartTypeSelector(isDark),
                    ),

                    const SizedBox(height: 12),

                    // 2.3 KHỐI CANVAS CHỨA BIỂU ĐỒ (Bọc Card đồng bộ 18px & RepaintBoundary tối ưu GPU)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: RepaintBoundary(
                        child: Container(
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(
                            color: context.cardBg,
                            borderRadius: AppRadius.card,
                            border: Border.all(
                              color: context.borderColor,
                              width: 1.0,
                            ),
                            boxShadow: AppShadows.card(isDark),
                          ),
                          child: _selectedChartType == 0
                              ? _buildWaveChart(chartPoints, total)
                              : (_selectedChartType == 1
                                    ? _buildPieChart(categoryGroups, total)
                                    : _buildDoubleBarChart(actualTx, range)),
                        ),
                      ),
                    ),

                    const SizedBox(height: 14),

                    // 2.4 ĐÁNH GIÁ SỨC KHỎE TÀI CHÍNH & TỶ LỆ TIẾT KIỆM
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _buildFinancialHealthCard(
                        totalIncome,
                        totalExpense,
                        savingsRate,
                        isDark,
                      ),
                    ),

                    // 2.4.1 LỐI VÀO PHÂN TÍCH TÀI CHÍNH AI (PHASE 4.6)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: FinancialInsightsEntryCard(
                        onTap: () {
                          Navigator.push(
                            context,
                            PageTransitions.slideRight(
                              widget.financialInsightsBuilder?.call(context) ??
                                  const FinancialInsightsScreen(),
                            ),
                          );
                        },
                      ),
                    ),

                    // 2.5 PHÂN BỔ THEO HẠNG MỤC
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _buildEnhancedTopSection(
                        categoryGroups,
                        total,
                        filteredAll,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),

          // 3. TOP APP BAR ĐỒNG BỘ VỚI VÍ TIỀN & TRANG CHỦ
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _buildStickyHeader(context, isDark, topPadding),
          ),
        ],
      ),
    );
  }

  // === STICKY TOP APP BAR (FROSTED GLASSMORPHISM) ===
  Widget _buildStickyHeader(
    BuildContext context,
    bool isDark,
    double topPadding,
  ) {
    return ValueListenableBuilder<bool>(
      valueListenable: _isScrolledNotifier,
      builder: (context, isScrolled, _) {
        return RepaintBoundary(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: EdgeInsets.only(
              top: topPadding + 6,
              bottom: 10,
              left: 20,
              right: 20,
            ),
            decoration: BoxDecoration(
              color: isScrolled
                  ? (isDark
                        ? AppColors.primaryTealDark.withValues(alpha: 0.95)
                        : AppColors.primaryTeal.withValues(alpha: 0.95))
                  : Colors.transparent,
              border: Border(
                bottom: BorderSide(
                  color: isScrolled
                      ? Colors.white.withValues(alpha: 0.15)
                      : Colors.transparent,
                  width: 1,
                ),
              ),
              boxShadow: isScrolled
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.35 : 0.12,
                        ),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : [],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // Trái: Tiêu đề "Thống kê" với Icon thương hiệu
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.analytics_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      context.tr('stats_title'),
                      style: context.textTheme.titleLarge?.copyWith(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),

                // Phải: Nút Lịch thu chi
                AnimatedScaleButton(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.push(
                      context,
                      PageTransitions.slideRight(
                        const CalendarTrackingScreen(),
                      ),
                    );
                  },
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.18),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.28),
                        width: 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.08),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.calendar_month_rounded,
                      size: 19,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // === THẺ HERO STATS SUMMARY CARD ĐẲNG CẤP FINTECH ===
  Widget _buildHeroStatsCard(
    BuildContext context, {
    required double total,
    required double totalExpense,
    required double totalIncome,
    required int transactionCount,
    required bool isDark,
  }) {
    return RepaintBoundary(
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        decoration: BoxDecoration(
          borderRadius: AppRadius.card,
          gradient: LinearGradient(
            colors: isDark
                ? [
                    const Color(0xFF132F2C),
                    AppColors.primaryTealDark,
                    const Color(0xFF0A1B19),
                  ]
                : [
                    const Color(0xFF2A6C67),
                    AppColors.primaryTeal,
                    const Color(0xFF35706B),
                  ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.22),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color:
                  (isDark
                          ? AppColors.primaryTealVibrant
                          : AppColors.primaryTeal)
                      .withValues(alpha: isDark ? 0.22 : 0.28),
              blurRadius: 22,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: AppRadius.card,
          child: Stack(
            children: [
              // Họa tiết watermark chìm góc phải
              Positioned(
                right: -20,
                top: -20,
                child: Transform.rotate(
                  angle: -0.2,
                  child: Icon(
                    Icons.insights_rounded,
                    size: 150,
                    color: Colors.white.withValues(alpha: 0.05),
                  ),
                ),
              ),

              Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 1. TABS CHỌN KỲ THỐNG KÊ (TUẦN / THÁNG / NĂM) - RỘNG RÃI, CÂN ĐỐI 100%
                    Container(
                      height: 38,
                      padding: const EdgeInsets.all(3.5),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          _buildHeroPeriodTab(
                            0,
                            context.tr('stats_filter_week'),
                            isDark,
                          ),
                          _buildHeroPeriodTab(
                            1,
                            context.tr('stats_filter_month'),
                            isDark,
                          ),
                          _buildHeroPeriodTab(
                            2,
                            context.tr('stats_filter_year'),
                            isDark,
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 10),

                    // 2. BỘ ĐIỀU HƯỚNG THỜI GIAN RIÊNG BIỆT (< Kỳ hiển thị >) - KHÔNG BAO GIỜ BỊ TRÀN CHỮ
                    Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.22),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          // Nút lùi (<)
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                Icons.chevron_left_rounded,
                                size: 20,
                                color: _canGoPrev
                                    ? Colors.white
                                    : Colors.white30,
                              ),
                              onPressed: _canGoPrev
                                  ? () {
                                      HapticFeedback.selectionClick();
                                      _onPrev();
                                    }
                                  : null,
                            ),
                          ),

                          // Nhãn thời gian (chạm để mở sheet chọn nhanh)
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                _showFilterPickerModal(context);
                              },
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.calendar_month_rounded,
                                    size: 14,
                                    color: Colors.white70,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        _getFilterLabel(),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  const Icon(
                                    Icons.arrow_drop_down_rounded,
                                    size: 18,
                                    color: Colors.white70,
                                  ),
                                ],
                              ),
                            ),
                          ),

                          // Nút tiến (>)
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                Icons.chevron_right_rounded,
                                size: 20,
                                color: _canGoNext
                                    ? Colors.white
                                    : Colors.white30,
                              ),
                              onPressed: _canGoNext
                                  ? () {
                                      HapticFeedback.selectionClick();
                                      _onNext();
                                    }
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 18),

                    // 2. KHỐI TỔNG TIỀN HIỂN THỊ CHÍNH (TYPOGRAPHY LỚN CHUẨN FINTECH)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      color: _isExpense
                                          ? AppColors.expenseRose
                                          : AppColors.incomeEmerald,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _isExpense
                                        ? context.tr('expense')
                                        : context.tr('income'),
                                    style: context.textTheme.labelMedium
                                        ?.copyWith(
                                          color: Colors.white.withValues(
                                            alpha: 0.8,
                                          ),
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: 0.2,
                                        ),
                                  ),
                                  Text(
                                    ' (${_getPeriodSummaryLabel()})',
                                    style: context.textTheme.bodySmall
                                        ?.copyWith(
                                          color: Colors.white.withValues(
                                            alpha: 0.6,
                                          ),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w500,
                                        ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  CurrencyUtils.formatCurrency(total),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 28,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Badge số lượng giao dịch
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.2),
                              width: 1,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.receipt_long_rounded,
                                size: 13,
                                color: Colors.white70,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '$transactionCount gd',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 18),

                    // 3. THANH DUAL SEGMENT TOGGLE (CHI TIÊU VS THU NHẬP) - CHUYỂN TAB 1 CHẠM
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.15),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          _buildDualFlowPill(
                            isExpensePill: true,
                            isSelected: _isExpense,
                            amount: totalExpense,
                            isDark: isDark,
                          ),
                          const SizedBox(width: 4),
                          _buildDualFlowPill(
                            isExpensePill: false,
                            isSelected: !_isExpense,
                            amount: totalIncome,
                            isDark: isDark,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeroPeriodTab(int index, String label, bool isDark) {
    final isSelected = _selectedMainTab == index;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() {
            _selectedMainTab = index;
            if (index == 0) {
              _selectedWeekOffset = 0;
            } else if (index == 1) {
              _selectedMonth = DateTime.now().month;
              _selectedYear = DateTime.now().year;
            } else if (index == 2) {
              _selectedYear = DateTime.now().year;
            }
          });
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 6.5),
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark ? AppColors.surfaceElevatedDark : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: isSelected && isDark
                ? Border.all(color: AppColors.borderDark, width: 1)
                : null,
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.25 : 0.12,
                      ),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: context.textTheme.labelSmall?.copyWith(
                  color: isSelected
                      ? (isDark
                            ? AppColors.primaryTealVibrant
                            : AppColors.primaryTealDark)
                      : Colors.white.withValues(alpha: 0.8),
                  fontSize: 12.5,
                  fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDualFlowPill({
    required bool isExpensePill,
    required bool isSelected,
    required double amount,
    required bool isDark,
  }) {
    final activeTextColor = isExpensePill
        ? AppColors.expenseRose
        : AppColors.incomeEmerald;
    final activeIconColor = isExpensePill
        ? AppColors.expenseRose
        : AppColors.incomeEmerald;

    return Expanded(
      child: AnimatedScaleButton(
        scaleDown: 0.96,
        onTap: () {
          HapticFeedback.selectionClick();
          if (_isExpense != isExpensePill) {
            setState(() {
              _isExpense = isExpensePill;
            });
          }
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark ? AppColors.surfaceElevatedDark : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: isSelected && isDark
                ? Border.all(color: AppColors.borderDark, width: 1)
                : null,
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.25 : 0.12,
                      ),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(3.5),
                decoration: BoxDecoration(
                  color: isSelected
                      ? (isExpensePill
                            ? AppColors.expenseRose.withValues(alpha: 0.2)
                            : AppColors.incomeEmerald.withValues(alpha: 0.2))
                      : Colors.white.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isExpensePill
                      ? Icons.arrow_upward_rounded
                      : Icons.arrow_downward_rounded,
                  color: isSelected ? activeIconColor : Colors.white,
                  size: 13,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        isExpensePill
                            ? context.tr('expense')
                            : context.tr('income'),
                        style: context.textTheme.labelSmall?.copyWith(
                          color: isSelected
                              ? activeTextColor
                              : Colors.white.withValues(alpha: 0.8),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 1,
                      ),
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        CurrencyUtils.formatCurrency(amount),
                        style: context.textTheme.labelMedium?.copyWith(
                          color: isSelected ? activeTextColor : Colors.white,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                        maxLines: 1,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _getPeriodSummaryLabel() {
    if (_selectedMainTab == 0) {
      if (_selectedWeekOffset == 0) return context.tr('this_week');
      if (_selectedWeekOffset == 1) return context.tr('last_week');
      return context.tr('by_week');
    } else if (_selectedMainTab == 1) {
      return '${context.tr('month')} $_selectedMonth';
    } else {
      return '${context.tr('year')} $_selectedYear';
    }
  }

  // ════════ DANH SÁCH THỐNG KÊ THEO HẠNG MỤC (NHẤN VÀO ĐỂ XEM CHI TIẾT) ════════

  Widget _buildEnhancedTopSection(
    List<_CategoryGroup> groups,
    double total,
    List<TransactionModel> allTx,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                _isExpense
                    ? context.tr('spending_breakdown')
                    : context.tr('income_breakdown'),
                style: const TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() => _isDescending = !_isDescending);
              },
              child: Row(
                children: [
                  Text(
                    context.tr(_isDescending ? 'highest' : 'lowest'),
                    style: TextStyle(
                      color: isDark
                          ? const Color(0xFF94A3B8)
                          : const Color(0xFF64748B),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Icon(
                    _isDescending ? Icons.expand_more : Icons.expand_less,
                    color: isDark
                        ? const Color(0xFF94A3B8)
                        : const Color(0xFF64748B),
                    size: 20,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        if (groups.isEmpty)
          _buildEmptyState()
        else
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: groups.length,
            itemBuilder: (context, index) {
              final group = groups[index];
              final double percent = total > 0
                  ? (group.totalAmount / total)
                  : 0;
              final color = CategoryUtils.getVibrantColor(group.category);
              final bgColor = CategoryUtils.getLightBgColor(
                group.category,
                isDark,
              );

              return StaggeredListItem(
                index: index,
                child: AnimatedScaleButton(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    _showCategoryDetailSheet(
                      context,
                      group,
                      total,
                      isDark,
                      allTransactions: allTx,
                    );
                  },
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: context.cardBg,
                      borderRadius: AppRadius.card,
                      border: Border.all(
                        color: context.borderColor,
                        width: 1.0,
                      ),
                      boxShadow: AppShadows.card(isDark),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            // Icon Badge
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: bgColor,
                                borderRadius: BorderRadius.circular(15),
                              ),
                              child: Icon(group.icon, color: color, size: 22),
                            ),
                            const SizedBox(width: 14),
                            // Content
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    context.trCat(group.category),
                                    style: context.textTheme.titleSmall
                                        ?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 15,
                                          color: context.textPrimaryColor,
                                        ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    '${group.transactionCount} ${context.tr('tx_history').toLowerCase()}',
                                    style: context.textTheme.bodySmall
                                        ?.copyWith(
                                          color: context.textMutedColor,
                                          fontSize: 12,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                            // Amount & Chevron
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      CurrencyUtils.formatCurrency(
                                        group.totalAmount,
                                      ),
                                      style: context.textTheme.titleSmall
                                          ?.copyWith(
                                            color: context.textPrimaryColor,
                                            fontWeight: FontWeight.w800,
                                            fontSize: 15,
                                          ),
                                    ),
                                    Text(
                                      '${(percent * 100).toStringAsFixed(1)}%',
                                      style: context.textTheme.labelSmall
                                          ?.copyWith(
                                            color: color,
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                          ),
                                    ),
                                  ],
                                ),
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 20,
                                  color: context.textMutedColor,
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        // Progress Bar
                        Stack(
                          children: [
                            Container(
                              height: 6,
                              width: double.infinity,
                              decoration: BoxDecoration(
                                color: isDark
                                    ? AppColors.borderDark
                                    : AppColors.inputBgLight,
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            FractionallySizedBox(
                              widthFactor: percent.clamp(0.0, 1.0),
                              child: Container(
                                height: 6,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [
                                      color,
                                      color.withValues(alpha: 0.6),
                                    ],
                                  ),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  // ════════ BOTTOM SHEET CHI TIẾT CÁC GIAO DỊCH THEO MỤC ════════

  void _showCategoryDetailSheet(
    BuildContext context,
    _CategoryGroup initialGroup,
    double initialTotalAll,
    bool isDark, {
    List<TransactionModel>? allTransactions,
  }) {
    final initialAll = (allTransactions != null && allTransactions.isNotEmpty)
        ? allTransactions
        : TransactionRepository().latestTransactions;

    final sheetStream = TransactionRepository().getTransactionsStream();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      builder: (modalContext) {
        return StreamBuilder<List<TransactionModel>>(
          stream: sheetStream,
          initialData: initialAll.isNotEmpty ? initialAll : null,
          builder: (context, snapshot) {
            final allTx =
                (snapshot.hasData &&
                    snapshot.data != null &&
                    snapshot.data!.isNotEmpty)
                ? snapshot.data!
                : initialAll;
            final range = _getRangeFromFilter();

            final filteredAll = allTx.where((tx) {
              return !tx.date.isBefore(range.start) &&
                  !tx.date.isAfter(range.end);
            }).toList();

            final sheetMetrics =
                FinancialCalculationService.calculatePeriodMetrics(filteredAll);
            final currentTotalAll = _isExpense
                ? sheetMetrics.totalExpense
                : sheetMetrics.totalIncome;

            final actualTx = filteredAll
                .where((tx) => !tx.isAssetReallocation)
                .toList();
            final filteredByType = actualTx
                .where((tx) => _isExpense ? !tx.isIncome : tx.isIncome)
                .toList();

            var currentCategoryTx = filteredByType
                .where((tx) => tx.category == initialGroup.category)
                .toList();
            if (_isExpense && initialGroup.category == _transferFeeCategory) {
              currentCategoryTx = [
                ...currentCategoryTx,
                ..._extractTransferFeeEntries(filteredAll),
              ]..sort((a, b) => b.date.compareTo(a.date));
            }
            // Nếu stream lọc chưa có kết quả (hoặc rỗng do lọc) thì lấy danh sách ban đầu đã lọc của group
            if (currentCategoryTx.isEmpty &&
                initialGroup.transactions.isNotEmpty) {
              currentCategoryTx = initialGroup.transactions;
            }
            final currentCategoryTotal = currentCategoryTx.fold<double>(
              0,
              (sum, tx) => FinancePrecision.add(sum, tx.amount),
            );

            final effectiveTotalAll = currentTotalAll > 0
                ? currentTotalAll
                : initialTotalAll;
            final percent = effectiveTotalAll > 0
                ? (currentCategoryTotal / effectiveTotalAll) * 100
                : 0.0;
            final color = CategoryUtils.getVibrantColor(initialGroup.category);
            final bgColor = CategoryUtils.getLightBgColor(
              initialGroup.category,
              isDark,
            );

            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.85,
              ),
              decoration: BoxDecoration(
                color: Theme.of(context).scaffoldBackgroundColor,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(30),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Handle bar
                  const SizedBox(height: 12),
                  Container(
                    width: 48,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.grey.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Header Banner
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Row(
                      children: [
                        Container(
                          width: 54,
                          height: 54,
                          decoration: BoxDecoration(
                            color: bgColor,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Icon(
                            initialGroup.icon,
                            color: color,
                            size: 26,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                context.trCat(initialGroup.category),
                                style: context.textTheme.titleMedium?.copyWith(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: context.textPrimaryColor,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      '${percent.toStringAsFixed(1)}%',
                                      style: context.textTheme.labelSmall
                                          ?.copyWith(
                                            color: color,
                                            fontWeight: FontWeight.w700,
                                            fontSize: 11,
                                          ),
                                    ),
                                  ),
                                  Text(
                                    '${currentCategoryTx.length} ${context.tr('tx_history').toLowerCase()}',
                                    style: context.textTheme.bodySmall
                                        ?.copyWith(
                                          color: context.textMutedColor,
                                          fontSize: 11.5,
                                        ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 135),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  CurrencyUtils.formatAmountWithSign(
                                    currentCategoryTotal,
                                    !_isExpense,
                                  ),
                                  style: context.textTheme.titleMedium
                                      ?.copyWith(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w900,
                                        color: _isExpense
                                            ? AppColors.expenseRose
                                            : AppColors.incomeEmerald,
                                      ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Divider(height: 1, color: context.borderColor),

                  // Subheader
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          context.tr('tx_history'),
                          style: context.textTheme.titleSmall?.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: context.textPrimaryColor,
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Danh sách giao dịch
                  if (currentCategoryTx.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Center(
                        child: Text(
                          context.tr('no_tx_category'),
                          style: context.textTheme.bodyMedium?.copyWith(
                            color: context.textMutedColor,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    )
                  else
                    Builder(
                      builder: (context) {
                        // Sắp xếp theo thời gian tăng dần để tính lũy kế theo dòng thời gian
                        final sortedAsc = List<TransactionModel>.from(
                          currentCategoryTx,
                        )..sort((a, b) => a.date.compareTo(b.date));
                        final Map<String, double> runningTotals = {};
                        double cumulative = 0;
                        for (int i = 0; i < sortedAsc.length; i++) {
                          final t = sortedAsc[i];
                          cumulative += t.amount;
                          final key = t.id.isNotEmpty
                              ? t.id
                              : '${t.date.millisecondsSinceEpoch}_$i';
                          runningTotals[key] = cumulative;
                        }

                        // Hiển thị danh sách mới nhất lên đầu
                        final displayList = List<TransactionModel>.from(
                          currentCategoryTx,
                        )..sort((a, b) => b.date.compareTo(a.date));
                        final walletMap = {
                          for (final w in WalletRepository().latestWallets)
                            w.id: w,
                        };

                        return Flexible(
                          child: ListView.separated(
                            physics: const BouncingScrollPhysics(),
                            cacheExtent: 400,
                            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                            shrinkWrap: true,
                            itemCount: displayList.length,
                            separatorBuilder: (context, index) =>
                                const SizedBox(height: 6),
                            itemBuilder: (context, idx) {
                              final tx = displayList[idx];
                              final key = tx.id.isNotEmpty
                                  ? tx.id
                                  : '${tx.date.millisecondsSinceEpoch}_$idx';
                              return TransactionItem(
                                transaction: tx,
                                showDate: true,
                                runningTotal: runningTotals[key],
                                runningTotalLabel: context.tr('total'),
                                wallet: walletMap[tx.walletId],
                              );
                            },
                          ),
                        );
                      },
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildEmptyState() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color:
                  (isDark
                          ? AppColors.primaryTealVibrant
                          : AppColors.primaryTeal)
                      .withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.receipt_long_rounded,
              size: 28,
              color:
                  (isDark
                          ? AppColors.primaryTealVibrant
                          : AppColors.primaryTeal)
                      .withValues(alpha: 0.6),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            context.tr('no_data'),
            style: context.textTheme.bodyMedium?.copyWith(
              color: context.textMutedColor,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  // ════════ BỘ LỌC MODAL PICKER (KHÓA TƯƠNG LAI & TRƯỚC KHI TẠO TÀI KHOẢN) ════════

  void _showFilterPickerModal(BuildContext context) {
    if (_selectedMainTab == 0) {
      _showWeekPickerSheet(context);
    } else if (_selectedMainTab == 1) {
      _showMonthPickerSheet(context);
    } else {
      _showYearPickerSheet(context);
    }
  }

  // MODAL CHỌN THÁNG & NĂM
  void _showMonthPickerSheet(BuildContext context) {
    final isDark = context.isDark;
    final primaryColor = context.colors.primary;
    final now = DateTime.now();
    int tempYear = _selectedYear;

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) {
          final canPrevYear = (tempYear - 1) >= 2000;
          final canNextYear = (tempYear + 1) <= now.year;

          return Container(
            decoration: BoxDecoration(
              color: Theme.of(context).scaffoldBackgroundColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(32),
              ),
            ),
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 50,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                const SizedBox(height: 20),

                // Tiêu đề & Chọn năm
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      context.tr('select_month_stat'),
                      style: context.textTheme.titleMedium?.copyWith(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: context.textPrimaryColor,
                      ),
                    ),
                    // Bộ chọn năm: [<] Năm YYYY [>]
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.surfaceElevatedDark
                            : AppColors.inputBgLight,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            icon: Icon(
                              Icons.chevron_left_rounded,
                              size: 20,
                              color: canPrevYear
                                  ? (isDark ? Colors.white : Colors.black87)
                                  : context.textMutedColor,
                            ),
                            onPressed: canPrevYear
                                ? () => setModalState(() => tempYear -= 1)
                                : null,
                          ),
                          Text(
                            '$tempYear',
                            style: context.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            icon: Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                              color: canNextYear
                                  ? (isDark ? Colors.white : Colors.black87)
                                  : context.textMutedColor,
                            ),
                            onPressed: canNextYear
                                ? () => setModalState(() => tempYear += 1)
                                : null,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // Lưới 12 tháng (3 hàng x 4 cột)
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 4,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 1.4,
                  ),
                  itemCount: 12,
                  itemBuilder: (context, idx) {
                    final month = idx + 1;
                    final isFutureMonth =
                        tempYear == now.year && month > now.month;
                    final isDisabled = (tempYear > now.year) || isFutureMonth;
                    final isSelected =
                        (month == _selectedMonth && tempYear == _selectedYear);

                    return InkWell(
                      onTap: isDisabled
                          ? null
                          : () {
                              setState(() {
                                _selectedMonth = month;
                                _selectedYear = tempYear;
                              });
                              Navigator.pop(context);
                            },
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        decoration: BoxDecoration(
                          color: isSelected
                              ? primaryColor
                              : isDisabled
                              ? (isDark
                                    ? Colors.white.withValues(alpha: 0.03)
                                    : AppColors.inputBgLight)
                              : (isDark
                                    ? AppColors.surfaceElevatedDark
                                    : AppColors.inputBgLight),
                          borderRadius: BorderRadius.circular(14),
                          border: isDisabled
                              ? Border.all(
                                  color: isDark
                                      ? Colors.white.withValues(alpha: 0.05)
                                      : context.borderColor,
                                )
                              : null,
                        ),
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              '${context.tr('month')} $month',
                              style: context.textTheme.labelMedium?.copyWith(
                                fontSize: 13,
                                fontWeight: isSelected
                                    ? FontWeight.bold
                                    : FontWeight.w600,
                                color: isSelected
                                    ? Colors.white
                                    : isDisabled
                                    ? (isDark
                                          ? Colors.white24
                                          : context.textMutedColor)
                                    : context.textPrimaryColor,
                              ),
                            ),
                            if (isDisabled) ...[
                              const SizedBox(height: 2),
                              Text(
                                context.tr('not_yet'),
                                style: context.textTheme.labelSmall?.copyWith(
                                  fontSize: 9,
                                  color: isDark
                                      ? Colors.white24
                                      : context.textMutedColor,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 16),
              ],
            ),
          );
        },
      ),
    );
  }

  // MODAL CHỌN NĂM (CHỈ CHO CHỌN TỪ NĂM TẠO TÀI KHOẢN ĐẾN HIỆN TẠI)
  void _showYearPickerSheet(BuildContext context) {
    final isDark = context.isDark;
    final primaryColor = context.colors.primary;
    final now = DateTime.now();

    const minYear = 2020;
    final maxYear = now.year;
    final years = <int>[];
    for (int y = maxYear; y >= minYear; y--) {
      years.add(y);
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.65,
          ),
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
          ),
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 50,
                height: 5,
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                context.tr('select_year_stat'),
                style: context.textTheme.titleMedium?.copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: context.textPrimaryColor,
                ),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  physics: const BouncingScrollPhysics(),
                  itemCount: years.length,
                  itemBuilder: (context, index) {
                    final year = years[index];
                    final isSelected = year == _selectedYear;

                    return GestureDetector(
                      onTap: () {
                        setState(() {
                          _selectedYear = year;
                        });
                        Navigator.pop(context);
                      },
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 16,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? primaryColor
                              : (isDark
                                    ? AppColors.surfaceElevatedDark
                                    : AppColors.inputBgLight),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              '${context.tr('year')} $year',
                              style: context.textTheme.labelLarge?.copyWith(
                                color: isSelected
                                    ? Colors.white
                                    : context.textPrimaryColor,
                                fontWeight: isSelected
                                    ? FontWeight.bold
                                    : FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                            if (isSelected)
                              const Icon(
                                Icons.check_circle_rounded,
                                color: Colors.white,
                                size: 20,
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  // MODAL CHỌN TUẦN
  void _showWeekPickerSheet(BuildContext context) {
    final isDark = context.isDark;
    final primaryColor = context.colors.primary;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    final weeks = <({int offset, String label})>[];
    for (int offset = 0; offset < 12; offset++) {
      final startOfWeek = today.subtract(
        Duration(days: today.weekday - 1 + offset * 7),
      );
      final endOfWeek = startOfWeek.add(const Duration(days: 6));

      String label;
      if (offset == 0) {
        label =
            '${context.tr('this_week')} (${startOfWeek.day}/${startOfWeek.month} - ${endOfWeek.day}/${endOfWeek.month})';
      } else if (offset == 1) {
        label =
            '${context.tr('last_week')} (${startOfWeek.day}/${startOfWeek.month} - ${endOfWeek.day}/${endOfWeek.month})';
      } else {
        label =
            '${startOfWeek.day}/${startOfWeek.month} - ${endOfWeek.day}/${endOfWeek.month}/${startOfWeek.year}';
      }
      weeks.add((offset: offset, label: label));
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.65,
          ),
          decoration: BoxDecoration(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
          ),
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 50,
                height: 5,
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                context.tr('select_week_stat'),
                style: context.textTheme.titleMedium?.copyWith(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: context.textPrimaryColor,
                ),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  physics: const BouncingScrollPhysics(),
                  itemCount: weeks.length,
                  itemBuilder: (context, index) {
                    final item = weeks[index];
                    final isSelected = item.offset == _selectedWeekOffset;

                    return GestureDetector(
                      onTap: () {
                        setState(() {
                          _selectedWeekOffset = item.offset;
                        });
                        Navigator.pop(context);
                      },
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 16,
                        ),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? primaryColor
                              : (isDark
                                    ? AppColors.surfaceElevatedDark
                                    : AppColors.inputBgLight),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              item.label,
                              style: context.textTheme.labelLarge?.copyWith(
                                color: isSelected
                                    ? Colors.white
                                    : context.textPrimaryColor,
                                fontWeight: isSelected
                                    ? FontWeight.bold
                                    : FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                            if (isSelected)
                              const Icon(
                                Icons.check_circle_rounded,
                                color: Colors.white,
                                size: 20,
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  // ════════ BIỂU ĐỒ LƯỢN SÓNG (CHART) ════════

  Widget _buildChartTypeSelector(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: isDark ? AppColors.inputBgDark : AppColors.inputBgLight,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.borderColor, width: 1.0),
      ),
      child: Row(
        children: [
          _buildChartTypeTab(
            0,
            Icons.show_chart_rounded,
            context.tr('chart_trend'),
            isDark,
          ),
          _buildChartTypeTab(
            1,
            Icons.pie_chart_rounded,
            context.tr('chart_distribution'),
            isDark,
          ),
          _buildChartTypeTab(
            2,
            Icons.bar_chart_rounded,
            context.tr('chart_income_expense'),
            isDark,
          ),
        ],
      ),
    );
  }

  Widget _buildChartTypeTab(
    int index,
    IconData icon,
    String label,
    bool isDark,
  ) {
    final isSelected = _selectedChartType == index;
    final primaryColor = context.colors.primary;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() => _selectedChartType = index);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 8.5, horizontal: 4),
          decoration: BoxDecoration(
            color: isSelected
                ? (isDark ? AppColors.surfaceElevatedDark : Colors.white)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: isSelected && isDark
                ? Border.all(color: AppColors.borderDark, width: 1)
                : null,
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.25 : 0.06,
                      ),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: isSelected
                    ? (isDark ? AppColors.primaryTealVibrant : primaryColor)
                    : context.textMutedColor,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    style: context.textTheme.labelSmall?.copyWith(
                      fontSize: 12,
                      fontWeight: isSelected
                          ? FontWeight.w800
                          : FontWeight.w600,
                      color: isSelected
                          ? (isDark ? AppColors.textPrimaryDark : primaryColor)
                          : context.textMutedColor,
                    ),
                    maxLines: 1,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPieChart(List<_CategoryGroup> groups, double total) {
    if (groups.isEmpty || total <= 0) {
      return Container(
        height: 240,
        width: double.infinity,
        decoration: BoxDecoration(
          color: context.isDark
              ? AppColors.surfaceElevatedDark
              : AppColors.inputBgLight,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Center(
          child: Text(
            context.tr('no_distribution_data'),
            style: context.textTheme.bodyMedium?.copyWith(
              color: context.textMutedColor,
            ),
          ),
        ),
      );
    }

    final sections = groups.asMap().entries.map((entry) {
      final idx = entry.key;
      final group = entry.value;
      final isTouched = idx == _touchedPieIndex;
      final radius = isTouched ? 62.0 : 52.0;
      final percent = (group.totalAmount / total * 100);
      final color = CategoryUtils.getVibrantColor(group.category);

      return PieChartSectionData(
        color: color,
        value: group.totalAmount,
        title: percent >= 8 ? '${percent.toStringAsFixed(0)}%' : '',
        radius: radius,
        titleStyle: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
      );
    }).toList();

    return Column(
      children: [
        SizedBox(
          height: 200,
          child: PieChart(
            PieChartData(
              pieTouchData: PieTouchData(
                touchCallback: (FlTouchEvent event, pieTouchResponse) {
                  setState(() {
                    if (!event.isInterestedForInteractions ||
                        pieTouchResponse == null ||
                        pieTouchResponse.touchedSection == null) {
                      _touchedPieIndex = -1;
                      return;
                    }
                    _touchedPieIndex =
                        pieTouchResponse.touchedSection!.touchedSectionIndex;
                  });
                },
              ),
              borderData: FlBorderData(show: false),
              sectionsSpace: 3,
              centerSpaceRadius: 40,
              sections: sections,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 6,
          alignment: WrapAlignment.center,
          children: groups.take(4).map((g) {
            final color = CategoryUtils.getVibrantColor(g.category);
            final percent = (g.totalAmount / total * 100).toStringAsFixed(1);
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  '${context.trCat(g.category)} ($percent%)',
                  style: context.textTheme.labelSmall?.copyWith(
                    fontSize: 11.5,
                    color: context.textPrimaryColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildDoubleBarChart(
    List<TransactionModel> allFilteredTx,
    ({DateTime start, DateTime end}) range,
  ) {
    if (allFilteredTx.isEmpty) {
      return Container(
        height: 240,
        width: double.infinity,
        decoration: BoxDecoration(
          color: context.isDark
              ? AppColors.surfaceElevatedDark
              : AppColors.inputBgLight,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Center(
          child: Text(
            context.tr('no_compare_data'),
            style: context.textTheme.bodyMedium?.copyWith(
              color: context.textMutedColor,
            ),
          ),
        ),
      );
    }

    final isDark = context.isDark;
    List<({String label, double income, double expense})> barData = [];

    if (_selectedMainTab == 0) {
      final isEn = LanguageService.instance.currentLanguage == 'en';
      final dayNames = isEn
          ? ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
          : ['CN', 'T2', 'T3', 'T4', 'T5', 'T6', 'T7'];
      for (int i = 0; i < 7; i++) {
        final d = range.start.add(Duration(days: i));
        final dayTx = allFilteredTx.where(
          (tx) =>
              tx.date.year == d.year &&
              tx.date.month == d.month &&
              tx.date.day == d.day,
        );
        final inc = dayTx
            .where((t) => t.isIncome)
            .fold<double>(0, (s, t) => s + t.amount);
        final exp = dayTx
            .where((t) => !t.isIncome)
            .fold<double>(0, (s, t) => s + t.amount);
        barData.add((
          label: dayNames[d.weekday % 7],
          income: inc,
          expense: exp,
        ));
      }
    } else if (_selectedMainTab == 1) {
      final daysInMonth = DateTime(_selectedYear, _selectedMonth + 1, 0).day;
      final intervals = [
        (start: 1, end: 7, label: 'W1'),
        (start: 8, end: 14, label: 'W2'),
        (start: 15, end: 21, label: 'W3'),
        (start: 22, end: daysInMonth, label: 'W4'),
      ];
      for (final itv in intervals) {
        final itvTx = allFilteredTx.where(
          (tx) =>
              tx.date.year == _selectedYear &&
              tx.date.month == _selectedMonth &&
              tx.date.day >= itv.start &&
              tx.date.day <= itv.end,
        );
        final inc = itvTx
            .where((t) => t.isIncome)
            .fold<double>(0, (s, t) => s + t.amount);
        final exp = itvTx
            .where((t) => !t.isIncome)
            .fold<double>(0, (s, t) => s + t.amount);
        barData.add((label: itv.label, income: inc, expense: exp));
      }
    } else {
      for (int i = 1; i <= 12; i++) {
        final monthTx = allFilteredTx.where(
          (tx) => tx.date.year == _selectedYear && tx.date.month == i,
        );
        final inc = monthTx
            .where((t) => t.isIncome)
            .fold<double>(0, (s, t) => s + t.amount);
        final exp = monthTx
            .where((t) => !t.isIncome)
            .fold<double>(0, (s, t) => s + t.amount);
        final isEn = LanguageService.instance.currentLanguage == 'en';
        barData.add((label: isEn ? 'M$i' : 'T$i', income: inc, expense: exp));
      }
    }

    double maxY = 1.0;
    for (var b in barData) {
      if (b.income > maxY) maxY = b.income;
      if (b.expense > maxY) maxY = b.expense;
    }
    maxY *= 1.25;

    final barGroups = barData.asMap().entries.map((entry) {
      final idx = entry.key;
      final item = entry.value;
      return BarChartGroupData(
        x: idx,
        barRods: [
          BarChartRodData(
            toY: item.income,
            color: AppColors.incomeEmerald,
            width: 8,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
          ),
          BarChartRodData(
            toY: item.expense,
            color: AppColors.expenseRose,
            width: 8,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
          ),
        ],
      );
    }).toList();

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: AppColors.incomeEmerald,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 4),
            Text(
              context.tr('income'),
              style: context.textTheme.labelSmall?.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: AppColors.incomeEmerald,
              ),
            ),
            const SizedBox(width: 16),
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: AppColors.expenseRose,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 4),
            Text(
              context.tr('expense'),
              style: context.textTheme.labelSmall?.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: AppColors.expenseRose,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 200,
          child: BarChart(
            BarChartData(
              alignment: BarChartAlignment.spaceAround,
              maxY: maxY,
              barTouchData: BarTouchData(
                touchTooltipData: BarTouchTooltipData(
                  getTooltipColor: (_) =>
                      isDark ? AppColors.surfaceElevatedDark : Colors.white,
                  tooltipBorder: BorderSide(
                    color: isDark
                        ? AppColors.borderDark
                        : AppColors.borderLight,
                    width: 1,
                  ),
                  getTooltipItem: (group, groupIndex, rod, rodIndex) {
                    final isInc = rodIndex == 0;
                    return BarTooltipItem(
                      '${isInc ? context.tr('flow_income') : context.tr('flow_expense')}: ${CurrencyUtils.formatCurrency(rod.toY)}',
                      context.textTheme.labelMedium?.copyWith(
                            color: isInc
                                ? AppColors.incomeEmerald
                                : AppColors.expenseRose,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ) ??
                          TextStyle(
                            color: isInc
                                ? AppColors.incomeEmerald
                                : AppColors.expenseRose,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                    );
                  },
                ),
              ),
              titlesData: FlTitlesData(
                show: true,
                leftTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    getTitlesWidget: (val, meta) {
                      final i = val.toInt();
                      if (i < 0 || i >= barData.length) return const SizedBox();
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          barData[i].label,
                          style: context.textTheme.labelSmall?.copyWith(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? AppColors.textSecondaryDark
                                : AppColors.textSecondaryLight,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              gridData: const FlGridData(show: false),
              borderData: FlBorderData(show: false),
              barGroups: barGroups,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFinancialHealthCard(
    double income,
    double expense,
    double savingsRate,
    bool isDark,
  ) {
    String healthStatus = context.tr('health_fair');
    Color healthColor = AppColors.incomeEmerald;
    IconData healthIcon = Icons.sentiment_satisfied_alt;

    if (savingsRate >= 30) {
      healthStatus = context.tr('health_excellent');
      healthColor = AppColors.incomeEmerald;
      healthIcon = Icons.sentiment_very_satisfied;
    } else if (savingsRate > 0) {
      healthStatus = context.tr('health_good');
      healthColor = AppColors.infoAzure;
      healthIcon = Icons.sentiment_satisfied;
    } else if (savingsRate == 0) {
      healthStatus = context.tr('health_fair');
      healthColor = AppColors.warningAmber;
      healthIcon = Icons.sentiment_neutral;
    } else {
      healthStatus = context.tr('health_warning');
      healthColor = AppColors.expenseRose;
      healthIcon = Icons.sentiment_dissatisfied;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: context.cardBg,
        borderRadius: AppRadius.card,
        border: Border.all(
          color: healthColor.withValues(alpha: isDark ? 0.35 : 0.25),
          width: 1.2,
        ),
        boxShadow: AppShadows.card(isDark),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(healthIcon, color: healthColor, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    context.tr('financial_health'),
                    style: context.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: context.textPrimaryColor,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: healthColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  healthStatus,
                  style: context.textTheme.labelSmall?.copyWith(
                    color: healthColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 11.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('savings_rate'),
                      style: context.textTheme.bodySmall?.copyWith(
                        fontSize: 11.5,
                        color: context.textMutedColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${savingsRate >= 0 ? "+" : ""}${savingsRate.toStringAsFixed(1)}%',
                      style: context.textTheme.titleMedium?.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: healthColor,
                      ),
                    ),
                  ],
                ),
              ),
              Container(width: 1, height: 28, color: context.borderColor),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('net_income_gap'),
                      style: context.textTheme.bodySmall?.copyWith(
                        fontSize: 11.5,
                        color: context.textMutedColor,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      CurrencyUtils.formatCurrency(income - expense),
                      style: context.textTheme.titleSmall?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: (income - expense) >= 0
                            ? AppColors.incomeEmerald
                            : AppColors.expenseRose,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWaveChart(List<_ChartPoint> data, double total) {
    final isDark = context.isDark;
    final chartColor = _isExpense
        ? AppColors.expenseRose
        : (isDark ? AppColors.primaryTealVibrant : AppColors.primaryTeal);
    if (data.isEmpty || total == 0) {
      return Container(
        height: 240,
        width: double.infinity,
        decoration: BoxDecoration(
          color: isDark
              ? AppColors.surfaceElevatedDark
              : AppColors.inputBgLight,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Center(
          child: Text(
            context.tr('no_transactions_period'),
            style: context.textTheme.bodyMedium?.copyWith(
              color: context.textMutedColor,
            ),
          ),
        ),
      );
    }
    final maxY = data.map((e) => e.value).reduce((a, b) => a > b ? a : b);
    final safeMaxY = maxY <= 0 ? 1.0 : maxY * 1.3;
    return SizedBox(
      height: 240,
      child: LineChart(
        LineChartData(
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          minX: 0,
          maxX: (data.length - 1).toDouble(),
          minY: 0,
          maxY: safeMaxY,
          titlesData: FlTitlesData(
            leftTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            rightTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            topTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 32,
                interval: 1,
                getTitlesWidget: (value, meta) {
                  final idx = value.toInt();
                  if (idx < 0 || idx >= data.length) return const SizedBox();
                  return Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      data[idx].label,
                      style: context.textTheme.labelSmall?.copyWith(
                        color: isDark
                            ? AppColors.textSecondaryDark
                            : AppColors.textSecondaryLight,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              getTooltipColor: (_) =>
                  isDark ? AppColors.surfaceElevatedDark : Colors.white,
              tooltipBorder: BorderSide(
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
                width: 1,
              ),
              getTooltipItems: (spots) => spots
                  .map(
                    (s) => LineTooltipItem(
                      CurrencyUtils.formatCurrency(s.y),
                      context.textTheme.labelMedium?.copyWith(
                            color: chartColor,
                            fontWeight: FontWeight.bold,
                          ) ??
                          TextStyle(
                            color: chartColor,
                            fontWeight: FontWeight.bold,
                          ),
                    ),
                  )
                  .toList(),
            ),
            handleBuiltInTouches: true,
          ),
          lineBarsData: [
            LineChartBarData(
              spots: data
                  .asMap()
                  .entries
                  .map((e) => FlSpot(e.key.toDouble(), e.value.value))
                  .toList(),
              isCurved: true,
              color: chartColor,
              barWidth: 3,
              isStrokeCapRound: true,
              belowBarData: BarAreaData(
                show: true,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    chartColor.withValues(alpha: 0.25),
                    chartColor.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<_ChartPoint> _buildChartData(
    List<TransactionModel> transactions,
    ({DateTime start, DateTime end}) range,
  ) {
    List<_ChartPoint> result = [];
    if (_selectedMainTab == 0) {
      final dayNames = ['CN', 'T2', 'T3', 'T4', 'T5', 'T6', 'T7'];
      for (int i = 0; i < 7; i++) {
        final d = range.start.add(Duration(days: i));
        final val = transactions
            .where(
              (tx) =>
                  tx.date.year == d.year &&
                  tx.date.month == d.month &&
                  tx.date.day == d.day,
            )
            .fold<double>(0, (s, tx) => s + tx.amount);
        result.add(_ChartPoint(label: dayNames[d.weekday % 7], value: val));
      }
    } else if (_selectedMainTab == 1) {
      final daysInMonth = DateTime(_selectedYear, _selectedMonth + 1, 0).day;
      final intervals = [
        (start: 1, end: 7, label: 'W1'),
        (start: 8, end: 14, label: 'W2'),
        (start: 15, end: 21, label: 'W3'),
        (start: 22, end: daysInMonth, label: 'W4'),
      ];
      for (final interval in intervals) {
        final val = transactions
            .where(
              (tx) =>
                  tx.date.year == _selectedYear &&
                  tx.date.month == _selectedMonth &&
                  tx.date.day >= interval.start &&
                  tx.date.day <= interval.end,
            )
            .fold<double>(0, (s, tx) => s + tx.amount);
        result.add(_ChartPoint(label: interval.label, value: val));
      }
    } else {
      for (int i = 1; i <= 12; i++) {
        final val = transactions
            .where((tx) => tx.date.year == _selectedYear && tx.date.month == i)
            .fold<double>(0, (s, tx) => s + tx.amount);
        result.add(_ChartPoint(label: 'T$i', value: val));
      }
    }
    return result;
  }

  static const String _transferFeeCategory = 'Phí chuyển khoản';

  /// Tách các khoản phí chuyển khoản dương theo đúng quy tắc ghép cặp của
  /// [FinancialCalculationService.calculatePeriodMetrics].
  List<TransactionModel> _extractTransferFeeEntries(
    List<TransactionModel> transactions,
  ) {
    final outByKey = <String, List<TransactionModel>>{};
    final inByKey = <String, double>{};
    final unkeyedOuts = <TransactionModel>[];
    double unkeyedOutSum = 0.0;
    double unkeyedInSum = 0.0;

    for (final tx in transactions) {
      if (tx.isDeleted || !tx.isTransfer) continue;
      final key = tx.transferId;
      if (key != null && key.isNotEmpty) {
        if (tx.isIncome) {
          inByKey[key] = FinancePrecision.add(inByKey[key] ?? 0.0, tx.amount);
        } else {
          outByKey.putIfAbsent(key, () => []).add(tx);
        }
      } else {
        if (tx.isIncome) {
          unkeyedInSum = FinancePrecision.add(unkeyedInSum, tx.amount);
        } else {
          unkeyedOuts.add(tx);
          unkeyedOutSum = FinancePrecision.add(unkeyedOutSum, tx.amount);
        }
      }
    }

    final feeIconCode = CategoryUtils.getCategoryIcon(
      _transferFeeCategory,
    ).codePoint;
    final entries = <TransactionModel>[];

    for (final entry in outByKey.entries) {
      final matchingIn = inByKey[entry.key];
      if (matchingIn == null) continue;
      final outSum = entry.value.fold<double>(
        0.0,
        (s, tx) => FinancePrecision.add(s, tx.amount),
      );
      final fee = FinancePrecision.subtract(outSum, matchingIn);
      if (fee > 0) {
        final refTx = entry.value.first;
        entries.add(
          refTx.copyWith(
            category: _transferFeeCategory,
            categoryIconCode: feeIconCode,
            amount: fee,
          ),
        );
      }
    }

    if (unkeyedOutSum > 0 && unkeyedInSum > 0) {
      final unkeyedFee = FinancePrecision.subtract(unkeyedOutSum, unkeyedInSum);
      if (unkeyedFee > 0 && unkeyedOuts.isNotEmpty) {
        final refTx = unkeyedOuts.first;
        entries.add(
          refTx.copyWith(
            category: _transferFeeCategory,
            categoryIconCode: feeIconCode,
            amount: unkeyedFee,
          ),
        );
      }
    }

    entries.sort((a, b) => b.date.compareTo(a.date));
    return entries;
  }

  // ════════ NHÓM GIAO DỊCH THEO HẠNG MỤC ════════

  List<_CategoryGroup> _getCategoryGroups(
    List<TransactionModel> txs, {
    double transferFeeTotal = 0.0,
    List<TransactionModel> transferFeeEntries = const [],
  }) {
    final Map<String, List<TransactionModel>> map = {};
    for (final tx in txs) {
      map.putIfAbsent(tx.category, () => []).add(tx);
    }

    final list = map.entries.map((e) {
      final sortedTxs = List<TransactionModel>.from(e.value)
        ..sort((a, b) => b.date.compareTo(a.date));
      final sum = sortedTxs.fold<double>(
        0,
        (prev, element) => FinancePrecision.add(prev, element.amount),
      );
      // Ưu tiên icon theo cấu hình danh mục hiện tại (user có thể đã đổi icon).
      // Icon lưu trong giao dịch chỉ dùng khi danh mục không còn tồn tại.
      final IconData icon = CategoryUtils.getCategoryIcon(
        e.key,
        fallbackCode: sortedTxs.isNotEmpty
            ? sortedTxs.first.categoryIconCode
            : null,
      );
      return _CategoryGroup(
        category: e.key,
        totalAmount: sum,
        transactionCount: sortedTxs.length,
        icon: icon,
        transactions: sortedTxs,
      );
    }).toList();

    if (transferFeeTotal > 0) {
      final existingIdx = list.indexWhere(
        (g) => g.category == _transferFeeCategory,
      );
      final feeCount = transferFeeEntries.isNotEmpty
          ? transferFeeEntries.length
          : 1;
      if (existingIdx >= 0) {
        final existing = list[existingIdx];
        final mergedTxs = [...existing.transactions, ...transferFeeEntries]
          ..sort((a, b) => b.date.compareTo(a.date));
        list[existingIdx] = _CategoryGroup(
          category: _transferFeeCategory,
          totalAmount: FinancePrecision.add(
            existing.totalAmount,
            transferFeeTotal,
          ),
          transactionCount: existing.transactionCount + feeCount,
          icon: existing.icon,
          transactions: mergedTxs,
        );
      } else {
        list.add(
          _CategoryGroup(
            category: _transferFeeCategory,
            totalAmount: transferFeeTotal,
            transactionCount: feeCount,
            icon: CategoryUtils.getCategoryIcon(_transferFeeCategory),
            transactions: transferFeeEntries,
          ),
        );
      }
    }

    list.sort(
      (a, b) => _isDescending
          ? b.totalAmount.compareTo(a.totalAmount)
          : a.totalAmount.compareTo(b.totalAmount),
    );
    return list;
  }
}

class _CategoryGroup {
  final String category;
  final double totalAmount;
  final int transactionCount;
  final IconData icon;
  final List<TransactionModel> transactions;

  _CategoryGroup({
    required this.category,
    required this.totalAmount,
    required this.transactionCount,
    required this.icon,
    required this.transactions,
  });
}

class _ChartPoint {
  final String label;
  final double value;
  _ChartPoint({required this.label, required this.value});
}
