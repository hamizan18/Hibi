import 'legacy_interpretation.dart';
import 'legacy_note_parser.dart';

enum LegacyCounterDisposition {
  missing,
  observedZero,
  progress,
  completed,
  failed,
  recovered,
}

enum LegacyChecklistDisposition { missing, completed, failed, recovered }

enum LegacyAvoidanceDisposition { missing, confirmed, failed }

/// Source-backed proposals are not database writes or import authorization.
sealed class LegacyPlannedEntry {
  const LegacyPlannedEntry({required this.lineNumber, required this.date});
  final int lineNumber;
  final LegacyDate date;
}

class LegacyPlannedCounter extends LegacyPlannedEntry {
  const LegacyPlannedCounter({
    required super.lineNumber,
    required super.date,
    required this.symbol,
    required this.disposition,
    required this.quantity,
    required this.recovery,
  });
  final String symbol;
  final LegacyCounterDisposition disposition;
  final BigInt? quantity;
  final LegacyRecoveryChoice? recovery;
}

class LegacyPlannedChecklistItem {
  const LegacyPlannedChecklistItem({
    required this.label,
    required this.disposition,
    this.recoveryDate,
  });
  final String label;
  final LegacyChecklistDisposition disposition;
  final LegacyDate? recoveryDate;
}

class LegacyPlannedChecklist extends LegacyPlannedEntry {
  LegacyPlannedChecklist({
    required super.lineNumber,
    required super.date,
    required this.symbol,
    required List<LegacyPlannedChecklistItem> items,
  }) : items = List.unmodifiable(items);
  final String symbol;
  final List<LegacyPlannedChecklistItem> items;
}

class LegacyPlannedAvoidance extends LegacyPlannedEntry {
  const LegacyPlannedAvoidance({
    required super.lineNumber,
    required super.date,
    required this.symbol,
    required this.disposition,
    required this.incidentCount,
  });
  final String symbol;
  final LegacyAvoidanceDisposition disposition;
  final int incidentCount;
}

class LegacyPlannedMoney extends LegacyPlannedEntry {
  const LegacyPlannedMoney({
    required super.lineNumber,
    required super.date,
    required this.kind,
    required this.amountIdr,
    required this.category,
  });
  final LegacyMoneyKind kind;
  final BigInt amountIdr;

  /// Zero is an observation with no inferred category or transaction.
  final String? category;
  bool get isZeroObservation => amountIdr == BigInt.zero;
}
