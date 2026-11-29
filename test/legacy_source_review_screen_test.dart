import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/features/data_management/presentation/legacy_source_review_screen.dart';

void main() {
  const source = '''2025年01月03日(金)
X [ ✅ ]
2025年01月03日(金)
X [  ]
outcome: Rp12.000''';

  Future<void> showReview(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: LegacySourceReviewScreen()),
    );
    await tester.enterText(find.byType(TextField).first, source);
    await tester.tap(find.text('Review source'));
    await tester.pumpAndSettle();
  }

  Future<void> scrollTo(
    WidgetTester tester,
    Finder target, {
    double delta = 250,
  }) => tester.scrollUntilVisible(
    target,
    delta,
    scrollable: find.byType(Scrollable).first,
  );

  testWidgets('does not claim an empty note is ready', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: LegacySourceReviewScreen()),
    );
    await tester.tap(find.text('Review source'));
    await tester.pumpAndSettle();
    expect(find.text('Add a dated entry to review.'), findsOneWidget);
    expect(
      find.text(
        'Source review resolved. No target data has been previewed or imported.',
      ),
      findsNothing,
    );
  });

  testWidgets(
    'resolves duplicate date, weekday and ambiguous money explicitly',
    (tester) async {
      await showReview(tester);
      await scrollTo(tester, find.text('Line 3: Duplicate date'));
      expect(find.text('Line 3: Duplicate date'), findsOneWidget);
      final date = find.byKey(const ValueKey('date-3'));
      await scrollTo(tester, date);
      await tester.enterText(date, '2025-01-04');
      await tester.pumpAndSettle();
      expect(find.text('Line 3: Weekday mismatch'), findsOneWidget);
      final acknowledgement = find.text(
        'Acknowledge weekday mismatch for line 3',
      );
      await scrollTo(tester, acknowledgement);
      await tester.tap(acknowledgement);
      await tester.pumpAndSettle();
      final amount = find.byKey(const ValueKey('amount-5'));
      await scrollTo(tester, amount);
      expect(
        find.text('Line 5: Ambiguous or malformed money amount'),
        findsOneWidget,
      );
      await tester.enterText(amount, '0');
      await tester.pumpAndSettle();
      expect(
        find.text('Line 5: Ambiguous or malformed money amount'),
        findsNothing,
      );
      await scrollTo(
        tester,
        find.text(
          'Source review resolved. No target data has been previewed or imported.',
        ),
        delta: -250,
      );
      expect(
        find.text(
          'Source review resolved. No target data has been previewed or imported.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('editing source clears prior decisions before a new review', (
    tester,
  ) async {
    await showReview(tester);
    final date = find.byKey(const ValueKey('date-3'));
    await scrollTo(tester, date);
    await tester.enterText(date, '2025-01-04');
    await tester.pumpAndSettle();
    final acknowledgement = find.text(
      'Acknowledge weekday mismatch for line 3',
    );
    await scrollTo(tester, acknowledgement);
    await tester.tap(acknowledgement);
    await tester.pumpAndSettle();
    final amount = find.byKey(const ValueKey('amount-5'));
    await scrollTo(tester, amount);
    await tester.enterText(amount, '12000');
    await tester.pumpAndSettle();
    final sourceField = find.byKey(const ValueKey('legacy-source'));
    await scrollTo(tester, sourceField, delta: -250);
    await tester.enterText(sourceField, '$source\n');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('date-3')), findsNothing);
    await scrollTo(tester, find.text('Review source'));
    await tester.tap(find.text('Review source'));
    await tester.pumpAndSettle();
    await scrollTo(tester, find.text('Line 3: Duplicate date'));
    expect(find.text('Line 3: Duplicate date'), findsOneWidget);
    await scrollTo(tester, find.byKey(const ValueKey('amount-5')));
    expect(
      find.text('Line 5: Ambiguous or malformed money amount'),
      findsOneWidget,
    );
    final field = tester.widget<TextFormField>(
      find.byKey(const ValueKey('amount-5')),
    );
    expect(field.initialValue, isEmpty);
  });
}
