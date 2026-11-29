import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/legacy_import_plan_preview.dart';
import 'package:hibi/features/data_management/data/legacy_target_preview.dart';
import 'package:hibi/features/data_management/domain/legacy_interpretation.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';
import 'package:hibi/features/data_management/domain/legacy_source_review.dart';
import 'package:hibi/features/finance/data/finance_service.dart';
import 'package:hibi/features/finance/domain/finance_models.dart';
import 'package:hibi/features/habits/domain/habit_metadata.dart';
import 'package:hibi/features/habits/domain/habit_schedule.dart';

class _Clock implements AppClock {
  DateTime value = DateTime(2025, 1, 5, 12);
  @override
  DateTime now() => value;
}

void main() {
  final decisions = LegacySourceDecisions();
  final choices = LegacyInterpretationChoices(
    markerMeaningsConfirmed: true,
    habits: {
      'R': LegacyHabitInterpretation(
        name: 'Reading',
        tracking: LegacyTracking.counter,
        startDate: const LegacyDate(2025, 1, 1),
        isPrivate: true,
        counterTarget: 5,
        counterUnit: 'pages',
      ),
    },
    counterQuantities: {2: BigInt.zero},
    recoveries: {
      (2, 0): LegacyRecoveryChoice(
        date: const LegacyDate(2025, 1, 3),
        quantity: BigInt.from(5),
      ),
    },
    moneyKinds: {
      LegacyMoneyKind.income: LegacyMoneyKind.income,
      LegacyMoneyKind.expense: LegacyMoneyKind.expense,
    },
  );
  LegacyInterpretation interpretation([
    String source = '2025-01-02\nR [ ⭕ ]\nincome: 40\nexpense: 30\nexpense: 0',
  ]) {
    final parsed = const LegacyNoteParser().parse(source);
    return const LegacyInterpreter().interpret(
      const LegacySourceReviewer().review(parsed, decisions),
      choices,
    );
  }

  LegacyImportPlanOptions options({
    int opening = 100,
    bool recovery = true,
    String? expenseCategory = 'Meals',
    LegacyBackupChoice backup = LegacyBackupChoice.encryptedBackup,
  }) => LegacyImportPlanOptions(
    habits: {
      'R': LegacyHabitOptions(
        category: 'Learning',
        priority: HabitPriority.normal,
        recoveryEnabled: recovery,
        includeInScore: true,
        includeInStreak: true,
        includeInRewards: false,
        dailyScheduleConfirmed: true,
      ),
    },
    wallet: LegacyWalletOptions(
      name: 'Test wallet',
      openingDate: const LegacyDate(2025, 1, 1),
      openingBalanceIdr: BigInt.from(opening),
      incomeCategory: 'Income',
      expenseCategory: expenseCategory,
    ),
    backupChoice: backup,
  );

  test(
    'preview totals and wallet conflict without changing the target',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = _Clock();
      await FinanceService(db, clock).createWallet(
        id: 'existing',
        auditId: 'audit',
        name: 'test wallet',
        openingBalanceIdr: 7,
        openingDate: LocalDate(2025, 1, 1),
      );
      await FinanceService(db, clock).createCategory(
        id: 'existing-category',
        auditId: 'category-audit',
        name: 'meals',
        kind: FinanceCategoryKind.expense,
      );
      final changes =
          (await db.customSelect('SELECT total_changes() AS n').getSingle())
              .read<int>('n');
      final service = LegacyImportPlanPreviewer(db, clock);
      final result = await service.preview(
        interpretation: interpretation(),
        sourceDecisions: decisions,
        choices: choices,
        mode: LegacyTargetMode.preserve,
        options: options(),
      );
      expect(result.incomeIdr, BigInt.from(40));
      expect(result.expenseIdr, BigInt.from(30));
      expect(result.proposedWalletBalanceIdr, BigInt.from(110));
      expect(result.matchingWalletIds, ['existing']);
      expect(result.matchingCategoryIds['expense'], ['existing-category']);
      expect(result.target.entries[1].habit!.isPrivate, isTrue);
      expect(result.target.entries.last.reviewed.amount, BigInt.zero);
      expect(result.downstreamImpact, 'unknown');
      expect(
        (await db.customSelect('SELECT total_changes() AS n').getSingle())
            .read<int>('n'),
        changes,
      );
      final changed = await service.preview(
        interpretation: interpretation(),
        sourceDecisions: decisions,
        choices: choices,
        mode: LegacyTargetMode.preserve,
        options: options(opening: 101),
      );
      expect(changed.token, isNot(result.token));
      final skippedBackup = await service.preview(
        interpretation: interpretation(),
        sourceDecisions: decisions,
        choices: choices,
        mode: LegacyTargetMode.preserve,
        options: options(
          backup: LegacyBackupChoice.skipWithExplicitAcknowledgement,
        ),
      );
      expect(skippedBackup.token, isNot(result.token));
      expect(
        await service.isStillCurrent(
          previous: result,
          interpretation: interpretation(),
          sourceDecisions: decisions,
          choices: choices,
          mode: LegacyTargetMode.preserve,
          options: options(),
        ),
        isTrue,
      );
      await db.setSetting('test-key', 'changed');
      expect(
        await service.isStillCurrent(
          previous: result,
          interpretation: interpretation(),
          sourceDecisions: decisions,
          choices: choices,
          mode: LegacyTargetMode.preserve,
          options: options(),
        ),
        isFalse,
      );
    },
  );

  test('rejects missing recovery permission, category and overflow', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final service = LegacyImportPlanPreviewer(db, _Clock());
    Future<LegacyImportPlanPreview> run(
      LegacyInterpretation source,
      LegacyImportPlanOptions settings,
    ) => service.preview(
      interpretation: source,
      sourceDecisions: decisions,
      choices: choices,
      mode: LegacyTargetMode.preserve,
      options: settings,
    );
    await expectLater(
      run(interpretation(), options(recovery: false)),
      throwsStateError,
    );
    await expectLater(
      run(interpretation(), options(expenseCategory: null)),
      throwsStateError,
    );
    final zeroOnly = await run(
      interpretation('2025-01-02\nR [ ⭕ ]\nexpense: 0'),
      options(expenseCategory: null),
    );
    expect(zeroOnly.expenseIdr, BigInt.zero);
    expect(zeroOnly.target.entries.last.reviewed.amount, BigInt.zero);
    await expectLater(
      run(
        interpretation('2025-01-02\nR [ ⭕ ]\nincome: 9223372036854775807'),
        options(opening: 1),
      ),
      throwsStateError,
    );
  });
}
