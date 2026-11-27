import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../transfer/agent_ipc.dart';

/// The agent's IPC name for a profile: `target-agent-<flavor>-<profile id>`,
/// as the Rust agent builds it from `[ipc]` (ADR-0020). Windows pipe:
/// `\\.\pipe\idr-<name>-<user SID>`; Unix: `<dataDir>/ipc/<name>.sock`.
String profileAgentName(String flavor, String profileId) => 'target-agent-$flavor-$profileId';

/// `agent_status` from a running profile agent.
class AgentStatus {
  AgentStatus(this.raw);

  final Map<String, dynamic> raw;

  int get pid => raw['pid'] as int? ?? 0;
  String get flavor => raw['flavor'] as String? ?? '';
  String get profileId => raw['profile_id'] as String? ?? '';
  int get leases => raw['leases'] as int? ?? 0;
  bool get keep => raw['keep'] as bool? ?? false;
  int get sessionsActive => raw['sessions_active'] as int? ?? 0;

  /// Unix seconds when the idle grace ends, while it runs.
  int? get idleDeadline => raw['idle_deadline'] as int?;

  /// Connected to at least one Presence server.
  bool get presenceConnected =>
      (raw['presence'] as List? ?? const []).any((e) => (e as Map)['connected'] == true);

  /// Relay tunnel streams open now (browser traffic, ACME challenges).
  int get relayStreamsActive => raw['relay_streams_active'] as int? ?? 0;

  /// A Let's Encrypt order is running.
  bool get acmeInProgress => raw['acme_in_progress'] as bool? ?? false;

  /// Presence recently replaced this agent's registration with another
  /// registration of the same host: a second agent with this identity runs
  /// somewhere (ADR-0020). Older agents never report it.
  bool get presenceSuperseded =>
      (raw['presence'] as List? ?? const []).any((e) => (e as Map)['superseded'] == true);
}

/// Why the agent's answer can't be used.
class AgentControlException implements Exception {
  const AgentControlException(this.code, this.message);

  /// `wrong_agent` (another flavor or profile answered), `agent_failed`, `agent_untrusted`.
  final String code;
  final String message;

  @override
  String toString() => message;
}

/// An attached client (ADR-0020): holds the agent up while it lives.
class AgentLease {
  AgentLease._(this.initial, this.events, this._release);

  /// Status at attach time.
  final AgentStatus initial;

  /// `{"event":"status","data":…}` on change, then `{"event":"stopping",
  /// "reason":…}` before an intentional exit. The stream closes when the
  /// connection ends: after `stopping`, that's an intentional exit; without
  /// it, the agent crashed.
  final Stream<Map<String, dynamic>> events;
  final Future<void> Function() _release;
  bool _released = false;

  /// Drop the lease. The agent's idle grace starts if no one else holds one.
  Future<void> release() async {
    if (_released) return;
    _released = true;
    await _release();
  }
}

/// Talks to one profile's agent: status, keep, shutdown and attach.
class ProfileAgentClient {
  ProfileAgentClient({required this.flavor, required this.profileId, required this.dataDir});

  final String flavor;
  final String profileId;

  /// The agent's `[file_transfer].data_dir` (holds the Unix socket).
  final String dataDir;

  String get agentName => profileAgentName(flavor, profileId);

  Future<Map<String, dynamic>?> _call(Map<String, Object?> req) async {
    final ipc = AgentIpc(agent: agentName, dataDir: dataDir);
    try {
      return await ipc.call(req);
    } on AgentIpcException catch (e) {
      if (e.kind == 'agent_not_running') return null;
      throw AgentControlException(e.kind, 'The agent did not answer: ${e.kind}.');
    } on Object {
      // The pipe broke mid-call: the agent is stopping or gone.
      return null;
    } finally {
      await ipc.close();
    }
  }

  AgentStatus _checked(Map<String, dynamic> data) {
    final s = AgentStatus(data);
    if (s.flavor != flavor || s.profileId != profileId) {
      throw AgentControlException(
        'wrong_agent',
        'Another agent answered (${s.flavor}/${s.profileId}), not $flavor/$profileId.',
      );
    }
    return s;
  }

  /// Null when no agent serves this profile.
  Future<AgentStatus?> status() async {
    final r = await _call({'cmd': 'agent_status'});
    if (r == null || r['ok'] != true) return null;
    return _checked(Map<String, dynamic>.from(r['data'] as Map));
  }

  Future<AgentStatus?> keep(bool on) async {
    final r = await _call({'cmd': 'agent_keep', 'on': on});
    if (r == null || r['ok'] != true) return null;
    return _checked(Map<String, dynamic>.from(r['data'] as Map));
  }

