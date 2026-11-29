import 'package:flutter/material.dart';

import '../domain/legacy_note_parser.dart';
import '../domain/legacy_source_review.dart';
import 'legacy_import_mapping_screen.dart';

/// An in-memory, read-only review of an offline legacy note.
class LegacySourceReviewScreen extends StatefulWidget {
  const LegacySourceReviewScreen({super.key});

  @override
  State<LegacySourceReviewScreen> createState() =>
      _LegacySourceReviewScreenState();
}

class _LegacySourceReviewScreenState extends State<LegacySourceReviewScreen> {
  final _source = TextEditingController();
  final _dates = <int, String>{};
  final _amounts = <int, String>{};
  final _acknowledged = <int>{};
  LegacyParseResult? _parsed;

  @override
  void dispose() {
    _source.dispose();
    super.dispose();
  }

  void _sourceChanged(String _) {
    setState(() {
      _parsed = null;
      _dates.clear();
      _amounts.clear();
      _acknowledged.clear();
    });
  }

  LegacyDate? _date(String value) {
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
    if (match == null) return null;
    final year = int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    if (year < 1 || month < 1 || month > 12 || day < 1) return null;
    final date = DateTime.utc(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      return null;
    }
    return LegacyDate(year, month, day);
  }

  String _issue(LegacyReviewIssueKind kind) => switch (kind) {
    LegacyReviewIssueKind.invalidDecision => 'Invalid decision',
    LegacyReviewIssueKind.invalidDate => 'Invalid date',
    LegacyReviewIssueKind.duplicateDate => 'Duplicate date',
    LegacyReviewIssueKind.weekdayMismatch => 'Weekday mismatch',
    LegacyReviewIssueKind.missingDate => 'Missing date',
    LegacyReviewIssueKind.unresolvedMoney =>
      'Ambiguous or malformed money amount',
    LegacyReviewIssueKind.invalidMoney => 'Money amount is out of range',
    LegacyReviewIssueKind.unresolvedSource =>
      'Unrecognized or ambiguous source',
  };

  @override
  Widget build(BuildContext context) {
    final parsed = _parsed;
    final dates = <int, LegacyDate>{};
    final amounts = <int, BigInt>{};
    final invalidDates = <int>{};
    final invalidAmounts = <int>{};
    for (final entry in _dates.entries) {
      if (entry.value.isEmpty) continue;
      final date = _date(entry.value);
      if (date == null) {
        invalidDates.add(entry.key);
      } else {
        dates[entry.key] = date;
      }
    }
    for (final entry in _amounts.entries) {
      if (entry.value.isEmpty) continue;
      if (!RegExp(r'^\d+$').hasMatch(entry.value)) {
        invalidAmounts.add(entry.key);
      } else {
        amounts[entry.key] = BigInt.parse(entry.value);
      }
    }
    final review = parsed == null
        ? null
        : const LegacySourceReviewer().review(
            parsed,
            LegacySourceDecisions(
              headingDates: dates,
              moneyAmounts: amounts,
              acknowledgedWeekdayMismatches: _acknowledged,
            ),
          );
    final hasRecords =
        parsed?.lines.any(
          (line) => line is LegacySymbolLine || line is LegacyMoneyLine,
        ) ??
        false;
    return Scaffold(
      appBar: AppBar(title: const Text('Review legacy source')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            const Text(
              'Review your note here. This does not check data on your phone, import, or delete anything. Hibi does not save the note from this screen; your keyboard or clipboard may keep a copy.',
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('legacy-source'),
              controller: _source,
              onChanged: _sourceChanged,
              enableSuggestions: false,
              autocorrect: false,
              minLines: 5,
              maxLines: 12,
              decoration: const InputDecoration(
                labelText: 'Legacy note source',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              onPressed: () => setState(() {
                _parsed = const LegacyNoteParser().parse(_source.text);
                _dates.clear();
                _amounts.clear();
                _acknowledged.clear();
              }),
              child: const Text('Review source'),
            ),
            if (review != null) ...[
              const SizedBox(height: 16),
              Text(
                !hasRecords
                    ? 'Add a dated entry to review.'
                    : review.isResolved &&
                          invalidDates.isEmpty &&
                          invalidAmounts.isEmpty
                    ? 'Source review resolved. No target data has been previewed or imported.'
                    : 'Source review has unresolved issues.',
              ),
              for (final line in parsed!.lines) ...[
                const Divider(),
                SelectableText('Line ${line.lineNumber}: ${line.sourceLine}'),
                for (final issue in review.issues.where(
                  (issue) => issue.lineNumber == line.lineNumber,
                ))
                  Text('Line ${issue.lineNumber}: ${_issue(issue.kind)}'),
                if (line is LegacyHeading) ...[
                  TextFormField(
                    key: ValueKey('date-${line.lineNumber}'),
                    initialValue: _dates[line.lineNumber] ?? '',
                    decoration: InputDecoration(
                      labelText:
                          'Change date for line ${line.lineNumber} (optional)',
                      hintText: 'YYYY-MM-DD',
                      errorText: invalidDates.contains(line.lineNumber)
                          ? 'Enter a valid date as YYYY-MM-DD'
                          : null,
                    ),
                    onChanged: (value) => setState(() {
                      _dates[line.lineNumber] = value;
                      _acknowledged.remove(line.lineNumber);
                    }),
                  ),
                  if (line.weekday != null &&
                      (_acknowledged.contains(line.lineNumber) ||
                          review.issues.any(
                            (issue) =>
                                issue.lineNumber == line.lineNumber &&
                                issue.kind ==
                                    LegacyReviewIssueKind.weekdayMismatch,
                          )))
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'Acknowledge weekday mismatch for line ${line.lineNumber}',
                      ),
                      value: _acknowledged.contains(line.lineNumber),
                      onChanged: (value) => setState(() {
                        if (value == true) {
                          _acknowledged.add(line.lineNumber);
                        } else {
                          _acknowledged.remove(line.lineNumber);
                        }
                      }),
                    ),
                ],
                if (line is LegacyMoneyLine)
                  TextFormField(
                    key: ValueKey('amount-${line.lineNumber}'),
                    initialValue: _amounts[line.lineNumber] ?? '',
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText:
                          'Set rupiah amount for line ${line.lineNumber}',
                      errorText: invalidAmounts.contains(line.lineNumber)
                          ? 'Enter a nonnegative whole number'
                          : null,
                    ),
                    onChanged: (value) =>
                        setState(() => _amounts[line.lineNumber] = value),
                  ),
              ],
              if (hasRecords &&
                  review.isResolved &&
                  invalidDates.isEmpty &&
                  invalidAmounts.isEmpty) ...[
                const SizedBox(height: 12),
                ElevatedButton(
                  onPressed: () {
                    final decisions = LegacySourceDecisions(
                      headingDates: dates,
                      moneyAmounts: amounts,
                      acknowledgedWeekdayMismatches: _acknowledged,
                    );
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => LegacyImportMappingScreen(
                          review: review,
                          sourceDecisions: decisions,
                        ),
                      ),
                    );
                  },
                  child: const Text('Review mapping'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
