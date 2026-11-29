import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/database/app_database.dart';
import '../../../core/security/privacy_deletion_service.dart';
import '../../../core/services/app_clock.dart';
import '../../finance/data/finance_service.dart';
import '../../finance/domain/finance_models.dart';
import '../../gamification/data/gamification_service.dart';
import '../../habits/data/habit_creation_audit.dart';
import '../../habits/data/habit_metadata_store.dart';
import '../../habits/data/habit_schedule_store.dart';
import '../../habits/domain/habit_metadata.dart';
import '../../habits/domain/habit_schedule.dart';
import '../domain/legacy_import_plan.dart';
import '../domain/legacy_interpretation.dart';
import '../domain/legacy_note_parser.dart';
import '../domain/legacy_source_review.dart';
import 'backup_restore_service.dart';
import 'legacy_import_plan_preview.dart';
import 'legacy_plan_compiler.dart';
import 'legacy_target_preview.dart';

/// A replacement is refused unless Android can confirm there are no pending or
/// visible Hibi notifications. No platform error is treated as a clear state.
abstract interface class LegacyNotificationGuard {
  Future<void> verifyClear();
}

class AndroidLegacyNotificationGuard implements LegacyNotificationGuard {
  AndroidLegacyNotificationGuard([FlutterLocalNotificationsPlugin? plugin])
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();
  final FlutterLocalNotificationsPlugin _plugin;

  @override
  Future<void> verifyClear() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Android verification is required');
    }
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
    final pending = await _plugin.pendingNotificationRequests();
    final active = await _plugin.getActiveNotifications();
    if (pending.isNotEmpty || active.isNotEmpty) {
      throw StateError('Clear Hibi notifications before replacing data');
    }
  }
}

class LegacyImportOutcome {
  const LegacyImportOutcome({
    required this.habitCount,
    required this.moneyEntryCount,
    required this.backupPath,
  });
  final int habitCount;
  final int moneyEntryCount;
  final String? backupPath;
}

/// A confirmed preview is revalidated and committed in a single transaction.
/// This service never infers source meanings or historical activity instants.
class LegacyImportExecutor {
  LegacyImportExecutor(
    this._db,
    this._clock, {
    LegacyNotificationGuard? notificationGuard,
    Future<Directory> Function()? backupDirectory,
  }) : _notificationGuard =
           notificationGuard ?? AndroidLegacyNotificationGuard(),
       _backupDirectory = backupDirectory ?? getApplicationDocumentsDirectory;

  static const confirmPreserve = 'IMPORT DATA';
  static const confirmReplace = 'REPLACE DATA';
  static const confirmReplaceWithoutBackup = 'REPLACE WITHOUT BACKUP';

  final AppDatabase _db;
  final AppClock _clock;
  final LegacyNotificationGuard _notificationGuard;
  final Future<Directory> Function() _backupDirectory;
  final Random _random = Random.secure();

