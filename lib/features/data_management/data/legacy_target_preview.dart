import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/app_clock.dart';
import '../domain/legacy_interpretation.dart';
import '../domain/legacy_note_parser.dart';
import '../domain/legacy_source_review.dart';
import 'backup_restore_service.dart';

enum LegacyTargetMode { preserve, replace }

/// A potential match, not a decision to merge or replace anything.
class LegacyTargetConflict {
  const LegacyTargetConflict({
    required this.lineNumber,
    required this.date,
    required this.kind,
    required this.targetId,
    this.otherLineNumber,
  });
  final int lineNumber;
  final String? date;
  final String kind;
  final String? targetId;
  final int? otherLineNumber;
}

/// This snapshot is informational and is never import authorization.
class LegacyTargetPreview {
  LegacyTargetPreview._(
    this.mode,
    this.localDate,
    Map<String, int> counts,
    List<LegacyInterpretedLine> entries,
    List<LegacyTargetConflict> conflicts,
    this.token,
  ) : tableRowCounts = Map.unmodifiable(counts),
      entries = List.unmodifiable(entries),
      conflicts = List.unmodifiable(conflicts);
  final LegacyTargetMode mode;
  final String localDate;
  final Map<String, int> tableRowCounts;

  /// All lines in source order, including blanks and explicit zero observations.
  final List<LegacyInterpretedLine> entries;
  final List<LegacyTargetConflict> conflicts;
  final String token;

  /// Import effects, wallet selection, derived data and collision resolution
  /// cannot be determined until an importer and explicit policies exist.
  String get impact => 'unknown';
}

class LegacyTargetPreviewService {
  const LegacyTargetPreviewService(this._db, this._clock);
  final AppDatabase _db;
  final AppClock _clock;