  /// Ask for a graceful stop. False when no agent was running.
  Future<bool> shutdown() async => (await _call({'cmd': 'agent_shutdown'}))?['ok'] == true;

  /// Hold a lease. Null when no agent serves this profile.
  Future<AgentLease?> attach() => Platform.isWindows ? _attachPipe() : _attachSocket();

  Future<AgentLease?> _attachSocket() async {
    final path = '$dataDir${Platform.pathSeparator}ipc${Platform.pathSeparator}$agentName.sock';
    final Socket s;
    try {
      s = await Socket.connect(InternetAddress(path, type: InternetAddressType.unix), 0);
    } on SocketException {
      return null;
    }
    s.write('{"cmd":"agent_attach"}\n');
    final lines = StreamIterator(
      s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()),
    );
    if (!await lines.moveNext()) {
      s.destroy();
      return null;
    }
    final reply = jsonDecode(lines.current) as Map<String, dynamic>;
    if (reply['ok'] != true) {
      s.destroy();
      throw AgentControlException('agent_failed', 'Attach refused: ${reply['error']}.');
    }
    final events = StreamController<Map<String, dynamic>>();
    unawaited(() async {
      while (await lines.moveNext()) {
        events.add(jsonDecode(lines.current) as Map<String, dynamic>);
      }
      await events.close();
    }());
    return AgentLease._(_checked(Map<String, dynamic>.from(reply['data'] as Map)), events.stream, () async {
      s.destroy();
    });
  }

  Future<AgentLease?> _attachPipe() async {
    final k = _Kernel();
    final cancel = k.createEvent(nullptr, 1, 0, nullptr);
    final port = ReceivePort();
    final msgs = StreamIterator<dynamic>(port);
    await Isolate.spawn(_leaseWorker, [port.sendPort, agentName, cancel], debugName: 'idr_agent_lease');
    var cleaned = false;
    void cleanup() {
      if (cleaned) return;
      cleaned = true;
      port.close(); // an open port would keep the process alive
      k.closeHandle(cancel);
    }

    if (!await msgs.moveNext() || msgs.current != 'ok') {
      final why = msgs.current;
      cleanup();
      if (why == 'agent_not_running') return null;
      throw AgentControlException('$why', 'Could not attach to the agent: $why.');
    }
    if (!await msgs.moveNext() || msgs.current is! String) {
      // The agent closed the connection before replying: it is stopping.
      cleanup();
      return null;
    }
    final reply = jsonDecode(msgs.current as String) as Map<String, dynamic>;
    if (reply['ok'] != true) {
      k.setEvent(cancel);
      cleanup();
      throw AgentControlException('agent_failed', 'Attach refused: ${reply['error']}.');
    }
    final events = StreamController<Map<String, dynamic>>();
    final done = Completer<void>();
    unawaited(() async {
      while (await msgs.moveNext() && msgs.current is String) {
        events.add(jsonDecode(msgs.current as String) as Map<String, dynamic>);
      }
      await events.close();
      // The agent ended it (stopping or gone): nothing will call release().
      cleanup();
      if (!done.isCompleted) done.complete();
    }());
    final initial = _checked(Map<String, dynamic>.from(reply['data'] as Map));
    return AgentLease._(initial, events.stream, () async {
      if (cleaned) return;
      k.setEvent(cancel);
      await done.future.timeout(const Duration(seconds: 5), onTimeout: () {});
      cleanup();
    });
  }
}

// ---- Windows: overlapped pipe lease --------------------------------------------
//
// A blocking read can't be interrupted and closing its handle blocks too, so a
// lease could never be released. The worker reads overlapped and waits on
// either the read or a cancel event that `release()` sets.

const _genericRead = 0x80000000;
const _genericWrite = 0x40000000;
const _openExisting = 3;
const _fileFlagOverlapped = 0x40000000;
const _statusPending = 0x103;
const _infinite = 0xFFFFFFFF;
const _overlappedSize = 32; // x64: Internal, InternalHigh, Offset, OffsetHigh, hEvent
const _hEventOffset = 24;

class _Kernel {
  _Kernel() : _k = DynamicLibrary.open('kernel32.dll');
  final DynamicLibrary _k;

