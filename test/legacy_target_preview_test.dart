import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/backup_restore_service.dart';
import 'package:hibi/features/data_management/data/legacy_target_preview.dart';
import 'package:hibi/features/data_management/domain/legacy_interpretation.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';
import 'package:hibi/features/data_management/domain/legacy_source_review.dart';

class _Clock implements AppClock {
  DateTime current = DateTime(2025, 1, 5, 12);
  @override
  DateTime now() => current;
}

void main() {
  final decisions = LegacySourceDecisions();
  LegacyInterpretationChoices choices({String name = 'Synthetic habit'}) =>
      LegacyInterpretationChoices(
        markerMeaningsConfirmed: true,
        habits: {
          for (final symbol in ['R', 'S'])
            symbol: LegacyHabitInterpretation(
              name: name,
              tracking: LegacyTracking.counter,
              startDate: const LegacyDate(2025, 1, 1),
              isPrivate: true,
              counterTarget: 5,
              counterUnit: 'units',
            ),
        },
        counterQuantities: {},
        recoveries: {},
        moneyKinds: {LegacyMoneyKind.outcome: LegacyMoneyKind.expense},
      );
  LegacyInterpretation interpret(LegacyInterpretationChoices c) {
    final parsed = const LegacyNoteParser().parse(
      '2025-01-03\nR [0]\nS [0]\noutcome: 0',
    );
    final review = const LegacySourceReviewer().review(parsed, decisions);
    return const LegacyInterpreter().interpret(review, c);
  }

  test(
    'read-only snapshot preserves conflicting mappings and explicit zeros',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = _Clock();
      final service = LegacyTargetPreviewService(db, clock);
      final c = choices();
      final source = interpret(c);
      expect(source.isResolved, isTrue);
      final initialChanges =
          (await db.customSelect('SELECT total_changes() AS count').getSingle())
              .read<int>('count');
      final before = await service.preview(
        interpretation: source,
        sourceDecisions: decisions,
        choices: c,
        mode: LegacyTargetMode.preserve,
      );
      final after = await service.preview(
        interpretation: source,
        sourceDecisions: decisions,
        choices: c,
        mode: LegacyTargetMode.preserve,
      );
      expect(before.token, after.token);
      expect(before.tableRowCounts, after.tableRowCounts);
      expect(
        before.tableRowCounts.keys,
        containsAll(BackupRestoreService.backupTables),
      );
      expect(before.tableRowCounts, contains('backup_history'));
      expect(before.entries.length, 4);
      expect(before.entries[1].counterQuantity, BigInt.zero);
      expect(before.entries[2].counterQuantity, BigInt.zero);
      expect(before.entries[3].reviewed.amount, BigInt.zero);
      expect(
        before.conflicts
            .where((c) => c.kind == 'duplicateProposedNameDay')
            .single
            .otherLineNumber,
        2,
      );
      expect(before.impact, 'unknown');
      expect(
        await service.isStillCurrent(
          previous: before,
          interpretation: source,
          sourceDecisions: decisions,
          choices: c,
          mode: LegacyTargetMode.preserve,
        ),
        isTrue,
      );
      final finalChanges =
          (await db.customSelect('SELECT total_changes() AS count').getSingle())
              .read<int>('count');
      expect(finalChanges, initialChanges);
    },
  );

  test(
    'choice, mode, all target tables and local day affect freshness',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = _Clock();
      final service = LegacyTargetPreviewService(db, clock);
      final c = choices();
      final source = interpret(c);
      final original = await service.preview(
        interpretation: source,
        sourceDecisions: decisions,
        choices: c,
        mode: LegacyTargetMode.replace,
      );
      final changed = choices(name: 'Different synthetic habit');
      final alternative = await service.preview(
        interpretation: interpret(changed),
        sourceDecisions: decisions,
        choices: changed,
        mode: LegacyTargetMode.replace,
      );
      expect(alternative.token, isNot(original.token));
      expect(
        await service.isStillCurrent(
          previous: original,
          interpretation: source,
          sourceDecisions: decisions,
          choices: c,
          mode: LegacyTargetMode.preserve,
        ),
        isFalse,
      );
      await db.customStatement(
        "INSERT INTO backup_history (id, operation, format, is_encrypted, occurred_at_utc_us) VALUES ('synthetic', 'backup', 'test', 1, 1)",
      );
      expect(
        await service.isStillCurrent(
          previous: original,
          interpretation: source,
          sourceDecisions: decisions,
          choices: c,
          mode: LegacyTargetMode.replace,
        ),
        isFalse,
      );
      final fresh = await service.preview(
        interpretation: source,
        sourceDecisions: decisions,
        choices: c,
        mode: LegacyTargetMode.replace,
      );
      await db.setSetting('synthetic', 'changed');
      expect(
        await service.isStillCurrent(
          previous: fresh,
          interpretation: source,
          sourceDecisions: decisions,
          choices: c,
          mode: LegacyTargetMode.replace,
        ),
        isFalse,
      );
      await db.customStatement(
        "INSERT INTO finance_wallets (id, name, opening_balance_idr, opening_date, is_archived, created_at_utc_us) VALUES ('test-wallet', 'Test', 0, '2025-01-01', 0, 1)",
      );
      final beforeZero = await service.preview(
        interpretation: source,
        sourceDecisions: decisions,
        choices: c,
        mode: LegacyTargetMode.replace,
      );
      await db.customStatement(
        "INSERT INTO legacy_zero_money_observations VALUES ('test-zero', 'test-wallet', 'expense', '2025-01-03', 1)",
      );
      expect(
        await service.isStillCurrent(
          previous: beforeZero,
          interpretation: source,
          sourceDecisions: decisions,
          choices: c,
          mode: LegacyTargetMode.replace,
        ),
        isFalse,
      );
      final latest = await service.preview(
        interpretation: source,
        sourceDecisions: decisions,
        choices: c,
        mode: LegacyTargetMode.replace,
      );
      clock.current = DateTime(2025, 1, 6, 0);
      expect(
        await service.isStillCurrent(
          previous: latest,
          interpretation: source,
          sourceDecisions: decisions,
          choices: c,
          mode: LegacyTargetMode.replace,
        ),
        isFalse,
      );
    },
  );

  test(
    'reports existing name and day matches without modifying records',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement("INSERT INTO habits VALUES ('synthetic-h', 1)");
      await db.customStatement(
        "INSERT INTO habit_versions (id, habit_id, name, effective_start, created_at_utc_us, revision) VALUES ('synthetic-v', 'synthetic-h', 'Synthetic habit', '2025-01-01', 1, 1)",
      );
      await db.customStatement(
        "INSERT INTO habit_counter_targets (habit_version_id, target_count, unit) VALUES ('synthetic-v', 5, 'units')",
      );
      await db.customStatement(
        "INSERT INTO habit_occurrences (id, habit_id, habit_version_id, local_date, target_count, unit) VALUES ('synthetic-o', 'synthetic-h', 'synthetic-v', '2025-01-03', 5, 'units')",
      );
      final service = LegacyTargetPreviewService(db, _Clock());
      final c = choices();
      final result = await service.preview(
        interpretation: interpret(c),
        sourceDecisions: decisions,
        choices: c,
        mode: LegacyTargetMode.replace,
      );
      expect(result.tableRowCounts['habits'], 1);
      expect(result.tableRowCounts['habit_occurrences'], 1);
      expect(result.conflicts.where((c) => c.kind == 'habitName').length, 2);
      expect(
        result.conflicts
            .where((c) => c.kind == 'habitDay:habit_occurrences')
            .length,
        2,
      );
      expect(
        (await db.customSelect('SELECT * FROM habit_occurrences').get()).length,
        1,
      );
      expect(
        await service.isStillCurrent(
          previous: result,
          interpretation: interpret(c),
          sourceDecisions: decisions,
          choices: c,
          mode: LegacyTargetMode.replace,
        ),
        isTrue,
      );
    },
  );

  test('rejects unresolved or mismatched choices', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final service = LegacyTargetPreviewService(db, _Clock());
    final c = choices();
    await expectLater(
      service.preview(
        interpretation: interpret(c),
        sourceDecisions: decisions,
        choices: choices(name: 'Other'),
        mode: LegacyTargetMode.preserve,
      ),
      throwsStateError,
    );
    await expectLater(
      service.preview(
        interpretation: LegacyInterpretation([], [
          const LegacyInterpretationIssue(
            LegacyInterpretationIssueKind.sourceUnresolved,
            0,
          ),
        ]),
        sourceDecisions: decisions,
        choices: c,
        mode: LegacyTargetMode.preserve,
      ),
      throwsStateError,
    );
  });
}
