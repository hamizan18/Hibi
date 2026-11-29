import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/app_clock.dart';
import '../../habits/domain/habit_metadata.dart';
import '../data/legacy_import_executor.dart';
import '../data/legacy_import_plan_preview.dart';
import '../data/legacy_plan_compiler.dart';
import '../data/legacy_target_preview.dart';
import '../domain/legacy_import_plan.dart';
import '../domain/legacy_interpretation.dart';
import '../domain/legacy_note_parser.dart';
import '../domain/legacy_source_review.dart';

final legacyImportExecutorProvider = Provider<LegacyImportExecutor>((ref) {
  return LegacyImportExecutor(
    ref.read(databaseProvider),
    ref.read(appClockProvider),
  );
});

/// Owner-supplied interpretation, preview and explicit import confirmation.
class LegacyImportMappingScreen extends ConsumerStatefulWidget {
  const LegacyImportMappingScreen({
    super.key,
    required this.review,
    required this.sourceDecisions,
  });
  final LegacySourceReview review;
  final LegacySourceDecisions sourceDecisions;

  @override
  ConsumerState<LegacyImportMappingScreen> createState() =>
      _LegacyImportMappingScreenState();
}

class _HabitInput {
  LegacyTracking? tracking;
  bool? isPrivate;
  bool daily = false;
  bool recovery = false;
  bool score = true;
  bool streak = true;
  bool rewards = true;
  HabitPriority priority = HabitPriority.normal;
}

