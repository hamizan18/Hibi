import '../domain/legacy_import_plan.dart';
import '../domain/legacy_interpretation.dart';
import '../domain/legacy_note_parser.dart';
import 'legacy_import_plan_preview.dart';

/// Converts only an already validated, read-only plan preview into explicit
/// source-backed entries. A later writer must still revalidate the target token
/// in its transaction and must not treat this result as confirmation.
class LegacyPlanCompiler {
  const LegacyPlanCompiler();

  List<LegacyPlannedEntry> compile(LegacyImportPlanPreview preview) {
    final output = <LegacyPlannedEntry>[];
    for (final entry in preview.target.entries) {
      final source = entry.reviewed.source;
      if (source is LegacyMoneyLine) {
        final amount = entry.reviewed.amount!;
        final kind = entry.moneyKind!;
        final wallet = preview.options.wallet!;
        final category = amount == BigInt.zero
            ? null
            : kind == LegacyMoneyKind.income
            ? wallet.incomeCategory
            : wallet.expenseCategory;
        output.add(
          LegacyPlannedMoney(
            lineNumber: source.lineNumber,
            date: entry.reviewed.date!,
            kind: kind,
            amountIdr: amount,
            category: category?.trim(),
          ),
        );
        continue;
      }
      if (source is! LegacySymbolLine) continue;
      final habit = entry.habit!;
      final date = entry.reviewed.date!;
      switch (habit.tracking) {
        case LegacyTracking.counter:
          final marker = source.markers.single;
          final disposition = switch (marker.kind) {
            LegacyMarkerKind.blank => LegacyCounterDisposition.missing,
            LegacyMarkerKind.integer
                when entry.counterQuantity == BigInt.zero =>
              LegacyCounterDisposition.observedZero,
            LegacyMarkerKind.integer => LegacyCounterDisposition.progress,
            LegacyMarkerKind.success => LegacyCounterDisposition.completed,
            LegacyMarkerKind.failure => LegacyCounterDisposition.failed,
            LegacyMarkerKind.recovered => LegacyCounterDisposition.recovered,
            LegacyMarkerKind.unknown => throw StateError('Unresolved marker'),
          };
          output.add(
            LegacyPlannedCounter(
              lineNumber: source.lineNumber,
              date: date,
              symbol: source.symbol,
              disposition: disposition,
              quantity: entry.counterQuantity,
              recovery: entry.recoveries[0],
            ),
          );
        case LegacyTracking.checklist:
          final items = <LegacyPlannedChecklistItem>[];
          for (var index = 0; index < source.markers.length; index++) {
            final disposition = switch (source.markers[index].kind) {
              LegacyMarkerKind.blank => LegacyChecklistDisposition.missing,
              LegacyMarkerKind.success => LegacyChecklistDisposition.completed,
              LegacyMarkerKind.failure => LegacyChecklistDisposition.failed,
              LegacyMarkerKind.recovered =>
                LegacyChecklistDisposition.recovered,
              LegacyMarkerKind.integer || LegacyMarkerKind.unknown =>
                throw StateError('Unresolved checklist marker'),
            };
            items.add(
              LegacyPlannedChecklistItem(
                label: habit.checklistItems[index],
                disposition: disposition,
                recoveryDate: entry.recoveries[index]?.date,
              ),
            );
          }
          output.add(
            LegacyPlannedChecklist(
              lineNumber: source.lineNumber,
              date: date,
              symbol: source.symbol,
              items: items,
            ),
          );
        case LegacyTracking.avoidance:
          final first = source.markers.first;
          final disposition = switch (first.kind) {
            LegacyMarkerKind.blank => LegacyAvoidanceDisposition.missing,
            LegacyMarkerKind.success => LegacyAvoidanceDisposition.confirmed,
            LegacyMarkerKind.failure => LegacyAvoidanceDisposition.failed,
            LegacyMarkerKind.recovered ||
            LegacyMarkerKind.integer ||
            LegacyMarkerKind.unknown => throw StateError(
              'Unresolved avoidance marker',
            ),
          };
          output.add(
            LegacyPlannedAvoidance(
              lineNumber: source.lineNumber,
              date: date,
              symbol: source.symbol,
              disposition: disposition,
              incidentCount: disposition == LegacyAvoidanceDisposition.failed
                  ? source.markers.length
                  : 0,
            ),
          );
      }
    }
    return List.unmodifiable(output);
  }
}
