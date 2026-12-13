import 'dart:io';

import 'package:sqflite/sqflite.dart';

typedef DownloadRow = Map<String, Object?>;

class DownloadIndex {
  late final Database _database;

  Future<List<DownloadRow>> open(Directory root) async {
    _database = await openDatabase(
      '${root.path}/downloads.db',
      version: 1,
      onCreate: (database, version) => database.execute('''
        CREATE TABLE tasks (
          id TEXT PRIMARY KEY NOT NULL,
          metadata TEXT NOT NULL,
          manifest TEXT,
          sizes TEXT NOT NULL,
          status TEXT NOT NULL,
          error TEXT
        )
      '''),
    );
    return _database.query('tasks', orderBy: 'rowid');
  }

  Future<void> insert(List<DownloadRow> rows) async {
    final batch = _database.batch();
    for (final row in rows) {
      batch.insert('tasks', row, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> update(String id, DownloadRow values) async {
    await _database.update('tasks', values, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> pausePending() async {
    await _database.update('tasks', {'status': 'paused', 'error': null},
        where: 'status IN (?, ?)', whereArgs: ['queued', 'downloading']);
  }

  Future<void> delete(Iterable<String> ids, {bool pending = false}) async {
    final batch = _database.batch();
    for (final id in ids) {
      if (pending) {
        batch.update('tasks', {'status': 'deleting'}, where: 'id = ?', whereArgs: [id]);
      } else {
        batch.delete('tasks', where: 'id = ?', whereArgs: [id]);
      }
    }
    await batch.commit(noResult: true);
  }
}