class _LegacyImportMappingScreenState
    extends ConsumerState<LegacyImportMappingScreen> {
  final _text = <String, String>{};
  final _habits = <String, _HabitInput>{};
  final _money = <LegacyMoneyKind, LegacyMoneyKind>{};
  bool _markers = false;
  LegacyTargetMode _mode = LegacyTargetMode.preserve;
  LegacyBackupChoice _backup = LegacyBackupChoice.encryptedBackup;
  LegacyImportPlanPreview? _preview;
  LegacyInterpretationChoices? _choices;
  String? _error;
  String? _success;
  bool _busy = false;

  Iterable<LegacySymbolLine> get _symbolLines =>
      widget.review.lines.map((e) => e.source).whereType<LegacySymbolLine>();
  Iterable<LegacyMoneyLine> get _moneyLines =>
      widget.review.lines.map((e) => e.source).whereType<LegacyMoneyLine>();
  String _value(String key) => _text[key]?.trim() ?? '';
  void _changed(void Function() change) => setState(() {
    change();
    _preview = null;
    _error = null;
    _success = null;
  });

  LegacyDate? _date(String value) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
    if (m == null) return null;
    final y = int.parse(m[1]!);
    final month = int.parse(m[2]!);
    final d = int.parse(m[3]!);
    if (y < 1 || month < 1 || month > 12 || d < 1) return null;
    final actual = DateTime.utc(y, month, d);
    if (actual.year != y || actual.month != month || actual.day != d) {
      return null;
    }
    return LegacyDate(y, month, d);
  }

  BigInt? _number(String value, {bool signed = false}) {
    if (!(signed ? RegExp(r'^-?\d+$') : RegExp(r'^\d+$')).hasMatch(value)) {
      return null;
    }
    return BigInt.tryParse(value);
  }

  Widget _field(
    String key,
    String label, {
    String? hint,
    bool numeric = false,
    bool signed = false,
    int lines = 1,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: TextFormField(
      key: ValueKey(key),
      initialValue: _text[key] ?? '',
      enabled: !_busy,
      keyboardType: numeric
          ? TextInputType.numberWithOptions(signed: signed)
          : TextInputType.text,
      minLines: lines,
      maxLines: lines,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
      onChanged: (value) => _changed(() => _text[key] = value),
    ),
  );

  Widget _check(String label, bool value, void Function(bool) update) =>
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        value: value,
        onChanged: _busy ? null : (v) => _changed(() => update(v == true)),
      );

  Future<void> _makePreview() async {
    setState(() {
      _busy = true;
      _error = null;
      _preview = null;
    });
    try {
      final mappings = <String, LegacyHabitInterpretation>{};
      final settings = <String, LegacyHabitOptions>{};
      for (final symbol in _symbolLines.map((e) => e.symbol).toSet()) {
        final input = _habits.putIfAbsent(symbol, _HabitInput.new);
        final start = _date(_value('start-$symbol'));
        final target = int.tryParse(_value('target-$symbol'));
        final maximum = int.tryParse(_value('maximum-$symbol'));
        if (input.tracking == null ||
            input.isPrivate == null ||
            start == null ||
            _value('name-$symbol').isEmpty ||
            _value('category-$symbol').isEmpty ||
            !input.daily ||
            (input.tracking == LegacyTracking.counter &&
                (target == null ||
                    target <= 0 ||
                    _value('unit-$symbol').isEmpty)) ||
            (input.tracking == LegacyTracking.avoidance &&
                (maximum == null || maximum < 0))) {
          throw StateError(
            'Complete the type, name, start date, privacy, category, schedule and target settings for every symbol.',
          );
        }
        final items = _value('items-$symbol')
            .split('\n')
            .map((e) => e.trim())
            .toList();
        mappings[symbol] = LegacyHabitInterpretation(
          name: _value('name-$symbol'),
          tracking: input.tracking!,
          startDate: start,
          isPrivate: input.isPrivate!,
          counterTarget: input.tracking == LegacyTracking.counter
              ? target
              : null,
          counterUnit: input.tracking == LegacyTracking.counter
              ? _value('unit-$symbol')
              : null,
          avoidanceMaximum: input.tracking == LegacyTracking.avoidance
              ? maximum
              : null,
          checklistItems: input.tracking == LegacyTracking.checklist
              ? items
              : const [],
        );
        settings[symbol] = LegacyHabitOptions(
          category: _value('category-$symbol'),
          priority: input.priority,
          recoveryEnabled: input.recovery,
          includeInScore: input.score,
          includeInStreak: input.streak,
          includeInRewards: input.rewards,
          dailyScheduleConfirmed: input.daily,
        );
      }
      final quantities = <int, BigInt>{};
      final recoveries = <LegacyMarkerRef, LegacyRecoveryChoice>{};
      for (final line in _symbolLines) {
        final tracking = _habits[line.symbol]?.tracking;
        if (tracking == LegacyTracking.counter &&
            line.markers.isNotEmpty &&
            line.markers.first.kind != LegacyMarkerKind.blank &&
            line.markers.first.kind != LegacyMarkerKind.integer) {
          final value = _number(_value('quantity-${line.lineNumber}'));
          if (value == null) {
            throw StateError(
              'Enter each symbolic counter quantity as a nonnegative whole number.',
            );
          }
          quantities[line.lineNumber] = value;
        }
        for (var i = 0; i < line.markers.length; i++) {
          if (line.markers[i].kind != LegacyMarkerKind.recovered) continue;
          final date = _date(_value('recovery-date-${line.lineNumber}-$i'));
          final quantity = _number(
            _value('recovery-quantity-${line.lineNumber}-$i'),
          );
          if (date == null ||
              (tracking == LegacyTracking.counter && quantity == null)) {
            throw StateError(
              'Enter the recovery date and, for counters, the exact recovery quantity.',
            );
          }
          recoveries[(line.lineNumber, i)] = LegacyRecoveryChoice(
            date: date,
            quantity: tracking == LegacyTracking.counter ? quantity : null,
          );
        }
      }
      final choices = LegacyInterpretationChoices(
        markerMeaningsConfirmed: _symbolLines.isEmpty || _markers,
        habits: mappings,
        counterQuantities: quantities,
        recoveries: recoveries,
        moneyKinds: _money,
      );
      final interpreted = const LegacyInterpreter().interpret(
        widget.review,
        choices,
      );
      if (!interpreted.isResolved) {
        throw StateError(
          'Resolve interpretation issues: ${interpreted.issues.map((e) => '${e.kind.name} (line ${e.lineNumber})').join(', ')}',
        );
      }
      LegacyWalletOptions? wallet;
      if (_moneyLines.isNotEmpty) {
        final opening = _date(_value('wallet-date'));
        final balance = _number(_value('wallet-balance'), signed: true);
        if (opening == null ||
            balance == null ||
            _value('wallet-name').isEmpty) {
          throw StateError(
            'Enter the wallet name, valid opening date and whole-number opening balance.',
          );
        }
        wallet = LegacyWalletOptions(
          name: _value('wallet-name'),
          openingDate: opening,
          openingBalanceIdr: balance,
          incomeCategory: _value('income-category'),
          expenseCategory: _value('expense-category'),
        );
      }
      final options = LegacyImportPlanOptions(
        habits: settings,
        wallet: wallet,
        backupChoice: _backup,
      );
      final preview =
          await LegacyImportPlanPreviewer(
            ref.read(databaseProvider),
            ref.read(appClockProvider),
          ).preview(
            interpretation: interpreted,
            sourceDecisions: widget.sourceDecisions,
            choices: choices,
            mode: _mode,
            options: options,
          );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _choices = choices;
      });
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = e is StateError ? e.message : 'Could not prepare the preview. Check your inputs and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmImport(LegacyImportPlanPreview preview) async {
    final choices = _choices!;
    final phrase = preview.target.mode == LegacyTargetMode.preserve
        ? LegacyImportExecutor.confirmPreserve
        : preview.options.backupChoice ==
              LegacyBackupChoice.skipWithExplicitAcknowledgement
        ? LegacyImportExecutor.confirmReplaceWithoutBackup
        : LegacyImportExecutor.confirmReplace;
    final needsBackup =
        preview.options.backupChoice == LegacyBackupChoice.encryptedBackup;
    final confirmation = await showDialog<({String phrase, String? password})>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ImportConfirmationDialog(
        phrase: phrase,
        needsBackup: needsBackup,
        replacing: preview.target.mode == LegacyTargetMode.replace,
      ),
    );
    if (!mounted || confirmation == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _success = null;
    });
    try {
      final interpretation = const LegacyInterpreter().interpret(
        widget.review,
        choices,
      );
      final result = await ref
          .read(legacyImportExecutorProvider)
          .execute(
            interpretation: interpretation,
            sourceDecisions: widget.sourceDecisions,
            choices: choices,
            mode: preview.target.mode,
            options: preview.options,
            confirmedPreviewToken: preview.token,
            confirmationPhrase: confirmation.phrase,
            backupPassphrase: confirmation.password,
          );
      if (!mounted) return;
      setState(() {
        _preview = null;
        _success =
            'Imported ${result.habitCount} habit(s) and '
            '${result.moneyEntryCount} money record(s).'
            '${result.backupPath == null ? '' : ' Encrypted backup: ${result.backupPath}'}';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _preview = null;
          _error = e is StateError
              ? '${e.message}. No data was imported. A backup file may have been saved. Create a new preview.'
              : 'Import failed. No data was imported. A backup file may have been saved. Create a new preview.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final symbols = _symbolLines.map((e) => e.symbol).toSet();
    final kinds = _moneyLines.map((e) => e.kind).toSet();
    return Scaffold(
      appBar: AppBar(title: const Text('Review old records')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            const Text(
              'Choose each meaning yourself. Blank source markers remain missing; zero is an observation. Dates have no activity time. Nothing is imported by previewing.',
            ),
            if (symbols.isNotEmpty)
              _check(
                'I confirm the source marker meanings: success, failure, recovered, blank and numbers',
                _markers,
                (v) => _markers = v,
              ),
            for (final symbol in symbols) ..._habitWidgets(symbol),
            for (final kind in kinds)
              DropdownButtonFormField<LegacyMoneyKind>(
                isExpanded: true,
                initialValue: _money[kind],
                decoration: InputDecoration(
                  labelText:
                      'Money source label: ${_moneyLines.where((e) => e.kind == kind).map((e) => e.label).toSet().join(', ')}',
                ),
                items: const [
                  DropdownMenuItem(
                    value: LegacyMoneyKind.income,
                    child: Text('Income'),
                  ),
                  DropdownMenuItem(
                    value: LegacyMoneyKind.expense,
                    child: Text('Expense'),
                  ),
                ],
                onChanged: _busy
                    ? null
                    : (v) => _changed(() {
                        if (v != null) _money[kind] = v;
                      }),
              ),
            if (kinds.isNotEmpty) ...[
              const SizedBox(height: 8),
              _field('wallet-name', 'New wallet name'),
              _field('wallet-date', 'Wallet opening date', hint: 'YYYY-MM-DD'),
              _field(
                'wallet-balance',
                'Opening balance (IDR)',
                numeric: true,
                signed: true,
              ),
              if (widget.review.lines.any(
                (e) =>
                    e.source is LegacyMoneyLine &&
                    (e.amount ?? BigInt.zero) > BigInt.zero &&
                    _money[(e.source as LegacyMoneyLine).kind] ==
                        LegacyMoneyKind.income,
              ))
                _field('income-category', 'Category for positive income'),
              if (widget.review.lines.any(
                (e) =>
                    e.source is LegacyMoneyLine &&
                    (e.amount ?? BigInt.zero) > BigInt.zero &&
                    _money[(e.source as LegacyMoneyLine).kind] ==
                        LegacyMoneyKind.expense,
              ))
                _field('expense-category', 'Category for positive expense'),
            ],
            const SizedBox(height: 16),
            DropdownButtonFormField<LegacyTargetMode>(
              isExpanded: true,
              initialValue: _mode,
              decoration: const InputDecoration(labelText: 'Existing data'),
              items: const [
                DropdownMenuItem(
                  value: LegacyTargetMode.preserve,
                  child: Text('Keep data'),
                ),
                DropdownMenuItem(
                  value: LegacyTargetMode.replace,
                  child: Text('Replace all'),
                ),
              ],
              onChanged: _busy
                  ? null
                  : (v) => _changed(() {
                      _mode = v!;
                      if (_mode == LegacyTargetMode.preserve) {
                        _backup = LegacyBackupChoice.encryptedBackup;
                      }
                    }),
            ),
            if (_mode == LegacyTargetMode.replace) ...[
              const SizedBox(height: 8),
              const Text(
                'Replacing permanently deletes all local user data, including settings and private data.',
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<LegacyBackupChoice>(
                isExpanded: true,
                initialValue: _backup,
                decoration: const InputDecoration(labelText: 'Backup choice'),
                items: const [
                  DropdownMenuItem(
                    value: LegacyBackupChoice.encryptedBackup,
                    child: Text('Encrypted backup'),
                  ),
                  DropdownMenuItem(
                    value: LegacyBackupChoice.skipWithExplicitAcknowledgement,
                    child: Text('No backup'),
                  ),
                ],
                onChanged: _busy ? null : (v) => _changed(() => _backup = v!),
              ),
              if (_backup == LegacyBackupChoice.skipWithExplicitAcknowledgement)
                const Text(
                  'Warning: no backup. Deleted data cannot be recovered.',
                ),
            ] else
              const Text('Encrypted backup required.'),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _busy ? null : _makePreview,
              child: const Text('Create read-only preview'),
            ),
            if (_error != null)
              Text(_error!, key: const ValueKey('import-message')),
            if (_success != null)
              Text(_success!, key: const ValueKey('import-success')),
            if (_preview != null) ..._previewWidgets(_preview!),
          ],
        ),
      ),
    );
  }

  List<Widget> _habitWidgets(String symbol) {
    final input = _habits.putIfAbsent(symbol, _HabitInput.new);
    return [
      const Divider(),
      Text('Symbol $symbol', style: Theme.of(context).textTheme.titleLarge),
      DropdownButtonFormField<LegacyTracking>(
        isExpanded: true,
        initialValue: input.tracking,
        decoration: const InputDecoration(labelText: 'Habit type'),
        items: LegacyTracking.values
            .map((v) => DropdownMenuItem(value: v, child: Text(v.name)))
            .toList(),
        onChanged: _busy
            ? null
            : (v) => _changed(() {
                input.tracking = v;
                if (v == LegacyTracking.avoidance) input.recovery = false;
              }),
      ),
      _field('name-$symbol', 'Habit name'),
      _field('start-$symbol', 'Habit start date', hint: 'YYYY-MM-DD'),
      DropdownButtonFormField<bool>(
        isExpanded: true,
        initialValue: input.isPrivate,
        decoration: const InputDecoration(
          labelText: 'Visibility (choose explicitly)',
        ),
        items: const [
          DropdownMenuItem(value: false, child: Text('Ordinary')),
          DropdownMenuItem(value: true, child: Text('Private')),
        ],
        onChanged: _busy ? null : (v) => _changed(() => input.isPrivate = v),
      ),
      _field('category-$symbol', 'Habit category'),
      DropdownButtonFormField<HabitPriority>(
        isExpanded: true,
        initialValue: input.priority,
        decoration: const InputDecoration(labelText: 'Priority'),
        items: HabitPriority.values
            .map((v) => DropdownMenuItem(value: v, child: Text(v.name)))
            .toList(),
        onChanged: _busy ? null : (v) => _changed(() => input.priority = v!),
      ),
      _check('Confirm daily schedule', input.daily, (v) => input.daily = v),
      if (input.tracking != LegacyTracking.avoidance)
        _check('Enable recovery', input.recovery, (v) => input.recovery = v),
      _check('Include in score', input.score, (v) => input.score = v),
      _check('Include in streak', input.streak, (v) => input.streak = v),
      _check('Include in rewards', input.rewards, (v) => input.rewards = v),
      if (input.tracking == LegacyTracking.counter) ...[
        _field('target-$symbol', 'Daily counter target', numeric: true),
        _field('unit-$symbol', 'Counter unit'),
      ],
      if (input.tracking == LegacyTracking.avoidance)
        _field('maximum-$symbol', 'Maximum daily incidents', numeric: true),
      if (input.tracking == LegacyTracking.checklist)
        _field(
          'items-$symbol',
          'Checklist items in marker order (one per line)',
          lines: 3,
        ),
      for (final line in _symbolLines.where((e) => e.symbol == symbol)) ...[
        Text('Line ${line.lineNumber}: ${line.sourceLine}'),
        if (input.tracking == LegacyTracking.counter &&
            line.markers.isNotEmpty &&
            line.markers.first.kind != LegacyMarkerKind.blank &&
            line.markers.first.kind != LegacyMarkerKind.integer)
          _field(
            'quantity-${line.lineNumber}',
            'Original quantity for line ${line.lineNumber}',
            numeric: true,
          ),
        for (var i = 0; i < line.markers.length; i++)
          if (line.markers[i].kind == LegacyMarkerKind.recovered) ...[
            _field(
              'recovery-date-${line.lineNumber}-$i',
              'Recovery date, line ${line.lineNumber}, item ${i + 1}',
              hint: 'YYYY-MM-DD',
            ),
            if (input.tracking == LegacyTracking.counter)
              _field(
                'recovery-quantity-${line.lineNumber}-$i',
                'Recovery quantity, line ${line.lineNumber}, item ${i + 1}',
                numeric: true,
              ),
          ],
      ],
    ];
  }

  List<Widget> _previewWidgets(LegacyImportPlanPreview p) {
    final sourceLines = {
      for (final entry in p.target.entries)
        entry.reviewed.source.lineNumber: entry.reviewed.source.sourceLine,
    };
    final planned = const LegacyPlanCompiler().compile(p);
    return [
      const Divider(),
      Text(
        'Read-only preview — not confirmation',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      Text(
        'Mode: ${p.target.mode.name}; backup: ${p.options.backupChoice.name}',
      ),
      const Text(
        'Scores, rewards, achievements and other downstream impacts: unknown. Missing entries are not invented.',
      ),
      const Text('Android reminders are not checked by this preview.'),
      for (final entry in planned) ...[
        Text('Line ${entry.lineNumber}: ${sourceLines[entry.lineNumber]}'),
        Text(_describePlannedEntry(entry)),
      ],
      for (final entry in _choices!.habits.entries) ...[
        Text(
          'Symbol ${entry.key}: ${entry.value.name}, ${entry.value.tracking.name}, start ${entry.value.startDate.iso}, ${entry.value.isPrivate ? 'private' : 'ordinary'}, target ${entry.value.counterTarget ?? entry.value.avoidanceMaximum ?? 'not applicable'}, unit ${entry.value.counterUnit ?? 'not applicable'}, items ${entry.value.checklistItems.join(', ')}',
        ),
        Text(
          'Category ${p.options.habits[entry.key]!.category}; priority ${p.options.habits[entry.key]!.priority.name}; daily schedule confirmed; recovery ${p.options.habits[entry.key]!.recoveryEnabled}; score ${p.options.habits[entry.key]!.includeInScore}; streak ${p.options.habits[entry.key]!.includeInStreak}; rewards ${p.options.habits[entry.key]!.includeInRewards}',
        ),
      ],
      if (p.options.wallet != null)
        Text(
          'New wallet ${p.options.wallet!.name}; opening ${p.options.wallet!.openingDate.iso}: ${p.options.wallet!.openingBalanceIdr} IDR; income category ${p.options.wallet!.incomeCategory}; expense category ${p.options.wallet!.expenseCategory}; income ${p.incomeIdr}; expense ${p.expenseIdr}; proposed balance ${p.proposedWalletBalanceIdr} IDR.',
        ),
      Text(
        'Potential wallet name matches: ${p.matchingWalletIds.length}; category name matches: ${p.matchingCategoryIds}',
      ),
      for (final conflict in p.target.conflicts)
        Text(
          'Potential conflict: ${conflict.kind}, line ${conflict.lineNumber}, date ${conflict.date ?? 'unknown'}, target ${conflict.targetId ?? 'unknown'}',
        ),
      const Text(
        'Current local table counts (replacement deletes all user data):',
      ),
      for (final count in p.target.tableRowCounts.entries)
        Text('${count.key}: ${count.value}'),
      const Text(
        'No data has changed yet. Check every detail before continuing.',
      ),
      const SizedBox(height: 12),
      FilledButton(
        key: const ValueKey('continue-import'),
        onPressed: _busy ? null : () => _confirmImport(p),
        child: const Text('Continue to confirmation'),
      ),
    ];
  }

  String _describePlannedEntry(LegacyPlannedEntry entry) => switch (entry) {
    LegacyPlannedCounter() =>
      '${entry.date.iso} • ${entry.symbol}: '
          '${switch (entry.disposition) {
            LegacyCounterDisposition.missing => 'No entry',
            LegacyCounterDisposition.observedZero => 'Recorded 0 (not failed)',
            LegacyCounterDisposition.progress => 'Progress ${entry.quantity}',
            LegacyCounterDisposition.completed => 'Completed ${entry.quantity}',
            LegacyCounterDisposition.failed => 'Failed with ${entry.quantity}',
            LegacyCounterDisposition.recovered => 'Recovered ${entry.recovery!.quantity} on ${entry.recovery!.date.iso}; original ${entry.quantity}',
          }}',
    LegacyPlannedChecklist() =>
      '${entry.date.iso} • ${entry.symbol}: '
          '${entry.items.map((item) => '${item.label}: ${item.disposition.name}${item.recoveryDate == null ? '' : ' on ${item.recoveryDate!.iso}'}').join('; ')}',
    LegacyPlannedAvoidance() =>
      '${entry.date.iso} • ${entry.symbol}: '
          '${switch (entry.disposition) {
            LegacyAvoidanceDisposition.missing => 'No entry',
            LegacyAvoidanceDisposition.confirmed => 'Confirmed safe',
            LegacyAvoidanceDisposition.failed => 'Failed; ${entry.incidentCount} incident(s)',
          }}',
    LegacyPlannedMoney() =>
      entry.isZeroObservation
          ? '${entry.date.iso} • No ${entry.kind.name}: Rp 0'
          : '${entry.date.iso} • ${entry.kind.name}: Rp ${entry.amountIdr} (${entry.category})',
  };
}

