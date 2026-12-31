import 'dart:async';
import 'dart:isolate';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_qjs/flutter_qjs.dart';
import 'package:venera/foundation/js_engine.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/update_schedule.dart';

class JSPool {
  static final int _maxInstances = 4;
  final List<IsolateJsEngine> _instances = [];
  final _initialization = RetryableInitialization();

  static final JSPool _singleton = JSPool._internal();
  factory JSPool() {
    return _singleton;
  }
  JSPool._internal();

  Future<void> init() => _initialization.run(_initialize);

  Future<void> _initialize() async {
    try {
      var jsInitBuffer = await rootBundle.load("assets/init.js");
      var jsInit = jsInitBuffer.buffer.asUint8List();
      while (_instances.length < _maxInstances) {
        _instances.add(IsolateJsEngine(jsInit));
      }
    } catch (e) {
      for (final instance in List<IsolateJsEngine>.from(_instances)) {
        instance.close();
      }
      _instances.clear();
      rethrow;
    }
  }

  Future<dynamic> execute(String jsFunction, List<dynamic> args) async {
    await init();
    var selectedInstance = _instances[0];
    for (var instance in _instances) {
      if (instance.pendingTasks < selectedInstance.pendingTasks) {
        selectedInstance = instance;
      }
    }
    return selectedInstance.execute(jsFunction, args);
  }
}

class _IsolateJsEngineInitParam {
  final SendPort sendPort;

  final Uint8List jsInit;

  final JsIpcScope scope;

  _IsolateJsEngineInitParam(this.sendPort, this.jsInit, this.scope);
}

typedef _IsolateSpawner =
    Future<Isolate> Function(
      SendPort sendPort,
      SendPort errorPort,
      SendPort exitPort,
    );

class IsolateJsEngine {
  static const defaultInitTimeout = Duration(seconds: 15);
  static const defaultTaskTimeout = Duration(seconds: 30);

  Isolate? _isolate;

  late final Future<Isolate> _spawnFuture;

  final Completer<SendPort> _readyCompleter = Completer<SendPort>();
  final Duration _initTimeout;
  final Duration _taskTimeout;

  SendPort? _sendPort;
  ReceivePort? _receivePort;
  ReceivePort? _errorPort;
  ReceivePort? _exitPort;

  int _counter = 0;
  final Map<int, Completer<dynamic>> _tasks = {};

  bool _isClosed = false;
  bool _isolateExited = false;

  int get pendingTasks => _tasks.length;

  IsolateJsEngine(
    Uint8List jsInit, {
    JsIpcScope scope = const JsIpcScope.computeSandbox(),
    Duration initTimeout = defaultInitTimeout,
    Duration taskTimeout = defaultTaskTimeout,
  }) : this._(
         spawn: (sendPort, errorPort, exitPort) {
           if (scope.clipboardAccessCheck != null) {
             throw ArgumentError(
               'JsIpcScope.clipboardAccessCheck cannot be sent across isolates.',
             );
           }
           return Isolate.spawn(
             _run,
             _IsolateJsEngineInitParam(sendPort, jsInit, scope),
             onError: errorPort,
             onExit: exitPort,
           );
         },
         initTimeout: initTimeout,
         taskTimeout: taskTimeout,
       );

  @visibleForTesting
  factory IsolateJsEngine.test({
    required void Function(SendPort sendPort) entryPoint,
    Duration initTimeout = defaultInitTimeout,
    Duration taskTimeout = defaultTaskTimeout,
  }) {
    return IsolateJsEngine._(
      spawn: (sendPort, errorPort, exitPort) => Isolate.spawn(
        entryPoint,
        sendPort,
        onError: errorPort,
        onExit: exitPort,
      ),
      initTimeout: initTimeout,
      taskTimeout: taskTimeout,
    );
  }

