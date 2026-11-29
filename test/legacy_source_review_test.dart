import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';
import 'package:hibi/features/data_management/domain/legacy_source_review.dart';

void main() {
  const parser = LegacyNoteParser();
  const reviewer = LegacySourceReviewer();

  test(
    'requires explicit duplicate-date, weekday and grouped-money decisions',
    () {
      final parsed = parser.parse('''2025年01月03日(金)
X [ ✅ ]
2025年01月03日(金)
X [  ]
outcome: Rp12.000''');
      final initial = reviewer.review(parsed, LegacySourceDecisions());
      expect(initial.isResolved, isFalse);
      expect(
        initial.issues.map((i) => i.kind),
        containsAll([
          LegacyReviewIssueKind.duplicateDate,
          LegacyReviewIssueKind.unresolvedMoney,
        ]),
      );
      final review = reviewer.review(
        parsed,
        LegacySourceDecisions(
          headingDates: {3: const LegacyDate(2025, 1, 4)},
          moneyAmounts: {5: BigInt.from(12000)},
          acknowledgedWeekdayMismatches: {3},
        ),
      );
      expect(review.issues, isEmpty);
      expect(review.lines[1].date!.iso, '2025-01-03');
      expect(review.lines[3].date!.iso, '2025-01-04');
      expect(
        (review.lines[3].source as LegacySymbolLine).markers.single.kind,
        LegacyMarkerKind.blank,
      );
      expect(review.lines.last.amount, BigInt.from(12000));
    },
  );

  test('a date correction does not silently excuse a mismatched weekday', () {
    final parsed = parser.parse('2025-01-03(金)\nX [ ✅ ]');
    final review = reviewer.review(
      parsed,
      LegacySourceDecisions(headingDates: {1: const LegacyDate(2025, 1, 4)}),
    );
    expect(
      review.issues.map((i) => i.kind),
      contains(LegacyReviewIssueKind.weekdayMismatch),
    );
  });

  test(
    'zero remains explicit and invalid or out-of-range amounts are rejected',
    () {
      final parsed = parser.parse(
        '2025-01-03\noutcome: Rp0\nincome: -1\noutcome: 9223372036854775808',
      );
      final review = reviewer.review(parsed, LegacySourceDecisions());
      expect(review.lines[1].amount, BigInt.zero);
      expect(
        review.issues.where(
          (i) => i.kind == LegacyReviewIssueKind.invalidMoney,
        ),
        hasLength(2),
      );
    },
  );

  test('invalid decisions and duplicate symbol lines stay unresolved', () {
    final parsed = parser.parse('2025-01-03\nX [ ✅ ]\nX [ ❌ ]\nincome: bad');
    final review = reviewer.review(
      parsed,
      LegacySourceDecisions(
        headingDates: {
          1: const LegacyDate(2025, 2, 30),
          99: const LegacyDate(2025, 1, 3),
        },
        moneyAmounts: {4: BigInt.from(7), 100: BigInt.one},
      ),
    );
    expect(
      review.issues.map((i) => i.kind),
      containsAll([
        LegacyReviewIssueKind.invalidDate,
        LegacyReviewIssueKind.invalidDecision,
        LegacyReviewIssueKind.unresolvedSource,
      ]),
    );
    expect(review.lines[1].date, isNull);
    expect(review.isResolved, isFalse);
  });

  test(
    'an unknown money label cannot be repaired by supplying only an amount',
    () {
      final parsed = parser.parse('2025-01-03\nincome 7');
      final review = reviewer.review(
        parsed,
        LegacySourceDecisions(moneyAmounts: {2: BigInt.from(7)}),
      );
      expect(review.isResolved, isFalse);
      expect(
        review.issues.map((issue) => issue.kind),
        contains(LegacyReviewIssueKind.unresolvedSource),
      );
    },
  );
}
