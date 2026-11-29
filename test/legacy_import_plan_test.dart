import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/legacy_import_plan_preview.dart';
import 'package:hibi/features/data_management/data/legacy_plan_compiler.dart';
import 'package:hibi/features/data_management/data/legacy_target_preview.dart';
import 'package:hibi/features/data_management/domain/legacy_import_plan.dart';
import 'package:hibi/features/data_management/domain/legacy_interpretation.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';
import 'package:hibi/features/data_management/domain/legacy_source_review.dart';
import 'package:hibi/features/habits/domain/habit_metadata.dart';

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime(2025, 1, 5, 12);
}

void main() {
  test('plans zero, missing, checklist recovery, repeated incidents and money without writing', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final parsed = const LegacyNoteParser().parse(
      '2025-01-02\nR [ 0 ]\nC [ ✅ | ⭕ ]\nA [ ❌ ❌ ]\nincome: 40\nexpense: 0\n2025-01-03\nR [ ]',
    );
    final decisions = LegacySourceDecisions();
    final review = const LegacySourceReviewer().review(parsed, decisions);
    final choices = LegacyInterpretationChoices(
      markerMeaningsConfirmed: true,
      habits: {
        'R': LegacyHabitInterpretation(
          name: 'Read',
          tracking: LegacyTracking.counter,
          startDate: const LegacyDate(2025, 1, 1),
          isPrivate: false,
          counterTarget: 5,
          counterUnit: 'pages',
        ),
        'C': LegacyHabitInterpretation(
          name: 'List',
          tracking: LegacyTracking.checklist,
          startDate: const LegacyDate(2025, 1, 1),
          isPrivate: false,
          checklistItems: ['First', 'Second'],
        ),
        'A': LegacyHabitInterpretation(
          name: 'Avoid',
          tracking: LegacyTracking.avoidance,
          startDate: const LegacyDate(2025, 1, 1),
          isPrivate: true,
          avoidanceMaximum: 0,
        ),
      },
      counterQuantities: {},
      recoveries: {
        (3, 1): const LegacyRecoveryChoice(date: LegacyDate(2025, 1, 3)),
      },
      moneyKinds: {
        LegacyMoneyKind.income: LegacyMoneyKind.income,
        LegacyMoneyKind.expense: LegacyMoneyKind.expense,
      },
    );
    final interpretation = const LegacyInterpreter().interpret(review, choices);
    final settings = LegacyImportPlanOptions(
      habits: {
        for (final symbol in ['R', 'C', 'A'])
          symbol: LegacyHabitOptions(
            category: 'Test',
            priority: HabitPriority.normal,
            recoveryEnabled: symbol == 'C',
            includeInScore: true,
            includeInStreak: true,
            includeInRewards: false,
            dailyScheduleConfirmed: true,
          ),
      },
      wallet: LegacyWalletOptions(
        name: 'Test',
        openingDate: const LegacyDate(2025, 1, 1),
        openingBalanceIdr: BigInt.from(100),
        incomeCategory: 'Income',
      ),
      backupChoice: LegacyBackupChoice.encryptedBackup,
    );
    final before =
        (await db.customSelect('SELECT total_changes() AS n').getSingle())
            .read<int>('n');
    final preview = await LegacyImportPlanPreviewer(db, _Clock()).preview(
      interpretation: interpretation,
      sourceDecisions: decisions,
      choices: choices,
      mode: LegacyTargetMode.preserve,
      options: settings,
    );
    final planned = const LegacyPlanCompiler().compile(preview);
    final zero = planned[0] as LegacyPlannedCounter;
    expect(zero.disposition, LegacyCounterDisposition.observedZero);
    expect(zero.quantity, BigInt.zero);
    final checklist = planned[1] as LegacyPlannedChecklist;
    expect(
      checklist.items[0].disposition,
      LegacyChecklistDisposition.completed,
    );
    expect(
      checklist.items[1].disposition,
      LegacyChecklistDisposition.recovered,
    );
    expect(checklist.items[1].recoveryDate!.iso, '2025-01-03');
    final avoidance = planned[2] as LegacyPlannedAvoidance;
    expect(avoidance.disposition, LegacyAvoidanceDisposition.failed);
    expect(avoidance.incidentCount, 2);
    expect((planned[3] as LegacyPlannedMoney).amountIdr, BigInt.from(40));
    final zeroMoney = planned[4] as LegacyPlannedMoney;
    expect(zeroMoney.isZeroObservation, isTrue);
    expect(zeroMoney.category, isNull);
    final missing = planned[5] as LegacyPlannedCounter;
    expect(missing.disposition, LegacyCounterDisposition.missing);
    expect(missing.quantity, isNull);
    expect(
      (await db.customSelect('SELECT total_changes() AS n').getSingle())
          .read<int>('n'),
      before,
    );
  });
}
