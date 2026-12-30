import 'package:sqlite3/sqlite3.dart';

/// Virtual folders never rename or move downloaded files.
class LocalLibrary {
  final Database db;
  LocalLibrary(this.db) {
    db.execute(
      'CREATE TABLE IF NOT EXISTS local_folders (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, position INTEGER NOT NULL)',
    );
    db.execute(
      'CREATE TABLE IF NOT EXISTS local_placement (comic_id TEXT NOT NULL, comic_type INTEGER NOT NULL, folder INTEGER, position INTEGER NOT NULL, PRIMARY KEY(comic_id, comic_type))',
    );
    db.execute(
      'CREATE TRIGGER IF NOT EXISTS local_placement_cleanup AFTER DELETE ON comics BEGIN DELETE FROM local_placement WHERE comic_id = OLD.id AND comic_type = OLD.comic_type; END',
    );
    db.execute(
      'CREATE TABLE IF NOT EXISTS local_sort_order (sort_field TEXT NOT NULL, comic_id TEXT NOT NULL, comic_type INTEGER NOT NULL, position INTEGER NOT NULL, pinned INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(sort_field, comic_id, comic_type))',
    );
    db.execute(
      'CREATE TRIGGER IF NOT EXISTS local_sort_order_cleanup AFTER DELETE ON comics BEGIN DELETE FROM local_sort_order WHERE comic_id = OLD.id AND comic_type = OLD.comic_type; END',
    );
  }

  List<({int id, String name})> get folders => db
      .select('SELECT id, name FROM local_folders ORDER BY position, id')
      .map((r) => (id: r['id'] as int, name: r['name'] as String))
      .toList();

  void createFolder(String name) {
    name = name.trim();
    if (name.isEmpty) throw ArgumentError('Folder name is empty');
    db.execute(
      'INSERT INTO local_folders(name, position) VALUES (?, (SELECT COALESCE(MAX(position), -1) + 1 FROM local_folders))',
      [name],
    );
  }

  void renameFolder(int id, String name) {
    name = name.trim();
    if (name.isEmpty) throw ArgumentError('Folder name is empty');
    db.execute('UPDATE local_folders SET name = ? WHERE id = ?', [name, id]);
  }

  void deleteFolder(int id) => _transaction(() {
    db.execute('UPDATE local_placement SET folder = NULL WHERE folder = ?', [
      id,
    ]);
    db.execute('DELETE FROM local_folders WHERE id = ?', [id]);
  });

  void reorderFolders(List<int> ids) => _transaction(() {
    for (var i = 0; i < ids.length; i++) {
      db.execute('UPDATE local_folders SET position = ? WHERE id = ?', [
        i,
        ids[i],
      ]);
    }
  });

  Map<(String, int), ({int? folder, int position})> get placements => {
    for (final r in db.select('SELECT * FROM local_placement'))
      (r['comic_id'] as String, r['comic_type'] as int): (
        folder: r['folder'] as int?,
        position: r['position'] as int,
      ),
  };

  void move(List<(String, int)> comics, int? folder) => _transaction(() {
    if (folder != null &&
        db.select('SELECT id FROM local_folders WHERE id = ?', [
          folder,
        ]).isEmpty) {
      throw ArgumentError('Unknown folder');
    }
    var position =
        db
                .select(
                  'SELECT COALESCE(MAX(position), -1) AS p FROM local_placement',
                )
                .first['p']
            as int;
    for (final comic in comics) {
      db.execute(
        'INSERT INTO local_placement(comic_id, comic_type, folder, position) VALUES (?, ?, ?, ?) ON CONFLICT(comic_id, comic_type) DO UPDATE SET folder = excluded.folder, position = excluded.position',
        [comic.$1, comic.$2, folder, ++position],
      );
    }
  });

  /// Legacy placement reorder retained for compatibility; local download sorting
  /// uses [local_sort_order] via [sortOrder] / [saveSortOrder].
  void reorderComics(List<(String, int)> comics) => _transaction(() {
    for (var i = 0; i < comics.length; i++) {
      final comic = comics[i];
      db.execute(
        'INSERT INTO local_placement(comic_id, comic_type, folder, position) VALUES (?, ?, NULL, ?) ON CONFLICT(comic_id, comic_type) DO UPDATE SET position = excluded.position',
        [comic.$1, comic.$2, i],
      );
    }
  });

  bool hasSortOrder(String field) => db
      .select(
        'SELECT 1 FROM local_sort_order WHERE sort_field = ? LIMIT 1',
        [field],
      )
      .isNotEmpty;

  Map<(String, int), ({int position, bool pinned})> sortOrder(String field) => {
    for (final r in db.select(
      'SELECT comic_id, comic_type, position, pinned FROM local_sort_order WHERE sort_field = ? ORDER BY position, comic_id, comic_type',
      [field],
    ))
      (r['comic_id'] as String, r['comic_type'] as int): (
        position: r['position'] as int,
        pinned: (r['pinned'] as int) != 0,
      ),
  };

  void saveSortOrder(
    String field,
    List<({String id, int comicType, bool pinned})> entries,
  ) => _transaction(() {
    db.execute('DELETE FROM local_sort_order WHERE sort_field = ?', [field]);
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      db.execute(
        'INSERT INTO local_sort_order(sort_field, comic_id, comic_type, position, pinned) VALUES (?, ?, ?, ?, ?)',
        [field, entry.id, entry.comicType, i, entry.pinned ? 1 : 0],
      );
    }
  });

  void compactSortOrders() => _transaction(() {
    final fields = db
        .select('SELECT DISTINCT sort_field FROM local_sort_order')
        .map((r) => r['sort_field'] as String)
        .toList();
    for (final field in fields) {
      final rows = db.select(
        'SELECT comic_id, comic_type FROM local_sort_order WHERE sort_field = ? ORDER BY position, comic_id, comic_type',
        [field],
      );
      for (var i = 0; i < rows.length; i++) {
        final row = rows[i];
        db.execute(
          'UPDATE local_sort_order SET position = ? WHERE sort_field = ? AND comic_id = ? AND comic_type = ?',
          [i, field, row['comic_id'] as String, row['comic_type'] as int],
        );
      }
    }
  });

  void clearAllSortOrders() => db.execute('DELETE FROM local_sort_order');

  void _transaction(void Function() action) {
    db.execute('BEGIN');
    try {
      action();
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
}
