// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:nsd/nsd.dart' as nsd;
import 'package:pxs_core/pxs_core.dart' hide WebSocket;

import 'web_socket.dart';

/// Serves a [PxsTree] on the network as an OSCQuery device: HTTP for the namespace and values, a WebSocket that pushes the values a
/// client LISTENs to (and takes OSC), a UDP socket for OSC, and the Bonjour announcement that lets clients find it.
///
/// pxs-core decides what the bytes mean and what the answer is; this class owns the sockets, because on a phone they are `dart:io`'s,
/// under the platform's permissions. Everything runs on the isolate that made the tree (the tree is not thread safe).
class PxsOscQueryService {
  PxsOscQueryService(this.tree, {required this.name, this.pingEvery = const Duration(seconds: 10)});

  final PxsTree tree;

  /// The device name clients see (HOST_INFO) and the Bonjour instance name.
  final String name;

  /// How often a WebSocket client is asked whether it is there: one that says nothing three times (a phone that sleeps) is let go.
  final Duration pingEvery;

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

  /// The WebSocket clients that are connected.
  int get webSockets => _clients.length;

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
    final closing = [for (final c in clients) c.socket.close(1001)];
    _clients.clear();
    _peers.clear();
    udp?.close();
    final reopening = _reopening;
    return _stopped = () async {
      await reopening;
      await _withdraw(query);
      await _withdraw(osc);
      await Future.wait(closing);
      await http?.close(force: true);
    }();
  }

  /// The namespace changed (nodes made or removed): every client is told to read it again (`PATH_CHANGED`).
  void notifyStructureChanged() {
    final message = jsonEncode({'COMMAND': 'PATH_CHANGED', 'DATA': '/'});
    for (final c in List.of(_clients)) {
      c.socket.sendText(message);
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
    for (final c in List.of(_clients)) {
      if (messages.any((m) => c.listening.contains(m.address))) c.socket.sendBinary(packet);
    }
    if (_telling) return;
    _said?.addAll(messages.map((m) => m.address));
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
      final messages = Osc.decode(packet);
      final parts = messages.length == 1 ? [packet] : _messagesOf(packet);
      assert(parts.length == messages.length);
      for (var i = 0; i < parts.length && running; i++) {
        _write(parts[i], messages[i].address);
      }
    } on PxsException {
      // a malformed packet is refused whole; the network is hostile by default
    }
  }

  Set<String>? _said; // what the application says by itself while a message is written
  bool _telling = false; // to the WebSocket clients only

  /// Writes one message, and tells the clients that listen to it what the parameter now holds. The application is not asked to: a setter that
  /// calls `tree.changed` has told them already. Not over UDP, where two devices that hear each other would never stop.
  void _write(Uint8List message, String address) {
    final before = _said;
    final said = _said = {};
    final int taken;
    try {
      taken = tree.applyPacket(message);
    } finally {
      _said = before;
    }
    before?.addAll(said);
    if (taken == 0 || !running) return;
    final pattern = _pattern(address);
    final paths = {
      for (final c in _clients) ...pattern == null ? [if (c.listening.contains(address)) address] : c.listening.where(pattern.hasMatch),
    }..removeAll(said);
    _telling = true;
    try {
      paths.forEach(tree.changed); // nothing for an action: it holds no value
    } finally {
      _telling = false;
    }
  }

  /// The messages of a bundle as they came, in order ([Osc.decode] has found it well formed).
  static List<Uint8List> _messagesOf(Uint8List packet) {
    if (packet.isEmpty || packet[0] != 0x23) return [packet]; // '#'
    final out = <Uint8List>[];
    for (var at = 16; at + 4 <= packet.length;) {
      final size = ByteData.sublistView(packet, at).getUint32(0);
      out.addAll(_messagesOf(Uint8List.sublistView(packet, at + 4, at + 4 + size)));
      at += 4 + size;
    }
    return out;
  }

  /// The addresses an OSC pattern means, null for an address that is not one.
  static RegExp? _pattern(String address) {
    if (!address.contains(RegExp(r'[?*\[{]'))) return null;
    final out = StringBuffer('^');
    var set = false, list = false;
    for (var i = 0; i < address.length; i++) {
      final c = address[i];
      if (set) {
        out.write(switch (c) { ']' => ']', '!' when address[i - 1] == '[' => '^/', '-' => '-', _ => RegExp.escape(c) });
        set = c != ']';
        continue;
      }
      switch (c) {
        case '?':
          out.write('[^/]');
        case '*':
          out.write('[^/]*');
        case '[':
          out.write('[');
          set = true;
        case '{':
          out.write('(?:');
          list = true;
        case '}' when list:
          out.write(')');
          list = false;
        case ',' when list:
          out.write('|');
        default:
          out.write(RegExp.escape(c));
      }
    }
    try {
      return RegExp('$out\$');
    } on FormatException {
      return null;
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
    final ws = await PxsServerSocket.upgrade(req, pingEvery: pingEvery);
    if (gen != _generation) return ws.destroy(); // stopped meanwhile
    final client = _Client(ws);
    _clients.add(client);
    ws
      ..onClosed = (() => _clients.remove(client))
      ..onMessage = (data) {
        if (gen != _generation) return;
        if (data is Uint8List) return _apply(data);
        final Object? o;
        try {
          o = jsonDecode(data as String);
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
      }
      ..start();
  }
}

class _Client {
  _Client(this.socket);
  final PxsServerSocket socket;
  final Set<String> listening = {};
}

class _Peer {
  _Peer(this.address, this.port) : last = DateTime.now();
  final InternetAddress address;
  final int port;
  DateTime last;
}
