import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/backup_restore_service.dart';
import 'package:hibi/features/data_management/data/legacy_import_executor.dart';
import 'package:hibi/features/data_management/data/legacy_import_plan_preview.dart';
import 'package:hibi/features/data_management/data/legacy_target_preview.dart';
import 'package:hibi/features/data_management/domain/legacy_interpretation.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';
import 'package:hibi/features/data_management/domain/legacy_source_review.dart';
import 'package:hibi/features/habits/data/unified_habit_history_reader.dart';
import 'package:hibi/features/habits/domain/habit_analytics.dart';
import 'package:hibi/features/habits/domain/habit_schedule.dart';
import 'package:hibi/features/habits/domain/habit_metadata.dart';

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime(2025, 1, 5, 12);
}

class _Guard implements LegacyNotificationGuard {
  bool fail = false;
  @override
  Future<void> verifyClear() async {
    if (fail) throw StateError('Synthetic platform failure');
  }
}

void main() {
  late AppDatabase db;
  late _Clock clock;
  late _Guard guard;
  late Directory directory;
  final decisions = LegacySourceDecisions();
  final choices = LegacyInterpretationChoices(
    markerMeaningsConfirmed: true,
    habits: {
      'R': LegacyHabitInterpretation(
        name: 'Reading',
        tracking: LegacyTracking.counter,
        startDate: const LegacyDate(2025, 1, 1),
        isPrivate: false,
        counterTarget: 5,
        counterUnit: 'pages',
      ),
      'C': LegacyHabitInterpretation(
        name: 'Steps',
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
    counterQuantities: {2: BigInt.zero, 13: BigInt.from(5), 15: BigInt.zero},
    recoveries: {
      (2, 0): LegacyRecoveryChoice(
        date: const LegacyDate(2025, 1, 3),
        quantity: BigInt.from(5),
      ),
      (3, 1): const LegacyRecoveryChoice(date: LegacyDate(2025, 1, 3)),
    },
    moneyKinds: {
      LegacyMoneyKind.income: LegacyMoneyKind.income,
      LegacyMoneyKind.expense: LegacyMoneyKind.expense,
    },
  );
  final source = const LegacyNoteParser().parse('''2025-01-02
R [ ⭕ ]
C [ ✅ | ⭕ ]
A [ ❌ ❌ ]
income: 40
expense: 30
expense: 0
2025-01-03
R [ 0 ]
C [ ✅ | ✅ ]
A [ ✅ ]
2025-01-04
R [ ✅ ]
2025-01-01
R [ ❌ ]
2025-01-05
R [ ]''');
  final interpretation = const LegacyInterpreter().interpret(
    const LegacySourceReviewer().review(source, decisions),
    choices,
  );
  LegacyImportPlanOptions options(LegacyBackupChoice backup) =>
      LegacyImportPlanOptions(
        habits: {
          for (final symbol in ['R', 'C', 'A'])
            symbol: LegacyHabitOptions(
              category: 'Test',
              priority: HabitPriority.normal,
              recoveryEnabled: symbol != 'A',
              includeInScore: true,
              includeInStreak: true,
              includeInRewards: symbol != 'C',
              dailyScheduleConfirmed: true,
            ),
        },
        wallet: LegacyWalletOptions(
          name: 'Wallet',
          openingDate: const LegacyDate(2025, 1, 1),
          openingBalanceIdr: BigInt.from(100),
          incomeCategory: 'Income',
          expenseCategory: 'Expense',
        ),
        backupChoice: backup,
      );
  Future<LegacyImportPlanPreview> preview(
    LegacyTargetMode mode,
    LegacyImportPlanOptions options,
  ) => LegacyImportPlanPreviewer(db, clock).preview(
    interpretation: interpretation,
    sourceDecisions: decisions,
    choices: choices,
    mode: mode,
    options: options,
  );
  Future<LegacyImportOutcome> execute(
    LegacyTargetMode mode,
    LegacyImportPlanOptions options,
    String token,
    String phrase, {
    String? passphrase,
  }) =>
      LegacyImportExecutor(
        db,
        clock,
        notificationGuard: guard,
        backupDirectory: () async => directory,
      ).execute(
        interpretation: interpretation,
        sourceDecisions: decisions,
        choices: choices,
        mode: mode,
        options: options,
        confirmedPreviewToken: token,
        confirmationPhrase: phrase,
        backupPassphrase: passphrase,
      );
  Future<int> count(String table) async =>
      (await db.customSelect('SELECT COUNT(*) AS n FROM $table').getSingle())
          .read<int>('n');

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    clock = _Clock();
    guard = _Guard();
    directory = await Directory.systemTemp.createTemp('hibi_import_test_');
    await db.setSetting('old', 'keep unless replaced');
    expect(interpretation.isResolved, isTrue);
  });
  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  test(
    'replacement writes exact date-only records and rejects reimport',
    () async {
      final planOptions = options(
        LegacyBackupChoice.skipWithExplicitAcknowledgement,
      );
      final p = await preview(LegacyTargetMode.replace, planOptions);
      final result = await execute(
        LegacyTargetMode.replace,
        planOptions,
        p.token,
        LegacyImportExecutor.confirmReplaceWithoutBackup,
      );
      expect(result.habitCount, 3);
      expect(result.moneyEntryCount, 3);
      expect(result.backupPath, isNull);
      expect(await count('habits'), 3);
      expect(await count('habit_occurrences'), 4);
      expect(await count('habit_counter_zero_observations'), 1);
      expect(await count('habit_counter_recoveries'), 1);
      expect(await count('habit_checklist_item_recoveries'), 1);
      expect(await count('habit_avoidance_incidents'), 2);
      expect(await count('finance_transactions'), 2);
      expect(await count('legacy_zero_money_observations'), 1);
      expect(await count('legacy_habit_import_receipts'), 3);
      expect(await count('legacy_wallet_import_receipts'), 1);
      expect(await count('gamification_xp_ledger'), 2);
      final xp = await db
          .customSelect(
            'SELECT SUM(xp_delta) AS total FROM gamification_xp_ledger',
          )
          .getSingle();
      expect(xp.read<int>('total'), 15);
      expect(await db.getSetting('old'), isNull);
      final zero = await db
          .customSelect('SELECT * FROM habit_counter_zero_observations')
          .getSingle();
      expect(zero.read<int>('is_imported_date_only'), 1);
      expect(
        zero.read<int>('recorded_at_utc_us'),
        clock.now().toUtc().microsecondsSinceEpoch,
      );
      final historical = await UnifiedHabitHistoryReader(db)
          .readDay(date: LocalDate(2025, 1, 2));
      expect(
        historical.singleWhere((e) => e.name == 'Reading').status,
        HabitAnalyticsStatus.recovered,
      );
      expect(
        historical.singleWhere((e) => e.name == 'Avoid').status,
        HabitAnalyticsStatus.failed,
      );
      expect(
        historical.singleWhere((e) => e.name == 'Avoid').isPrivate,
        isTrue,
      );
      final nextDay = await UnifiedHabitHistoryReader(db)
          .readDay(date: LocalDate(2025, 1, 3));
      final recordedZero = nextDay.singleWhere((e) => e.name == 'Reading');
      expect(recordedZero.status, HabitAnalyticsStatus.pending);
      expect(recordedZero.hasExplicitZero, isTrue);
      final firstDay = await UnifiedHabitHistoryReader(db)
          .readDay(date: LocalDate(2025, 1, 1));
      expect(
        firstDay.singleWhere((e) => e.name == 'Reading').status,
        HabitAnalyticsStatus.failed,
      );
      final completedDay = await UnifiedHabitHistoryReader(db)
          .readDay(date: LocalDate(2025, 1, 4));
      expect(
        completedDay.singleWhere((e) => e.name == 'Reading').status,
        HabitAnalyticsStatus.completed,
      );
      final blankDay = await UnifiedHabitHistoryReader(db)
          .readDay(date: LocalDate(2025, 1, 5));
      final blank = blankDay.singleWhere((e) => e.name == 'Reading');
      expect(blank.status, HabitAnalyticsStatus.pending);
      expect(blank.hasOccurrence, isFalse);
      final wallet = await db
          .customSelect('SELECT opening_balance_idr FROM finance_wallets')
          .getSingle();
      expect(wallet.read<int>('opening_balance_idr'), 100);
      final next = await preview(LegacyTargetMode.replace, planOptions);
      await expectLater(
        execute(
          LegacyTargetMode.replace,
          planOptions,
          next.token,
          LegacyImportExecutor.confirmReplaceWithoutBackup,
        ),
        throwsStateError,
      );
      expect(await count('habits'), 3);
      expect(await count('finance_transactions'), 2);
    },
  );

  test(
    'stale preview, wrong phrase, and platform failure never wipe',
    () async {
      final o = options(LegacyBackupChoice.skipWithExplicitAcknowledgement);
      final p = await preview(LegacyTargetMode.replace, o);
      await expectLater(
        execute(LegacyTargetMode.replace, o, p.token, 'wrong'),
        throwsStateError,
      );
      guard.fail = true;
      await expectLater(
        execute(
          LegacyTargetMode.replace,
          o,
          p.token,
          LegacyImportExecutor.confirmReplaceWithoutBackup,
        ),
        throwsStateError,
      );
      guard.fail = false;
      await db.setSetting('new', 'changed');
      await expectLater(
        execute(
          LegacyTargetMode.replace,
          o,
          p.token,
          LegacyImportExecutor.confirmReplaceWithoutBackup,
        ),
        throwsStateError,
      );
      expect(await db.getSetting('old'), 'keep unless replaced');
      expect(await count('habits'), 0);
    },
  );

  test('existing reminder prevents replacement without changes', () async {
    await db.customStatement(
      "INSERT INTO habits (id, created_at_utc_us) VALUES ('old-habit', 1)",
    );
    await db.customStatement(
      "INSERT INTO habit_reminders (id, habit_id, hour, minute, created_at_utc_us, updated_at_utc_us) VALUES ('old-reminder', 'old-habit', 8, 0, 1, 1)",
    );
    final o = options(LegacyBackupChoice.skipWithExplicitAcknowledgement);
    final p = await preview(LegacyTargetMode.replace, o);
    await expectLater(
      execute(
        LegacyTargetMode.replace,
        o,
        p.token,
        LegacyImportExecutor.confirmReplaceWithoutBackup,
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('reminders'),
        ),
      ),
    );
    expect(await db.getSetting('old'), 'keep unless replaced');
    expect(await count('habit_reminders'), 1);
  });

  test('write failure after wipe rolls the entire replacement back', () async {
    await db.customStatement(
      "CREATE TRIGGER synthetic_failure BEFORE INSERT ON habits BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END",
    );
    final o = options(LegacyBackupChoice.skipWithExplicitAcknowledgement);
    final p = await preview(LegacyTargetMode.replace, o);
    await expectLater(
      execute(
        LegacyTargetMode.replace,
        o,
        p.token,
        LegacyImportExecutor.confirmReplaceWithoutBackup,
      ),
      throwsA(anything),
    );
    expect(await db.getSetting('old'), 'keep unless replaced');
    expect(await count('habits'), 0);
  });

  test(
    'preserve creates a verified encrypted snapshot before import',
    () async {
      final o = options(LegacyBackupChoice.encryptedBackup);
      final p = await preview(LegacyTargetMode.preserve, o);
      final result = await execute(
        LegacyTargetMode.preserve,
        o,
        p.token,
        LegacyImportExecutor.confirmPreserve,
        passphrase: 'synthetic passphrase',
      );
      expect(await db.getSetting('old'), 'keep unless replaced');
      final envelope = await File(result.backupPath!).readAsString();
      final backup = await BackupRestoreService(db, clock).previewBackup(
        encryptedEnvelope: envelope,
        passphrase: 'synthetic passphrase',
      );
      expect(backup.tableRowCounts['app_settings'], 1);
      expect(backup.tableRowCounts['habits'], 0);
    },
  );
}
