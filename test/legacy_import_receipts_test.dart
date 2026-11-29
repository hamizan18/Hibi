import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hibi/core/database/app_database.dart';
import 'package:hibi/core/security/privacy_deletion_service.dart';
import 'package:hibi/core/services/app_clock.dart';
import 'package:hibi/features/data_management/data/backup_restore_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

class _Clock implements AppClock {
  @override
  DateTime now() => DateTime.utc(2025, 1, 5, 12);
}

Future<String> _markAsV18(String encrypted) async {
  final envelope = jsonDecode(encrypted) as Map<String, dynamic>;
  final key =
      await Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: envelope['iterations'] as int,
        bits: 256,
      ).deriveKeyFromPassword(
        password: 'synthetic passphrase',
        nonce: base64Decode(envelope['salt_b64'] as String),
      );
  final cipher = AesGcm.with256bits();
  final plain = await cipher.decrypt(
    SecretBox(
      base64Decode(envelope['ciphertext_b64'] as String),
      nonce: base64Decode(envelope['nonce_b64'] as String),
      mac: Mac(base64Decode(envelope['mac_b64'] as String)),
    ),
    secretKey: key,
  );
  final payload = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
  payload['schema_version'] = 18;
  final box = await cipher.encrypt(
    utf8.encode(jsonEncode(payload)),
    secretKey: key,
  );
  envelope['schema_version'] = 18;
  envelope['nonce_b64'] = base64Encode(box.nonce);
  envelope['mac_b64'] = base64Encode(box.mac.bytes);
  envelope['ciphertext_b64'] = base64Encode(box.cipherText);
  return jsonEncode(envelope);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'entity receipts survive encrypted restore and private deletion is scoped',
    () async {
      final source = AppDatabase(NativeDatabase.memory());
      final restored = AppDatabase(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(restored.close);
      const a =
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
      const b =
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
      const c =
          'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';
      await source.customStatement(
        "INSERT INTO habits VALUES ('private', 1), ('ordinary', 1)",
      );
      await source.customStatement(
        "INSERT INTO finance_wallets VALUES ('wallet', 'Synthetic', 0, '2025-01-01', 0, 1)",
      );
      await source.customStatement(
        'INSERT INTO legacy_habit_import_receipts VALUES (?, ?), (?, ?)',
        [a, 'private', b, 'ordinary'],
      );
      await source.customStatement(
        'INSERT INTO legacy_wallet_import_receipts VALUES (?, ?)',
        [c, 'wallet'],
      );
      final backup = await BackupRestoreService(source, _Clock())
          .createEncryptedBackup(
            passphrase: 'synthetic passphrase',
            recordHistory: false,
          );
      await expectLater(
        BackupRestoreService(restored, _Clock()).previewBackup(
          encryptedEnvelope: await _markAsV18(backup),
          passphrase: 'synthetic passphrase',
        ),
        throwsFormatException,
      );
      await BackupRestoreService(restored, _Clock()).restoreFromBackup(
        encryptedEnvelope: backup,
        passphrase: 'synthetic passphrase',
        confirmFullReplace: true,
      );
      await PrivacyDeletionService(restored, _Clock()).permanentlyDeleteHabit(
        habitId: 'private',
        confirmationPhrase: PrivacyDeletionService.confirmDeleteHabitPhrase,
      );
      final receipts = await restored
          .customSelect('SELECT fingerprint FROM legacy_habit_import_receipts')
          .get();
      expect(receipts.map((row) => row.read<String>('fingerprint')), [b]);
      expect(
        (await restored
                .customSelect(
                  'SELECT fingerprint FROM legacy_wallet_import_receipts',
                )
                .getSingle())
            .read<String>('fingerprint'),
        c,
      );
      expect(
        await restored.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
      await PrivacyDeletionService(
        restored,
        _Clock(),
      ).permanentlyWipeAllLocalData(
        confirmationPhrase: PrivacyDeletionService.confirmWipeAllPhrase,
      );
      expect(
        await restored
            .customSelect('SELECT * FROM legacy_habit_import_receipts')
            .get(),
        isEmpty,
      );
      expect(
        await restored
            .customSelect('SELECT * FROM legacy_wallet_import_receipts')
            .get(),
        isEmpty,
      );
    },
  );

  test(
    'receipts require valid unique fingerprints and existing entities',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const fingerprint =
          'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
      await db.customStatement(
        "INSERT INTO habits VALUES ('one', 1), ('two', 1)",
      );
      await db.customStatement(
        'INSERT INTO legacy_habit_import_receipts VALUES (?, ?)',
        [fingerprint, 'one'],
      );
      await expectLater(
        db.customStatement(
          'INSERT INTO legacy_habit_import_receipts VALUES (?, ?)',
          [fingerprint, 'two'],
        ),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        db.customStatement(
          'INSERT INTO legacy_habit_import_receipts VALUES (?, ?)',
          ['not-a-digest', 'two'],
        ),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        db.customStatement(
          'INSERT INTO legacy_habit_import_receipts VALUES (?, ?)',
          [
            'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee',
            'missing',
          ],
        ),
        throwsA(isA<Exception>()),
      );
    },
  );
  test('v18 upgrades without modifying existing rows', () async {
    final dir = await Directory.systemTemp.createTemp(
      'hibi_receipt_migration_',
    );
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/test.sqlite');
    final original = AppDatabase(NativeDatabase(file));
    await original.customStatement(
      "INSERT INTO habits VALUES ('existing', 123)",
    );
    await original.close();
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute('DROP TABLE legacy_habit_import_receipts');
    raw.execute('DROP TABLE legacy_wallet_import_receipts');
    raw.execute('DROP TABLE habit_counter_zero_observations');
    raw.execute('PRAGMA user_version = 18');
    raw.close();
    final migrated = AppDatabase(NativeDatabase(file));
    addTearDown(migrated.close);
    expect(
      (await migrated
              .customSelect(
                "SELECT created_at_utc_us FROM habits WHERE id = 'existing'",
              )
              .getSingle())
          .read<int>('created_at_utc_us'),
      123,
    );
    expect(
      await migrated
          .customSelect('SELECT * FROM legacy_habit_import_receipts')
          .get(),
      isEmpty,
    );
    expect(
      await migrated
          .customSelect('SELECT * FROM legacy_wallet_import_receipts')
          .get(),
      isEmpty,
    );
    expect(
      await migrated.customSelect('PRAGMA foreign_key_check').get(),
      isEmpty,
    );
  });
}
