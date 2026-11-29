import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/legacy_import_executor.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';
import 'package:hibi/features/data_management/domain/legacy_source_review.dart';
import 'package:hibi/features/data_management/presentation/legacy_import_mapping_screen.dart';

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime(2025, 1, 10, 12);
}

class _Guard implements LegacyNotificationGuard {
  @override
  Future<void> verifyClear() async {}
}

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  Future<void> showMapping(WidgetTester tester) async {
    final parsed = const LegacyNoteParser().parse('2025-01-02\nincome: 0');
    final decisions = LegacySourceDecisions();
    final review = const LegacySourceReviewer().review(parsed, decisions);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          appClockProvider.overrideWithValue(_Clock()),
          legacyImportExecutorProvider.overrideWithValue(
            LegacyImportExecutor(db, _Clock(), notificationGuard: _Guard()),
          ),
        ],
        child: MaterialApp(
          home: LegacyImportMappingScreen(
            review: review,
            sourceDecisions: decisions,
          ),
        ),
      ),
    );
  }

  Future<void> reveal(
    WidgetTester tester,
    Finder finder, {
    double delta = 250,
  }) async {
    await tester.scrollUntilVisible(
      finder,
      delta,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('invalid inputs never produce a preview', (tester) async {
    await showMapping(tester);
    final button = find.text('Create read-only preview');
    await reveal(tester, button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Resolve interpretation issues'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('continue-import')), findsNothing);
  });

  testWidgets('zero observation preview makes no database writes', (
    tester,
  ) async {
    await showMapping(tester);
    await tester.tap(find.textContaining('Money source label:'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Income').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('wallet-name')),
      'Synthetic wallet',
    );
    await tester.enterText(
      find.byKey(const ValueKey('wallet-date')),
      '2025-01-01',
    );
    await tester.enterText(find.byKey(const ValueKey('wallet-balance')), '0');
    final button = find.text('Create read-only preview');
    await reveal(tester, button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await reveal(tester, find.textContaining('No income: Rp 0'));
    expect(find.textContaining('No income: Rp 0'), findsOneWidget);
    final continueButton = find.byKey(const ValueKey('continue-import'));
    await reveal(tester, continueButton);
    await tester.tap(continueButton);
    await tester.pumpAndSettle();
    expect(find.text('Final confirmation'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('confirm-import')))
          .onPressed,
      isNull,
    );
    await tester.enterText(
      find.byKey(const ValueKey('import-confirmation')),
      'IMPORT DATA',
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('confirm-import')))
          .onPressed,
      isNull,
    );
    await tester.enterText(
      find.byKey(const ValueKey('import-backup-password')),
      'synthetic password',
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('confirm-import')))
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    final rows = await db
        .customSelect('SELECT COUNT(*) AS n FROM finance_wallets')
        .getSingle();
    expect(rows.read<int>('n'), 0);
  });

  testWidgets('replacement needs separate no-backup confirmation', (
    tester,
  ) async {
    await db.setSetting('old', 'test data');
    await showMapping(tester);
    await tester.tap(find.textContaining('Money source label:'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Income').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('wallet-name')),
      'Synthetic wallet',
    );
    await tester.enterText(
      find.byKey(const ValueKey('wallet-date')),
      '2025-01-01',
    );
    await tester.enterText(find.byKey(const ValueKey('wallet-balance')), '0');
    await reveal(tester, find.text('Keep data'));
    await tester.tap(find.text('Keep data'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Replace all').last);
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Encrypted backup'));
    await tester.tap(find.text('Encrypted backup'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No backup').last);
    await tester.pumpAndSettle();
    final preview = find.text('Create read-only preview');
    await reveal(tester, preview);
    await tester.tap(preview);
    await tester.pumpAndSettle();
    final next = find.byKey(const ValueKey('continue-import'));
    await reveal(tester, next);
    expect(await db.getSetting('old'), 'test data');
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Deleted data cannot be recovered'),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('import-confirmation')),
      'REPLACE WITHOUT BACKUP',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-import')));
    await tester.pumpAndSettle();
    expect(await db.getSetting('old'), isNull);
    expect(find.byKey(const ValueKey('import-success')), findsOneWidget);
    final rows = await db
        .customSelect(
          'SELECT COUNT(*) AS n FROM legacy_zero_money_observations',
        )
        .getSingle();
    expect(rows.read<int>('n'), 1);
  });

  testWidgets(
    'habit mapping requires explicit settings and correctable target',
    (tester) async {
      final decisions = LegacySourceDecisions();
      final review = const LegacySourceReviewer().review(
        const LegacyNoteParser().parse('2025-01-02\nR [ 0 ]'),
        decisions,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            appClockProvider.overrideWithValue(_Clock()),
          ],
          child: MaterialApp(
            home: LegacyImportMappingScreen(
              review: review,
              sourceDecisions: decisions,
            ),
          ),
        ),
      );
      await tester.tap(
        find.textContaining('I confirm the source marker meanings'),
      );
      await tester.tap(find.text('Habit type'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('counter').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('name-R')), 'Reading');
      await tester.enterText(
        find.byKey(const ValueKey('start-R')),
        '2025-01-01',
      );
      await reveal(tester, find.text('Visibility (choose explicitly)'));
      await tester.tap(find.text('Visibility (choose explicitly)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Private').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('category-R')),
        'Learning',
      );
      await reveal(tester, find.text('Confirm daily schedule'));
      await tester.tap(find.text('Confirm daily schedule'));
      await reveal(tester, find.byKey(const ValueKey('target-R')));
      await tester.enterText(find.byKey(const ValueKey('target-R')), '0');
      await tester.enterText(find.byKey(const ValueKey('unit-R')), 'pages');
      final preview = find.text('Create read-only preview');
      await reveal(tester, preview);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      expect(find.textContaining('Complete the type'), findsOneWidget);
      await reveal(tester, find.byKey(const ValueKey('target-R')), delta: -250);
      await tester.enterText(find.byKey(const ValueKey('target-R')), '5');
      await reveal(tester, preview);
      await tester.tap(preview);
      await tester.pumpAndSettle();
      await reveal(tester, find.textContaining('Reading, counter'));
      expect(find.textContaining('Reading, counter'), findsOneWidget);
      expect(find.textContaining('private'), findsWidgets);
      final rows = await db
          .customSelect('SELECT COUNT(*) AS n FROM habits')
          .getSingle();
      expect(rows.read<int>('n'), 0);
    },
  );

  testWidgets('mapping remains readable on a narrow enlarged display', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final decisions = LegacySourceDecisions();
    final review = const LegacySourceReviewer().review(
      const LegacyNoteParser().parse('2025-01-02\nR [ 0 ]'),
      decisions,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          appClockProvider.overrideWithValue(_Clock()),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: LegacyImportMappingScreen(
            review: review,
            sourceDecisions: decisions,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Create read-only preview'));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'mapping respects bottom system inset and signed wallet balance',
    (tester) async {
      final decisions = LegacySourceDecisions();
      final review = const LegacySourceReviewer().review(
        const LegacyNoteParser().parse('2025-01-02\nincome: 0'),
        decisions,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            appClockProvider.overrideWithValue(_Clock()),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(bottom: 80),
                viewPadding: const EdgeInsets.only(bottom: 80),
              ),
              child: child!,
            ),
            home: LegacyImportMappingScreen(
              review: review,
              sourceDecisions: decisions,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final balanceField = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const ValueKey('wallet-balance')),
          matching: find.byType(TextField),
        ),
      );
      expect(
        balanceField.keyboardType,
        const TextInputType.numberWithOptions(signed: true),
      );
      final button = find.text('Create read-only preview');
      await reveal(tester, button);
      final screenHeight = tester.getSize(find.byType(Scaffold)).height;
      expect(
        tester.getBottomLeft(button).dy,
        lessThanOrEqualTo(screenHeight - 80),
      );
    },
  );
}
