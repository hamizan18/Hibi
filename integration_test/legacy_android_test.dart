import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/legacy_import_executor.dart';
import 'package:hibi/features/data_management/data/legacy_import_plan_preview.dart';
import 'package:hibi/features/data_management/data/legacy_target_preview.dart';
import 'package:hibi/features/data_management/domain/legacy_interpretation.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';
import 'package:hibi/features/data_management/domain/legacy_source_review.dart';
import 'package:hibi/features/data_management/presentation/legacy_source_review_screen.dart';
import 'package:hibi/features/habits/data/unified_habit_history_reader.dart';
import 'package:hibi/features/habits/domain/habit_analytics.dart';
import 'package:hibi/features/habits/domain/habit_metadata.dart';
import 'package:hibi/features/habits/domain/habit_schedule.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../test/test_schema_downgrade.dart';

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime(2025, 1, 5, 12);
}

Future<void> _requireIsolatedApplication() async {
  final directory = await getApplicationDocumentsDirectory();
  if (!path.split(directory.path).contains('com.example.hibi.isolatedtest')) {
    throw StateError('Run only under the isolated Android application ID');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Android import uses real notification preflight and remains atomic',
    (tester) async {
      await _requireIsolatedApplication();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.setSetting('old-synthetic', 'replace only after confirmation');
      final choices = LegacyInterpretationChoices(
        markerMeaningsConfirmed: true,
        habits: {
          'R': LegacyHabitInterpretation(
            name: 'Sample reading',
            tracking: LegacyTracking.counter,
            startDate: const LegacyDate(2025, 1, 1),
            isPrivate: false,
            counterTarget: 5,
            counterUnit: 'pages',
          ),
          'A': LegacyHabitInterpretation(
            name: 'Private sample',
            tracking: LegacyTracking.avoidance,
            startDate: const LegacyDate(2025, 1, 1),
            isPrivate: true,
            avoidanceMaximum: 0,
          ),
          'C': LegacyHabitInterpretation(
            name: 'Sample checklist',
            tracking: LegacyTracking.checklist,
            startDate: const LegacyDate(2025, 1, 1),
            isPrivate: false,
            checklistItems: ['First', 'Second'],
          ),
        },
        counterQuantities: {2: BigInt.from(5), 10: BigInt.zero},
        recoveries: {
          (4, 1): const LegacyRecoveryChoice(date: LegacyDate(2025, 1, 3)),
          (10, 0): LegacyRecoveryChoice(
            date: const LegacyDate(2025, 1, 5),
            quantity: BigInt.from(5),
          ),
        },
        moneyKinds: {
          LegacyMoneyKind.income: LegacyMoneyKind.income,
          LegacyMoneyKind.expense: LegacyMoneyKind.expense,
        },
      );
      final decisions = LegacySourceDecisions();
      final source = const LegacyNoteParser().parse('''2025-01-02
R [ ✅ ]
A [ ❌ ❌ ]
C [ ✅ | ⭕ ]
income: 40
expense: 0
2025-01-03
R [ 0 ]
2025-01-04
R [ ⭕ ]''');
      final interpretation = const LegacyInterpreter().interpret(
        const LegacySourceReviewer().review(source, decisions),
        choices,
      );
      expect(interpretation.isResolved, isTrue);
      final options = LegacyImportPlanOptions(
        habits: {
          for (final symbol in ['R', 'A', 'C'])
            symbol: LegacyHabitOptions(
              category: 'Sample',
              priority: HabitPriority.normal,
              recoveryEnabled: symbol != 'A',
              includeInScore: true,
              includeInStreak: true,
              includeInRewards: true,
              dailyScheduleConfirmed: true,
            ),
        },
        wallet: LegacyWalletOptions(
          name: 'Sample wallet',
          openingDate: const LegacyDate(2025, 1, 1),
          openingBalanceIdr: BigInt.from(100),
          incomeCategory: 'Sample income',
        ),
        backupChoice: LegacyBackupChoice.skipWithExplicitAcknowledgement,
      );
      final clock = _Clock();
      final preview = await LegacyImportPlanPreviewer(db, clock).preview(
        interpretation: interpretation,
        sourceDecisions: decisions,
        choices: choices,
        mode: LegacyTargetMode.replace,
        options: options,
      );
      expect(await db.getSetting('old-synthetic'), isNotNull);
      final result = await LegacyImportExecutor(db, clock).execute(
        interpretation: interpretation,
        sourceDecisions: decisions,
        choices: choices,
        mode: LegacyTargetMode.replace,
        options: options,
        confirmedPreviewToken: preview.token,
        confirmationPhrase: LegacyImportExecutor.confirmReplaceWithoutBackup,
      );
      expect(result.habitCount, 3);
      expect(await db.getSetting('old-synthetic'), isNull);
      final today = await UnifiedHabitHistoryReader(db)
          .readDay(date: LocalDate(2025, 1, 3));
      final zero = today.singleWhere((e) => e.name == 'Sample reading');
      expect(zero.status, HabitAnalyticsStatus.pending);
      expect(zero.hasExplicitZero, isTrue);
      final privateDay = await UnifiedHabitHistoryReader(db)
          .readDay(date: LocalDate(2025, 1, 2));
      expect(
        privateDay.singleWhere((e) => e.name == 'Private sample').isPrivate,
        isTrue,
      );
      final recoveryDay = await UnifiedHabitHistoryReader(db)
          .readDay(date: LocalDate(2025, 1, 4));
      expect(
        recoveryDay.singleWhere((e) => e.name == 'Sample reading').status,
        HabitAnalyticsStatus.recovered,
      );
      final checkRecovery = await db
          .customSelect(
            'SELECT COUNT(*) AS n FROM habit_checklist_item_recoveries',
          )
          .getSingle();
      expect(checkRecovery.read<int>('n'), 1);
      final zeroMoney = await db
          .customSelect(
            'SELECT COUNT(*) AS n FROM legacy_zero_money_observations',
          )
          .getSingle();
      expect(zeroMoney.read<int>('n'), 1);
      final transactions = await db
          .customSelect('SELECT COUNT(*) AS n FROM finance_transactions')
          .getSingle();
      expect(transactions.read<int>('n'), 1);
    },
  );

  testWidgets('Android v17 migration preserves existing data and enables v19', (
    tester,
  ) async {
    await _requireIsolatedApplication();
    final dir = await getTemporaryDirectory();
    final file = File(
      path.join(dir.path, 'hibi_synthetic_v17_migration.sqlite'),
    );
    if (await file.exists()) await file.delete();
    var db = AppDatabase(NativeDatabase(file));
    await db.setSetting('synthetic', 'preserved');
    await db.customStatement("INSERT INTO habits VALUES ('h', 1)");
    await db.customStatement(
      "INSERT INTO habit_versions VALUES ('v', 'h', 'Example', '2020-01-01', NULL, 1, 1)",
    );
    await db.customStatement(
      "INSERT INTO habit_counter_targets VALUES ('v', 5, 'items')",
    );
    await db.customStatement(
      "INSERT INTO habit_occurrences VALUES ('o', 'h', 'v', '2020-01-01', 5, 'items')",
    );
    await db.customStatement(
      "INSERT INTO habit_counter_events (id, occurrence_id, quantity, occurred_at_utc_us) VALUES ('e', 'o', 1, 123)",
    );
    await db.close();
    final old = sqlite.sqlite3.open(file.path);
    dropV18Schema(old);
    old.execute('PRAGMA user_version = 17');
    old.close();
    db = AppDatabase(NativeDatabase(file));
    expect(await db.getSetting('synthetic'), 'preserved');
    final event = await db
        .customSelect(
          "SELECT quantity, occurred_at_utc_us, is_imported_date_only FROM habit_counter_events WHERE id = 'e'",
        )
        .getSingle();
    expect(event.read<int>('quantity'), 1);
    expect(event.read<int>('occurred_at_utc_us'), 123);
    expect(event.read<int>('is_imported_date_only'), 0);
    final version = await db.customSelect('PRAGMA user_version').getSingle();
    expect(version.read<int>('user_version'), 19);
    final foreignKeys = await db.customSelect('PRAGMA foreign_key_check').get();
    expect(foreignKeys, isEmpty);
    await db.close();
    await file.delete();
  });

  testWidgets('Android UI flow reviews, maps, previews and confirms import', (
    tester,
  ) async {
    await _requireIsolatedApplication();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.setSetting('synthetic-ui', 'replace via UI');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          appClockProvider.overrideWithValue(_Clock()),
        ],
        child: const MaterialApp(home: LegacySourceReviewScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('legacy-source')),
      '2025-01-02\nincome: 0',
    );
    await tester.tap(find.text('Review source'));
    await tester.pumpAndSettle();
    final reviewMapping = find.text('Review mapping');
    await tester.scrollUntilVisible(
      reviewMapping,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(reviewMapping);
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Money source label:'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Income').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('wallet-name')),
      'Android UI Wallet',
    );
    await tester.enterText(
      find.byKey(const ValueKey('wallet-date')),
      '2025-01-01',
    );
    await tester.enterText(find.byKey(const ValueKey('wallet-balance')), '0');

    final existingData = find.text('Keep data');
    await tester.scrollUntilVisible(
      existingData,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(existingData);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace all').last);
    await tester.pumpAndSettle();

    final backupChoice = find.text('Encrypted backup');
    await tester.scrollUntilVisible(
      backupChoice,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(backupChoice);
    await tester.pumpAndSettle();
    await tester.tap(find.text('No backup').last);
    await tester.pumpAndSettle();

    final previewButton = find.text('Create read-only preview');
    await tester.scrollUntilVisible(
      previewButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(previewButton);
    await tester.pumpAndSettle();

    final continueButton = find.byKey(const ValueKey('continue-import'));
    await tester.scrollUntilVisible(
      continueButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(continueButton);
    await tester.pumpAndSettle();

    expect(find.text('Final confirmation'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('import-confirmation')),
      LegacyImportExecutor.confirmReplaceWithoutBackup,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-import')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('import-success')), findsOneWidget);
    expect(await db.getSetting('synthetic-ui'), isNull);
    final zeroMoney = await db
        .customSelect(
          'SELECT COUNT(*) AS n FROM legacy_zero_money_observations',
        )
        .getSingle();
    expect(zeroMoney.read<int>('n'), 1);
  });
}
