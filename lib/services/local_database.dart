import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sembast/sembast.dart';
import 'package:sembast/sembast_io.dart' show databaseFactoryIo;
import 'package:sembast_web/sembast_web.dart' show databaseFactoryWeb;

class LocalDatabase {
  LocalDatabase._();

  static final LocalDatabase instance = LocalDatabase._();

  final _records = stringMapStoreFactory.store('records');

  Database? _db;
  Future<Database>? _opening;

  Future<void> initialize() async {
    await _getDatabase();
  }

  Future<Database> _getDatabase() async {
    final existing = _db;

    if (existing != null) return existing;

    final Future<Database> opening = _opening ??= _openDatabase();

    try {
      final database = await opening;
      _db = database;
      return database;
    } catch (_) {
      if (identical(_opening, opening)) {
        _opening = null;
      }

      rethrow;
    }
  }

  Future<Database> _openDatabase() async {
    if (kIsWeb) {
      return databaseFactoryWeb.openDatabase('myrepair.db');
    }

    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);

    return databaseFactoryIo.openDatabase(
      p.join(directory.path, 'myrepair.db'),
    );
  }

  Future<Map<String, Object?>?> readRecord(String key) async {
    final database = await _getDatabase();
    final value = await _records.record(key).get(database);

    return value == null ? null : Map<String, Object?>.from(value);
  }

  Future<void> writeRecord(String key, Map<String, Object?> value) {
    return writeRecords({key: value});
  }

  Future<void> writeRecords(Map<String, Map<String, Object?>> values) async {
    final database = await _getDatabase();

    await database.transaction((transaction) async {
      for (final entry in values.entries) {
        await _records.record(entry.key).put(transaction, entry.value);
      }
    });
  }

  Future<int> writeVersionedRecord(
    String key,
    Map<String, Object?> value, {
    required int expectedVersion,
  }) async {
    final database = await _getDatabase();

    return database.transaction<int>((transaction) async {
      final reference = _records.record(key);
      final current = await reference.get(transaction);

      final currentVersion = (current?['storageVersion'] as num?)?.toInt() ?? 0;

      if (currentVersion != expectedVersion) {
        throw StateError('Saved data changed in another app tab.');
      }

      final nextVersion = expectedVersion + 1;

      await reference.put(transaction, {
        ...value,
        'storageVersion': nextVersion,
      });

      return nextVersion;
    });
  }

  Future<void> deleteRecord(String key) async {
    final database = await _getDatabase();
    await _records.record(key).delete(database);
  }
}
