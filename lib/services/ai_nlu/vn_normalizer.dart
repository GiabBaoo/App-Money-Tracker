/// Chuẩn hoá tiếng Việt đời thường (tiền tệ lóng, thời gian tương đối) dạng
/// thuần Dart, không phụ thuộc Flutter/Firebase để có thể unit-test độc lập.
library;

class VnText {
  VnText._();

  static const _src =
      'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
  static const _dst =
      'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';

  /// Chữ thường + bỏ dấu (giữ nguyên độ dài chuỗi với input NFC).
  static String fold(String input) {
    final lower = input.toLowerCase();
    final sb = StringBuffer();
    for (final ch in lower.split('')) {
      final i = _src.indexOf(ch);
      sb.write(i >= 0 ? _dst[i] : ch);
    }
    return sb.toString();
  }
}

/// Phân tích số tiền kiểu nói: "50k", "2 xị", "1 củ", "1tr2", "nửa triệu",
/// "4 củ rưỡi", "9.880đ", "1.5tr", "35000".
class VnAmountParser {
  VnAmountParser._();

  static const _bigUnits = 'xi|lit|cu|trieu|tr|m|ty|ti';
  static const _allUnits = 'k|nghin|ngan|xi|lit|cu|trieu|tr|m|ty|ti|dong|d|vnd';

  static final _amountRe = RegExp(
    r'(?<![\d.,])(\d+(?:[.,]\d+)*)(?![\d])\s*(' +
        _allUnits +
        r')?(?![a-z])(?:\s*(ruoi|\d{1,3}(?![\d.,]|\s*(?:' +
        _allUnits +
        r')(?![a-z]))))?',
  );

  static final _halfRe = RegExp(
    r'\bnua\s*(trieu|cu|xi|lit|ty|ti|k|nghin|ngan)(?![a-z])',
  );

  static final _wordNumRe = RegExp(
    r'\b(mot|hai|ba|bon|tu|nam|sau|bay|tam|chin|muoi)\s+(?=(?:trieu|cu|xi|lit|k|nghin|ngan|ty)(?![a-z]))',
  );

  static const _wordNums = {
    'mot': '1',
    'hai': '2',
    'ba': '3',
    'bon': '4',
    'tu': '4',
    'nam': '5',
    'sau': '6',
    'bay': '7',
    'tam': '8',
    'chin': '9',
    'muoi': '10',
  };

  static double _multiplier(String? unit) {
    switch (unit) {
      case 'k':
      case 'nghin':
      case 'ngan':
        return 1e3;
      case 'xi':
      case 'lit':
        return 1e5;
      case 'cu':
      case 'trieu':
      case 'tr':
      case 'm':
        return 1e6;
      case 'ty':
      case 'ti':
        return 1e9;
      default:
        return 1;
    }
  }

  static double? _parseNumber(String raw) {
    if (RegExp(r'^\d{1,3}([.,]\d{3})+$').hasMatch(raw)) {
      return double.tryParse(raw.replaceAll(RegExp(r'[.,]'), ''));
    }
    final normalized = raw.replaceAll(',', '.');
    return double.tryParse(normalized) ??
        double.tryParse(normalized.replaceAll('.', ''));
  }

  /// Trích tất cả số tiền theo thứ tự xuất hiện.
  /// [includeBare]: giữ cả số trần < 1000 không đơn vị (mặc định bỏ để tránh
  /// nhầm giờ "8h", "thứ 2", số lượng "2 ly").
  static List<double> extractAll(String text, {bool includeBare = false}) {
    var folded = VnText.fold(text);
    folded = folded.replaceAllMapped(
      _wordNumRe,
      (m) => '${_wordNums[m.group(1)]} ',
    );

    final found = <MapEntry<int, double>>[];
    final halfSpans = <List<int>>[];
    for (final m in _halfRe.allMatches(folded)) {
      found.add(MapEntry(m.start, 0.5 * _multiplier(m.group(1))));
      halfSpans.add([m.start, m.end]);
    }

    for (final m in _amountRe.allMatches(folded)) {
      if (halfSpans.any((s) => m.start >= s[0] && m.start < s[1])) continue;
      final base = _parseNumber(m.group(1)!);
      if (base == null) continue;
      final unit = m.group(2);
      final mult = _multiplier(unit);
      final isBig = RegExp('^(?:$_bigUnits)\$').hasMatch(unit ?? '');
      var value = base * mult;
      final sub = m.group(3);
      if (sub != null) {
        if (sub == 'ruoi' && mult >= 1e3) {
          value += 0.5 * mult;
        } else if (sub != 'ruoi' && isBig) {
          value += int.parse(sub) / _pow10(sub.length) * mult;
        }
      }
      if (unit == null && value < 1000 && !includeBare) continue;
      found.add(MapEntry(m.start, value));
    }

    found.sort((a, b) => a.key.compareTo(b.key));
    return found.map((e) => e.value.roundToDouble()).toList();
  }

