import 'legacy_note_parser.dart';
import 'legacy_source_review.dart';

/// Explicit interpretation chosen by the owner, not an inferred habit type.
enum LegacyTracking { counter, checklist, avoidance }

enum LegacyInterpretationIssueKind {
  sourceUnresolved,
  markerMeaningUnconfirmed,
  unmappedSymbol,
  invalidDecision,
  invalidMapping,
  unsupportedMarkers,
  missingQuantity,
  invalidQuantity,
  inconsistentQuantity,
  missingRecovery,
  invalidRecovery,
  unmappedMoney,
}

class LegacyInterpretationIssue {
  const LegacyInterpretationIssue(this.kind, this.lineNumber);
  final LegacyInterpretationIssueKind kind;
  final int lineNumber;
}

/// Target names and checklist positions are supplied explicitly by the owner.
class LegacyHabitInterpretation {
  LegacyHabitInterpretation({
    required this.name,
    required this.tracking,
    required this.startDate,
    required this.isPrivate,
    this.counterTarget,
    this.counterUnit,
    this.avoidanceMaximum,
    List<String> checklistItems = const [],
  }) : checklistItems = List.unmodifiable(checklistItems);

  final String name;
  final LegacyTracking tracking;
  final LegacyDate startDate;
  final bool isPrivate;
  final int? counterTarget;
  final String? counterUnit;
  final int? avoidanceMaximum;
  final List<String> checklistItems;
}

/// A recovered marker needs a date, and a counter also needs its exact amount.
class LegacyRecoveryChoice {
  const LegacyRecoveryChoice({required this.date, this.quantity});
  final LegacyDate date;
  final BigInt? quantity;
}

/// Item index is zero for counters, otherwise the explicitly chosen checklist
/// position. These keys identify source markers, never database records.
typedef LegacyMarkerRef = (int lineNumber, int itemIndex);

class LegacyInterpretationChoices {
  LegacyInterpretationChoices({
    required this.markerMeaningsConfirmed,
    required Map<String, LegacyHabitInterpretation> habits,
    required Map<int, BigInt> counterQuantities,
    required Map<LegacyMarkerRef, LegacyRecoveryChoice> recoveries,
    required Map<LegacyMoneyKind, LegacyMoneyKind> moneyKinds,
  }) : habits = Map.unmodifiable(habits),
       counterQuantities = Map.unmodifiable(counterQuantities),
       recoveries = Map.unmodifiable(recoveries),
       moneyKinds = Map.unmodifiable(moneyKinds);

  final bool markerMeaningsConfirmed;
  final Map<String, LegacyHabitInterpretation> habits;

  /// Exact original-day quantity for symbolic counter entries.
  final Map<int, BigInt> counterQuantities;
  final Map<LegacyMarkerRef, LegacyRecoveryChoice> recoveries;

  /// Explicitly maps each source label to income or expense.
  final Map<LegacyMoneyKind, LegacyMoneyKind> moneyKinds;
}

/// A source-backed interpretation, not a target-state preview or a write.
class LegacyInterpretedLine {
  const LegacyInterpretedLine({
    required this.reviewed,
    this.habit,
    this.counterQuantity,
    this.moneyKind,
    this.recoveries = const {},
  });
  final LegacyReviewedLine reviewed;
  final LegacyHabitInterpretation? habit;
  final BigInt? counterQuantity;
  final LegacyMoneyKind? moneyKind;
  final Map<int, LegacyRecoveryChoice> recoveries;
}

class LegacyInterpretation {
  LegacyInterpretation(
    List<LegacyInterpretedLine> lines,
    List<LegacyInterpretationIssue> issues,
  ) : lines = List.unmodifiable(lines),
      issues = List.unmodifiable(issues);
  final List<LegacyInterpretedLine> lines;
  final List<LegacyInterpretationIssue> issues;
  bool get isResolved => issues.isEmpty;
}

/// Resolves source meanings only. It does not inspect or change a database.
class LegacyInterpreter {
  const LegacyInterpreter();

