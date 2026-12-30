import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/history.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'corrupt history recovery preserves corrupt db and clears stale wal/shm',
    () async {
      final dir = await Directory.systemTemp.createTemp('venera-history-wal-');
      App.dataPath = dir.path;
      final manager = HistoryManager();
      manager.close();

      try {
        final dbPath = '${dir.path}/history.db';
        await File(dbPath).writeAsString('not a valid sqlite database');
        await File('$dbPath-wal').writeAsString('stale wal bytes');
        await File('$dbPath-shm').writeAsString('stale shm bytes');

        await manager.init();
        expect(manager.isInitialized, isTrue);
        expect(manager.length, 0);

        final files = dir
            .listSync()
            .whereType<File>()
            .map((file) => file.uri.pathSegments.last)
            .toList();
        expect(
          files.any((name) => name.startsWith('history.db.corrupt.')),
          isTrue,
        );
        final walFile = File('$dbPath-wal');
        if (walFile.existsSync()) {
          expect(await walFile.readAsBytes(), isNot('stale wal bytes'.codeUnits));
        }
        final shmFile = File('$dbPath-shm');
        if (shmFile.existsSync()) {
          expect(await shmFile.readAsBytes(), isNot('stale shm bytes'.codeUnits));
        }

        manager.addHistory(
          History.fromMap({
            'id': 'rec-1',
            'type': ComicType.local.value,
            'title': 'Recovered',
            'subtitle': '',
            'cover': '',
            'time': DateTime.now().millisecondsSinceEpoch,
            'ep': 1,
            'page': 1,
          }),
        );
        expect(manager.length, 1);
      } finally {
        manager.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'corrupt history recovery renames surviving wal and shm sidecars',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'venera-history-wal-live-',
      );
      App.dataPath = dir.path;
      final manager = HistoryManager();
      manager.close();
      Database? holder;

      try {
        final dbPath = '${dir.path}/history.db';
        final seed = sqlite3.open(dbPath);
        seed.execute('PRAGMA journal_mode = WAL;');
        seed.execute('CREATE TABLE history (id TEXT PRIMARY KEY);');
        seed.execute("INSERT INTO history VALUES ('keep-wal');");
        seed.dispose();

        // Hold a second WAL connection so SQLite retains -wal/-shm across close.
        holder = sqlite3.open(dbPath);
        holder.execute('BEGIN;');
        holder.select('SELECT * FROM history;');

        // Corrupt a non-header page byte to fail integrity_check.
        final raf = File(dbPath).openSync(mode: FileMode.append);
        final length = raf.lengthSync();
        if (length > 100) {
          raf.setPositionSync(length - 1);
          raf.writeByteSync(0xFF);
        }
        raf.closeSync();

        await File('$dbPath-wal').writeAsBytes(
          File('$dbPath-wal').existsSync()
              ? File('$dbPath-wal').readAsBytesSync()
              : const [1, 2, 3],
        );
        await File('$dbPath-shm').writeAsBytes(
          File('$dbPath-shm').existsSync()
              ? File('$dbPath-shm').readAsBytesSync()
              : const [1, 2, 3],
        );

        await manager.init();
        expect(manager.isInitialized, isTrue);
        expect(manager.length, 0);

        final names = dir
            .listSync()
            .whereType<File>()
            .map((file) => file.uri.pathSegments.last)
            .toList();
        expect(
          names.any(
            (name) => name.contains('.corrupt.') && name.endsWith('-wal'),
          ),
          isTrue,
        );
        expect(
          names.any(
            (name) => name.contains('.corrupt.') && name.endsWith('-shm'),
          ),
          isTrue,
        );
      } finally {
        holder?.dispose();
        manager.close();
        await dir.delete(recursive: true);
      }
    },
  );
}
