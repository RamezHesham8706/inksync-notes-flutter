import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'sync.dart';

Uint8List _bytes(dynamic d) => d is Uint8List ? d : Uint8List.fromList((d as List).cast<int>());

/// PC side: accepts tablet connections on [port] (0 = pick a free port).
class LanServer {
  final SyncHub hub;
  final Duration flushEvery;
  HttpServer? _server;
  final List<WebSocket> _sockets = [];
  LanServer(this.hub, {this.flushEvery = const Duration(milliseconds: 50)});

  int get port => _server!.port;

  Future<void> start({int port = 0, InternetAddress? address}) async {
    _server = await HttpServer.bind(address ?? InternetAddress.anyIPv4, port);
    _server!.listen((req) async {
      if (!WebSocketTransformer.isUpgradeRequest(req)) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final ws = await WebSocketTransformer.upgrade(req);
      _sockets.add(ws);
      late SyncSession s;
      s = SyncSession(hub, (f) {
        if (ws.readyState == WebSocket.open) ws.add(f);
      }, flushEvery: flushEvery, onRejected: (_) => ws.close(WebSocketStatus.policyViolation));
      ws.listen((d) => s.onFrame(_bytes(d)), onDone: () {
        s.close();
        _sockets.remove(ws);
      }, onError: (_) => ws.close());
      s.start();
    });
  }

  Future<void> stop() async {
    for (final s in List.of(_sockets)) {
      await s.close();
    }
    await _server?.close(force: true);
    _server = null;
  }
}

/// Tablet side: connects to the PC and reconnects with backoff.
class LanClient {
  final SyncHub hub;
  final Uri uri;
  final Duration flushEvery;
  final Duration maxBackoff;
  bool _running = false;
  WebSocket? _ws;
  SyncSession? _session;
  int connects = 0;

  LanClient(this.hub, this.uri,
      {this.flushEvery = const Duration(milliseconds: 50),
      this.maxBackoff = const Duration(seconds: 5)});

  bool get connected => _session?.ready ?? false;

  void start() {
    if (_running) return;
    _running = true;
    _loop();
  }

  Future<void> _loop() async {
    var backoff = const Duration(milliseconds: 100);
    while (_running) {
      try {
        final ws = await WebSocket.connect(uri.toString()).timeout(const Duration(seconds: 3));
        _ws = ws;
        connects++;
        backoff = const Duration(milliseconds: 100);
        final done = Completer<void>();
        final s = SyncSession(hub, (f) {
          if (ws.readyState == WebSocket.open) ws.add(f);
        }, flushEvery: flushEvery, onRejected: (_) => ws.close(WebSocketStatus.policyViolation));
        _session = s;
        ws.listen((d) => s.onFrame(_bytes(d)), onDone: () => done.complete(), onError: (_) {
          if (!done.isCompleted) done.complete();
        }, cancelOnError: true);
        s.start();
        await done.future;
        s.close();
        _session = null;
      } catch (_) {
        // fall through to backoff
      }
      if (!_running) break;
      await Future<void>.delayed(backoff);
      backoff = Duration(milliseconds: (backoff.inMilliseconds * 2).clamp(100, maxBackoff.inMilliseconds));
    }
  }

  Future<void> stop() async {
    _running = false;
    _session?.close();
    await _ws?.close();
  }
}

/// UDP beacon so the tablet finds the PC without typing an IP.
class LanBeacon {
  static const int defaultPort = 48731;

  /// Announces {app, replica, name, port} every [interval] to [target].
  static Timer announce(
      {required String replica, required String name, required int wsPort, InternetAddress? target, int beaconPort = defaultPort, Duration interval = const Duration(seconds: 2)}) {
    RawDatagramSocket? sock;
    final payload = utf8.encode(jsonEncode({'app': 'inksync', 'v': kProtocolVersion, 'replica': replica, 'name': name, 'port': wsPort}));
    final dest = target ?? InternetAddress('255.255.255.255');
    Future<void> send() async {
      try {
        sock ??= await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0)
          ..broadcastEnabled = true;
        sock!.send(payload, dest, beaconPort);
      } catch (_) {
        // network down / broadcast not permitted: try again next tick
      }
    }

    send();
    final t = Timer.periodic(interval, (_) => send());
    return _BeaconTimer(t, () => sock?.close());
  }

  /// Listens for beacons; yields (host, wsPort, name, replica).
  static Stream<({InternetAddress host, int port, String name, String replica})> listen({int beaconPort = defaultPort, InternetAddress? bindTo}) async* {
    final sock = await RawDatagramSocket.bind(bindTo ?? InternetAddress.anyIPv4, beaconPort, reuseAddress: true, reusePort: false);
    try {
      await for (final ev in sock) {
        if (ev != RawSocketEvent.read) continue;
        final dg = sock.receive();
        if (dg == null) continue;
        try {
          final m = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
          if (m['app'] != 'inksync' || m['v'] != kProtocolVersion) continue;
          yield (host: dg.address, port: m['port'] as int, name: m['name'] as String, replica: m['replica'] as String);
        } catch (_) {}
      }
    } finally {
      sock.close();
    }
  }
}

class _BeaconTimer implements Timer {
  final Timer _t;
  final void Function() _onCancel;
  _BeaconTimer(this._t, this._onCancel);
  @override
  void cancel() {
    _t.cancel();
    _onCancel();
  }

  @override
  bool get isActive => _t.isActive;
  @override
  int get tick => _t.tick;
}
