import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import '../core/session/session_manager.dart';
import '../data/local/database_helper.dart';
import '../utils/category_utils.dart';
import 'ai_nlu/vn_normalizer.dart';

/// Kết quả gợi ý tự động điền theo thói quen người dùng.
class HabitSuggestion {
  /// Loại giao dịch: 'expense' hoặc 'income'.
  final String type;

  /// Định danh danh mục (tương ứng cột `transactions.category`).
  final String categoryId;

  /// Mã icon danh mục đã lưu kèm theo thói quen.
  final int categoryIconCode;

  /// ID ví thường dùng nhất cho thói quen này (rỗng nếu chưa xác định).
  final String walletId;

  /// Ghi chú đầy đủ (có dấu chuẩn) đại diện cho cụm thói quen thắng cuộc.
  final String suggestedNote;

  /// Danh sách tối đa 3 gợi ý ghi chú đầy đủ để hiển thị chip bấm chọn nhanh.
  final List<String> noteCandidates;

  /// Số tiền tự động điền nếu độ ổn định >= [HabitSuggestionService.fixedAmountRatioThreshold]
  /// và số lần lặp >= 2. Bằng `null` nếu số tiền biến động.
  final double? autoFillAmount;

  /// 2-3 mức tiền phổ biến nhất khi số tiền biến động ([autoFillAmount] == null).
  final List<double> popularAmounts;

  /// Tổng điểm chấm được của gợi ý.
  final double score;

  /// Số lần xuất hiện của cụm thói quen trong cửa sổ 60 ngày.
  final int occurrenceCount;

  const HabitSuggestion({
    required this.type,
    required this.categoryId,
    required this.categoryIconCode,
    required this.walletId,
    required this.suggestedNote,
    required this.noteCandidates,
    required this.autoFillAmount,
    required this.popularAmounts,
    required this.score,
    required this.occurrenceCount,
  });
}

class _HabitRecord {
  final String type;
  final String category;
  final int categoryIconCode;
  final int amountRounded;
  final DateTime occurredAt;
  final double hourOfDay;
  final String rawNote;
  final String normalizedNote;
  final List<String> noteTokens;
  final String walletId;

  const _HabitRecord({
    required this.type,
    required this.category,
    required this.categoryIconCode,
    required this.amountRounded,
    required this.occurredAt,
    required this.hourOfDay,
    required this.rawNote,
    required this.normalizedNote,
    required this.noteTokens,
    required this.walletId,
  });
}

class _ScoredCluster {
  final String key;
  final List<_HabitRecord> records;
  final double noteScore;
  final double freqRecencyScore;
  final double timeScore;

  const _ScoredCluster({
    required this.key,
    required this.records,
    required this.noteScore,
    required this.freqRecencyScore,
    required this.timeScore,
  });

  double get totalScore => noteScore + freqRecencyScore + timeScore;
}

/// Dịch vụ phân tích và gợi ý giao dịch theo thói quen trong 60 ngày gần nhất từ SQLite.
class HabitSuggestionService {
  static final HabitSuggestionService instance =
      HabitSuggestionService._internal();

  @visibleForTesting
  static HabitSuggestionService? debugOverride;

  static HabitSuggestionService get active => debugOverride ?? instance;

  factory HabitSuggestionService({
    Future<DatabaseExecutor> Function()? dbProvider,
    DateTime Function()? clock,
  }) {
    if (dbProvider != null || clock != null) {
      return HabitSuggestionService.forTesting(
        dbProvider: dbProvider,
        clock: clock,
      );
    }
    return instance;
  }

  HabitSuggestionService._internal()
    : _dbProvider = (() => DatabaseHelper().database),
      _clock = DateTime.now {
    SessionManager.instance.changes.listen((_) => invalidateCache());
  }

  @visibleForTesting
  HabitSuggestionService.forTesting({
    Future<DatabaseExecutor> Function()? dbProvider,
    DateTime Function()? clock,
  }) : _dbProvider = dbProvider ?? (() => DatabaseHelper().database),
       _clock = clock ?? DateTime.now;

  final Future<DatabaseExecutor> Function() _dbProvider;
  final DateTime Function() _clock;

