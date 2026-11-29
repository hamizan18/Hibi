import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/security/privacy_deletion_service.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/backup_restore_service.dart';
import 'package:hibi/features/data_management/data/legacy_zero_money_reader.dart';
import 'package:hibi/features/finance/data/finance_service.dart';
import 'package:hibi/features/habits/domain/habit_schedule.dart';

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime.utc(2025, 1, 5, 12);
}

void main() {
  test('explicit zero survives backup without becoming a transaction or changing balance', () async {
    final source = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);
    final clock = _Clock();
    await FinanceService(source, clock).createWallet(
      id: 'test-wallet',
      auditId: 'test-audit',
      name: 'Test',
      openingBalanceIdr: 42,
      openingDate: LocalDate(2025, 1, 1),
    );
    await source.customStatement(
      "INSERT INTO legacy_zero_money_observations VALUES ('test-zero', 'test-wallet', 'expense', '2025-01-03', 123)",
    );
    final backup = await BackupRestoreService(source, clock)
        .createEncryptedBackup(
          passphrase: 'synthetic-passphrase',
          recordHistory: false,
        );
    await BackupRestoreService(target, clock).restoreFromBackup(
      encryptedEnvelope: backup,
      passphrase: 'synthetic-passphrase',
      confirmFullReplace: true,
    );
    final observations = await LegacyZeroMoneyReader(target)
        .readForWallet('test-wallet');
    expect(observations.single.kind, LegacyZeroMoneyKind.expense);
    expect(observations.single.date, LocalDate(2025, 1, 3));
    expect(observations.single.recordedAtUtc.microsecondsSinceEpoch, 123);
    expect(await LegacyZeroMoneyReader(target).readForWallet('other'), isEmpty);
    final finance = FinanceService(target, clock);
    expect(await finance.readTransactions(), isEmpty);
    final dashboard = await finance.readDashboardSnapshot(
      startInclusive: LocalDate(2025, 1, 1),
      endInclusive: LocalDate(2025, 1, 5),
    );
    expect(dashboard.walletBalances.single.currentBalanceIdr, 42);
    expect(dashboard.zeroMoneyObservations.single.id, 'test-zero');
    await PrivacyDeletionService(target, clock).permanentlyWipeAllLocalData(
      confirmationPhrase: PrivacyDeletionService.confirmWipeAllPhrase,
    );
    expect(
      await LegacyZeroMoneyReader(target).readForWallet('test-wallet'),
      isEmpty,
    );
  });

  test('database rejects invalid dates, kinds and missing wallets', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await FinanceService(db, _Clock()).createWallet(
      id: 'test-wallet',
      auditId: 'test-audit',
      name: 'Test',
      openingBalanceIdr: 0,
      openingDate: LocalDate(2025, 1, 1),
    );
    for (final statement in [
      "INSERT INTO legacy_zero_money_observations VALUES ('a', 'test-wallet', 'other', '2025-01-03', 1)",
      "INSERT INTO legacy_zero_money_observations VALUES ('b', 'test-wallet', 'expense', '2025-02-30', 1)",
      "INSERT INTO legacy_zero_money_observations VALUES ('c', 'missing-wallet', 'expense', '2025-01-03', 1)",
    ]) {
      await expectLater(
        db.customStatement(statement),
        throwsA(isA<Exception>()),
      );
    }
  });
}
