import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/habits/data/counter_audit_reader.dart';
import 'package:hibi/features/habits/data/counter_correction_preview.dart';
import 'package:hibi/features/habits/data/counter_correction_writer.dart';
import 'package:hibi/features/habits/data/counter_habit_writer.dart';
import 'package:hibi/features/habits/data/counter_occurrence_store.dart';
import 'package:hibi/features/habits/data/unified_habit_registry.dart';
import 'package:hibi/features/habits/domain/counter_target.dart';
import 'package:hibi/features/habits/domain/habit_schedule.dart';
import 'package:hibi/features/habits/presentation/counter_audit_history_sheet.dart';
import 'package:hibi/features/habits/presentation/counter_today_card.dart';

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime(2026, 11, 26, 12);
}

void main() {
  final date = LocalDate(2026, 11, 26);
  final recordedAt = DateTime.utc(2026, 11, 28, 15, 42);
  late AppDatabase db;
  late _Clock clock;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    clock = _Clock();
    await CounterHabitWriter(db, clock).create(
      habitId: 'h',
      versionId: 'v',
      auditId: 'a',
      lifecycleEventId: 'l',
      name: 'Reading',
      effectiveDate: DateTime(2026, 11, 26),
      target: CounterTarget(count: 10, unit: 'pages'),
      schedule: DailySchedule(start: date),
    );
    await CounterOccurrenceStore(db)
        .getOrCreate(habitId: 'h', date: date, occurrenceId: 'o');
    await db.customStatement(
      'INSERT INTO habit_counter_zero_observations (occurrence_id, recorded_at_utc_us, is_imported_date_only) VALUES (?, ?, 1)',
      ['o', recordedAt.microsecondsSinceEpoch],
    );
  });
  tearDown(() => db.close());

  testWidgets('recorded zero is visible and later progress displays normally', (
    tester,
  ) async {
    final habit = (await UnifiedHabitRegistryReader(db).readAll(asOfDate: date))
        .single;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          appClockProvider.overrideWithValue(clock),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CounterTodayCard(
                habit: habit,
                date: date,
                onChanged: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Recorded 0'), findsOneWidget);
    expect(find.text('Not started'), findsNothing);
    expect(
      tester
          .widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, 'Add progress'),
          )
          .onPressed,
      isNotNull,
    );
    await tester.enterText(find.byType(TextField), '2');
    await tester.tap(find.text('Add progress'));
    await tester.pumpAndSettle();
    expect(find.text('In progress'), findsOneWidget);
    expect(find.text('Progress: 2 / 10 pages'), findsOneWidget);
    expect(find.text('Recorded 0'), findsNothing);
    expect(
      (await CounterAuditReader(db).readForHabit('h')).zeroObservations,
      hasLength(1),
    );
  });

  testWidgets(
    'history labels the import recording instant, not activity time',
    (tester) async {
      final trail = await CounterAuditReader(db).readForHabit('h');
      expect(trail.eventAudits, isEmpty);
      expect(trail.zeroObservations.single.recordedAtUtc, recordedAt);
      expect(trail.zeroObservations.single.isImportedDateOnly, isTrue);
      final habit = (await UnifiedHabitRegistryReader(
        db,
      ).readAll(asOfDate: date)).single;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            appClockProvider.overrideWithValue(clock),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: CounterAuditHistorySheet(
                habit: habit,
                date: date,
                showPrivateHistory: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('2026-11-26: Recorded 0'), findsOneWidget);
      expect(
        find.textContaining(
          'imported date-only; recorded at 2026-11-28T15:42:00.000Z',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('activity time'), findsNothing);
    },
  );

  test(
    'correction binds and preserves zero provenance in source preimage',
    () async {
      const proposal = CounterTargetCorrectionProposal(
        habitId: 'h',
        versionId: 'v',
        proposedTargetCount: 12,
        proposedUnit: 'pages',
      );
      final previewer = CounterCorrectionPreviewer(db, clock);
      final preview = await previewer.preview(proposal);
      final source =
          (jsonDecode(preview.snapshotSignature)['occurrences'] as List).single;
      expect(source['zero_observation'], {
        'recorded_at_utc_us': recordedAt.microsecondsSinceEpoch,
        'is_imported_date_only': 1,
      });
      expect(source['events'], isEmpty);
      expect(await previewer.isStale(preview), isFalse);
      await CounterCorrectionWriter(
        db,
        clock,
      ).commit(correctionAuditId: 'c', confirmedPreview: preview);
      final audit = (await CounterCorrectionWriter(
        db,
        clock,
      ).readAuditsForHabit('h')).single;
      final saved = (audit.beforeSnapshot['source_occurrences'] as List).single;
      expect(saved['zero_observation'], source['zero_observation']);

      const nextProposal = CounterTargetCorrectionProposal(
        habitId: 'h',
        versionId: 'v',
        proposedTargetCount: 15,
        proposedUnit: 'pages',
      );
      final next = await previewer.preview(nextProposal);
      await db.customStatement(
        'DELETE FROM habit_counter_zero_observations WHERE occurrence_id = ?',
        ['o'],
      );
      expect(await previewer.isStale(next), isTrue);
    },
  );
}