  static const int lookbackDays = 60;
  static const Duration debounceDuration = Duration(milliseconds: 250);
  static const double fixedAmountRatioThreshold = 0.70;
  static const double timeWindowHours = 2.0;
  static const double _halfLifeDays = 14.0;
  static final double _decayLambda = math.ln2 / _halfLifeDays;
  static const Duration _cacheTtl = Duration(seconds: 20);

  static const Set<String> _excludedCategories = {
    'Chuyển tiền',
    'Nhận chuyển tiền',
    'Chuyển ví',
    'Tiết kiệm',
    'Rút tiết kiệm',
  };

  String? _cachedUid;
  DateTime? _cachedAt;
  List<_HabitRecord>? _cachedRecords;

  /// Xoá cache lịch sử 60 ngày (gọi khi mở màn hình mới hoặc sau khi lưu/sửa giao dịch).
  void invalidateCache() {
    _cachedUid = null;
    _cachedAt = null;
    _cachedRecords = null;
  }

  /// Làm nóng trước cache 60 ngày từ SQLite để các lần gõ phím phản hồi tức thì.
  Future<void> preload({bool forceRefresh = false}) async {
    if (forceRefresh) invalidateCache();
    await _loadRecentRecords();
  }

  /// Chuẩn hoá ghi chú tiếng Việt: chữ thường, bỏ dấu, gom khoảng trắng thừa.
  static String normalizeNote(String input) {
    if (input.isEmpty) return '';
    return VnText.fold(input).trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  static List<String> _tokenize(String normalized) {
    if (normalized.isEmpty) return const [];
    return normalized
        .split(RegExp(r'[^a-z0-9]+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
  }

  /// Khoảng cách giờ trên vòng tròn 24h (xử lý đúng biên nửa đêm 23:00 <-> 01:00).
  static double circularHourDiff(double h1, double h2) {
    final diff = (h1 - h2).abs() % 24.0;
    return diff > 12.0 ? 24.0 - diff : diff;
  }

  /// Điểm khớp ghi chú không dấu [0..50].
  static double computeNoteMatchScore(
    String normalizedQuery,
    List<String> queryTokens,
    String candidateNormalized,
    List<String> candidateTokens,
  ) {
    if (normalizedQuery.isEmpty || candidateNormalized.isEmpty) return 0.0;
    if (candidateNormalized == normalizedQuery) return 50.0;

    if (candidateNormalized.startsWith(normalizedQuery)) {
      final ratio = normalizedQuery.length / candidateNormalized.length;
      return 38.0 + 10.0 * ratio;
    }

    // Mọi token trong query khớp tiền tố theo đúng thứ tự các token trong candidate
    if (queryTokens.isNotEmpty && candidateTokens.isNotEmpty) {
      int cIdx = 0;
      int matched = 0;
      for (final qt in queryTokens) {
        while (cIdx < candidateTokens.length) {
          if (candidateTokens[cIdx].startsWith(qt)) {
            matched++;
            cIdx++;
            break;
          }
          cIdx++;
        }
      }
      if (matched == queryTokens.length) {
        return 32.0;
      }
    }

    // Khớp viết tắt chữ cái đầu (vd: "cp" -> "ca phe", "dx" -> "do xang")
    if (queryTokens.length == 1 &&
        normalizedQuery.length >= 2 &&
        candidateTokens.length >= 2) {
      final initials = candidateTokens.map((t) => t[0]).join();
      if (initials.startsWith(normalizedQuery)) {
        return 26.0;
      }
    }

    // User gõ mở rộng hơn tên thói quen gốc (vd: gõ "ca phe den" khớp cụm "ca phe")
    if (candidateNormalized.length >= 3 &&
        normalizedQuery.startsWith('$candidateNormalized ')) {
      return 24.0;
    }

    if (normalizedQuery.length >= 2 &&
        candidateNormalized.contains(normalizedQuery)) {
      return 22.0;
    }

    if (queryTokens.isNotEmpty && candidateTokens.isNotEmpty) {
      final qSet = queryTokens.toSet();
      final cSet = candidateTokens.toSet();
      final intersection = qSet.intersection(cSet).length;
      if (intersection > 0) {
        final union = qSet.union(cSet).length;
        final jaccard = intersection / union;
        if (jaccard >= 0.5) {
          return 15.0 + 5.0 * jaccard;
        }
      }
    }

    return 0.0;
  }

  /// Gợi ý dựa trên nội dung ghi chú người dùng đang nhập.
  ///
  /// [typeFilter]: truyền `'expense'` hoặc `'income'` khi user đã khóa cứng loại
  /// giao dịch (đã tự chọn danh mục hoặc bấm chuyển tab Thu/Chi thủ công).
  Future<HabitSuggestion?> suggestByNote(
    String noteInput, {
    TimeOfDay? currentTime,
    String? typeFilter,
    int maxPopularAmounts = 3,
  }) async {
    final normalizedQuery = normalizeNote(noteInput);
    if (normalizedQuery.length < 2) return null;

    final records = await _loadRecentRecords();
    if (records.isEmpty) return null;

    final now = _clock();
    final currentHour = _resolveHour(currentTime, now);
    final queryTokens = _tokenize(normalizedQuery);

    // Gom cụm theo normalizedNote (chỉ xét các giao dịch có ghi chú thực sự)
    final Map<String, List<_HabitRecord>> clusters = {};
    for (final rec in records) {
      if (rec.normalizedNote.isEmpty) continue;
      if (typeFilter != null && rec.type != typeFilter) continue;
      clusters.putIfAbsent(rec.normalizedNote, () => []).add(rec);
    }

    if (clusters.isEmpty) return null;

    final List<_ScoredCluster> scored = [];
    clusters.forEach((normNote, clusterRecords) {
      final first = clusterRecords.first;
      final noteScore = computeNoteMatchScore(
        normalizedQuery,
        queryTokens,
        normNote,
        first.noteTokens,
      );
      if (noteScore < 15.0) return;

      final freqTime = _computeFreqRecencyAndTimeScores(
        clusterRecords,
        now: now,
        currentHour: currentHour,
      );

      final cluster = _ScoredCluster(
        key: normNote,
        records: clusterRecords,
        noteScore: noteScore,
        freqRecencyScore: freqTime.freqRecencyScore,
        timeScore: freqTime.timeScore,
      );

      if (cluster.totalScore >= 30.0) {
        scored.add(cluster);
      }
    });

    if (scored.isEmpty) return null;

    scored.sort((a, b) {
      final cmp = b.totalScore.compareTo(a.totalScore);
      if (cmp != 0) return cmp;
      return b.records.first.occurredAt.compareTo(a.records.first.occurredAt);
    });

    final winner = scored.first;
    final noteCandidates = <String>[];
    for (final sc in scored) {
      final bestRaw = _selectBestRawNote(sc.records, now);
      if (bestRaw.isNotEmpty && !noteCandidates.contains(bestRaw)) {
        noteCandidates.add(bestRaw);
        if (noteCandidates.length >= 3) break;
      }
    }

    return _buildSuggestionFromCluster(
      winner,
      now: now,
      noteCandidates: noteCandidates,
      maxPopularAmounts: maxPopularAmounts,
      allowSingleOccurrenceFixedAmount: false,
    );
  }

  /// Gợi ý dựa trên số tiền người dùng vừa nhập trên bàn phím số.
  Future<HabitSuggestion?> suggestByAmount(
    double amount, {
    TimeOfDay? currentTime,
    String? typeFilter,
    int minOccurrences = 2,
  }) async {
    final targetAmount = amount.round();
    if (targetAmount <= 0) return null;

    final records = await _loadRecentRecords();
    if (records.isEmpty) return null;

    final matched = records.where((r) {
      if (r.amountRounded != targetAmount) return false;
      if (typeFilter != null && r.type != typeFilter) return false;
      return true;
    }).toList();

    if (matched.length < minOccurrences) return null;

    final now = _clock();
    final currentHour = _resolveHour(currentTime, now);

    // Gom nhóm theo (type, category) để tìm thói quen gắn với mức tiền này
    final Map<String, List<_HabitRecord>> clusters = {};
    for (final rec in matched) {
      final key = '${rec.type}::${rec.category}';
      clusters.putIfAbsent(key, () => []).add(rec);
    }

    final List<_ScoredCluster> scored = [];
    clusters.forEach((key, clusterRecords) {
      if (clusterRecords.length < minOccurrences) return;
      final freqTime = _computeFreqRecencyAndTimeScores(
        clusterRecords,
        now: now,
        currentHour: currentHour,
      );
      scored.add(
        _ScoredCluster(
          key: key,
          records: clusterRecords,
          noteScore: 0.0,
          freqRecencyScore: freqTime.freqRecencyScore,
          timeScore: freqTime.timeScore,
        ),
      );
    });

    if (scored.isEmpty) return null;

    scored.sort((a, b) {
      final cmp = b.totalScore.compareTo(a.totalScore);
      if (cmp != 0) return cmp;
      return b.records.length.compareTo(a.records.length);
    });

    final winner = scored.first;
    final noteCandidates = _extractTopNotesFromRecords(winner.records, now);

    return _buildSuggestionFromCluster(
      winner,
      now: now,
      noteCandidates: noteCandidates,
      maxPopularAmounts: 3,
      allowSingleOccurrenceFixedAmount: true,
    );
  }

  double _resolveHour(TimeOfDay? currentTime, DateTime now) {
    if (currentTime != null) {
      return currentTime.hour + currentTime.minute / 60.0;
    }
    return now.hour + now.minute / 60.0;
  }

  double _recencyWeight(DateTime occurredAt, DateTime now) {
    final diffHours = now.difference(occurredAt).inMinutes / 60.0;
    final ageDays = math.max(0.0, diffHours / 24.0);
    return math.exp(-_decayLambda * ageDays);
  }

  ({double freqRecencyScore, double timeScore})
  _computeFreqRecencyAndTimeScores(
    List<_HabitRecord> records, {
    required DateTime now,
    required double currentHour,
  }) {
    double totalWeight = 0.0;
    double maxWeight = 0.0;
    double inWindowWeight = 0.0;
    double maxCloseness = 0.0;

    for (final rec in records) {
      final w = _recencyWeight(rec.occurredAt, now);
      totalWeight += w;
      if (w > maxWeight) maxWeight = w;

      final hourDiff = circularHourDiff(currentHour, rec.hourOfDay);
      if (hourDiff <= timeWindowHours) {
        inWindowWeight += w;
        final closeness = 1.0 - (hourDiff / timeWindowHours);
        if (closeness > maxCloseness) {
          maxCloseness = closeness;
        }
      }
    }

    final freqRecencyScore = math.min(
      35.0,
      15.0 * math.log(1.0 + totalWeight) + 8.0 * maxWeight,
    );

    double timeScore = 0.0;
    if (inWindowWeight > 0 && totalWeight > 0) {
      final timeRatio = inWindowWeight / totalWeight;
      timeScore = 12.0 * timeRatio + 8.0 * maxCloseness;
    }

    return (freqRecencyScore: freqRecencyScore, timeScore: timeScore);
  }

  HabitSuggestion _buildSuggestionFromCluster(
    _ScoredCluster cluster, {
    required DateTime now,
    required List<String> noteCandidates,
    required int maxPopularAmounts,
    required bool allowSingleOccurrenceFixedAmount,
  }) {
    final records = cluster.records;

    final Map<String, double> typeWeights = {};
    final Map<String, double> categoryWeights = {};
    final Map<String, int> categoryIcons = {};
    final Map<String, double> walletWeights = {};
    final Map<int, int> amountCounts = {};
    final Map<int, double> amountWeights = {};
    int validAmountTotal = 0;

    for (final rec in records) {
      final w = _recencyWeight(rec.occurredAt, now);
      typeWeights[rec.type] = (typeWeights[rec.type] ?? 0.0) + w;

      if (rec.category.isNotEmpty) {
        categoryWeights[rec.category] =
            (categoryWeights[rec.category] ?? 0.0) + w;
        categoryIcons.putIfAbsent(rec.category, () => rec.categoryIconCode);
      }

      if (rec.walletId.isNotEmpty) {
        walletWeights[rec.walletId] =
            (walletWeights[rec.walletId] ?? 0.0) + w;
      }

      if (rec.amountRounded > 0) {
        validAmountTotal++;
        amountCounts[rec.amountRounded] =
            (amountCounts[rec.amountRounded] ?? 0) + 1;
        amountWeights[rec.amountRounded] =
            (amountWeights[rec.amountRounded] ?? 0.0) + w;
      }
    }

    final bestType = _pickHighestWeightedKey(typeWeights) ?? 'expense';
    final bestCategory =
        _pickHighestWeightedKey(categoryWeights) ??
        (bestType == 'income' ? 'Tiền lương' : 'Ăn uống');
    final bestIconCode =
        categoryIcons[bestCategory] ??
        CategoryUtils.getCategoryIcon(bestCategory).codePoint;
    final bestWalletId = _pickHighestWeightedKey(walletWeights) ?? '';
    final bestNote = _selectBestRawNote(records, now);

    // Phân tích độ biến động của số tiền
    double? autoFillAmount;
    List<double> popularAmounts = const [];

    if (validAmountTotal > 0 && amountCounts.isNotEmpty) {
      final sortedAmounts = amountCounts.keys.toList()
        ..sort((a, b) {
          final countCmp = amountCounts[b]!.compareTo(amountCounts[a]!);
          if (countCmp != 0) return countCmp;
          return (amountWeights[b] ?? 0.0).compareTo(amountWeights[a] ?? 0.0);
        });

      final topAmount = sortedAmounts.first;
      final topCount = amountCounts[topAmount]!;
      final topRatio = topCount / validAmountTotal;

      final minSamplesForFixed = allowSingleOccurrenceFixedAmount ? 1 : 2;
      if (validAmountTotal >= minSamplesForFixed &&
          topRatio >= fixedAmountRatioThreshold) {
        autoFillAmount = topAmount.toDouble();
      } else {
        popularAmounts = sortedAmounts
            .take(maxPopularAmounts.clamp(2, 3))
            .map((a) => a.toDouble())
            .toList(growable: false);
      }
    }

    return HabitSuggestion(
      type: bestType,
      categoryId: bestCategory,
      categoryIconCode: bestIconCode,
      walletId: bestWalletId,
      suggestedNote: bestNote,
      noteCandidates: noteCandidates,
      autoFillAmount: autoFillAmount,
      popularAmounts: popularAmounts,
      score: cluster.totalScore,
      occurrenceCount: records.length,
    );
  }

  String? _pickHighestWeightedKey(Map<String, double> weights) {
    if (weights.isEmpty) return null;
    String? winner;
    double best = -1.0;
    weights.forEach((key, w) {
      if (w > best) {
        best = w;
        winner = key;
      }
    });
    return winner;
  }

  String _selectBestRawNote(List<_HabitRecord> records, DateTime now) {
    final Map<String, double> noteWeights = {};
    final Map<String, DateTime> latestDates = {};

    for (final rec in records) {
      final raw = rec.rawNote.trim();
      if (raw.isEmpty) continue;
      final w = _recencyWeight(rec.occurredAt, now);
      noteWeights[raw] = (noteWeights[raw] ?? 0.0) + w;
      final prev = latestDates[raw];
      if (prev == null || rec.occurredAt.isAfter(prev)) {
        latestDates[raw] = rec.occurredAt;
      }
    }

    if (noteWeights.isEmpty) return '';
    final keys = noteWeights.keys.toList()
      ..sort((a, b) {
        final wCmp = noteWeights[b]!.compareTo(noteWeights[a]!);
        if (wCmp != 0) return wCmp;
        return latestDates[b]!.compareTo(latestDates[a]!);
      });
    return keys.first;
  }

  List<String> _extractTopNotesFromRecords(
    List<_HabitRecord> records,
    DateTime now,
  ) {
    final Map<String, List<_HabitRecord>> byNorm = {};
    for (final rec in records) {
      if (rec.normalizedNote.isEmpty) continue;
      byNorm.putIfAbsent(rec.normalizedNote, () => []).add(rec);
    }
    if (byNorm.isEmpty) return const [];

    final entries = byNorm.entries.toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));

    final result = <String>[];
    for (final entry in entries) {
      final bestRaw = _selectBestRawNote(entry.value, now);
      if (bestRaw.isNotEmpty && !result.contains(bestRaw)) {
        result.add(bestRaw);
        if (result.length >= 3) break;
      }
    }
    return result;
  }

  Future<List<_HabitRecord>> _loadRecentRecords() async {
    final uid = SessionManager.instance.uidOrNull;
    if (uid == null || uid.isEmpty) return const [];

    final now = _clock();
    if (_cachedRecords != null &&
        _cachedUid == uid &&
        _cachedAt != null &&
        now.difference(_cachedAt!) <= _cacheTtl) {
      return _cachedRecords!;
    }

    try {
      final db = await _dbProvider();
      final cutoff = now.subtract(const Duration(days: lookbackDays));
      final startOfCutoffDayMs = DateTime(
        cutoff.year,
        cutoff.month,
        cutoff.day,
      ).millisecondsSinceEpoch;

      final rows = await db.query(
        'transactions',
        columns: const [
          'type',
          'category',
          'categoryIconCode',
          'amount',
          'date',
          'time',
          'description',
          'walletId',
          'createdAt',
          'source',
          'transferId',
          'goalId',
          'isDeleted',
        ],
        where:
            "uid = ? AND (isDeleted IS NULL OR isDeleted = 0) "
            "AND (source IS NULL OR source = 'personal') "
            "AND (transferId IS NULL OR transferId = '') "
            "AND (goalId IS NULL OR goalId = '') "
            "AND date >= ?",
        whereArgs: [uid, startOfCutoffDayMs],
        orderBy: 'date DESC, createdAt DESC',
      );

      final parsed = <_HabitRecord>[];
      for (final row in rows) {
        final isDeleted = (row['isDeleted'] as int? ?? 0) == 1;
        if (isDeleted) continue;

        final source = row['source'] as String? ?? 'personal';
        if (source != 'personal') continue;

        final transferId = row['transferId'] as String?;
        if (transferId != null && transferId.isNotEmpty) continue;

        final goalId = row['goalId'] as String?;
        if (goalId != null && goalId.isNotEmpty) continue;

        final category = (row['category'] as String? ?? '').trim();
        if (category.isEmpty || _excludedCategories.contains(category)) {
          continue;
        }

        final type = (row['type'] as String? ?? 'expense').trim();
        if (type != 'expense' && type != 'income') continue;

        final amountNum = row['amount'] as num?;
        final amountRounded = amountNum?.round() ?? 0;
        if (amountRounded <= 0) continue;

        final dateMs = row['date'] as int?;
        if (dateMs == null) continue;
        final baseDate = DateTime.fromMillisecondsSinceEpoch(dateMs);

        final createdAtMs = row['createdAt'] as int?;
        final createdAt = createdAtMs != null
            ? DateTime.fromMillisecondsSinceEpoch(createdAtMs)
            : baseDate;

        final timeStr = (row['time'] as String? ?? '').trim();
        final resolvedTime = _parseTimeOrFallback(timeStr, createdAt);
        final occurredAt = DateTime(
          baseDate.year,
          baseDate.month,
          baseDate.day,
          resolvedTime.hour,
          resolvedTime.minute,
        );

        // Chặn chính xác mốc 60 ngày tính tới thời điểm phát sinh giao dịch
        if (occurredAt.isBefore(cutoff)) continue;

        final rawNote = (row['description'] as String? ?? '').trim();
        final normNote = normalizeNote(rawNote);

        parsed.add(
          _HabitRecord(
            type: type,
            category: category,
            categoryIconCode:
                (row['categoryIconCode'] as int?) ??
                Icons.category_outlined.codePoint,
            amountRounded: amountRounded,
            occurredAt: occurredAt,
            hourOfDay: resolvedTime.hour + resolvedTime.minute / 60.0,
            rawNote: rawNote,
            normalizedNote: normNote,
            noteTokens: _tokenize(normNote),
            walletId: (row['walletId'] as String? ?? '').trim(),
          ),
        );
      }

      _cachedUid = uid;
      _cachedAt = now;
      _cachedRecords = parsed;
      return parsed;
    } catch (e) {
      debugPrint('HabitSuggestionService._loadRecentRecords error: $e');
      return const [];
    }
  }

  static ({int hour, int minute}) _parseTimeOrFallback(
    String timeStr,
    DateTime fallback,
  ) {
    if (timeStr.contains(':')) {
      final parts = timeStr.split(':');
      if (parts.length >= 2) {
        final h = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        if (h != null && m != null && h >= 0 && h < 24 && m >= 0 && m < 60) {
          return (hour: h, minute: m);
        }
      }
    }
    return (hour: fallback.hour, minute: fallback.minute);
  }
}
