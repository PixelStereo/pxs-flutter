// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:nsd/nsd.dart' as nsd;
import 'package:pxs_core/pxs_core.dart' hide WebSocket;

/// Serves a [PxsTree] on the network as an OSCQuery device: HTTP for the namespace and values, a WebSocket that pushes the values a
/// client LISTENs to (and takes OSC), a UDP socket for OSC, and the Bonjour announcement that lets clients find it.
///
/// pxs-core decides what the bytes mean and what the answer is; this class owns the sockets, because on a phone they are `dart:io`'s,
/// under the platform's permissions. Everything runs on the isolate that made the tree (the tree is not thread safe).
class PxsOscQueryService {
  PxsOscQueryService(this.tree, {required this.name});

  final PxsTree tree;

  /// The device name clients see (HOST_INFO) and the Bonjour instance name.
  final String name;

  // pxs-core's own limits (oscquery/server.h): the network is hostile
  static const _maxWebSockets = 32;
  static const _maxListening = 4096;
  static const _maxPeers = 256;

  // The largest datagram the system sends (macOS and iOS: net.inet.udp.maxdgram)
  static final _maxDatagram = Platform.isMacOS || Platform.isIOS ? 9216 : 65507;

  HttpServer? _http;
  RawDatagramSocket? _udp; // null while running: being opened again
  int _oscPort = 0;
  Future<void> _reopening = Future.value();
  Future<void>? _started; // null: stopped
  Future<void> _stopped = Future.value();
  int _generation = 0; // what was asked for before the last stop() is given back
  final List<_Client> _clients = [];
  final Map<String, _Peer> _peers = {};
  Set<String> _unreached = const {}; // the peers the last packet could not be sent to
  nsd.Registration? _queryRegistration;
  nsd.Registration? _oscRegistration;

  /// Packets that came from the network, for an application that wants to log them.
  void Function(Uint8List packet)? onPacket;

  /// Why the Bonjour announcement failed, null when it did not.
  String? advertiseError;

  bool get running => _http != null;

  /// The name Bonjour gave the announcement (it may differ from [name] when another device has it), null before or without an announcement.
  String? get announcedName => _queryRegistration?.service.name;
  int get httpPort => _http?.port ?? 0;
  int get oscPort => running ? _oscPort : 0;

  /// The sockets, then (when [advertise]) `_oscjson._tcp` and `_osc._udp` on Bonjour. Ports 0 pick free ones.
  Future<void> start({int httpPort = 0, int oscPort = 0, bool advertise = true}) =>
      _started ??= _start(httpPort, oscPort, advertise, _generation);

  Future<void> _start(int httpPort, int oscPort, bool advertise, int gen) async {
    HttpServer? http;
    RawDatagramSocket? udp;
    try {
      await _stopped; // the ports of the last time are free
      http = await HttpServer.bind(InternetAddress.anyIPv6, httpPort, v6Only: false);
      udp = await RawDatagramSocket.bind(InternetAddress.anyIPv6, oscPort, reuseAddress: false);
    } on Object {
      await http?.close(force: true); // both sockets or neither
      if (gen != _generation) return;
      _started = null;
      rethrow;
    }
    if (gen != _generation) { // stopped meanwhile
      udp.close();
      await http.close(force: true);
      return;
    }
    http.listen((req) => _request(req, gen), onError: (Object _) {});
    _http = http;
    _oscPort = udp.port;
    _hear(udp, gen);
    tree.onOutput = _output;
    advertiseError = null;
    if (advertise) await _advertise(gen);
  }

  void _hear(RawDatagramSocket udp, int gen) {
    _udp = udp;
    udp.listen(_datagram, onError: (Object _) {}, onDone: () {
      if (gen == _generation) _reopening = _reopen(gen);
    });
  }