class _ImportConfirmationDialog extends StatefulWidget {
  const _ImportConfirmationDialog({
    required this.phrase,
    required this.needsBackup,
    required this.replacing,
  });
  final String phrase;
  final bool needsBackup;
  final bool replacing;

  @override
  State<_ImportConfirmationDialog> createState() =>
      _ImportConfirmationDialogState();
}

class _ImportConfirmationDialogState extends State<_ImportConfirmationDialog> {
  final _phrase = TextEditingController();
  final _password = TextEditingController();

  @override
  void dispose() {
    _phrase.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Final confirmation'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.replacing
                ? 'This replaces all local data, including private data and settings. Your App Lock PIN is not removed.'
                : 'This adds new records without merging existing records.',
          ),
          if (widget.needsBackup)
            const Text(
              'An encrypted backup will be saved in this app’s private files. It can be lost if app data is cleared or the app is uninstalled. Keep your password safe.',
            )
          else
            const Text(
              'No backup will be made. Deleted data cannot be recovered.',
            ),
          const Text(
            'Replacement stops if Hibi reminders or Android notifications need review. Dates have no activity time. Scores and rewards may change.',
          ),
          const SizedBox(height: 12),
          Text('Type exactly: ${widget.phrase}'),
          TextField(
            key: const ValueKey('import-confirmation'),
            controller: _phrase,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Confirmation'),
          ),
          if (widget.needsBackup) ...[
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('import-backup-password'),
              controller: _password,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Backup password (at least 8 characters)',
              ),
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('confirm-import'),
        onPressed:
            _phrase.text == widget.phrase &&
                (!widget.needsBackup || _password.text.length >= 8)
            ? () => Navigator.pop(context, (
                phrase: _phrase.text,
                password: widget.needsBackup ? _password.text : null,
              ))
            : null,
        child: const Text('Import now'),
      ),
    ],
  );
}
