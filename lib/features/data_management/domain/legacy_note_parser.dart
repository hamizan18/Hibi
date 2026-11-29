/// A calendar date from a heading, without a time or timezone.
class LegacyDate {
  const LegacyDate(this.year, this.month, this.day);

  final int year;
  final int month;
  final int day;

  String get iso =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
}

enum LegacyIssueKind {
  invalidDate,
  duplicateDate,
  weekdayMismatch,
  missingDate,
  unrecognizedLine,
  malformedMarker,
  unknownMarker,
  malformedMoney,
  ambiguousRecord,
}

class LegacyIssue {
  const LegacyIssue(this.kind, this.lineNumber, this.sourceLine);

  final LegacyIssueKind kind;

  /// One-based source line number.
  final int lineNumber;
  final String sourceLine;
}

/// Source lines appear once, in order, including blank and invalid lines.
sealed class LegacyLine {
  const LegacyLine(this.lineNumber, this.sourceLine, this.headingLineNumber);

  final int lineNumber;
  final String sourceLine;

  /// The most recent heading, even when that heading has an invalid date.
  final int? headingLineNumber;
}

final class LegacyHeading extends LegacyLine {
  const LegacyHeading(
    int lineNumber,
    String sourceLine,
    this.date,
    this.weekday,
  ) : super(lineNumber, sourceLine, null);

  /// Null for an invalid date; no later entry inherits the preceding date.
  final LegacyDate? date;

  /// The optional source weekday, not an inferred activity time.
  final String? weekday;
}

enum LegacyMarkerKind { success, failure, recovered, blank, integer, unknown }

class LegacyMarker {
  const LegacyMarker(this.raw, this.kind, this.integer);

  /// Marker token as written; the source line retains its separators.
  final String raw;
  final LegacyMarkerKind kind;
  final BigInt? integer;
}

final class LegacySymbolLine extends LegacyLine {
  LegacySymbolLine(
    super.lineNumber,
    super.sourceLine,
    super.headingLineNumber,
    this.symbol,
    List<LegacyMarker> markers,
  ) : markers = List.unmodifiable(markers);

  /// Source label only; it is not mapped to a habit or checklist item.
  final String symbol;

  /// Every bracketed marker is independent, including repeated values.
  final List<LegacyMarker> markers;
}

enum LegacyMoneyKind { income, outcome, expense, unknown }

final class LegacyMoneyLine extends LegacyLine {
  const LegacyMoneyLine(
    super.lineNumber,
    super.sourceLine,
    super.headingLineNumber,
    this.label,
    this.kind,
    this.rawValue,
    this.amount,
  );

  final String label;

  /// The source label is not mapped to a transaction type.
  final LegacyMoneyKind kind;
  final String rawValue;

  /// Exact integer when unambiguous; null for missing or malformed values.
  final BigInt? amount;
}

final class LegacyUnrecognizedLine extends LegacyLine {
  const LegacyUnrecognizedLine(
    super.lineNumber,
    super.sourceLine,
    super.headingLineNumber,
  );
}

final class LegacyBlankLine extends LegacyLine {
  const LegacyBlankLine(
    super.lineNumber,
    super.sourceLine,
    super.headingLineNumber,
  );
}

/// A source definition or structural header; its meaning is not applied.
final class LegacyMetadataLine extends LegacyLine {
  const LegacyMetadataLine(
    super.lineNumber,
    super.sourceLine,
    super.headingLineNumber,
    this.key,
    this.value,
  );

  final String? key;
  final String? value;
}

class LegacyParseResult {
  LegacyParseResult(List<LegacyLine> lines, List<LegacyIssue> issues)
    : lines = List.unmodifiable(lines),
      issues = List.unmodifiable(issues);

  final List<LegacyLine> lines;
  final List<LegacyIssue> issues;
}

/// Parses source text only. No mapping, conflict resolution, clock or I/O.
class LegacyNoteParser {
  const LegacyNoteParser();

