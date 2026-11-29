import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../../../core/database/app_database.dart';
import '../../../core/services/app_clock.dart';
import '../../habits/domain/habit_metadata.dart';
import '../domain/legacy_interpretation.dart';
import '../domain/legacy_note_parser.dart';
import '../domain/legacy_source_review.dart';
import 'legacy_target_preview.dart';

enum LegacyBackupChoice { encryptedBackup, skipWithExplicitAcknowledgement }

/// Explicit metadata for a newly proposed daily habit version.
class LegacyHabitOptions {
  const LegacyHabitOptions({
    required this.category,
    required this.priority,
    required this.recoveryEnabled,
    required this.includeInScore,
    required this.includeInStreak,
    required this.includeInRewards,
    required this.dailyScheduleConfirmed,
  });
  final String category;
  final HabitPriority priority;
  final bool recoveryEnabled;
  final bool includeInScore;
  final bool includeInStreak;
  final bool includeInRewards;
  final bool dailyScheduleConfirmed;
}

/// A new wallet only; matching existing wallet names are reported as conflicts.
class LegacyWalletOptions {
  const LegacyWalletOptions({
    required this.name,
    required this.openingDate,
    required this.openingBalanceIdr,
    this.incomeCategory,
    this.expenseCategory,
  });
  final String name;
  final LegacyDate openingDate;
  final BigInt openingBalanceIdr;
  final String? incomeCategory;
  final String? expenseCategory;
}

class LegacyImportPlanOptions {
  LegacyImportPlanOptions({
    required Map<String, LegacyHabitOptions> habits,
    required this.wallet,
    required this.backupChoice,
  }) : habits = Map.unmodifiable(habits);
  final Map<String, LegacyHabitOptions> habits;
  final LegacyWalletOptions? wallet;
  final LegacyBackupChoice backupChoice;
}

/// Read-only proposal, not approval and not a guarantee of downstream effects.
class LegacyImportPlanPreview {
  LegacyImportPlanPreview._({
    required this.target,
    required this.options,
    required this.incomeIdr,
    required this.expenseIdr,
    required this.proposedWalletBalanceIdr,
    required List<String> matchingWalletIds,
    required Map<String, List<String>> matchingCategoryIds,
    required this.token,
  }) : matchingWalletIds = List.unmodifiable(matchingWalletIds),
       matchingCategoryIds = Map.unmodifiable({
         for (final entry in matchingCategoryIds.entries)
           entry.key: List<String>.unmodifiable(entry.value),
       });
  final LegacyTargetPreview target;
  final LegacyImportPlanOptions options;
  final BigInt incomeIdr;
  final BigInt expenseIdr;

  /// Based only on the proposed new wallet and supplied money entries; it
  /// excludes existing wallets and cannot account for unreported transactions.
  final BigInt? proposedWalletBalanceIdr;
  final List<String> matchingWalletIds;
  final Map<String, List<String>> matchingCategoryIds;
  final String token;

  /// Existing rewards, scores and achievements have not yet been simulated.
  String get downstreamImpact => 'unknown';
}

/// Builds a read-only proposal bound to source, settings, day and target state.
/// It never authorizes writes; the final importer must revalidate in its own
/// transaction after displaying and confirming the complete proposal.
class LegacyImportPlanPreviewer {
  const LegacyImportPlanPreviewer(this._db, this._clock);
  final AppDatabase _db;
  final AppClock _clock;