  Future<LegacyTargetPreview> preview({
    required LegacyInterpretation interpretation,
    required LegacySourceDecisions sourceDecisions,
    required LegacyInterpretationChoices choices,
    required LegacyTargetMode mode,
  }) async {
    if (!interpretation.isResolved) {
      throw StateError('Interpretation is unresolved');
    }
    // Recreate the interpretation so public model constructors cannot bypass
    // review or attach choices that differ from the displayed source.
    final text = interpretation.lines
        .map((e) => e.reviewed.source.sourceLine)
        .join('\n');
    final parsed = const LegacyNoteParser().parse(text);
    final review = const LegacySourceReviewer().review(parsed, sourceDecisions);
    final rebuilt = const LegacyInterpreter().interpret(review, choices);
    final lines = interpretation.lines.map(_line).toList();
    if (!review.isResolved ||
        !rebuilt.isResolved ||
        jsonEncode(lines) != jsonEncode(rebuilt.lines.map(_line).toList())) {
      throw StateError(
        'Interpretation does not match resolved source and choices',
      );
    }
    // Retain reconstructed immutable maps rather than caller-owned recovery maps.
    return _db.transaction(() async {
      final now = _clock.now().toLocal();
      final day = LegacyDate(now.year, now.month, now.day).iso;
      final schemaRows = await _db
          .customSelect(
            "SELECT type, name, tbl_name, sql FROM sqlite_master "
            "WHERE name NOT LIKE 'sqlite_%'",
          )
          .get();
      final schema = schemaRows.map((r) => _row(r.data)).toList()..sort();
      final names =
          schemaRows
              .where((r) => r.data['type'] == 'table')
              .map((r) => r.data['name'] as String)
              .toList()
            ..sort();
      final tables = <String, List<Map<String, Object?>>>{};
      final counts = <String, int>{};
      final canonical = <String, List<String>>{};
      for (final name in names) {
        final quoted = name.replaceAll('"', '""');
        final result = await _db.customSelect('SELECT * FROM "$quoted"').get();
        final rows = result
            .map((r) => Map<String, Object?>.from(r.data))
            .toList();
        if (const {
          'habit_versions',
          'habit_occurrences',
          'habit_checklist_occurrences',
          'habit_avoidance_occurrences',
          'habit_typed_occurrences',
        }.contains(name)) {
          tables[name] = rows;
        }
        counts[name] = rows.length;
        canonical[name] = rows.map(_row).toList()..sort();
      }
      if (!counts.keys.toSet().containsAll(BackupRestoreService.backupTables)) {
        throw StateError('Target database is missing backup tables');
      }
      final conflicts = <LegacyTargetConflict>[];
      final sourceDays = <String, List<int>>{};
      final namedDays = <String, List<(int, String)>>{};
      for (final entry in rebuilt.lines) {
        final source = entry.reviewed.source;
        if (source is! LegacySymbolLine) continue;
        final date = entry.reviewed.date?.iso;
        final key = jsonEncode([source.symbol, date]);
        for (final other in sourceDays[key] ?? <int>[]) {
          conflicts.add(
            LegacyTargetConflict(
              lineNumber: source.lineNumber,
              date: date,
              kind: 'duplicateSourceDay',
              targetId: null,
              otherLineNumber: other,
            ),
          );
        }
        (sourceDays[key] ??= []).add(source.lineNumber);
        final nameKey = jsonEncode([entry.habit!.name, date]);
        for (final other in namedDays[nameKey] ?? <(int, String)>[]) {
          if (other.$2 != source.symbol) {
            conflicts.add(
              LegacyTargetConflict(
                lineNumber: source.lineNumber,
                date: date,
                kind: 'duplicateProposedNameDay',
                targetId: null,
                otherLineNumber: other.$1,
              ),
            );
          }
        }
        (namedDays[nameKey] ??= []).add((source.lineNumber, source.symbol));
        for (final version in tables['habit_versions']!) {
          if (version['name'] != entry.habit!.name) continue;
          final id = version['habit_id'] as String;
          conflicts.add(
            LegacyTargetConflict(
              lineNumber: source.lineNumber,
              date: date,
              kind: 'habitName',
              targetId: id,
            ),
          );
          for (final table in const [
            'habit_occurrences',
            'habit_checklist_occurrences',
            'habit_avoidance_occurrences',
            'habit_typed_occurrences',
          ]) {
            for (final occurrence in tables[table]!) {
              if (occurrence['habit_id'] == id &&
                  occurrence['local_date'] == date) {
                conflicts.add(
                  LegacyTargetConflict(
                    lineNumber: source.lineNumber,
                    date: date,
                    kind: 'habitDay:$table',
                    targetId: occurrence['id'] as String,
                  ),
                );
              }
            }
          }
        }
      }
      // A wallet is not selected by the interpretation: no name match can be
      // inferred from an income/expense label.
      conflicts.sort(
        (a, b) =>
            jsonEncode([
              a.lineNumber,
              a.date,
              a.kind,
              a.targetId,
              a.otherLineNumber,
            ]).compareTo(
              jsonEncode([
                b.lineNumber,
                b.date,
                b.kind,
                b.targetId,
                b.otherLineNumber,
              ]),
            ),
      );
      final payload = jsonEncode([
        'legacy-target-preview-v1',
        mode.name,
        day,
        lines,
        _sourceChoices(sourceDecisions),
        _choices(choices),
        schema,
        canonical,
      ]);
      final digest = await Sha256().hash(utf8.encode(payload));
      final token = digest.bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final end = _clock.now().toLocal();
      if (LegacyDate(end.year, end.month, end.day).iso != day) {
        throw StateError('Local day changed during preview');
      }
      return LegacyTargetPreview._(
        mode,
        day,
        counts,
        rebuilt.lines,
        conflicts,
        token,
      );
    });
  }

  /// Re-snapshots the target and choices. This is not an authorization or lock.
  Future<bool> isStillCurrent({
    required LegacyTargetPreview previous,
    required LegacyInterpretation interpretation,
    required LegacySourceDecisions sourceDecisions,
    required LegacyInterpretationChoices choices,
    required LegacyTargetMode mode,
  }) async {
    final current = await preview(
      interpretation: interpretation,
      sourceDecisions: sourceDecisions,
      choices: choices,
      mode: mode,
    );
    return previous.token == current.token;
  }
}

