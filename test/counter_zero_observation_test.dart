import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/security/privacy_deletion_service.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/backup_restore_service.dart';
import 'package:hibi/features/habits/data/counter_habit_writer.dart';
import 'package:hibi/features/habits/data/counter_occurrence_store.dart';
import 'package:hibi/features/habits/data/counter_progress_reader.dart';
import 'package:hibi/features/habits/data/counter_progress_writer.dart';
import 'package:hibi/features/habits/data/unified_habit_history_reader.dart';
import 'package:hibi/features/habits/domain/counter_progress.dart';
import 'package:hibi/features/habits/domain/counter_target.dart';
import 'package:hibi/features/habits/domain/habit_analytics.dart';
import 'package:hibi/features/habits/domain/habit_schedule.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime.utc(2026, 11, 26, 12, 30);
}

class _V18Database extends AppDatabase {
  _V18Database(super.executor);
  @override
  int get schemaVersion => 18;
}

final _date = LocalDate(2026, 11, 26);

Future<void> _create(AppDatabase db) async {
  await CounterHabitWriter(db, _Clock()).create(
    habitId: 'h',
    versionId: 'v',
    auditId: 'a',
    lifecycleEventId: 'l',
    name: 'Read',
    effectiveDate: DateTime(2026, 11, 26),
    target: CounterTarget(count: 5, unit: 'pages'),
    schedule: DailySchedule(start: _date),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'explicit zero is recorded pending, and later progress is not duplicated',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await _create(db);
      final reader = UnifiedHabitHistoryReader(db);
      Future<UnifiedHabitDayEvaluation> day() async =>
          (await reader.readHabitRange(
            habitId: 'h',
            startInclusive: _date,
            endInclusive: _date,
          )).single;
      expect((await day()).hasOccurrence, isFalse);
      await CounterOccurrenceStore(db)
          .getOrCreate(habitId: 'h', date: _date, occurrenceId: 'o');
      expect((await day()).hasExplicitZero, isFalse);
      final clock = _Clock();
      await db.customStatement(
        'INSERT INTO habit_counter_zero_observations VALUES (?, ?, 1)',
        ['o', clock.now().microsecondsSinceEpoch],
      );
      final zero = await day();
      expect(zero.hasExplicitZero, isTrue);
      expect(zero.status, HabitAnalyticsStatus.pending);
      expect(zero.summaryText, contains('Recorded zero'));
      expect(zero.scoringUnavailable, isTrue);
      final score = DailyWeightedScoreCalculator.calculate(
        date: _date,
        evaluations: [zero],
      );
      expect(score.recordedApplicableCount, 1);
      expect(score.recordingCoveragePercent, 100);
      expect(score.weightedScorePercent, isNull);
      expect(score.unavailableRecordedScoreCount, 1);
      final streak = HabitStreakEvaluator.evaluate(
        habitId: 'h',
        habitName: 'Read',
        asOfDate: _date,
        chronologicalEvaluations: [zero],
      );
      expect(streak.currentStreak, 0);
      expect(streak.isPendingToday, isTrue);
      expect(
        (await db
                .customSelect(
                  'SELECT recorded_at_utc_us FROM habit_counter_zero_observations',
                )
                .getSingle())
            .read<int>('recorded_at_utc_us'),
        clock.now().microsecondsSinceEpoch,
      );
      await CounterProgressWriter(
        db,
        clock,
      ).append(eventId: 'e1', occurrenceId: 'o', quantity: 2);
      await CounterProgressWriter(
        db,
        clock,
      ).append(eventId: 'e2', occurrenceId: 'o', quantity: 1);
      final progress = (await CounterProgressReader(db).find('o'))!.progress;
      expect(progress.hasExplicitZero, isTrue);
      expect(progress.total, 3);
      expect(progress.status, CounterProgressStatus.partial);
      final later = await day();
      expect(later.summaryText, contains('3/5'));
      expect(later.summaryText, isNot(contains('Recorded zero')));
      expect(later.scoringUnavailable, isFalse);
      expect(later.hasExplicitZero, isTrue);
    },
  );

  test('encrypted restore retains provenance and deletion removes zero without orphans', () async {
    final source = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);
    await _create(source);
    await CounterOccurrenceStore(source)
        .getOrCreate(habitId: 'h', date: _date, occurrenceId: 'o');
    final instant = _Clock().now().microsecondsSinceEpoch;
    await source.customStatement(
      'INSERT INTO habit_counter_zero_observations VALUES (?, ?, 1)',
      ['o', instant],
    );
    final backup = await BackupRestoreService(source, _Clock())
        .createEncryptedBackup(
          passphrase: 'synthetic passphrase',
          recordHistory: false,
        );
    await BackupRestoreService(target, _Clock()).restoreFromBackup(
      encryptedEnvelope: backup,
      passphrase: 'synthetic passphrase',
      confirmFullReplace: true,
    );
    final row = await target
        .customSelect('SELECT * FROM habit_counter_zero_observations')
        .getSingle();
    expect(row.read<int>('recorded_at_utc_us'), instant);
    expect(row.read<int>('is_imported_date_only'), 1);
    await PrivacyDeletionService(target, _Clock()).permanentlyDeleteHabit(
      habitId: 'h',
      confirmationPhrase: PrivacyDeletionService.confirmDeleteHabitPhrase,
    );
    expect(
      await target
          .customSelect('SELECT * FROM habit_counter_zero_observations')
          .get(),
      isEmpty,
    );
    expect(
      await target.customSelect('PRAGMA foreign_key_check').get(),
      isEmpty,
    );
  });

  test(
    'v18 migration preserves occurrences and creates no zero observations',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'counter_zero_migration_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/test.sqlite');
      final original = AppDatabase(NativeDatabase(file));
      await _create(original);
      await CounterOccurrenceStore(original)
          .getOrCreate(habitId: 'h', date: _date, occurrenceId: 'o');
      await original.close();
      final raw = sqlite.sqlite3.open(file.path);
      raw.execute('DROP TABLE habit_counter_zero_observations');
      raw.execute('DROP TABLE legacy_habit_import_receipts');
      raw.execute('DROP TABLE legacy_wallet_import_receipts');
      raw.execute('PRAGMA user_version = 18');
      raw.close();
      final legacy = _V18Database(NativeDatabase(file));
      final backup = await BackupRestoreService(legacy, _Clock())
          .createEncryptedBackup(
            passphrase: 'synthetic passphrase',
            recordHistory: false,
          );
      await legacy.close();
      final restored = AppDatabase(NativeDatabase.memory());
      addTearDown(restored.close);
      await BackupRestoreService(restored, _Clock()).restoreFromBackup(
        encryptedEnvelope: backup,
        passphrase: 'synthetic passphrase',
        confirmFullReplace: true,
      );
      expect(
        (await CounterProgressReader(restored).find('o'))!
            .progress
            .hasExplicitZero,
        isFalse,
      );
      final migrated = AppDatabase(NativeDatabase(file));
      addTearDown(migrated.close);
      expect(
        await migrated
            .customSelect('SELECT * FROM habit_counter_zero_observations')
            .get(),
        isEmpty,
      );
      expect(
        (await CounterProgressReader(migrated).find('o'))!
            .progress
            .hasExplicitZero,
        isFalse,
      );
      expect(
        await migrated.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );
}
