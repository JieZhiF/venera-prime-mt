import 'dart:async';
import 'dart:collection';

class Channel<T> {
  final Queue<T> _queue;

  final int size;

  Channel(this.size) : _queue = Queue<T>();

  Completer? _releaseCompleter;

  Completer? _pushCompleter;

  var currentSize = 0;

  var isClosed = false;

  Future<void> push(T item) async {
    while (true) {
      if (isClosed) {
        return;
      }
      if (currentSize < size) {
        _queue.addLast(item);
        currentSize++;
        _completePushWaiter();
        return;
      }
      _releaseCompleter ??= Completer();
      await _releaseCompleter!.future;
    }
  }

  void _completePushWaiter() {
    final waiter = _pushCompleter;
    _pushCompleter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  void _completeReleaseWaiter() {
    final waiter = _releaseCompleter;
    _releaseCompleter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  Future<T?> pop() async {
    while (_queue.isEmpty) {
      if (isClosed) {
        return null;
      }
      _pushCompleter ??= Completer();
      await _pushCompleter!.future;
    }
    var item = _queue.removeFirst();
    currentSize--;
    if (currentSize < size) {
      _completeReleaseWaiter();
    }
    return item;
  }

  void close() {
    if (isClosed) {
      return;
    }
    isClosed = true;
    _completePushWaiter();
    _completeReleaseWaiter();
  }
}