  late final createEvent = _k.lookupFunction<IntPtr Function(Pointer<Void>, Int32, Int32, Pointer<Utf16>),
      int Function(Pointer<Void>, int, int, Pointer<Utf16>)>('CreateEventW');
  late final setEvent = _k.lookupFunction<Int32 Function(IntPtr), int Function(int)>('SetEvent');
  late final closeHandle = _k.lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  late final createFile = _k.lookupFunction<IntPtr Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr),
      int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)>('CreateFileW');
  late final waitNamedPipe =
      _k.lookupFunction<Int32 Function(Pointer<Utf16>, Uint32), int Function(Pointer<Utf16>, int)>('WaitNamedPipeW');
  late final readFile = _k.lookupFunction<Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint8>)>('ReadFile');
  late final writeFile = _k.lookupFunction<Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Uint8>)>('WriteFile');
  late final overlappedResult = _k.lookupFunction<Int32 Function(IntPtr, Pointer<Uint8>, Pointer<Uint32>, Int32),
      int Function(int, Pointer<Uint8>, Pointer<Uint32>, int)>('GetOverlappedResult');
  late final waitMultiple = _k.lookupFunction<Uint32 Function(Uint32, Pointer<IntPtr>, Int32, Uint32),
      int Function(int, Pointer<IntPtr>, int, int)>('WaitForMultipleObjects');
  late final cancelIoEx =
      _k.lookupFunction<Int32 Function(IntPtr, Pointer<Uint8>), int Function(int, Pointer<Uint8>)>('CancelIoEx');
}

/// Worker messages: 'ok' or why not; the reply line; one message per event
/// line; null when the lease ends (EOF, broken pipe or released).
void _leaseWorker(List<Object?> args) {
  final out = args[0]! as SendPort;
  final agent = args[1]! as String;
  final cancel = args[2]! as int;
  final k = _Kernel();
  final win = PipeWin();
  final sid = win.processSid(win.currentProcess());
  if (sid == null) {
    out.send('agent_failed');
    return;
  }
  final name = '\\\\.\\pipe\\idr-$agent-$sid'.toNativeUtf16();
  const access = _genericRead | _genericWrite;
  var h = k.createFile(name, access, 0, nullptr, _openExisting, _fileFlagOverlapped, 0);
  if (h == -1 && k.waitNamedPipe(name, 2000) != 0) {
    h = k.createFile(name, access, 0, nullptr, _openExisting, _fileFlagOverlapped, 0);
  }
  calloc.free(name);
  if (h == -1) {
    out.send('agent_not_running');
    return;
  }
  if (!win.serverIs(h, sid)) {
    k.closeHandle(h);
    out.send('agent_untrusted');
    return;
  }
  final ev = k.createEvent(nullptr, 1, 0, nullptr);
  final ov = calloc<Uint8>(_overlappedSize);
  final n = calloc<Uint32>();
  final handles = calloc<IntPtr>(2);
  handles[0] = ev;
  handles[1] = cancel;
  const chunk = 16 * 1024;
  final buf = calloc<Uint8>(chunk);

  void resetOv() {
    ov.asTypedList(_overlappedSize).fillRange(0, _overlappedSize, 0);
    (ov + _hEventOffset).cast<IntPtr>().value = ev;
  }

  /// Waits for the pending I/O or the cancel event. False = cancelled or failed.
  ///
  /// "Pending" is read from OVERLAPPED.Internal (STATUS_PENDING), not from
  /// GetLastError: the Dart VM may overwrite the thread's last error between
  /// two FFI calls. A synchronous failure leaves Internal at 0, so
  /// GetOverlappedResult then reports 0 bytes and the lease ends.
  bool finish(int started) {
    if (started == 0 && ov.cast<IntPtr>().value == _statusPending) {
      final w = k.waitMultiple(2, handles, 0, _infinite);
      if (w != 0) {
        k.cancelIoEx(h, ov);
        k.overlappedResult(h, ov, n, 1);
        return false;
      }
    }
    return k.overlappedResult(h, ov, n, 0) != 0;
  }

  var ok = true;
  final line = utf8.encode('{"cmd":"agent_attach"}\n');
  final w = calloc<Uint8>(line.length);
  w.asTypedList(line.length).setAll(0, line);
  resetOv();
  ok = finish(k.writeFile(h, w, line.length, nullptr, ov));
  calloc.free(w);
  if (ok) out.send('ok');

  final pending = BytesBuilder(copy: false);
  while (ok) {
    resetOv();
    if (!finish(k.readFile(h, buf, chunk, nullptr, ov)) || n.value == 0) break;
    pending.add(Uint8List.fromList(buf.asTypedList(n.value)));
    var bytes = pending.takeBytes();
    var nl = bytes.indexOf(10);
    while (nl >= 0) {
      out.send(utf8.decode(bytes.sublist(0, nl)));
      bytes = bytes.sublist(nl + 1);
      nl = bytes.indexOf(10);
    }
    if (bytes.isNotEmpty) pending.add(bytes);
  }
  k.closeHandle(h);
  k.closeHandle(ev);
  calloc.free(ov);
  calloc.free(n);
  calloc.free(handles);
  calloc.free(buf);
  out.send(null);
}