  String _id() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<LegacyImportOutcome> execute({
    required LegacyInterpretation interpretation,
    required LegacySourceDecisions sourceDecisions,
    required LegacyInterpretationChoices choices,
    required LegacyTargetMode mode,
    required LegacyImportPlanOptions options,
    required String confirmedPreviewToken,
    required String confirmationPhrase,
    String? backupPassphrase,
  }) async {
    final skip =
        options.backupChoice ==
        LegacyBackupChoice.skipWithExplicitAcknowledgement;
    if (skip && mode != LegacyTargetMode.replace) {
      throw StateError('Keeping existing data requires an encrypted backup');
    }
    final requiredPhrase = mode == LegacyTargetMode.preserve
        ? confirmPreserve
        : skip
        ? confirmReplaceWithoutBackup
        : confirmReplace;
    if (confirmationPhrase != requiredPhrase) {
      throw StateError('Confirmation does not match the requested operation');
    }
    if (confirmedPreviewToken.isEmpty) {
      throw StateError('A confirmed preview is required');
    }
    if (!skip &&
        (backupPassphrase == null ||
            backupPassphrase.length <
                BackupRestoreService.minPassphraseLength)) {
      throw StateError('A backup passphrase is required');
    }

    return _db.transaction(() async {
      final preview = await LegacyImportPlanPreviewer(_db, _clock).preview(
        interpretation: interpretation,
        sourceDecisions: sourceDecisions,
        choices: choices,
        mode: mode,
        options: options,
      );
      if (preview.token != confirmedPreviewToken) {
        throw StateError('Preview changed; review it again');
      }
      final names = <String>{};
      for (final habit in choices.habits.values) {
        if (!names.add(habit.name.trim().toLowerCase())) {
          throw StateError('Habit names conflict');
        }
      }
      if (preview.target.conflicts.any(
        (c) =>
            c.kind == 'duplicateSourceDay' ||
            c.kind == 'duplicateProposedNameDay',
      )) {
        throw StateError('Source entries conflict');
      }
      if (mode == LegacyTargetMode.preserve &&
          (preview.target.conflicts.isNotEmpty ||
              preview.matchingWalletIds.isNotEmpty ||
              preview.matchingCategoryIds.isNotEmpty)) {
        throw StateError('Existing data conflicts; review names and dates');
      }
      final fingerprints = await _fingerprints(preview);
      for (final fingerprint in fingerprints.habits.values) {
        final row = await _db
            .customSelect(
              'SELECT 1 FROM legacy_habit_import_receipts WHERE fingerprint = ?',
              variables: [Variable<String>(fingerprint)],
            )
            .getSingleOrNull();
        if (row != null) {
          throw StateError('These habit records were already imported');
        }
      }
      if (fingerprints.wallet != null) {
        final row = await _db
            .customSelect(
              'SELECT 1 FROM legacy_wallet_import_receipts WHERE fingerprint = ?',
              variables: [Variable<String>(fingerprints.wallet!)],
            )
            .getSingleOrNull();
        if (row != null) {
          throw StateError('These money records were already imported');
        }
      }
      if (mode == LegacyTargetMode.replace) {
        final reminder = await _db
            .customSelect('SELECT 1 FROM habit_reminders LIMIT 1')
            .getSingleOrNull();
        if (reminder != null) {
          throw StateError('Existing reminders need review before replacement');
        }
        await _notificationGuard.verifyClear();
      }
      String? backupPath;
      if (!skip) backupPath = await _writeVerifiedBackup(backupPassphrase!);
      // Re-read after platform and filesystem work while still in this transaction.
      final current = await LegacyImportPlanPreviewer(_db, _clock).preview(
        interpretation: interpretation,
        sourceDecisions: sourceDecisions,
        choices: choices,
        mode: mode,
        options: options,
      );
      if (current.token != confirmedPreviewToken) {
        throw StateError('Preview changed; review it again');
      }
      if (mode == LegacyTargetMode.replace) {
        await PrivacyDeletionService(_db, _clock).permanentlyWipeAllLocalData(
          confirmationPhrase: PrivacyDeletionService.confirmWipeAllPhrase,
        );
      }
      final now = _clock.now().toLocal();
      final recorded = now.toUtc();
      final currentDay = LegacyDate(now.year, now.month, now.day).iso;
      if (currentDay != current.target.localDate) {
        throw StateError('Local day changed; review again');
      }
      final habitIds = <String, _ImportedHabit>{};
      for (final symbol in fingerprints.habits.keys) {
        final habit = choices.habits[symbol]!;
        final setting = options.habits[symbol]!;
        habitIds[symbol] = await _createHabit(symbol, habit, setting, recorded);
        await _db.customStatement(
          'INSERT INTO legacy_habit_import_receipts (fingerprint, habit_id) VALUES (?, ?)',
          [fingerprints.habits[symbol], habitIds[symbol]!.habitId],
        );
      }
      String? walletId;
      String? incomeCategory;
      String? expenseCategory;
      final wallet = options.wallet;
      final finance = FinanceService(_db, _CapturedClock(recorded));
      if (wallet != null) {
        walletId = _id();
        await finance.createWallet(
          id: walletId,
          auditId: _id(),
          name: wallet.name,
          openingBalanceIdr: wallet.openingBalanceIdr.toInt(),
          openingDate: _localDate(wallet.openingDate),
        );
        if (preview.incomeIdr > BigInt.zero) {
          incomeCategory = _id();
          await finance.createCategory(
            id: incomeCategory,
            auditId: _id(),
            name: wallet.incomeCategory!,
            kind: FinanceCategoryKind.income,
          );
        }
        if (preview.expenseIdr > BigInt.zero) {
          expenseCategory = _id();
          await finance.createCategory(
            id: expenseCategory,
            auditId: _id(),
            name: wallet.expenseCategory!,
            kind: FinanceCategoryKind.expense,
          );
        }
        if (fingerprints.wallet != null) {
          await _db.customStatement(
            'INSERT INTO legacy_wallet_import_receipts (fingerprint, wallet_id) VALUES (?, ?)',
            [fingerprints.wallet, walletId],
          );
        }
      }
      final entries = const LegacyPlanCompiler().compile(preview);
      var moneyCount = 0;
      for (final entry in entries) {
        switch (entry) {
          case LegacyPlannedCounter():
            await _writeCounter(entry, habitIds[entry.symbol]!, recorded);
          case LegacyPlannedChecklist():
            await _writeChecklist(entry, habitIds[entry.symbol]!, recorded);
          case LegacyPlannedAvoidance():
            await _writeAvoidance(entry, habitIds[entry.symbol]!, recorded);
          case LegacyPlannedMoney():
            moneyCount++;
            if (walletId == null) throw StateError('A wallet is required');
            if (entry.isZeroObservation) {
              await _db.customStatement(
                'INSERT INTO legacy_zero_money_observations (id, wallet_id, kind, local_date, recorded_at_utc_us) VALUES (?, ?, ?, ?, ?)',
                [
                  _id(),
                  walletId,
                  entry.kind.name,
                  entry.date.iso,
                  recorded.microsecondsSinceEpoch,
                ],
              );
            } else {
              final isIncome = entry.kind == LegacyMoneyKind.income;
              await finance.createTransaction(
                id: _id(),
                auditId: _id(),
                walletId: walletId,
                categoryId: (isIncome ? incomeCategory : expenseCategory)!,
                type: isIncome
                    ? FinanceTransactionType.income
                    : FinanceTransactionType.expense,
                amountIdr: entry.amountIdr.toInt(),
                localDate: _localDate(entry.date),
              );
            }
        }
      }
      await GamificationService(
        _db,
        _CapturedClock(recorded),
      ).reconcileInCurrentTransaction();
      final foreignKeys = await _db
          .customSelect('PRAGMA foreign_key_check')
          .get();
      if (foreignKeys.isNotEmpty) {
        throw StateError('Import failed integrity validation');
      }
      return LegacyImportOutcome(
        habitCount: habitIds.length,
        moneyEntryCount: moneyCount,
        backupPath: backupPath,
      );
    });
  }