String _row(Map<String, Object?> row) {
  final keys = row.keys.toList()..sort();
  return jsonEncode([
    for (final key in keys) [key, _sqlValue(row[key])],
  ]);
}

Object? _sqlValue(Object? value) {
  if (value is Uint8List || value is List<int>) {
    return ['blob', base64Encode(value as List<int>)];
  }
  if (value == null || value is String || value is int || value is double) {
    return value;
  }
  throw StateError('Unsupported SQLite value type');
}

Object _habit(LegacyHabitInterpretation h) => [
  h.name,
  h.tracking.name,
  h.startDate.iso,
  h.isPrivate,
  h.counterTarget,
  h.counterUnit,
  h.avoidanceMaximum,
  h.checklistItems,
];
Object _line(LegacyInterpretedLine entry) {
  final s = entry.reviewed.source;
  Object? details;
  if (s is LegacyHeading) details = [s.date?.iso, s.weekday];
  if (s is LegacySymbolLine) {
    details = [
      s.symbol,
      [
        for (final m in s.markers) [m.raw, m.kind.name, m.integer?.toString()],
      ],
    ];
  }
  if (s is LegacyMoneyLine) {
    details = [s.label, s.kind.name, s.rawValue, s.amount?.toString()];
  }
  if (s is LegacyMetadataLine) details = [s.key, s.value];
  final recoveryKeys = entry.recoveries.keys.toList()..sort();
  final type = switch (s) {
    LegacyHeading() => 'heading',
    LegacySymbolLine() => 'symbol',
    LegacyMoneyLine() => 'money',
    LegacyMetadataLine() => 'metadata',
    LegacyBlankLine() => 'blank',
    LegacyUnrecognizedLine() => 'unrecognized',
  };
  return [
    type,
    s.lineNumber,
    s.sourceLine,
    s.headingLineNumber,
    details,
    entry.reviewed.date?.iso,
    entry.reviewed.amount?.toString(),
    entry.habit == null ? null : _habit(entry.habit!),
    entry.counterQuantity?.toString(),
    entry.moneyKind?.name,
    [
      for (final k in recoveryKeys)
        [
          k,
          entry.recoveries[k]!.date.iso,
          entry.recoveries[k]!.quantity?.toString(),
        ],
    ],
  ];
}

Object _sourceChoices(LegacySourceDecisions c) {
  final dates = c.headingDates.keys.toList()..sort();
  final amounts = c.moneyAmounts.keys.toList()..sort();
  final acknowledged = c.acknowledgedWeekdayMismatches.toList()..sort();
  return [
    [
      for (final k in dates) [k, c.headingDates[k]!.iso],
    ],
    [
      for (final k in amounts) [k, c.moneyAmounts[k]!.toString()],
    ],
    acknowledged,
  ];
}

Object _choices(LegacyInterpretationChoices c) {
  final habits = c.habits.keys.toList()..sort();
  final quantities = c.counterQuantities.keys.toList()..sort();
  final recoveries = c.recoveries.keys.toList()
    ..sort((a, b) {
      final first = a.$1.compareTo(b.$1);
      return first != 0 ? first : a.$2.compareTo(b.$2);
    });
  final kinds = c.moneyKinds.keys.toList()
    ..sort((a, b) => a.index.compareTo(b.index));
  return [
    c.markerMeaningsConfirmed,
    [
      for (final k in habits) [k, _habit(c.habits[k]!)],
    ],
    [
      for (final k in quantities) [k, c.counterQuantities[k]!.toString()],
    ],
    [
      for (final k in recoveries)
        [
          k.$1,
          k.$2,
          c.recoveries[k]!.date.iso,
          c.recoveries[k]!.quantity?.toString(),
        ],
    ],
    [
      for (final k in kinds) [k.name, c.moneyKinds[k]!.name],
    ],
  ];
}
