import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/download_scheduler.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/network/download.dart';

class _TestSource implements ComicSource {
  @override
  final String key;

  _TestSource(this.key);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('selectDownloadsToStart', () {
    test('runs different sources in parallel and serializes same source', () {
      final result = selectDownloadsToStart(
        const [
          DownloadQueueEntry(sourceKey: 'a', isRunning: false, isBlocked: false),
          DownloadQueueEntry(sourceKey: 'a', isRunning: false, isBlocked: false),
          DownloadQueueEntry(sourceKey: 'b', isRunning: false, isBlocked: false),
          DownloadQueueEntry(sourceKey: 'c', isRunning: false, isBlocked: false),
        ],
        maxConcurrent: 5,
        globalPaused: false,
      );
      expect(result, [0, 2, 3]);
    });

    test('respects maxConcurrent, 0 unlimited, globalPaused, and blocked', () {
      final entries = const [
        DownloadQueueEntry(sourceKey: 'a', isRunning: true, isBlocked: false),
        DownloadQueueEntry(sourceKey: 'b', isRunning: false, isBlocked: true),
        DownloadQueueEntry(sourceKey: 'c', isRunning: false, isBlocked: false),
        DownloadQueueEntry(sourceKey: 'd', isRunning: false, isBlocked: false),
      ];
      expect(
        selectDownloadsToStart(entries, maxConcurrent: 2, globalPaused: false),
        [2],
      );
      expect(
        selectDownloadsToStart(entries, maxConcurrent: 1, globalPaused: false),
        isEmpty,
      );
      expect(
        selectDownloadsToStart(entries, maxConcurrent: 0, globalPaused: false),
        [2, 3],
      );
      expect(
        selectDownloadsToStart(entries, maxConcurrent: 0, globalPaused: true),
        isEmpty,
      );
    });
  });