  /// Số tiền đầu tiên trong chuỗi (chấp nhận cả số trần).
  static double? parse(String text) {
    final all = extractAll(text, includeBare: true);
    return all.isEmpty ? null : all.first;
  }

  static int _pow10(int n) {
    var r = 1;
    for (var i = 0; i < n; i++) {
      r *= 10;
    }
    return r;
  }
}

class VnDateRange {
  final DateTime from;
  final DateTime to;
  const VnDateRange(this.from, this.to);
}

/// Quy đổi mốc thời gian tương đối tiếng Việt sang ngày giờ thực tế.
class VnRelativeDateResolver {
  VnRelativeDateResolver._();

  static const dayPartHours = {
    'sang': 8,
    'trua': 12,
    'chieu': 15,
    'toi': 19,
    'dem': 22,
  };

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  static DateTime mondayOf(DateTime d) =>
      _day(d).subtract(Duration(days: d.weekday - 1));

  static DateTime _endOfDay(DateTime d) =>
      DateTime(d.year, d.month, d.day, 23, 59, 59);

  /// 0 = Thứ 2 ... 6 = Chủ nhật; null nếu không nêu thứ.
  static int? _weekdayIndex(String folded) {
    if (RegExp(r'\bchu nhat\b|\bcn\b').hasMatch(folded)) return 6;
    final m = RegExp(
      r'\bthu\s*(2|3|4|5|6|7|hai|ba|tu|nam|sau|bay)\b',
    ).firstMatch(folded);
    if (m == null) return null;
    const map = {
      '2': 0, 'hai': 0, '3': 1, 'ba': 1, '4': 2, 'tu': 2, //
      '5': 3, 'nam': 3, '6': 4, 'sau': 4, '7': 5, 'bay': 5,
    };
    return map[m.group(1)];
  }

  /// Buổi trong ngày — xét trên chuỗi CÓ dấu để phân biệt "tối" và "tôi",
  /// "sáng" và "sang (ví)"; chuỗi không dấu chỉ nhận khi có "nay/qua".
  static String? _dayPart(String lower, String folded) {
    if (lower.contains('sáng') ||
        RegExp(r'\bsang (nay|qua)\b').hasMatch(folded)) {
      return 'sang';
    }
    if (lower.contains('trưa') ||
        RegExp(r'\btrua (nay|qua)\b').hasMatch(folded)) {
      return 'trua';
    }
    if (lower.contains('chiều') ||
        RegExp(r'\bchieu (nay|qua)\b').hasMatch(folded)) {
      return 'chieu';
    }
    if (lower.contains('tối') || RegExp(r'\btoi (nay|qua)\b').hasMatch(folded)) {
      return 'toi';
    }
    if (lower.contains('đêm') || RegExp(r'\bdem (nay|qua)\b').hasMatch(folded)) {
      return 'dem';
    }
    return null;
  }

  static bool hasRelativeDate(String text) {
    final f = VnText.fold(text);
    return RegExp(
      r'\b(hom|bua) (nay|qua|kia)\b|\b(sang|trua|chieu|toi|dem) (nay|qua)\b|\btuan (nay|truoc)\b|\bthang (nay|truoc)\b',
    ).hasMatch(f);
  }

