import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/habits/data/boolean_duration_habit_store.dart';
import 'package:hibi/features/habits/data/counter_habit_writer.dart';
import 'package:hibi/features/habits/data/counter_today_action_service.dart';
import 'package:hibi/features/habits/data/habit_metadata_store.dart';
import 'package:hibi/features/habits/domain/boolean_duration_habit.dart';
import 'package:hibi/features/habits/domain/counter_target.dart';
import 'package:hibi/features/habits/domain/habit_metadata.dart';
import 'package:hibi/features/habits/domain/habit_schedule.dart';
import 'package:hibi/features/habits/presentation/today_habit_insights.dart';
import 'package:hibi/features/habits/presentation/today_habit_roster.dart';

class FixedClock implements AppClock {
  @override
  DateTime now() => DateTime(2026, 11, 26, 12);
}

class MutableClock implements AppClock {
  DateTime current = DateTime(2026, 11, 24, 10);
  @override
  DateTime now() => current;
}

void main() {
  testWidgets(
    'roster hides private data and never writes occurrences on load',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = FixedClock();
      for (final private in [false, true]) {
        final suffix = private ? 'private' : 'public';
        await CounterHabitWriter(db, clock).create(
          habitId: 'h_$suffix',
          versionId: 'v_$suffix',
          auditId: 'a_$suffix',
          lifecycleEventId: 'l_$suffix',
          name: private ? 'Sensitive name' : 'Walk',
          effectiveDate: DateTime(2026, 11, 26),
          target: CounterTarget(count: 5, unit: 'steps'),
          schedule: DailySchedule(start: LocalDate(2026, 11, 26)),
        );
        await HabitMetadataStore(db).insert(
          'v_$suffix',
          HabitMetadata(category: 'Health', isPrivate: private),
        );
      }
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            appClockProvider.overrideWithValue(clock),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TodayHabitRoster(date: LocalDate(2026, 11, 26)),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Walk'), findsOneWidget);
      expect(find.text('Sensitive name'), findsNothing);
      expect(find.text('2026-11-26 · No score data'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.text('Some habits are still pending.'), findsOneWidget);
      expect(find.byIcon(Icons.local_fire_department), findsOneWidget);
      expect(find.text('Walk: Pending'), findsOneWidget);
      expect(
        find.text('Walk: No completed streak yet · today pending'),
        findsOneWidget,
      );
      expect(
        (await db
                .customSelect('SELECT COUNT(*) AS n FROM habit_occurrences')
                .getSingle())
            .read<int>('n'),
        0,
      );
      await tester.tap(find.text('Show private habits'));
      await tester.pumpAndSettle();
      expect(find.text('Sensitive name'), findsOneWidget);
      expect(
        (await db
                .customSelect('SELECT COUNT(*) AS n FROM habit_occurrences')
                .getSingle())
            .read<int>('n'),
        0,
      );
      await tester.ensureVisible(find.text('Walk'));
      await tester.tap(find.text('Walk'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Habit options'));
      await tester.tap(find.text('Habit options'));
      await tester.pumpAndSettle();
      expect(find.text('Pause, archive or delete'), findsOneWidget);
      expect(find.text('Versions, corrections and history'), findsOneWidget);
      await tester.ensureVisible(
        find.text('Versions, corrections and history'),
      );
      await tester.tap(find.text('Versions, corrections and history'));
      await tester.pumpAndSettle();
      expect(find.text('View history & audit'), findsOneWidget);
    },
  );

  testWidgets(
    'unconfigured legacy habit remains unknown without creating data',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement("INSERT INTO habits VALUES ('legacy', 1)");
      await db.customStatement(
        "INSERT INTO habit_versions VALUES ('v_legacy', 'legacy', 'Legacy', '2026-01-01', NULL, 1, 1)",
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            appClockProvider.overrideWithValue(FixedClock()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TodayHabitRoster(date: LocalDate(2026, 11, 26)),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Legacy'), findsNothing);
      await tester.tap(find.text('Show private habits'));
      await tester.pumpAndSettle();
      expect(find.text('Legacy'), findsOneWidget);
      await tester.ensureVisible(find.text('Legacy'));
      await tester.tap(find.text('Legacy'));
      await tester.pumpAndSettle();
      expect(
        find.text('Finish setting up this habit to see its status.'),
        findsOneWidget,
      );
      expect(
        (await db
                .customSelect('SELECT COUNT(*) AS n FROM habit_occurrences')
                .getSingle())
            .read<int>('n'),
        0,
      );
    },
  );

  testWidgets('saving another habit preserves an active timer', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = FixedClock();
    final start = LocalDate(2026, 11, 26);
    await CounterHabitWriter(db, clock).create(
      habitId: 'counter',
      versionId: 'counter_v',
      auditId: 'counter_a',
      lifecycleEventId: 'counter_l',
      name: 'Counter',
      effectiveDate: DateTime(2026, 11, 26),
      target: CounterTarget(count: 5, unit: 'times'),
      schedule: DailySchedule(start: start),
    );
    await HabitMetadataStore(db)
        .insert('counter_v', HabitMetadata(category: 'Health'));
    await BooleanDurationHabitService(db, clock).createDuration(
      habitId: 'duration',
      versionId: 'duration_v',
      lifecycleEventId: 'duration_l',
      name: 'Duration',
      effectiveDate: DateTime(2026, 11, 26),
      target: DurationTarget(targetSeconds: 10),
      schedule: DailySchedule(start: start),
      metadata: HabitMetadata(category: 'Health'),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          appClockProvider.overrideWithValue(clock),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: TodayHabitRoster(date: start)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Duration'));
    await tester.tap(find.text('Duration'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Start timer'));
    await tester.tap(find.text('Start timer'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Counter'));
    await tester.tap(find.text('Counter'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(TextField, 'Amount to add'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Amount to add'),
      '1',
    );
    await tester.ensureVisible(find.text('Add progress'));
    await tester.tap(find.text('Add progress'));
    await tester.pumpAndSettle();
    expect(find.text('Stop and save timer'), findsOneWidget);
  });

  for (final unclassified in [false, true]) {
    testWidgets(
      'insights respect historical ${unclassified ? 'unknown' : 'private'} boundaries',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final clock = MutableClock();
        final writer = CounterHabitWriter(db, clock);
        final target = CounterTarget(count: 10, unit: 'pages');
        final public = HabitMetadata(category: 'Reading');
        await writer.create(
          habitId: 'reading',
          versionId: 'v1',
          auditId: 'a1',
          lifecycleEventId: 'l1',
          name: 'Reading',
          effectiveDate: DateTime(2026, 11, 24),
          target: target,
          schedule: DailySchedule(start: LocalDate(2026, 11, 24)),
        );
        await HabitMetadataStore(db).insert('v1', public);
        await writer.scheduleVersion(
          habitId: 'reading',
          versionId: 'v2',
          auditId: 'a2',
          name: 'Secret version',
          effectiveDate: DateTime(2026, 11, 25),
          target: target,
          schedule: DailySchedule(start: LocalDate(2026, 11, 25)),
          metadata: unclassified
              ? null
              : HabitMetadata(category: 'Reading', isPrivate: true),
        );
        await writer.scheduleVersion(
          habitId: 'reading',
          versionId: 'v3',
          auditId: 'a3',
          name: 'Reading',
          effectiveDate: DateTime(2026, 11, 26),
          target: target,
          schedule: DailySchedule(start: LocalDate(2026, 11, 26)),
          metadata: public,
        );
        final actions = CounterTodayActionService(db, clock);
        for (var day = 24; day <= 26; day++) {
          clock.current = DateTime(2026, 11, day, 10);
          await actions.recordTodayProgress(
            habitId: 'reading',
            occurrenceId: 'o$day',
            eventId: 'e$day',
            quantity: 10,
          );
        }
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(db),
              appClockProvider.overrideWithValue(clock),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: TodayHabitRoster(date: LocalDate(2026, 11, 26)),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('2026-11-26 · 100%'), findsOneWidget);
        expect(find.text('Reading: 1 scheduled completions'), findsOneWidget);
        final bar = tester.widget<LinearProgressIndicator>(
          find.descendant(
            of: find.byType(TodayHabitInsights),
            matching: find.byType(LinearProgressIndicator),
          ),
        );
        expect(bar.value, 1);
        expect(find.byType(ActionChip), findsNothing);
        expect(find.textContaining('Secret version'), findsNothing);
        await tester.ensureVisible(find.text('Show private habits'));
        await tester.tap(find.text('Show private habits'));
        await tester.pumpAndSettle();
        expect(find.text('Reading: 3 scheduled completions'), findsOneWidget);
        expect(find.text('2026-11-26 · 100%'), findsOneWidget);
        expect(find.textContaining('Secret version'), findsNothing);
        await tester.ensureVisible(find.text('Show private habits'));
        await tester.tap(find.text('Show private habits'));
        await tester.pump();
        expect(find.textContaining('Secret version'), findsNothing);
        await tester.pumpAndSettle();
        expect(find.text('Reading: 1 scheduled completions'), findsOneWidget);
      },
    );
  }
  testWidgets('today progress reflects recorded score and pending habits', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = FixedClock();
    for (final name in ['Reading', 'Walking']) {
      await CounterHabitWriter(db, clock).create(
        habitId: name,
        versionId: 'v$name',
        auditId: 'a$name',
        lifecycleEventId: 'l$name',
        name: name,
        effectiveDate: DateTime(2026, 11, 26),
        target: CounterTarget(count: 10, unit: 'units'),
        schedule: DailySchedule(start: LocalDate(2026, 11, 26)),
      );
      await HabitMetadataStore(db)
          .insert('v$name', HabitMetadata(category: 'Health'));
    }
    await CounterTodayActionService(db, clock).recordTodayProgress(
      habitId: 'Reading',
      occurrenceId: 'reading-occurrence',
      eventId: 'reading-event',
      quantity: 5,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          appClockProvider.overrideWithValue(clock),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TodayHabitInsights(
                date: LocalDate(2026, 11, 26),
                includePrivate: false,
                revision: 0,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2026-11-26 · 50%'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.5,
    );
    expect(find.text('Reading: Partial'), findsOneWidget);
    expect(find.text('Walking: Pending'), findsOneWidget);
    expect(
      find.text('Some habits are still pending; this score is partial.'),
      findsOneWidget,
    );
  });

  testWidgets('insights stay usable at 320px with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: TodayHabitInsights(
                date: LocalDate(2026, 11, 26),
                includePrivate: false,
                revision: 0,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2026-11-26 · No score data'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