  Future<String> _writeVerifiedBackup(String passphrase) async {
    final service = BackupRestoreService(_db, _clock);
    final envelope = await service.createEncryptedBackup(
      passphrase: passphrase,
      recordHistory: false,
    );
    final base = await _backupDirectory();
    final dir = Directory(p.join(base.path, 'hibi_exports'));
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, 'hibi_preimport_${_id()}.enc.json'));
    await file.create(exclusive: true);
    await file.writeAsString(envelope, flush: true);
    final saved = await file.readAsString();
    if (saved != envelope) throw StateError('Backup verification failed');
    await service.previewBackup(
      encryptedEnvelope: saved,
      passphrase: passphrase,
    );
    return file.path;
  }

  Future<_ImportedHabit> _createHabit(
    String symbol,
    LegacyHabitInterpretation habit,
    LegacyHabitOptions options,
    DateTime recorded,
  ) async {
    final habitId = _id(), versionId = _id(), lifecycleId = _id();
    final timestamp = recorded.microsecondsSinceEpoch;
    final date = habit.startDate.iso;
    await _db.customStatement(
      'INSERT INTO habits (id, created_at_utc_us) VALUES (?, ?)',
      [habitId, timestamp],
    );
    await _db.customStatement(
      'INSERT INTO habit_versions (id, habit_id, name, effective_start, effective_end, created_at_utc_us, revision) VALUES (?, ?, ?, ?, NULL, ?, 1)',
      [versionId, habitId, habit.name.trim(), date, timestamp],
    );
    final items = <String>[];
    switch (habit.tracking) {
      case LegacyTracking.counter:
        await _db.customStatement(
          'INSERT INTO habit_counter_targets (habit_version_id, target_count, unit) VALUES (?, ?, ?)',
          [versionId, habit.counterTarget, habit.counterUnit!.trim()],
        );
      case LegacyTracking.checklist:
        for (var index = 0; index < habit.checklistItems.length; index++) {
          final id = _id();
          items.add(id);
          await _db.customStatement(
            'INSERT INTO habit_checklist_items (id, habit_version_id, label, display_order, recovery_enabled) VALUES (?, ?, ?, ?, ?)',
            [
              id,
              versionId,
              habit.checklistItems[index].trim(),
              index,
              options.recoveryEnabled ? 1 : 0,
            ],
          );
        }
      case LegacyTracking.avoidance:
        await _db.customStatement(
          'INSERT INTO habit_avoidance_targets (habit_version_id, max_incidents) VALUES (?, ?)',
          [versionId, habit.avoidanceMaximum],
        );
    }
    final metadata = HabitMetadata(
      symbol: symbol,
      category: options.category,
      priority: options.priority,
      isPrivate: habit.isPrivate,
      recoveryEnabled: options.recoveryEnabled,
      includeInScore: options.includeInScore,
      includeInStreak: options.includeInStreak,
      includeInRewards: options.includeInRewards,
    );
    await HabitMetadataStore(_db).insert(versionId, metadata);
    await HabitScheduleStore(_db)
        .insert(versionId, DailySchedule(start: _localDate(habit.startDate)));
    await _db.customStatement(
      'INSERT INTO habit_lifecycle_events (id, habit_id, effective_date, previous_state, state, reason, created_at_utc_us) VALUES (?, ?, ?, NULL, ?, NULL, ?)',
      [lifecycleId, habitId, date, 'active', timestamp],
    );
    if (habit.tracking == LegacyTracking.counter) {
      await _db.customStatement(
        'INSERT INTO habit_version_audit (id, habit_id, operation, previous_values, updated_values, occurred_at_utc_us) VALUES (?, ?, ?, NULL, ?, ?)',
        [
          _id(),
          habitId,
          'create',
          jsonEncode({
            'version_id': versionId,
            'name': habit.name.trim(),
            'effective_start': date,
            'effective_end': null,
            'revision': 1,
            'target_count': habit.counterTarget,
            'unit': habit.counterUnit!.trim(),
            'schedule': {
              'recurrence': 'daily',
              'start_date': date,
              'end_exclusive': null,
              'weekdays': null,
            },
            'lifecycle': {
              'event_id': lifecycleId,
              'state': 'active',
              'effective_date': date,
            },
          }),
          timestamp,
        ],
      );
    } else {
      await writeNonCounterCreationAudit(
        _db,
        habitId: habitId,
        versionId: versionId,
        lifecycleEventId: lifecycleId,
        trackingType: habit.tracking.name,
      );
    }
    return _ImportedHabit(habitId, versionId, habit, items);
  }

  Future<void> _writeCounter(
    LegacyPlannedCounter entry,
    _ImportedHabit habit,
    DateTime recorded,
  ) async {
    if (entry.disposition == LegacyCounterDisposition.missing) return;
    final occurrence = _id(), timestamp = recorded.microsecondsSinceEpoch;
    final target = habit.definition.counterTarget!;
    await _db.customStatement(
      'INSERT INTO habit_occurrences (id, habit_id, habit_version_id, local_date, target_count, unit) VALUES (?, ?, ?, ?, ?, ?)',
      [
        occurrence,
        habit.habitId,
        habit.versionId,
        entry.date.iso,
        target,
        habit.definition.counterUnit!.trim(),
      ],
    );
    final quantity = entry.quantity!.toInt();
    if (entry.disposition == LegacyCounterDisposition.observedZero) {
      await _db.customStatement(
        'INSERT INTO habit_counter_zero_observations (occurrence_id, recorded_at_utc_us, is_imported_date_only) VALUES (?, ?, 1)',
        [occurrence, timestamp],
      );
    } else if (quantity > 0) {
      final event = _id();
      await _db.customStatement(
        'INSERT INTO habit_counter_events (id, occurrence_id, quantity, occurred_at_utc_us, is_imported_date_only) VALUES (?, ?, ?, ?, 1)',
        [event, occurrence, quantity, timestamp],
      );
      await _db.customStatement(
        'INSERT INTO habit_counter_event_audit (event_id, occurrence_id, quantity, occurred_at_utc_us, is_imported_date_only) VALUES (?, ?, ?, ?, 1)',
        [event, occurrence, quantity, timestamp],
      );
    }
    if (entry.disposition == LegacyCounterDisposition.failed ||
        entry.disposition == LegacyCounterDisposition.recovered) {
      await _db.customStatement(
        'INSERT INTO habit_counter_resolutions (id, occurrence_id, state, reason, target_count, progress_total, occurred_at_utc_us, is_imported_date_only) VALUES (?, ?, ?, NULL, ?, ?, ?, 1)',
        [_id(), occurrence, 'failed', target, quantity, timestamp],
      );
    }
    if (entry.disposition == LegacyCounterDisposition.recovered) {
      final recovery = entry.recovery!;
      final recovered = recovery.quantity!.toInt();
      await _db.customStatement(
        'INSERT INTO habit_counter_recoveries (id, occurrence_id, recovery_local_date, quantity, original_target_count, original_progress_total, remaining_deficit, note, occurred_at_utc_us, is_imported_date_only) VALUES (?, ?, ?, ?, ?, ?, ?, NULL, ?, 1)',
        [
          _id(),
          occurrence,
          recovery.date.iso,
          recovered,
          target,
          quantity,
          target - quantity - recovered,
          timestamp,
        ],
      );
    }
  }

  Future<void> _writeChecklist(
    LegacyPlannedChecklist entry,
    _ImportedHabit habit,
    DateTime recorded,
  ) async {
    if (entry.items.every(
      (item) => item.disposition == LegacyChecklistDisposition.missing,
    )) {
      return;
    }
    final occurrence = _id(), timestamp = recorded.microsecondsSinceEpoch;
    await _db.customStatement(
      'INSERT INTO habit_checklist_occurrences (id, habit_id, habit_version_id, local_date) VALUES (?, ?, ?, ?)',
      [occurrence, habit.habitId, habit.versionId, entry.date.iso],
    );
    for (var index = 0; index < entry.items.length; index++) {
      final item = entry.items[index];
      if (item.disposition == LegacyChecklistDisposition.missing) continue;
      final log = _id();
      final state = item.disposition == LegacyChecklistDisposition.completed
          ? 'completed'
          : 'failed';
      await _db.customStatement(
        'INSERT INTO habit_checklist_item_logs (id, occurrence_id, item_id, state, reason, occurred_at_utc_us, is_imported_date_only) VALUES (?, ?, ?, ?, NULL, ?, 1)',
        [log, occurrence, habit.itemIds[index], state, timestamp],
      );
      if (item.disposition == LegacyChecklistDisposition.recovered) {
        await _db.customStatement(
          'INSERT INTO habit_checklist_item_recoveries (id, item_log_id, occurrence_id, item_id, recovery_local_date, note, occurred_at_utc_us, is_imported_date_only) VALUES (?, ?, ?, ?, ?, NULL, ?, 1)',
          [
            _id(),
            log,
            occurrence,
            habit.itemIds[index],
            item.recoveryDate!.iso,
            timestamp,
          ],
        );
      }
    }
  }

  Future<void> _writeAvoidance(
    LegacyPlannedAvoidance entry,
    _ImportedHabit habit,
    DateTime recorded,
  ) async {
    if (entry.disposition == LegacyAvoidanceDisposition.missing) return;
    final occurrence = _id(), timestamp = recorded.microsecondsSinceEpoch;
    await _db.customStatement(
      'INSERT INTO habit_avoidance_occurrences (id, habit_id, habit_version_id, local_date, max_incidents) VALUES (?, ?, ?, ?, ?)',
      [
        occurrence,
        habit.habitId,
        habit.versionId,
        entry.date.iso,
        habit.definition.avoidanceMaximum,
      ],
    );
    for (var i = 0; i < entry.incidentCount; i++) {
      await _db.customStatement(
        'INSERT INTO habit_avoidance_incidents (id, occurrence_id, note, occurred_at_utc_us, is_imported_date_only) VALUES (?, ?, NULL, ?, 1)',
        [_id(), occurrence, timestamp],
      );
    }
    await _db.customStatement(
      'INSERT INTO habit_avoidance_resolutions (id, occurrence_id, state, incident_count_snapshot, reason, occurred_at_utc_us, is_imported_date_only) VALUES (?, ?, ?, ?, NULL, ?, 1)',
      [
        _id(),
        occurrence,
        entry.disposition == LegacyAvoidanceDisposition.confirmed
            ? 'confirmed_completed'
            : 'failed',
        entry.incidentCount,
        timestamp,
      ],
    );
  }

  Future<({Map<String, String> habits, String? wallet})> _fingerprints(
    LegacyImportPlanPreview preview,
  ) async {
    final bySymbol = <String, List<String>>{};
    final money = <String>[];
    for (final entry in preview.target.entries) {
      final source = entry.reviewed.source;
      if (source is LegacySymbolLine) {
        final value = jsonEncode([
          entry.reviewed.date!.iso,
          [
            for (final marker in source.markers)
              [marker.kind.name, marker.integer?.toString()],
          ],
        ]);
        (bySymbol[source.symbol] ??= []).add(value);
      } else if (source is LegacyMoneyLine) {
        money.add(
          jsonEncode([
            entry.reviewed.date!.iso,
            source.kind.name,
            entry.reviewed.amount!.toString(),
          ]),
        );
      }
    }
    Future<String> digest(Object value) async {
      final hash = await Sha256().hash(utf8.encode(jsonEncode(value)));
      return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    }

    final habits = <String, String>{};
    final symbols = bySymbol.keys.toList()..sort();
    for (final symbol in symbols) {
      final lines = bySymbol[symbol]!..sort();
      habits[symbol] = await digest(['legacy-habit-v1', symbol, lines]);
    }
    money.sort();
    return (
      habits: habits,
      wallet: money.isEmpty ? null : await digest(['legacy-money-v1', money]),
    );
  }
}

class _ImportedHabit {
  const _ImportedHabit(
    this.habitId,
    this.versionId,
    this.definition,
    this.itemIds,
  );
  final String habitId;
  final String versionId;
  final LegacyHabitInterpretation definition;
  final List<String> itemIds;
}

class _CapturedClock implements AppClock {
  const _CapturedClock(this.instant);
  final DateTime instant;
  @override
  DateTime now() => instant;
}

LocalDate _localDate(LegacyDate date) =>
    LocalDate(date.year, date.month, date.day);