  /// Ngày giờ của một giao dịch được nhắc trong [text], tính từ [now].
  static DateTime resolve(String text, DateTime now) {
    final lower = text.toLowerCase();
    final f = VnText.fold(text);
    var day = _day(now);

    final weekday = _weekdayIndex(f);
    if (RegExp(r'\btuan truoc\b').hasMatch(f)) {
      day = weekday != null
          ? mondayOf(now).subtract(const Duration(days: 7)).add(Duration(days: weekday))
          : day.subtract(const Duration(days: 7));
    } else if (RegExp(r'\b(hom|bua) kia\b').hasMatch(f)) {
      day = day.subtract(const Duration(days: 2));
    } else if (RegExp(r'\b(hom|bua|sang|trua|chieu|toi|dem) qua\b').hasMatch(f)) {
      day = day.subtract(const Duration(days: 1));
    } else if (weekday != null && RegExp(r'\btuan nay\b').hasMatch(f)) {
      day = mondayOf(now).add(Duration(days: weekday));
    }

    final part = _dayPart(lower, f);
    int? hour;
    var minute = 0;
    final t = RegExp(
      r'(?<![\d])(\d{1,2})\s*(?:h(?![a-z])|gio\b|:)\s*(\d{1,2})?(?![\d])',
    ).firstMatch(f);
    if (t != null) {
      hour = int.parse(t.group(1)!);
      minute = int.tryParse(t.group(2) ?? '') ?? 0;
      if ((part == 'chieu' || part == 'toi') && hour < 12) hour += 12;
      if (part == 'dem' && hour >= 6 && hour < 12) hour += 12;
      if (hour > 23 || minute > 59) hour = null;
    }
    hour ??= part != null ? dayPartHours[part] : null;

    if (hour == null) {
      return DateTime(day.year, day.month, day.day, now.hour, now.minute);
    }
    return DateTime(day.year, day.month, day.day, hour, minute);
  }

  /// Khoảng thời gian cho câu hỏi thống kê ("tuần trước tiêu bao nhiêu").
  /// "tuần trước" = tuần lịch trước (Thứ 2 → Chủ nhật).
  static VnDateRange? resolveRange(String text, DateTime now) {
    final f = VnText.fold(text);
    final today = _day(now);
    final nDays = RegExp(r'\b(\d{1,3}) ngay (qua|gan day|vua roi)\b').firstMatch(f);
    if (nDays != null) {
      final n = int.parse(nDays.group(1)!);
      return VnDateRange(today.subtract(Duration(days: n - 1)), _endOfDay(today));
    }
    if (RegExp(r'\btuan truoc\b').hasMatch(f)) {
      final from = mondayOf(now).subtract(const Duration(days: 7));
      return VnDateRange(from, _endOfDay(from.add(const Duration(days: 6))));
    }
    if (RegExp(r'\btuan nay\b').hasMatch(f)) {
      return VnDateRange(mondayOf(now), _endOfDay(today));
    }
    if (RegExp(r'\bthang truoc\b').hasMatch(f)) {
      final from = DateTime(now.year, now.month - 1, 1);
      return VnDateRange(from, _endOfDay(DateTime(now.year, now.month, 0)));
    }
    if (RegExp(r'\bthang nay\b').hasMatch(f)) {
      return VnDateRange(DateTime(now.year, now.month, 1), _endOfDay(today));
    }
    if (RegExp(r'\bnam nay\b').hasMatch(f)) {
      return VnDateRange(DateTime(now.year, 1, 1), _endOfDay(today));
    }
    if (RegExp(r'\b(hom|bua) kia\b').hasMatch(f)) {
      final d = today.subtract(const Duration(days: 2));
      return VnDateRange(d, _endOfDay(d));
    }
    if (RegExp(r'\b(hom|bua) qua\b').hasMatch(f)) {
      final d = today.subtract(const Duration(days: 1));
      return VnDateRange(d, _endOfDay(d));
    }
    if (RegExp(r'\b(hom|bua) nay\b').hasMatch(f)) {
      return VnDateRange(today, _endOfDay(today));
    }
    return null;
  }
}
