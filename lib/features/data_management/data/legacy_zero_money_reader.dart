import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../habits/domain/habit_schedule.dart';

enum LegacyZeroMoneyKind { income, expense }

/// A report of zero movement, not a transaction or an inferred activity time.
class LegacyZeroMoneyObservation {
  const LegacyZeroMoneyObservation({
    required this.id,
    required this.walletId,
    required this.kind,
    required this.date,
    required this.recordedAtUtc,
  });

  final String id;
  final String walletId;
  final LegacyZeroMoneyKind kind;
  final LocalDate date;
  final DateTime recordedAtUtc;
}

/// Read-only access; historical creation requires the future confirmed importer.
class LegacyZeroMoneyReader {
  const LegacyZeroMoneyReader(this._db);
  final AppDatabase _db;

  Future<List<LegacyZeroMoneyObservation>> readAll() => _read();

  Future<List<LegacyZeroMoneyObservation>> readForWallet(String walletId) =>
      _read(walletId: walletId);

  Future<List<LegacyZeroMoneyObservation>> _read({String? walletId}) async {
    final where = walletId == null ? '' : 'WHERE wallet_id = ?';
    final rows = await _db
        .customSelect(
          '''SELECT id, wallet_id, kind, local_date, recorded_at_utc_us
         FROM legacy_zero_money_observations
         $where ORDER BY local_date DESC, id''',
          variables: [if (walletId != null) Variable<String>(walletId)],
        )
        .get();
    return List.unmodifiable(
      rows.map((row) {
        final raw = row.read<String>('local_date');
        return LegacyZeroMoneyObservation(
          id: row.read<String>('id'),
          walletId: row.read<String>('wallet_id'),
          kind: LegacyZeroMoneyKind.values.byName(row.read<String>('kind')),
          date: LocalDate(
            int.parse(raw.substring(0, 4)),
            int.parse(raw.substring(5, 7)),
            int.parse(raw.substring(8, 10)),
          ),
          recordedAtUtc: DateTime.fromMicrosecondsSinceEpoch(
            row.read<int>('recorded_at_utc_us'),
            isUtc: true,
          ),
        );
      }),
    );
  }
}