  group('DownloadFailure & appendChapters', () {
    test('sanitizes URLs in serialized failures', () {
      final failure = DownloadFailure(
        kind: DownloadFailureKind.page,
        chapterId: 'ch1',
        chapterTitle: 'Chapter 1',
        pageIndex: 4,
        message: 'HTTP 403 for https://example.com/secret/token?abc=1',
      );
      final json = failure.toJson();
      expect(json['message'], isNot(contains('https://')));
      expect(json['message'], contains('<url>'));
      final restored = DownloadFailure.fromJson(json)!;
      expect(restored.kind, DownloadFailureKind.page);
      expect(restored.chapterId, 'ch1');
      expect(restored.pageIndex, 4);
      expect(restored.displayTarget, 'Chapter 1 · P5');
    });

    test('appends only new chapters and preserves manualPaused state', () async {
      final dir = await Directory.systemTemp.createTemp('append-task-');
      App.dataPath = dir.path;
      try {
        final source = _TestSource('append-test');
        ComicSourceManager().add(source);
        final comic = ComicDetails.fromJson({
          'sourceKey': source.key,
          'comicId': 'c1',
          'title': 'Append Test',
          'cover': '',
          'tags': <String, dynamic>{},
          'chapters': {
            '1': 'One',
            '2': 'Two',
            '3': 'Three',
          },
        });
        final task = ImagesDownloadTask(
          source: source,
          comicId: 'c1',
          comic: comic,
          chapters: const ['1'],
        );
        task.setManualPause(true);
        expect(task.appendChapters(const ['1', '3'], comicDetails: comic), 1);
        expect(task.chapters, ['1', '3']);
        final json = jsonDecode(jsonEncode(task.toJson()))
            as Map<String, dynamic>;
        expect(json['manualPaused'], isTrue);
        expect(json['plannedChapterIds'], ['1', '3']);
        final restored = ImagesDownloadTask.fromJson(json)!;
        expect(restored.isManuallyPaused, isTrue);
        expect(restored.plannedChapterIds, ['1', '3']);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('Log rotation', () {
    test('rotates logs.txt at 1MB, isolates errors.txt, and clears all files', () async {
      final dir = await Directory.systemTemp.createTemp('log-rotate-');
      Log.setLogDirectoryForTesting(dir.path);
      try {
        Log.clear();
        await Log.flush();
        Log.error('Boom', 'critical-error-marker');
        final chunk = 'x' * 2500;
        for (var i = 0; i < 450; i++) {
          Log.info('Rotate', '$i-$chunk');
        }
        await Log.flush();
        expect(Log.maxLogFileBytes, 1024 * 1024);
        expect(Log.maxErrorLogFileBytes, 4 * 1024 * 1024);
        expect(File('${dir.path}/logs.old.txt').existsSync(), isTrue);
        expect(File('${dir.path}/logs.old.txt').lengthSync(), greaterThan(0));
        expect(File('${dir.path}/logs.txt').existsSync(), isTrue);
        expect(File('${dir.path}/errors.txt').existsSync(), isTrue);
        expect(
          File('${dir.path}/errors.txt').readAsStringSync(),
          contains('critical-error-marker'),
        );
        expect(Log.errorLogSizeBytes(), greaterThan(0));
        expect(Log.totalLogSizeBytes(), greaterThan(Log.errorLogSizeBytes()));
        Log.clear();
        await Log.flush();
        expect(Log.totalLogSizeBytes(), 0);
        expect(File('${dir.path}/logs.old.txt').existsSync(), isFalse);
        expect(File('${dir.path}/errors.txt').existsSync(), isFalse);
      } finally {
        Log.setLogDirectoryForTesting(null);
        await dir.delete(recursive: true);
      }
    });
  });

  group('Manual backup restore', () {
    test('restores non-sync fields, keeps deviceId, fills defaults', () {
      appdata.settings['deviceId'] = 'local-device-123';
      appdata.settings['maxConcurrentDownloads'] = 2;
      final report = appdata.restoreBackupData({
        'settings': {
          'deviceId': 'backup-device-999',
          'proxy': 'direct',
          'maxConcurrentDownloads': null,
          'downloadThreads': 'not-a-number',
          'cacheSize': 4096,
        },
      }, persist: false);
      expect(appdata.settings['deviceId'], 'local-device-123');
      expect(appdata.settings['proxy'], 'direct');
      expect(appdata.settings['cacheSize'], 4096);
      expect(appdata.settings['maxConcurrentDownloads'], 5);
      expect(appdata.settings['deleteLocalComicFiles'], isTrue);
      expect(appdata.settings['deleteLocalComicFavoriteAndHistory'], isFalse);
      expect(report.preservedFields, contains('deviceId'));
      expect(report.discardedFields, contains('downloadThreads'));
      expect(report.restoredCount, greaterThanOrEqualTo(2));
    });
  });

  group('Storage directory inspection & migration', () {
    test('handles non-empty parent, existing library, and non-nesting', () async {
      final root = await Directory.systemTemp.createTemp('storage-inspect-');
      final oldDir = await Directory('${root.path}/old').create();
      final parent = await Directory('${root.path}/parent').create();
      File('${parent.path}/user_file.txt').writeAsStringSync('keep');
      App.dataPath = root.path;
      File('${root.path}/local_path').writeAsStringSync(oldDir.path);
      final manager = LocalManager()..close();
      try {
        await manager.init();
        final first = await manager.inspectStorageTarget(parent.path);
        expect(first.hasExistingLibrary, isFalse);
        expect(first.hasUserContents, isTrue);
        expect(
          first.suggestedNewPath,
          '${parent.path}/${LocalManager.defaultLibraryFolderName}',
        );

        final existing =
            await Directory('${parent.path}/${LocalManager.defaultLibraryFolderName}')
                .create();
        File('${existing.path}/sample.jpg').writeAsBytesSync([1, 2, 3]);
        final second = await manager.inspectStorageTarget(parent.path);
        expect(second.hasExistingLibrary, isTrue);
        expect(second.existingLibraryPath, existing.path);
        expect(
          second.suggestedNewPath,
          '${parent.path}/${LocalManager.defaultLibraryFolderName} (2)',
        );

        final nested = await manager.inspectStorageTarget(existing.path);
        expect(nested.isSelectedNamedDefault, isTrue);
        expect(
          nested.suggestedNewPath,
          '${parent.path}/${LocalManager.defaultLibraryFolderName} (2)',
        );
      } finally {
        manager.close();
        await root.delete(recursive: true);
      }
    });

    test(
      'hasExistingDownloads ignores marker files and switching keeps old files',
      () async {
        final root = await Directory.systemTemp.createTemp('storage-keep-old-');
        final oldDir = await Directory('${root.path}/old').create();
        final newDir = await Directory('${root.path}/new').create();
        App.dataPath = root.path;
        File('${root.path}/local_path').writeAsStringSync(oldDir.path);
        final manager = LocalManager()..close();
        try {
          await manager.init();
          expect(await manager.hasExistingDownloads(), isFalse);
          File('${oldDir.path}/.nomedia').writeAsStringSync('');
          expect(await manager.hasExistingDownloads(), isFalse);

          final downloaded = File('${oldDir.path}/comic_a/1.jpg');
          await downloaded.create(recursive: true);
          await downloaded.writeAsBytes([1, 2, 3, 4]);
          expect(await manager.hasExistingDownloads(), isTrue);
          expect(manager.isSameStoragePath(oldDir.path), isTrue);
          expect(manager.isSameStoragePath(newDir.path), isFalse);

          final err = await manager.switchToExistingLibrary(newDir.path);
          expect(err, isNull);
          expect(manager.path, newDir.path);
          expect(await downloaded.exists(), isTrue);
          expect(await downloaded.length(), 4);
        } finally {
          manager.close();
          await root.delete(recursive: true);
        }
      },
    );
  });
}
