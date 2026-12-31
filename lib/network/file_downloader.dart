import 'dart:async';

import 'package:dio/io.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/network/proxy.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/io.dart';

class FileDownloader {
  static const _writeBufferSize = 256 * 1024;
  static const _statusSaveInterval = Duration(seconds: 1);

  final String url;
  final String savePath;
  final int maxConcurrent;

  FileDownloader(this.url, this.savePath, {this.maxConcurrent = 4});

  int _currentBytes = 0;

  int _lastBytes = 0;

  late int _fileSize;
  bool _rangeSupported = true;

  final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 15),
    ),
  );

  final _cancelToken = CancelToken();

  RandomAccessFile? _file;

  Future<void> _closeFile() async {
    final file = _file;
    _file = null;
    if (file != null) {
      try {
        await file.close();
      } on FileSystemException {
        // Already closed by concurrent stop()/cleanup.
      }
    }
  }

  bool _isWriting = false;

  int _kChunkSize = 16 * 1024 * 1024;

  bool _canceled = false;

  Timer? _progressTimer;

  final Stopwatch _statusSaveStopwatch = Stopwatch()..start();

  final _activeDownloads = <Future<void>>{};

  late List<_DownloadBlock> _blocks;

  Future<void> _writeStatus() async {
    var file = File("$savePath.download");
    await file.writeAsString(_blocks.map((e) => e.toString()).join("\n"));
  }

  Future<void> _writeStatusIfDue({bool force = false}) async {
    if (!force && _statusSaveStopwatch.elapsed < _statusSaveInterval) {
      return;
    }
    await _writeStatus();
    _statusSaveStopwatch
      ..reset()
      ..start();
  }

  Future<void> _readStatus() async {
    var file = File("$savePath.download");
    if (!await file.exists()) {
      return;
    }

    var lines = await file.readAsLines();
    try {
      _blocks = lines.map((e) => _DownloadBlock.fromString(e)).toList();
      if (_blocks.isEmpty ||
          _blocks.any(
            (block) =>
                block.start < 0 ||
                block.start >= block.end ||
                block.end > _fileSize ||
                block.downloadedBytes < 0 ||
                block.downloadedBytes > block.end - block.start,
          ) ||
          _blocks.first.start != 0 ||
          _blocks.last.end != _fileSize ||
          _blocks.asMap().entries.any(
            (entry) =>
                entry.key > 0 &&
                _blocks[entry.key - 1].end != entry.value.start,
          )) {
        throw const FormatException('Invalid download state');
      }
    } catch (_) {
      await file.delete();
      rethrow;
    }
  }

  /// create file and write empty bytes
  Future<void> _prepareFile() async {
    var file = File(savePath);
    if (await file.exists()) {
      if (_fileSize > 0 &&
          file.lengthSync() == _fileSize &&
          File("$savePath.download").existsSync()) {
        _file = await file.open(mode: FileMode.append);
        return;
      } else {
        await file.delete();
      }
    }

    await file.create(recursive: true);
    _file = await file.open(mode: FileMode.append);
    if (_fileSize > 0) {
      await _file!.truncate(_fileSize);
    }
  }

  Future<void> _probeWithGet() async {
    final response = await _dio.get<ResponseBody>(
      url,
      cancelToken: _cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        headers: {..._identityHeaders, 'Range': 'bytes=0-0'},
        validateStatus: (status) =>
            status != null && status >= 200 && status < 400,
      ),
    );
    try {
      // Cancel immediately so a server that ignores Range cannot force the
      // probe to download the whole archive before the real transfer starts.
      await response.data?.stream.listen(null).cancel();
    } catch (_) {
      // Probe body is discarded after headers are read.
    }
    final contentRange = response.headers.value('content-range');
    final rangeMatch = contentRange == null
        ? null
        : RegExp(r'^bytes\s+\d+-\d+/(\d+|\*)$').firstMatch(contentRange);
    if (response.statusCode == 206 &&
        rangeMatch != null &&
        rangeMatch.group(1) != '*') {
      _fileSize = int.parse(rangeMatch.group(1)!);
      _rangeSupported = _fileSize > 0;
      return;
    }
    _fileSize =
        int.tryParse(response.headers.value('content-length') ?? '') ?? 0;
    _rangeSupported =
        response.headers.value('accept-ranges')?.toLowerCase() == 'bytes' &&
        _fileSize > 0;
  }

  static const _identityHeaders = {'Accept-Encoding': 'identity'};

  Future<void> _createTasks() async {
    Response? res;
    try {
      res = await _dio.head(
        url,
        cancelToken: _cancelToken,
        options: Options(
          headers: _identityHeaders,
          validateStatus: (status) =>
              status != null && (status < 400 || status == 405),
        ),
      );
    } on DioException catch (e) {
      if (e.response?.statusCode != 405) rethrow;
      res = e.response;
    }

    var length = res?.headers.value('content-length');
    _fileSize = int.tryParse(length ?? '') ?? 0;
    final headOk =
        res != null &&
        res.statusCode != null &&
        res.statusCode! >= 200 &&
        res.statusCode! < 400;
    if (!headOk || res.statusCode == 405 || _fileSize <= 0) {
      await _probeWithGet();
    } else {
      _rangeSupported =
          res.headers.value('accept-ranges')?.toLowerCase() == 'bytes';
    }

    await _prepareFile();

    if (_fileSize > 0 &&
        _rangeSupported &&
        File("$savePath.download").existsSync()) {
      await _readStatus();
      _currentBytes = _blocks.fold<int>(
        0,
        (previousValue, element) => previousValue + element.downloadedBytes,
      );
    } else {
      if (_fileSize > 1024 * 1024 * 1024) {
        _kChunkSize = 64 * 1024 * 1024;
      } else if (_fileSize > 512 * 1024 * 1024) {
        _kChunkSize = 32 * 1024 * 1024;
      }

      _blocks = [];
      for (var i = 0; i < _fileSize; i += _kChunkSize) {
        var end = i + _kChunkSize;
        if (end > _fileSize) {
          _blocks.add(_DownloadBlock(i, _fileSize, 0, false));
        } else {
          _blocks.add(_DownloadBlock(i, i + _kChunkSize, 0, false));
        }
      }
    }
  }

  Stream<DownloadingStatus> start() {
    var stream = StreamController<DownloadingStatus>();
    _download(stream);
    return stream.stream;
  }

  void _reportStatus(StreamController<DownloadingStatus> stream) {
    stream.add(DownloadingStatus(_currentBytes, _fileSize, 0));
  }

  void _download(StreamController<DownloadingStatus> resultStream) async {
    try {
      var proxy = await getProxy();
      _dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () => createProxyHttpClient(proxy),
      );

      // get file size
      await _createTasks();

      if (_canceled) {
        await _closeFile();
        resultStream.close();
        return;
      }

      if (!_rangeSupported || _fileSize <= 0) {
        final singleTask = _downloadSingleStream();
        _activeDownloads.add(singleTask);
        try {
          await singleTask;
        } finally {
          _activeDownloads.remove(singleTask);
        }
        await _closeFile();
        if (_canceled) {
          resultStream.close();
          return;
        }
        await File("$savePath.download").deleteIfExists();
        resultStream.add(DownloadingStatus(_currentBytes, _fileSize, 0, true));
        resultStream.close();
        return;
      }

      // check if file is downloaded
      if (_fileSize > 0 && _currentBytes >= _fileSize) {
        await _closeFile();
        await File("$savePath.download").deleteIfExists();
        resultStream.add(DownloadingStatus(_fileSize, _fileSize, 0, true));
        resultStream.close();
        return;
      }

      _reportStatus(resultStream);

      _progressTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (_canceled || _currentBytes >= _fileSize) {
          timer.cancel();
          return;
        }
        resultStream.add(
          DownloadingStatus(
            _currentBytes,
            _fileSize,
            _currentBytes - _lastBytes,
          ),
        );
        _lastBytes = _currentBytes;
      });

      // start downloading
      await _scheduleDownload();
      if (_canceled) {
        await _closeFile();
        resultStream.close();
        return;
      }
      final complete =
          _blocks.isNotEmpty &&
          _blocks.every(
            (block) => block.downloadedBytes == block.end - block.start,
          );
      await _closeFile();
      final actualLength = await File(savePath).length();

      // check if download is finished
      if (!complete || _currentBytes < _fileSize || actualLength != _fileSize) {
        resultStream.addError(
          Exception(
            "Download failed: Expected $_fileSize bytes, "
            "but only $_currentBytes bytes downloaded.",
          ),
        );
        resultStream.close();
        return;
      }

      await File("$savePath.download").delete();
      resultStream.add(DownloadingStatus(_currentBytes, _fileSize, 0, true));
      resultStream.close();
    } catch (e, s) {
      final cancelledByCaller =
          _canceled && e is DioException && e.type == DioExceptionType.cancel;
      _canceled = true;
      await Future.wait(
        List<Future<void>>.from(
          _activeDownloads.map((task) => task.catchError((Object _) {})),
        ),
        eagerError: false,
      );
      await _closeFile();
      if (!cancelledByCaller) {
        resultStream.addError(e, s);
      }
      resultStream.close();
    } finally {
      _progressTimer?.cancel();
      _progressTimer = null;
    }
  }

  Future<void> _downloadSingleStream() async {
    await _closeFile();
    await File(savePath).deleteIfExists();
    await File('$savePath.download').deleteIfExists();
    final file = File(savePath);
    await file.create(recursive: true);
    _file = await file.open(mode: FileMode.write);
    _currentBytes = 0;
    final response = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        headers: _identityHeaders,
      ),
      cancelToken: _cancelToken,
    );
    if (_canceled) return;
    if (response.statusCode == null ||
        response.statusCode! < 200 ||
        response.statusCode! >= 300 ||
        response.data == null) {
      throw Exception(
        'Single-stream download failed with status ${response.statusCode}',
      );
    }
    await for (final chunk in response.data!.stream) {
      if (_canceled) return;
      await _file!.writeFrom(chunk);
      _currentBytes += chunk.length;
    }
    if (_canceled) return;
    if (_fileSize > 0 && _currentBytes != _fileSize) {
      throw Exception(
        'Download size mismatch: expected $_fileSize, got $_currentBytes',
      );
    }
    if (_fileSize <= 0) {
      _fileSize = _currentBytes;
    }
  }

  Future<void> _scheduleDownload() async {
    var tasks = <Future>[];
    while (true) {
      if (_canceled) return;
      if (tasks.length >= maxConcurrent) {
        await Future.any(tasks);
      }
      final block = _blocks.firstWhereOrNull(
        (element) =>
            !element.downloading &&
            element.end - element.start > element.downloadedBytes,
      );
      if (block == null) {
        break;
      }
      block.downloading = true;
      var task = _fetchBlock(block);
      _activeDownloads.add(task);
      task.then(
        (_) {
          tasks.remove(task);
          _activeDownloads.remove(task);
        },
        onError: (Object error, StackTrace stack) {
          tasks.remove(task);
          _activeDownloads.remove(task);
        },
      );
      tasks.add(task);
    }
    await Future.wait(tasks);
  }

  Future<void> _fetchBlock(_DownloadBlock block) async {
    final start = block.start;
    final end = block.end;

    if (start > _fileSize) {
      return;
    }

    var options = Options(
      responseType: ResponseType.stream,
      headers: {
        "Range": "bytes=${start + block.downloadedBytes}-${end - 1}",
        "Accept": "*/*",
        "Accept-Encoding": "identity",
      },
      preserveHeaderCase: true,
    );
    final res = await _dio.get<ResponseBody>(
      url,
      options: options,
      cancelToken: _cancelToken,
    );
    if (_canceled) return;
    final expectedStart = start + block.downloadedBytes;
    final expectedLength = end - expectedStart;
    if (res.statusCode != 206 || res.data == null) {
      throw Exception(
        'Range request failed: expected 206, got ${res.statusCode}',
      );
    }
    final range = res.headers.value('content-range');
    final match = range == null
        ? null
        : RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$').firstMatch(range);
    if (match == null ||
        int.parse(match.group(1)!) != expectedStart ||
        int.parse(match.group(2)!) != end - 1 ||
        (match.group(3) != '*' && int.parse(match.group(3)!) != _fileSize)) {
      throw Exception('Invalid Content-Range for block $expectedStart-$end');
    }
    final contentLength = res.headers.value('content-length');
    if (contentLength != null &&
        int.tryParse(contentLength) != expectedLength) {
      throw Exception('Invalid Content-Length for block $expectedStart-$end');
    }

    var buffer = BytesBuilder(copy: false);
    var received = 0;
    Future<void> flushBuffer({bool forceStatus = false}) async {
      if (buffer.isEmpty) return;
      while (_isWriting) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      _isWriting = true;
      try {
        final bytes = buffer.takeBytes();
        if (received + bytes.length > expectedLength) {
          throw Exception('Range response exceeded requested length');
        }
        await _file!.setPosition(expectedStart + received);
        await _file!.writeFrom(bytes);
        received += bytes.length;
        block.downloadedBytes += bytes.length;
        _currentBytes += bytes.length;
        buffer = BytesBuilder(copy: false);
        await _writeStatusIfDue(force: forceStatus);
      } finally {
        _isWriting = false;
      }
    }

    try {
      await for (var data in res.data!.stream) {
        if (_canceled) return;
        buffer.add(data);
        if (buffer.length >= _writeBufferSize) await flushBuffer();
      }
      await flushBuffer(forceStatus: true);
      if (received != expectedLength) {
        throw Exception(
          'Range response length mismatch: expected $expectedLength, got $received',
        );
      }
    } finally {
      block.downloading = false;
    }
  }

  Future<void> stop() async {
    _canceled = true;
    if (!_cancelToken.isCancelled) {
      _cancelToken.cancel('Download stopped');
    }
    await Future.wait(
      List<Future<void>>.from(
        _activeDownloads.map((task) => task.catchError((Object _) {})),
      ),
      eagerError: false,
    );
    await _closeFile();
  }
}

class DownloadingStatus {
  /// The current downloaded bytes
  final int downloadedBytes;

  /// The total bytes of the file
  final int totalBytes;

  /// Whether the download is finished
  final bool isFinished;

  /// The download speed in bytes per second
  final int bytesPerSecond;

  const DownloadingStatus(
    this.downloadedBytes,
    this.totalBytes,
    this.bytesPerSecond, [
    this.isFinished = false,
  ]);

  @override
  String toString() {
    return "Downloaded: $downloadedBytes/$totalBytes ${isFinished ? "Finished" : ""}";
  }
}

class _DownloadBlock {
  final int start;
  final int end;
  int downloadedBytes;
  bool downloading;

  _DownloadBlock(this.start, this.end, this.downloadedBytes, this.downloading);

  @override
  String toString() {
    return "$start-$end-$downloadedBytes";
  }

  _DownloadBlock.fromString(String str)
    : start = int.parse(str.split("-")[0]),
      end = int.parse(str.split("-")[1]),
      downloadedBytes = int.parse(str.split("-")[2]),
      downloading = false;
}