  Future<LegacyImportPlanPreview> preview({
    required LegacyInterpretation interpretation,
    required LegacySourceDecisions sourceDecisions,
    required LegacyInterpretationChoices choices,
    required LegacyTargetMode mode,
    required LegacyImportPlanOptions options,
  }) => _db.transaction(() async {
    final target = await LegacyTargetPreviewService(_db, _clock).preview(
      interpretation: interpretation,
      sourceDecisions: sourceDecisions,
      choices: choices,
      mode: mode,
    );
    final entries = target.entries;
    final symbols = <String>{};
    final money = <LegacyInterpretedLine>[];
    for (final entry in entries) {
      final source = entry.reviewed.source;
      final date = entry.reviewed.date;
      if (source is LegacySymbolLine) {
        symbols.add(source.symbol);
        if (date == null || date.iso.compareTo(target.localDate) > 0) {
          throw StateError('A habit date is missing or in the future');
        }
        for (final recovery in entry.recoveries.values) {
          if (recovery.date.iso.compareTo(target.localDate) > 0) {
            throw StateError('A recovery date is in the future');
          }
        }
      } else if (source is LegacyMoneyLine) {
        if (date == null ||
            date.iso.compareTo(target.localDate) > 0 ||
            entry.reviewed.amount == null) {
          throw StateError(
            'A money entry has a missing or future date or amount',
          );
        }
        money.add(entry);
      }
    }
    if (symbols.isEmpty && money.isEmpty) {
      throw StateError('No entries to preview');
    }
    if (options.habits.keys.toSet().difference(symbols).isNotEmpty ||
        symbols.difference(options.habits.keys.toSet()).isNotEmpty) {
      throw StateError(
        'Every symbol needs exactly one explicit habit configuration',
      );
    }
    for (final entry in entries) {
      final source = entry.reviewed.source;
      if (source is! LegacySymbolLine) continue;
      final setting = options.habits[source.symbol]!;
      if (setting.category.trim().isEmpty || !setting.dailyScheduleConfirmed) {
        throw StateError('Habit category and daily schedule must be explicit');
      }
      if (entry.recoveries.isNotEmpty && !setting.recoveryEnabled) {
        throw StateError('Recovery must be enabled for recovered entries');
      }
      if (entry.habit!.tracking == LegacyTracking.avoidance &&
          setting.recoveryEnabled) {
        throw StateError('Avoidance habits do not support recovery');
      }
    }
    final wallet = options.wallet;
    if (money.isNotEmpty && wallet == null) {
      throw StateError('A wallet is required');
    }
    var income = BigInt.zero;
    var expense = BigInt.zero;
    final max = BigInt.parse('9223372036854775807');
    final min = -max - BigInt.one;
    if (wallet != null) {
      if (wallet.name.trim().isEmpty ||
          !_validDate(wallet.openingDate) ||
          wallet.openingDate.iso.compareTo(target.localDate) > 0 ||
          wallet.openingBalanceIdr < min ||
          wallet.openingBalanceIdr > max) {
        throw StateError('Wallet name, opening date or balance is invalid');
      }
      for (final entry in money) {
        if (entry.reviewed.date!.iso.compareTo(wallet.openingDate.iso) < 0) {
          throw StateError('A money entry is before the wallet opening date');
        }
        final amount = entry.reviewed.amount!;
        if (entry.moneyKind == LegacyMoneyKind.income) {
          if (amount > BigInt.zero &&
              (wallet.incomeCategory?.trim().isEmpty ?? true)) {
            throw StateError('A category is required for positive income');
          }
          income += amount;
        } else if (entry.moneyKind == LegacyMoneyKind.expense) {
          if (amount > BigInt.zero &&
              (wallet.expenseCategory?.trim().isEmpty ?? true)) {
            throw StateError('A category is required for positive expense');
          }
          expense += amount;
        } else {
          throw StateError('Money meaning must be explicit');
        }
      }
    }
    final balance = wallet == null
        ? null
        : wallet.openingBalanceIdr + income - expense;
    if (income > max ||
        expense > max ||
        (balance != null && (balance < min || balance > max))) {
      throw StateError(
        'Proposed finance totals exceed supported integer range',
      );
    }
    final matches = <String>[];
    final categoryMatches = <String, List<String>>{};
    if (wallet != null) {
      final rows = await _db
          .customSelect('SELECT id, name FROM finance_wallets')
          .get();
      for (final row in rows) {
        if (row.read<String>('name').trim().toLowerCase() ==
            wallet.name.trim().toLowerCase()) {
          matches.add(row.read<String>('id'));
        }
      }
      final desired = {
        'income': wallet.incomeCategory,
        'expense': wallet.expenseCategory,
      };
      final categories = await _db
          .customSelect('SELECT id, name, kind FROM finance_categories')
          .get();
      for (final row in categories) {
        final kind = row.read<String>('kind');
        final name = desired[kind]?.trim();
        if (name != null &&
            name.isNotEmpty &&
            row.read<String>('name').trim().toLowerCase() ==
                name.toLowerCase()) {
          (categoryMatches[kind] ??= []).add(row.read<String>('id'));
        }
      }
      for (final values in categoryMatches.values) {
        values.sort();
      }
      matches.sort();
    }
    final keys = options.habits.keys.toList()..sort();
    final canonical = [
      'legacy-import-plan-v1',
      target.token,
      options.backupChoice.name,
      [
        for (final key in keys)
          [
            key,
            options.habits[key]!.category,
            options.habits[key]!.priority.name,
            options.habits[key]!.recoveryEnabled,
            options.habits[key]!.includeInScore,
            options.habits[key]!.includeInStreak,
            options.habits[key]!.includeInRewards,
            options.habits[key]!.dailyScheduleConfirmed,
          ],
      ],
      if (wallet == null)
        null
      else
        [
          wallet.name,
          wallet.openingDate.iso,
          wallet.openingBalanceIdr.toString(),
          wallet.incomeCategory,
          wallet.expenseCategory,
        ],
    ];
    final digest = await Sha256().hash(utf8.encode(jsonEncode(canonical)));
    final token = digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final current = _clock.now().toLocal();
    if (LegacyDate(current.year, current.month, current.day).iso !=
        target.localDate) {
      throw StateError('Local day changed during preview');
    }
    return LegacyImportPlanPreview._(
      target: target,
      options: options,
      incomeIdr: income,
      expenseIdr: expense,
      proposedWalletBalanceIdr: balance,
      matchingWalletIds: matches,
      matchingCategoryIds: categoryMatches,
      token: token,
    );
  });

  /// Rechecks the complete proposal. This does not lock or authorize writes.
  Future<bool> isStillCurrent({
    required LegacyImportPlanPreview previous,
    required LegacyInterpretation interpretation,
    required LegacySourceDecisions sourceDecisions,
    required LegacyInterpretationChoices choices,
    required LegacyTargetMode mode,
    required LegacyImportPlanOptions options,
  }) async {
    final current = await preview(
      interpretation: interpretation,
      sourceDecisions: sourceDecisions,
      choices: choices,
      mode: mode,
      options: options,
    );
    return previous.token == current.token;
  }

  bool _validDate(LegacyDate date) {
    if (date.year < 1 ||
        date.year > 9999 ||
        date.month < 1 ||
        date.month > 12 ||
        date.day < 1) {
      return false;
    }
    final check = DateTime.utc(date.year, date.month, date.day);
    return check.year == date.year &&
        check.month == date.month &&
        check.day == date.day;
  }
}