  /// Dart closes a socket for one packet that could not leave (a peer that went: "Host is down"). The device goes on hearing on its port, and
  /// that peer is forgotten until it speaks again.
  Future<void> _reopen(int gen) async {
    _udp = null;
    _unreached.forEach(_peers.remove);
    for (var tries = 0; gen == _generation; tries++) {
      try {
        final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv6, _oscPort, reuseAddress: false);
        if (gen == _generation) return _hear(udp, gen);
        udp.close();
      } on Object {
        await Future<void>.delayed(Duration(milliseconds: tries < 50 ? 100 : 1000)); // not free yet
      }
    }
  }

  Future<void> _advertise(int gen) async {
    try {
      final query = await nsd.register(nsd.Service(name: name, type: '_oscjson._tcp', port: httpPort));
      if (gen != _generation) return await _withdraw(query);
      _queryRegistration = query;
      final osc = await nsd.register(nsd.Service(name: name, type: '_osc._udp', port: oscPort));
      if (gen != _generation) return await _withdraw(osc);
      _oscRegistration = osc;
    } on Object catch (e) {
      if (gen != _generation) return;
      // No Bonjour (permission refused, no network): the device still answers to whoever knows its address.
      advertiseError = '$e';
      stderr.writeln('pxs_flutter: Bonjour announcement failed: $e');
    }
  }

  Future<void> _withdraw(nsd.Registration? registration) async {
    if (registration == null) return;
    try {
      await nsd.unregister(registration);
    } on Object {
      // already gone
    }
  }

  /// Nothing is heard nor announced any more from the call on, a [start] under way included; the future completes once all is closed.
  Future<void> stop() {
    final started = _started;
    _generation++;
    _started = null;
    if (!running) {
      // still opening: it closes what it opened
      if (started != null) _stopped = started.then((_) {}, onError: (Object _) {});
      return _stopped;
    }
    tree.onOutput = null;
    final http = _http, udp = _udp, query = _queryRegistration, osc = _oscRegistration, clients = List.of(_clients);
    _http = null;
    _udp = null;
    _queryRegistration = _oscRegistration = null;
    _clients.clear();
    _peers.clear();
    udp?.close();
    final reopening = _reopening;
    return _stopped = () async {
      await reopening;
      await _withdraw(query);
      await _withdraw(osc);
      for (final c in clients) {
        await c.socket.close();
      }
      await http?.close(force: true);
    }();
  }

  /// The namespace changed (nodes made or removed): every client is told to read it again (`PATH_CHANGED`).
  void notifyStructureChanged() {
    final message = jsonEncode({'COMMAND': 'PATH_CHANGED', 'DATA': '/'});
    for (final c in _clients) {
      try {
        c.socket.add(message);
      } on Object {
        // the client went
      }
    }
  }

  // ---- what the tree says: to the WebSocket listeners and to the UDP peers

  void _output(Uint8List packet) {
    final List<OscMessage> messages;
    try {
      messages = Osc.decode(packet);
    } on Object {
      return;
    }
    if (messages.isEmpty) return;
    for (final c in _clients) {
      if (messages.any((m) => c.listening.contains(m.address))) {
        try {
          c.socket.add(packet);
        } on Object {
          // the client went
        }
      }
    }
    final udp = _udp;
    if (udp != null && packet.length <= _maxDatagram) {
      final now = DateTime.now();
      _peers.removeWhere((_, p) => now.difference(p.last) > const Duration(seconds: 30));
      final missed = {
        for (final MapEntry(:key, value: p) in _peers.entries)
          if (udp.send(packet, p.address, p.port) == 0) key,
      };
      // Nobody reached right after somebody was not: the socket is closing, and the others are not to blame
      if (missed.length < _peers.length || _unreached.isEmpty) _unreached = missed;
    }
  }

  // ---- what comes in

  void _datagram(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final udp = _udp;
    Datagram? d;
    while (udp != null && (d = udp.receive()) != null) {
      heardFrom(d!.address, d.port);
      _apply(d.data);
    }
  }

  /// Who sends OSC is sent what changes, for a while.
  @visibleForTesting
  void heardFrom(InternetAddress address, int port) {
    final key = '${address.address}:$port';
    _peers.remove(key); // the latest heard is the last forgotten
    if (_peers.length >= _maxPeers) _peers.remove(_peers.keys.first);
    _peers[key] = _Peer(address, port);
  }

  void _apply(Uint8List packet) {
    onPacket?.call(packet);
    try {
      tree.applyPacket(packet);
    } on PxsException {
      // a malformed packet is refused whole; the network is hostile by default
    }
  }

  Future<void> _request(HttpRequest req, int gen) async {
    try {
      if (WebSocketTransformer.isUpgradeRequest(req)) {
        if (_clients.length >= _maxWebSockets) {
          req.response.statusCode = HttpStatus.serviceUnavailable;
          await req.response.close();
          return;
        }
        await _webSocket(req, gen);
        return;
      }
      final answer = tree.oscQueryAnswer(req.method, req.uri.toString(), name: name, oscPort: oscPort);
      final res = req.response
        ..statusCode = answer.status
        ..headers.set('Access-Control-Allow-Origin', '*');
      if (answer.body != null) {
        res
          ..headers.contentType = ContentType.json
          ..write(req.uri.query == 'HOST_INFO' ? _hostInfo(answer.body!) : answer.body);
      }
      await res.close();
    } on Object {
      try {
        await req.response.close();
      } on Object {
        // gone
      }
    }
  }

  /// pxs-core says what the tree knows; the transport is ours, so the WebSocket (the same port as HTTP) and LISTEN are declared here.
  String _hostInfo(String body) {
    try {
      final info = jsonDecode(body) as Map<String, dynamic>;
      final ext = (info['EXTENSIONS'] as Map<String, dynamic>?) ?? <String, dynamic>{};
      ext['LISTEN'] = true;
      info['EXTENSIONS'] = ext;
      info['WS_PORT'] = httpPort;
      return jsonEncode(info);
    } on Object {
      return body;
    }
  }

  // A browser says which page asks: only one of this machine may drive the application (pxs-core's rule). A native client says nothing
  Future<bool> _allowed(HttpRequest req) async {
    final origins = req.headers['origin'];
    if (origins == null) return true;
    final own = [
      for (final i in await NetworkInterface.list())
        for (final a in i.addresses) a.address.split('%').first,
    ];
    return origins.every((o) => PxsTree.oscQueryOriginAllowed(o, ownAddresses: own));
  }

  Future<void> _webSocket(HttpRequest req, int gen) async {
    if (!await _allowed(req)) {
      req.response.statusCode = HttpStatus.forbidden;
      await req.response.close();
      return;
    }
    final ws = await WebSocketTransformer.upgrade(req);
    if (gen != _generation) return unawaited(ws.close()); // stopped meanwhile
    final client = _Client(ws);
    _clients.add(client);
    ws.listen(
      (data) {
        if (gen != _generation) return;
        if (data is String) {
          final Object? o;
          try {
            o = jsonDecode(data);
          } on FormatException {
            return;
          }
          if (o is! Map) return;
          final path = o['DATA'];
          if (path is! String) return;
          switch (o['COMMAND']) {
            case 'LISTEN':
              if (client.listening.length < _maxListening) client.listening.add(path);
            case 'IGNORE':
              client.listening.remove(path);
          }
        } else if (data is List<int>) {
          _apply(data is Uint8List ? data : Uint8List.fromList(data));
        }
      },
      onDone: () => _clients.remove(client),
      onError: (Object _) => _clients.remove(client),
    );
  }
}

class _Client {
  _Client(this.socket);
  final WebSocket socket;
  final Set<String> listening = {};
}

class _Peer {
  _Peer(this.address, this.port) : last = DateTime.now();
  final InternetAddress address;
  final int port;
  DateTime last;
}
