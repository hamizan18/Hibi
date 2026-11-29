import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/security/privacy_deletion_service.dart';
import 'package:hibi/core/services/app_clock.dart';

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime.utc(2025, 1, 5);
}

void main() {
  test('confirmed wipe removes related records while retaining database protections', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement("INSERT INTO habits VALUES ('test-habit', 1)");
    await db.customStatement(
      "INSERT INTO habit_versions (id, habit_id, name, effective_start, created_at_utc_us, revision) VALUES ('test-version', 'test-habit', 'Test', '2025-01-01', 1, 1)",
    );
    await db.customStatement(
      "INSERT INTO habit_counter_targets VALUES ('test-version', 5, 'units')",
    );
    await db.customStatement(
      "INSERT INTO habit_occurrences VALUES ('test-day', 'test-habit', 'test-version', '2025-01-02', 5, 'units')",
    );
    await db.customStatement(
      "INSERT INTO habit_counter_events (id, occurrence_id, quantity, occurred_at_utc_us) VALUES ('test-event', 'test-day', 1, 1)",
    );

    final service = PrivacyDeletionService(db, _Clock());
    await service.permanentlyWipeAllLocalData(
      confirmationPhrase: PrivacyDeletionService.confirmWipeAllPhrase,
    );

    for (final table in [
      'habits',
      'habit_versions',
      'habit_occurrences',
      'habit_counter_events',
    ]) {
      expect(
        (await db.customSelect('SELECT COUNT(*) AS n FROM $table').getSingle())
            .read<int>('n'),
        0,
      );
    }
    expect(
      (await db.customSelect('PRAGMA foreign_keys').getSingle()).read<int>(
        'foreign_keys',
      ),
      1,
    );
    expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    final trigger = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'trigger' AND name = 'habit_occurrences_validate_insert'",
        )
        .getSingleOrNull();
    expect(trigger, isNotNull);
  });

  test(
    'a later transaction failure restores wiped rows and triggers',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement("INSERT INTO habits VALUES ('test-habit', 1)");
      final service = PrivacyDeletionService(db, _Clock());
      await expectLater(
        db.transaction(() async {
          await service.permanentlyWipeAllLocalData(
            confirmationPhrase: PrivacyDeletionService.confirmWipeAllPhrase,
          );
          throw StateError('synthetic failure');
        }),
        throwsStateError,
      );
      expect(
        (await db.customSelect('SELECT COUNT(*) AS n FROM habits').getSingle())
            .read<int>('n'),
        1,
      );
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
      expect(
        await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'trigger' AND name = 'habit_occurrences_validate_insert'",
            )
            .getSingleOrNull(),
        isNotNull,
      );
    },
  );

  test(
    'cyclic foreign keys reject a wipe without deleting existing data',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.setSetting('test-key', 'test-value');
      await db.customStatement(
        'CREATE TABLE test_cycle_a (id INTEGER PRIMARY KEY, b INTEGER REFERENCES test_cycle_b(id))',
      );
      await db.customStatement(
        'CREATE TABLE test_cycle_b (id INTEGER PRIMARY KEY, a INTEGER REFERENCES test_cycle_a(id))',
      );
      await expectLater(
        PrivacyDeletionService(db, _Clock()).permanentlyWipeAllLocalData(
          confirmationPhrase: PrivacyDeletionService.confirmWipeAllPhrase,
        ),
        throwsStateError,
      );
      expect(await db.getSetting('test-key'), 'test-value');
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    },
  );
}
