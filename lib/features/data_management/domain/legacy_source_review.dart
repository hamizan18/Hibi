import 'legacy_note_parser.dart';

/// An explicit owner decision about a source heading or money value.
/// These decisions do not map symbols to habits and never authorize a write.
class LegacySourceDecisions {
  LegacySourceDecisions({
    Map<int, LegacyDate> headingDates = const {},
    Map<int, BigInt> moneyAmounts = const {},
    Set<int> acknowledgedWeekdayMismatches = const {},
  }) : headingDates = Map.unmodifiable(headingDates),
       moneyAmounts = Map.unmodifiable(moneyAmounts),
       acknowledgedWeekdayMismatches = Set.unmodifiable(
         acknowledgedWeekdayMismatches,
       );

  /// Keys are one-based source line numbers, not dates or array offsets.
  final Map<int, LegacyDate> headingDates;
  final Map<int, BigInt> moneyAmounts;
  final Set<int> acknowledgedWeekdayMismatches;
}

enum LegacyReviewIssueKind {
  invalidDecision,
  invalidDate,
  duplicateDate,
  weekdayMismatch,
  missingDate,
  unresolvedMoney,
  invalidMoney,
  unresolvedSource,
}

class LegacyReviewIssue {
  const LegacyReviewIssue(this.kind, this.lineNumber);
  final LegacyReviewIssueKind kind;
  final int lineNumber;
}

/// A source line plus explicitly resolved calendar date and, for money, amount.
/// This is not a target-database preview and contains no permission to import.
class LegacyReviewedLine {
  const LegacyReviewedLine({required this.source, this.date, this.amount});
  final LegacyLine source;
  final LegacyDate? date;
  final BigInt? amount;
}

class LegacySourceReview {
  LegacySourceReview(
    List<LegacyReviewedLine> lines,
    List<LegacyReviewIssue> issues,
  ) : lines = List.unmodifiable(lines),
      issues = List.unmodifiable(issues);
  final List<LegacyReviewedLine> lines;
  final List<LegacyReviewIssue> issues;
  bool get isResolved => issues.isEmpty;
}

/// Resolves only user-supplied dates and integer money amounts. Symbol meaning,
/// target matching, activity times and writes remain separate decisions.
class LegacySourceReviewer {
  const LegacySourceReviewer();

  LegacySourceReview review(
    LegacyParseResult parsed,
    LegacySourceDecisions decisions,
  ) {
    final issues = <LegacyReviewIssue>[];
    final result = <LegacyReviewedLine>[];
    final headingDates = <int, LegacyDate?>{};
    final dateKeys = <String>{};
    final headingLines = parsed.lines
        .whereType<LegacyHeading>()
        .map((line) => line.lineNumber)
        .toSet();
    final moneyLines = parsed.lines
        .whereType<LegacyMoneyLine>()
        .map((line) => line.lineNumber)
        .toSet();
    for (final line in decisions.headingDates.keys) {
      if (!headingLines.contains(line)) {
        issues.add(
          LegacyReviewIssue(LegacyReviewIssueKind.invalidDecision, line),
        );
      }
    }
    for (final line in decisions.acknowledgedWeekdayMismatches) {
      if (!headingLines.contains(line)) {
        issues.add(
          LegacyReviewIssue(LegacyReviewIssueKind.invalidDecision, line),
        );
      }
    }
    for (final line in decisions.moneyAmounts.keys) {
      if (!moneyLines.contains(line)) {
        issues.add(
          LegacyReviewIssue(LegacyReviewIssueKind.invalidDecision, line),
        );
      }
    }

    for (final line in parsed.lines) {
      if (line is LegacyHeading) {
        final selected = decisions.headingDates[line.lineNumber] ?? line.date;
        if (selected == null || !_isValidDate(selected)) {
          headingDates[line.lineNumber] = null;
          issues.add(
            LegacyReviewIssue(
              LegacyReviewIssueKind.invalidDate,
              line.lineNumber,
            ),
          );
          result.add(LegacyReviewedLine(source: line));
          continue;
        }
        headingDates[line.lineNumber] = selected;
        if (!dateKeys.add(selected.iso)) {
          issues.add(
            LegacyReviewIssue(
              LegacyReviewIssueKind.duplicateDate,
              line.lineNumber,
            ),
          );
        }
        final weekday = line.weekday;
        if (weekday != null &&
            '月火水木金土日'[DateTime.utc(
                      selected.year,
                      selected.month,
                      selected.day,
                    ).weekday -
                    1] !=
                weekday &&
            !decisions.acknowledgedWeekdayMismatches.contains(
              line.lineNumber,
            )) {
          issues.add(
            LegacyReviewIssue(
              LegacyReviewIssueKind.weekdayMismatch,
              line.lineNumber,
            ),
          );
        }
        result.add(LegacyReviewedLine(source: line, date: selected));
        continue;
      }
      final date = headingDates[line.headingLineNumber];
      if (line is LegacySymbolLine || line is LegacyMoneyLine) {
        if (date == null) {
          issues.add(
            LegacyReviewIssue(
              LegacyReviewIssueKind.missingDate,
              line.lineNumber,
            ),
          );
        }
      }
      if (line is LegacyMoneyLine) {
        if (line.kind == LegacyMoneyKind.unknown) {
          issues.add(
            LegacyReviewIssue(
              LegacyReviewIssueKind.unresolvedSource,
              line.lineNumber,
            ),
          );
        }
        final amount = decisions.moneyAmounts[line.lineNumber] ?? line.amount;
        if (amount == null) {
          issues.add(
            LegacyReviewIssue(
              LegacyReviewIssueKind.unresolvedMoney,
              line.lineNumber,
            ),
          );
        } else if (amount < BigInt.zero ||
            amount > BigInt.parse('9223372036854775807')) {
          issues.add(
            LegacyReviewIssue(
              LegacyReviewIssueKind.invalidMoney,
              line.lineNumber,
            ),
          );
        }
        result.add(
          LegacyReviewedLine(source: line, date: date, amount: amount),
        );
      } else {
        result.add(LegacyReviewedLine(source: line, date: date));
      }
    }

    for (final issue in parsed.issues) {
      switch (issue.kind) {
        case LegacyIssueKind.invalidDate:
        case LegacyIssueKind.duplicateDate:
        case LegacyIssueKind.weekdayMismatch:
        case LegacyIssueKind.missingDate:
        case LegacyIssueKind.malformedMoney:
          // Re-evaluated against explicit decisions above.
          break;
        case LegacyIssueKind.ambiguousRecord:
          // Grouped money requires an explicit amount; other ambiguity cannot
          // be resolved here and must not be silently dropped.
          if (!moneyLines.contains(issue.lineNumber)) {
            issues.add(
              LegacyReviewIssue(
                LegacyReviewIssueKind.unresolvedSource,
                issue.lineNumber,
              ),
            );
          }
        case LegacyIssueKind.unknownMarker:
        case LegacyIssueKind.malformedMarker:
        case LegacyIssueKind.unrecognizedLine:
          issues.add(
            LegacyReviewIssue(
              LegacyReviewIssueKind.unresolvedSource,
              issue.lineNumber,
            ),
          );
      }
    }
    return LegacySourceReview(result, issues);
  }

  bool _isValidDate(LegacyDate date) {
    if (date.year < 1 ||
        date.year > 9999 ||
        date.month < 1 ||
        date.month > 12 ||
        date.day < 1) {
      return false;
    }
    final parsed = DateTime.utc(date.year, date.month, date.day);
    return parsed.year == date.year &&
        parsed.month == date.month &&
        parsed.day == date.day;
  }
}