  LegacyInterpretation interpret(
    LegacySourceReview review,
    LegacyInterpretationChoices choices,
  ) {
    final lines = <LegacyInterpretedLine>[];
    final issues = <LegacyInterpretationIssue>[];
    final usedQuantities = <int>{};
    final usedRecoveries = <LegacyMarkerRef>{};
    void issue(LegacyInterpretationIssueKind kind, int line) =>
        issues.add(LegacyInterpretationIssue(kind, line));
    if (!review.isResolved) {
      issue(LegacyInterpretationIssueKind.sourceUnresolved, 0);
    }
    if (!choices.markerMeaningsConfirmed) {
      issue(LegacyInterpretationIssueKind.markerMeaningUnconfirmed, 0);
    }
    final max = BigInt.parse('9223372036854775807');
    bool validAmount(BigInt value) => value >= BigInt.zero && value <= max;
    for (final reviewed in review.lines) {
      final source = reviewed.source;
      if (source is LegacyMoneyLine) {
        final kind = choices.moneyKinds[source.kind];
        if (kind != LegacyMoneyKind.income && kind != LegacyMoneyKind.expense) {
          issue(LegacyInterpretationIssueKind.unmappedMoney, source.lineNumber);
        }
        lines.add(LegacyInterpretedLine(reviewed: reviewed, moneyKind: kind));
        continue;
      }
      if (source is! LegacySymbolLine) {
        lines.add(LegacyInterpretedLine(reviewed: reviewed));
        continue;
      }
      final habit = choices.habits[source.symbol];
      if (habit == null) {
        issue(LegacyInterpretationIssueKind.unmappedSymbol, source.lineNumber);
        lines.add(LegacyInterpretedLine(reviewed: reviewed));
        continue;
      }
      final date = reviewed.date;
      final start = habit.startDate;
      if (habit.name.trim().isEmpty ||
          !_validDate(start) ||
          date == null ||
          start.iso.compareTo(date.iso) > 0 ||
          (habit.tracking == LegacyTracking.counter &&
              (habit.counterTarget == null ||
                  habit.counterTarget! <= 0 ||
                  habit.counterUnit == null ||
                  habit.counterUnit!.trim().isEmpty)) ||
          (habit.tracking == LegacyTracking.checklist &&
              (habit.checklistItems.isEmpty ||
                  habit.checklistItems.any((item) => item.trim().isEmpty) ||
                  habit.checklistItems.toSet().length !=
                      habit.checklistItems.length)) ||
          (habit.tracking == LegacyTracking.avoidance &&
              (habit.avoidanceMaximum == null ||
                  habit.avoidanceMaximum! < 0))) {
        issue(LegacyInterpretationIssueKind.invalidMapping, source.lineNumber);
      }
      BigInt? quantity;
      final recoveries = <int, LegacyRecoveryChoice>{};
      if ((habit.tracking == LegacyTracking.counter &&
              source.markers.length != 1) ||
          (habit.tracking == LegacyTracking.checklist &&
              source.markers.length != habit.checklistItems.length)) {
        issue(
          LegacyInterpretationIssueKind.unsupportedMarkers,
          source.lineNumber,
        );
      }
      for (var index = 0; index < source.markers.length; index++) {
        final marker = source.markers[index];
        if (marker.kind == LegacyMarkerKind.unknown ||
            (habit.tracking != LegacyTracking.counter &&
                marker.kind == LegacyMarkerKind.integer) ||
            (habit.tracking == LegacyTracking.avoidance &&
                marker.kind == LegacyMarkerKind.recovered)) {
          issue(
            LegacyInterpretationIssueKind.unsupportedMarkers,
            source.lineNumber,
          );
        }
        if (habit.tracking == LegacyTracking.counter &&
            index == 0 &&
            marker.kind != LegacyMarkerKind.blank) {
          if (marker.kind != LegacyMarkerKind.integer) {
            usedQuantities.add(source.lineNumber);
          }
          quantity = marker.kind == LegacyMarkerKind.integer
              ? marker.integer
              : choices.counterQuantities[source.lineNumber];
          if (quantity == null) {
            issue(
              LegacyInterpretationIssueKind.missingQuantity,
              source.lineNumber,
            );
          } else if (!validAmount(quantity)) {
            issue(
              LegacyInterpretationIssueKind.invalidQuantity,
              source.lineNumber,
            );
          }
          if (quantity != null &&
              habit.counterTarget != null &&
              habit.counterTarget! > 0) {
            final target = BigInt.from(habit.counterTarget!);
            if ((marker.kind == LegacyMarkerKind.success &&
                    quantity < target) ||
                ((marker.kind == LegacyMarkerKind.failure ||
                        marker.kind == LegacyMarkerKind.recovered) &&
                    quantity >= target)) {
              issue(
                LegacyInterpretationIssueKind.inconsistentQuantity,
                source.lineNumber,
              );
            }
          }
        }
        if (marker.kind == LegacyMarkerKind.recovered) {
          usedRecoveries.add((source.lineNumber, index));
          final recovery = choices.recoveries[(source.lineNumber, index)];
          if (recovery == null) {
            issue(
              LegacyInterpretationIssueKind.missingRecovery,
              source.lineNumber,
            );
          } else {
            recoveries[index] = recovery;
            if (!_validDate(recovery.date) ||
                date == null ||
                recovery.date.iso.compareTo(date.iso) <= 0 ||
                (habit.tracking == LegacyTracking.counter &&
                    (recovery.quantity == null ||
                        !validAmount(recovery.quantity!) ||
                        recovery.quantity == BigInt.zero))) {
              issue(
                LegacyInterpretationIssueKind.invalidRecovery,
                source.lineNumber,
              );
            }
            if (habit.tracking == LegacyTracking.checklist &&
                recovery.quantity != null) {
              issue(
                LegacyInterpretationIssueKind.invalidRecovery,
                source.lineNumber,
              );
            }
            if (habit.tracking == LegacyTracking.counter &&
                quantity != null &&
                recovery.quantity != null &&
                habit.counterTarget != null &&
                quantity + recovery.quantity! !=
                    BigInt.from(habit.counterTarget!)) {
              issue(
                LegacyInterpretationIssueKind.inconsistentQuantity,
                source.lineNumber,
              );
            }
          }
        }
      }
      if (habit.tracking == LegacyTracking.avoidance &&
          source.markers.length > 1 &&
          source.markers.any(
            (marker) => marker.kind != LegacyMarkerKind.failure,
          )) {
        issue(
          LegacyInterpretationIssueKind.unsupportedMarkers,
          source.lineNumber,
        );
      }
      if (habit.tracking == LegacyTracking.avoidance &&
          habit.avoidanceMaximum != null &&
          source.markers.isNotEmpty &&
          source.markers.every(
            (marker) => marker.kind == LegacyMarkerKind.failure,
          ) &&
          source.markers.length <= habit.avoidanceMaximum!) {
        issue(
          LegacyInterpretationIssueKind.inconsistentQuantity,
          source.lineNumber,
        );
      }
      lines.add(
        LegacyInterpretedLine(
          reviewed: reviewed,
          habit: habit,
          counterQuantity: quantity,
          recoveries: Map.unmodifiable(recoveries),
        ),
      );
    }
    for (final line in choices.counterQuantities.keys) {
      if (!usedQuantities.contains(line)) {
        issue(LegacyInterpretationIssueKind.invalidDecision, line);
      }
    }
    for (final marker in choices.recoveries.keys) {
      if (!usedRecoveries.contains(marker)) {
        issue(LegacyInterpretationIssueKind.invalidDecision, marker.$1);
      }
    }
    return LegacyInterpretation(lines, issues);
  }

  bool _validDate(LegacyDate date) {
    if (date.year < 1 ||
        date.year > 9999 ||
        date.month < 1 ||
        date.month > 12 ||
        date.day < 1) {
      return false;
    }
    final actual = DateTime.utc(date.year, date.month, date.day);
    return actual.year == date.year &&
        actual.month == date.month &&
        actual.day == date.day;
  }
}
