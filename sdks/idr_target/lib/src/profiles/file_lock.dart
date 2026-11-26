import 'dart:async';
import 'dart:io';

/// Runs [body] holding an exclusive OS lock on [lockFile], so the GUI and `idr`
/// (separate processes) never interleave it. The OS releases the lock if the
/// process dies, so a crash can't wedge it.
///
/// File locks don't exclude callers within one isolate, so those are queued here.
Future<T> withFileLock<T>(File lockFile, Future<T> Function() body) {
  final key = lockFile.absolute.path;
  final prev = _queues[key] ?? Future<void>.value();
  final done = Completer<void>();
  _queues[key] = done.future;
  return prev.then((_) async {
    await lockFile.parent.create(recursive: true);
    final raf = await lockFile.open(mode: FileMode.append);
    try {
      await raf.lock(FileLock.blockingExclusive, 0, 1);
      return await body();
    } finally {
      try {
        await raf.unlock(0, 1);
      } catch (_) {}
      await raf.close();
      if (identical(_queues[key], done.future)) _queues.remove(key);
      done.complete();
    }
  });
}

final _queues = <String, Future<void>>{};

/// Writes [contents] to [file] atomically: a crash leaves the old file or the
/// new one, never half of either.
Future<void> writeAtomically(File file, String contents) async {
  await file.parent.create(recursive: true);
  final tmp = File('${file.path}.tmp');
  await tmp.writeAsString(contents, flush: true);
  if (!Platform.isWindows) await Process.run('chmod', ['600', tmp.path]);
  await tmp.rename(file.path);
}
