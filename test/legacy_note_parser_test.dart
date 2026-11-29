import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/features/data_management/domain/legacy_note_parser.dart';

void main() {
  const parser = LegacyNoteParser();

  test('preserves duplicate dates, empty values, repeated markers and money source', () {
    final result = parser.parse('''NOTE:
X = activity
Y = reading
2025年01月03日(金)
X [ ❌ ❌ ]
Y [  ]
income: Rp12.000
outcome: Rp0
2025年01月03日(金)
Y [ ✅ | ⭕ | 2 ]''');
    final headings = result.lines.whereType<LegacyHeading>().toList();
    expect(headings.map((h) => h.date?.iso), ['2025-01-03', '2025-01-03']);
    expect(
      result.issues.where((i) => i.kind == LegacyIssueKind.duplicateDate),
      hasLength(1),
    );
    final symbols = result.lines.whereType<LegacySymbolLine>().toList();
    expect(symbols[0].markers.map((m) => m.kind), [
      LegacyMarkerKind.failure,
      LegacyMarkerKind.failure,
    ]);
    expect(symbols[1].markers.single.kind, LegacyMarkerKind.blank);
    expect(symbols[2].markers.map((m) => m.kind), [
      LegacyMarkerKind.success,
      LegacyMarkerKind.recovered,
      LegacyMarkerKind.integer,
    ]);
    expect(symbols[2].markers.last.integer, BigInt.from(2));
    final money = result.lines.whereType<LegacyMoneyLine>().toList();
    expect(money[0].rawValue.trim(), 'Rp12.000');
    expect(money[0].amount, isNull);
    expect(money[1].amount, BigInt.zero);
    expect(
      result.issues.where((i) => i.kind == LegacyIssueKind.ambiguousRecord),
      hasLength(1),
    );
  });

  test(
    'invalid headings do not attach subsequent records to an earlier date',
    () {
      final result = parser.parse('''2025-02-28
X [ ✅ ]
2025-02-30
X [ ❌ ]
2024-02-29
X [ ? ]''');
      final headings = result.lines.whereType<LegacyHeading>().toList();
      expect(headings.map((h) => h.date?.iso), [
        '2025-02-28',
        null,
        '2024-02-29',
      ]);
      final symbols = result.lines.whereType<LegacySymbolLine>().toList();
      expect(symbols[1].headingLineNumber, headings[1].lineNumber);
      expect(
        result.issues.any((i) => i.kind == LegacyIssueKind.invalidDate),
        isTrue,
      );
      expect(
        result.issues.any(
          (i) =>
              i.kind == LegacyIssueKind.missingDate &&
              i.lineNumber == symbols[1].lineNumber,
        ),
        isTrue,
      );
      expect(
        result.issues.any((i) => i.kind == LegacyIssueKind.unknownMarker),
        isTrue,
      );
    },
  );

  test('reports weekday mismatch and unrecognised or malformed input', () {
    final result = parser.parse('''2025年01月03日(月)
X [ broken
unexpected text
income: rubbish''');
    expect(
      result.issues.map((i) => i.kind),
      containsAll([
        LegacyIssueKind.weekdayMismatch,
        LegacyIssueKind.malformedMarker,
        LegacyIssueKind.unrecognizedLine,
        LegacyIssueKind.malformedMoney,
      ]),
    );
    expect(result.lines.map((l) => l.sourceLine), [
      '2025年01月03日(月)',
      'X [ broken',
      'unexpected text',
      'income: rubbish',
    ]);
  });

  test('flags repeated symbol lines without merging or losing either', () {
    final result = parser.parse('''2025-01-03
X [ ✅ ]
X [ ❌ ]''');
    final entries = result.lines.whereType<LegacySymbolLine>().toList();
    expect(entries, hasLength(2));
    expect(entries.first.markers.single.kind, LegacyMarkerKind.success);
    expect(entries.last.markers.single.kind, LegacyMarkerKind.failure);
    expect(
      result.issues.where(
        (issue) =>
            issue.kind == LegacyIssueKind.ambiguousRecord &&
            issue.lineNumber == 3,
      ),
      hasLength(1),
    );
  });
}
