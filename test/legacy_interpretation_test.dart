import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/features/data_management/domain/legacy_interpretation.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';
import 'package:hibi/features/data_management/domain/legacy_source_review.dart';

void main() {
  const parser = LegacyNoteParser();
  const reviewer = LegacySourceReviewer();
  const interpreter = LegacyInterpreter();
  final mapping = LegacyHabitInterpretation(
    name: 'Reading',
    tracking: LegacyTracking.counter,
    startDate: const LegacyDate(2025, 1, 1),
    isPrivate: false,
    counterTarget: 5,
    counterUnit: 'pages',
  );
  final review = reviewer.review(
    parser.parse('2025-01-03\nR [ ⭕ ]\noutcome: 0'),
    LegacySourceDecisions(),
  );

  test('requires exact quantity, recovery and explicit finance mapping', () {
    final result = interpreter.interpret(
      review,
      LegacyInterpretationChoices(
        markerMeaningsConfirmed: true,
        habits: {'R': mapping},
        counterQuantities: {},
        recoveries: {},
        moneyKinds: {},
      ),
    );
    expect(result.isResolved, isFalse);
    expect(
      result.issues.map((issue) => issue.kind),
      containsAll([
        LegacyInterpretationIssueKind.missingQuantity,
        LegacyInterpretationIssueKind.missingRecovery,
        LegacyInterpretationIssueKind.unmappedMoney,
      ]),
    );
  });

  test('keeps an explicit zero and date-only recovery without a write', () {
    final result = interpreter.interpret(
      review,
      LegacyInterpretationChoices(
        markerMeaningsConfirmed: true,
        habits: {'R': mapping},
        counterQuantities: {2: BigInt.zero},
        recoveries: {
          (2, 0): LegacyRecoveryChoice(
            date: const LegacyDate(2025, 1, 4),
            quantity: BigInt.from(5),
          ),
        },
        moneyKinds: {LegacyMoneyKind.outcome: LegacyMoneyKind.expense},
      ),
    );
    expect(result.isResolved, isTrue);
    expect(result.lines[1].counterQuantity, BigInt.zero);
    expect(result.lines[1].recoveries[0]!.date.iso, '2025-01-04');
    expect(result.lines[2].reviewed.amount, BigInt.zero);
    expect(result.lines[2].moneyKind, LegacyMoneyKind.expense);
  });

  test('rejects a recovery that does not match the target', () {
    final result = interpreter.interpret(
      review,
      LegacyInterpretationChoices(
        markerMeaningsConfirmed: true,
        habits: {'R': mapping},
        counterQuantities: {2: BigInt.zero},
        recoveries: {
          (2, 0): LegacyRecoveryChoice(
            date: const LegacyDate(2025, 1, 4),
            quantity: BigInt.one,
          ),
        },
        moneyKinds: {LegacyMoneyKind.outcome: LegacyMoneyKind.expense},
      ),
    );
    expect(result.isResolved, isFalse);
    expect(
      result.issues.map((issue) => issue.kind),
      contains(LegacyInterpretationIssueKind.inconsistentQuantity),
    );
  });

  test('rejects decisions that do not identify a matching marker', () {
    final result = interpreter.interpret(
      review,
      LegacyInterpretationChoices(
        markerMeaningsConfirmed: true,
        habits: {'R': mapping},
        counterQuantities: {2: BigInt.zero, 99: BigInt.one},
        recoveries: {
          (2, 0): LegacyRecoveryChoice(
            date: const LegacyDate(2025, 1, 4),
            quantity: BigInt.from(5),
          ),
          (99, 0): const LegacyRecoveryChoice(date: LegacyDate(2025, 1, 4)),
        },
        moneyKinds: {LegacyMoneyKind.outcome: LegacyMoneyKind.expense},
      ),
    );
    expect(
      result.issues.where(
        (issue) => issue.kind == LegacyInterpretationIssueKind.invalidDecision,
      ),
      hasLength(2),
    );
    expect(result.isResolved, isFalse);
  });

  test(
    'keeps checklist positions and repeated avoidance incidents distinct',
    () {
      final source = reviewer.review(
        parser.parse('2025-01-03\nC [ ✅ | ⭕ ]\nA [ ❌ ❌ ]'),
        LegacySourceDecisions(),
      );
      final result = interpreter.interpret(
        source,
        LegacyInterpretationChoices(
          markerMeaningsConfirmed: true,
          habits: {
            'C': LegacyHabitInterpretation(
              name: 'Checklist',
              tracking: LegacyTracking.checklist,
              startDate: const LegacyDate(2025, 1, 1),
              isPrivate: false,
              checklistItems: ['First', 'Second'],
            ),
            'A': LegacyHabitInterpretation(
              name: 'Avoidance',
              tracking: LegacyTracking.avoidance,
              startDate: const LegacyDate(2025, 1, 1),
              isPrivate: true,
              avoidanceMaximum: 0,
            ),
          },
          counterQuantities: {},
          recoveries: {
            (2, 1): const LegacyRecoveryChoice(date: LegacyDate(2025, 1, 4)),
          },
          moneyKinds: {},
        ),
      );
      expect(result.isResolved, isTrue);
      expect(result.lines[1].recoveries.keys, [1]);
      final avoidance = result.lines[2].reviewed.source as LegacySymbolLine;
      expect(avoidance.markers.map((marker) => marker.kind), [
        LegacyMarkerKind.failure,
        LegacyMarkerKind.failure,
      ]);
    },
  );

  test('avoidance maximum must be explicit and agree with a failure', () {
    final source = reviewer.review(
      parser.parse('2025-01-03\nA [ ❌ ]'),
      LegacySourceDecisions(),
    );
    LegacyInterpretation withMaximum(int? maximum) => interpreter.interpret(
      source,
      LegacyInterpretationChoices(
        markerMeaningsConfirmed: true,
        habits: {
          'A': LegacyHabitInterpretation(
            name: 'Avoidance',
            tracking: LegacyTracking.avoidance,
            startDate: const LegacyDate(2025, 1, 1),
            isPrivate: true,
            avoidanceMaximum: maximum,
          ),
        },
        counterQuantities: {},
        recoveries: {},
        moneyKinds: {},
      ),
    );
    expect(
      withMaximum(null).issues.map((issue) => issue.kind),
      contains(LegacyInterpretationIssueKind.invalidMapping),
    );
    expect(
      withMaximum(1).issues.map((issue) => issue.kind),
      contains(LegacyInterpretationIssueKind.inconsistentQuantity),
    );
    expect(withMaximum(0).isResolved, isTrue);
  });

  test('checklist recovery does not silently discard a quantity', () {
    final source = reviewer.review(
      parser.parse('2025-01-03\nC [ ⭕ ]'),
      LegacySourceDecisions(),
    );
    final result = interpreter.interpret(
      source,
      LegacyInterpretationChoices(
        markerMeaningsConfirmed: true,
        habits: {
          'C': LegacyHabitInterpretation(
            name: 'Checklist',
            tracking: LegacyTracking.checklist,
            startDate: const LegacyDate(2025, 1, 1),
            isPrivate: false,
            checklistItems: ['First'],
          ),
        },
        counterQuantities: {},
        recoveries: {
          (2, 0): LegacyRecoveryChoice(
            date: const LegacyDate(2025, 1, 4),
            quantity: BigInt.one,
          ),
        },
        moneyKinds: {},
      ),
    );
    expect(
      result.issues.map((issue) => issue.kind),
      contains(LegacyInterpretationIssueKind.invalidRecovery),
    );
  });
}