  static final _iso = RegExp(
    r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:\s*[(（]([日月火水木金土])(?:曜日)?[)）])?$',
  );
  static final _japanese = RegExp(
    r'^(\d{4})年\s*(\d{1,2})月\s*(\d{1,2})日(?:\s*[(（]([日月火水木金土])(?:曜日)?[)）])?$',
  );
  static final _dateLike = RegExp(r'^(?:\d{4}[-/年]|\d{1,4}年)');
  static final _marker = RegExp(r'\[([^\[\]]*)\]|［([^［］]*)］');
  static final _integer = RegExp(r'^[+-]?\d+$');
  static final _money = RegExp(
    r'^(income|outcome|expense|収入|支出)\s*(?::|：|=)\s*(.*)$',
    caseSensitive: false,
  );
  static final _moneyLike = RegExp(
    r'^(income|outcome|expense|収入|支出)\b',
    caseSensitive: false,
  );
  static final _definition = RegExp(r'^(.+?)\s*=\s*(.*)$');
  static final _structural = RegExp(
    r'^(?:NOTE|STATUS)\s*[:：]?$|^[-─━]{3,}$',
    caseSensitive: false,
  );
  static final _groupedMoney = RegExp(
    r'^(?:Rp\s*)?[+-]?\d{1,3}(?:[.,]\d{3})+$',
    caseSensitive: false,
  );
  static final _rupiahInteger = RegExp(
    r'^Rp\s*([+-]?\d+)$',
    caseSensitive: false,
  );

  LegacyParseResult parse(String source) {
    final lines = <LegacyLine>[];
    final issues = <LegacyIssue>[];
    final seenDates = <String>{};
    final seenSymbols = <(int, String)>{};
    int? headingLine;
    LegacyDate? currentDate;
    final sourceLines = source.split(RegExp(r'\r\n|\n|\r'));
    for (var index = 0; index < sourceLines.length; index++) {
      final raw = sourceLines[index];
      final text = raw.trim();
      final number = index + 1;
      if (text.isEmpty) {
        lines.add(LegacyBlankLine(number, raw, headingLine));
        continue;
      }
      void issue(LegacyIssueKind kind) =>
          issues.add(LegacyIssue(kind, number, raw));

      final heading = _iso.firstMatch(text) ?? _japanese.firstMatch(text);
      if (heading != null || _dateLike.hasMatch(text)) {
        currentDate = heading == null ? null : _parseDate(heading);
        headingLine = number;
        final weekday = heading?.group(4);
        lines.add(LegacyHeading(number, raw, currentDate, weekday));
        if (currentDate == null) {
          issue(LegacyIssueKind.invalidDate);
        } else if (!seenDates.add(currentDate.iso)) {
          issue(LegacyIssueKind.duplicateDate);
        }
        if (currentDate != null &&
            weekday != null &&
            '月火水木金土日'[DateTime.utc(
                      currentDate.year,
                      currentDate.month,
                      currentDate.day,
                    ).weekday -
                    1] !=
                weekday) {
          issue(LegacyIssueKind.weekdayMismatch);
        }
        continue;
      }

      final definition = _definition.firstMatch(text);
      if ((_structural.hasMatch(text) || definition != null) &&
          !_money.hasMatch(text)) {
        lines.add(
          LegacyMetadataLine(
            number,
            raw,
            headingLine,
            definition?.group(1)?.trim(),
            definition?.group(2),
          ),
        );
        continue;
      }
      if (currentDate == null) issue(LegacyIssueKind.missingDate);
      final money = _money.firstMatch(text);
      if (money != null) {
        final label = money.group(1)!;
        final value = money.group(2)!;
        final trimmed = value.trim();
        final numeric = _rupiahInteger.firstMatch(trimmed)?.group(1) ?? trimmed;
        final amount = _integer.hasMatch(numeric)
            ? BigInt.tryParse(numeric)
            : null;
        lines.add(
          LegacyMoneyLine(
            number,
            raw,
            headingLine,
            label,
            _moneyKind(label),
            value,
            amount,
          ),
        );
        if (trimmed.isNotEmpty && amount == null) {
          issue(
            _groupedMoney.hasMatch(trimmed)
                ? LegacyIssueKind.ambiguousRecord
                : LegacyIssueKind.malformedMoney,
          );
        }
        continue;
      }
      if (_moneyLike.hasMatch(text)) {
        lines.add(
          LegacyMoneyLine(
            number,
            raw,
            headingLine,
            text,
            LegacyMoneyKind.unknown,
            '',
            null,
          ),
        );
        issue(LegacyIssueKind.malformedMoney);
        continue;
      }

      final matches = _marker.allMatches(text).toList();
      if (matches.isNotEmpty) {
        final symbol = text.substring(0, matches.first.start).trim();
        final markers = <LegacyMarker>[];
        var lastEnd = matches.first.start;
        var malformed = symbol.isEmpty;
        for (final match in matches) {
          if (text.substring(lastEnd, match.start).trim().isNotEmpty) {
            malformed = true;
          }
          final value = match.group(1) ?? match.group(2)!;
          final parts = value.contains('|')
              ? value.split('|')
              : value.trim().isEmpty
              ? <String>[value]
              : value.trim().split(RegExp(r'\s+'));
          for (final part in parts) {
            final tokens = part.trim().isEmpty
                ? <String>[part]
                : part.trim().split(RegExp(r'\s+'));
            for (final token in tokens) {
              final marker = _parseMarker(token);
              markers.add(marker);
              if (marker.kind == LegacyMarkerKind.unknown) {
                issue(LegacyIssueKind.unknownMarker);
              }
            }
          }
          lastEnd = match.end;
        }
        if (text.substring(lastEnd).trim().isNotEmpty) malformed = true;
        lines.add(LegacySymbolLine(number, raw, headingLine, symbol, markers));
        if (currentDate != null &&
            symbol.isNotEmpty &&
            !seenSymbols.add((headingLine!, symbol))) {
          issue(LegacyIssueKind.ambiguousRecord);
        }
        if (malformed) issue(LegacyIssueKind.ambiguousRecord);
        continue;
      }
      lines.add(LegacyUnrecognizedLine(number, raw, headingLine));
      issue(
        text.contains('[') ||
                text.contains(']') ||
                text.contains('［') ||
                text.contains('］')
            ? LegacyIssueKind.malformedMarker
            : LegacyIssueKind.unrecognizedLine,
      );
    }
    return LegacyParseResult(lines, issues);
  }

  static LegacyDate? _parseDate(RegExpMatch match) {
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    if (year < 1 || month < 1 || month > 12 || day < 1) return null;
    final leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    final days = <int>[
      31,
      leap ? 29 : 28,
      31,
      30,
      31,
      30,
      31,
      31,
      30,
      31,
      30,
      31,
    ];
    if (day > days[month - 1]) return null;
    return LegacyDate(year, month, day);
  }

  static LegacyMoneyKind _moneyKind(String label) {
    switch (label.toLowerCase()) {
      case 'income':
      case '収入':
        return LegacyMoneyKind.income;
      case 'outcome':
        return LegacyMoneyKind.outcome;
      case 'expense':
      case '支出':
        return LegacyMoneyKind.expense;
      default:
        return LegacyMoneyKind.unknown;
    }
  }

  static LegacyMarker _parseMarker(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return LegacyMarker(raw, LegacyMarkerKind.blank, null);
    if (_integer.hasMatch(value)) {
      return LegacyMarker(
        raw,
        LegacyMarkerKind.integer,
        BigInt.tryParse(value),
      );
    }
    switch (value.toLowerCase()) {
      case '✓':
      case '✔':
      case '✅':
      case '○':
      case '〇':
      case 'success':
        return LegacyMarker(raw, LegacyMarkerKind.success, null);
      case '✗':
      case '✘':
      case '❌':
      case '×':
      case 'x':
      case 'failure':
        return LegacyMarker(raw, LegacyMarkerKind.failure, null);
      case '↻':
      case '⭕':
      case 'recovered':
        return LegacyMarker(raw, LegacyMarkerKind.recovered, null);
      default:
        return LegacyMarker(raw, LegacyMarkerKind.unknown, null);
    }
  }
}