  IsolateJsEngine._({
    required _IsolateSpawner spawn,
    required this._initTimeout,
    required this._taskTimeout,
  }) {
    // Prevent unhandled zone errors if the isolate fails or closes before
    // any caller awaits execute().
    unawaited(
      _readyCompleter.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    _receivePort = ReceivePort();
    _errorPort = ReceivePort();
    _exitPort = ReceivePort();
    _receivePort!.listen(_onMessage);
    _errorPort!.listen(_onError);
    _exitPort!.listen(_onExit);
    _spawnFuture = spawn(
      _receivePort!.sendPort,
      _errorPort!.sendPort,
      _exitPort!.sendPort,
    );
    unawaited(_captureIsolate());
  }

  Future<void> _captureIsolate() async {
    try {
      final isolate = await _spawnFuture;
      if (_isClosed) {
        isolate.kill(priority: Isolate.immediate);
        return;
      }
      _isolate = isolate;
    } catch (e, s) {
      Log.error("IsolateJsEngine", "Failed to spawn JS isolate: $e", s);
      _failAndClose(e, s);
    }
  }

  void _onError(dynamic message) {
    final Object error;
    StackTrace? stackTrace;
    if (message is List && message.isNotEmpty) {
      error = Exception("JS isolate error: ${message[0]}");
      if (message.length > 1 && message[1] is String) {
        stackTrace = StackTrace.fromString(message[1] as String);
      }
    } else {
      error = Exception("JS isolate error: $message");
    }
    Log.error("IsolateJsEngine", error.toString(), stackTrace);
    _failAndClose(error, stackTrace);
  }

  void _onExit(dynamic _) {
    _isolateExited = true;
    _isolate = null;
    if (!_isClosed || !_readyCompleter.isCompleted || _tasks.isNotEmpty) {
      final error = Exception("IsolateJsEngine exited unexpectedly.");
      _failAndClose(error);
    } else {
      _closePorts();
    }
  }

  void _onMessage(dynamic message) {
    if (message is SendPort) {
      if (_isClosed) {
        return;
      }
      _sendPort = message;
      if (!_readyCompleter.isCompleted) {
        _readyCompleter.complete(message);
      }
    } else if (message is TaskResult) {
      final completer = _tasks.remove(message.id);
      if (completer != null && !completer.isCompleted) {
        if (message.error != null) {
          completer.completeError(message.error!);
        } else {
          completer.complete(message.result);
        }
      }
    } else if (message is Exception) {
      Log.error("IsolateJsEngine", message.toString());
      _failAndClose(message);
    }
  }

  void _failPendingTasks(Object error, [StackTrace? stackTrace]) {
    if (!_readyCompleter.isCompleted) {
      _readyCompleter.completeError(error, stackTrace);
    }
    final pending = _tasks.values.toList();
    _tasks.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    }
  }

  void _closePorts() {
    _receivePort?.close();
    _receivePort = null;
    _errorPort?.close();
    _errorPort = null;
    _exitPort?.close();
    _exitPort = null;
  }

  void _failAndClose(Object error, [StackTrace? stackTrace]) {
    _isClosed = true;
    _sendPort = null;
    _failPendingTasks(error, stackTrace);
    _closePorts();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }

  static void _run(_IsolateJsEngineInitParam params) async {
    var sendPort = params.sendPort;
    final port = ReceivePort();
    final engine = JsEngine.createIsolated(params.scope);
    try {
      JsEngine.cacheJsInit(params.jsInit);
      await engine.init();
      if (!engine.isRunning) {
        throw StateError("JS engine failed to start.");
      }
    } catch (e, s) {
      port.close();
      sendPort.send(Exception("Failed to initialize JS engine: $e\n$s"));
      return;
    }
    sendPort.send(port.sendPort);
    await for (final message in port) {
      if (message is Task) {
        try {
          final jsFunc = engine.runCode(message.jsFunction);
          if (jsFunc is! JSInvokable) {
            throw Exception(
              "The provided code does not evaluate to a function.",
            );
          }
          final Object? result;
          try {
            result = jsFunc.invoke(message.args);
          } finally {
            jsFunc.free();
          }
          sendPort.send(TaskResult(message.id, result, null));
        } catch (e) {
          sendPort.send(TaskResult(message.id, null, e.toString()));
        }
      }
    }
  }

  Future<dynamic> execute(String jsFunction, List<dynamic> args) async {
    if (_isClosed) {
      throw Exception("IsolateJsEngine is closed.");
    }
    await _spawnFuture;
    if (_isClosed) {
      throw Exception("IsolateJsEngine is closed.");
    }
    final SendPort sendPort;
    try {
      sendPort = await _readyCompleter.future.timeout(_initTimeout);
    } on TimeoutException catch (e, s) {
      _failAndClose(e, s);
      rethrow;
    }
    if (_isClosed || _isolateExited) {
      throw Exception("IsolateJsEngine is closed.");
    }
    final completer = Completer<dynamic>();
    final taskId = _counter++;
    _tasks[taskId] = completer;
    final task = Task(taskId, jsFunction, args);
    sendPort.send(task);
    return completer.future.timeout(
      _taskTimeout,
      onTimeout: () {
        _tasks.remove(taskId);
        throw TimeoutException(
          "IsolateJsEngine task timed out after $_taskTimeout",
          _taskTimeout,
        );
      },
    );
  }

  void close() async {
    if (!_isClosed) {
      _isClosed = true;
      if (!_readyCompleter.isCompleted) {
        _readyCompleter.completeError(Exception("IsolateJsEngine is closed."));
      }
      final deadline = DateTime.now().add(_taskTimeout);
      while (_tasks.isNotEmpty &&
          !_isolateExited &&
          _sendPort != null &&
          DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 50));
      }
      if (_tasks.isNotEmpty) {
        _failPendingTasks(Exception("IsolateJsEngine is closed."));
      }
      _sendPort = null;
      _closePorts();
      _isolate?.kill(priority: Isolate.immediate);
      _isolate = null;
    }
  }
}

class Task {
  final int id;
  final String jsFunction;
  final List<dynamic> args;

  const Task(this.id, this.jsFunction, this.args);
}

class TaskResult {
  final int id;
  final Object? result;
  final String? error;

  const TaskResult(this.id, this.result, this.error);
}
