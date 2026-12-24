// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
//
// A client of an OSCQuery device: reads its namespace over HTTP into a pxs-core remote tree, listens to the values it pushes (WebSocket LISTEN)
// or polls them, and writes parameters as OSC over UDP. What the answers mean (what a node is, a parameter's range, its default) is pxs-core's
// (PxsRemoteTree, the same rule as the server's); this only moves the bytes. Extracted from Kadran's mobile app.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pxs_core/pxs_core.dart' show Osc, OscMessage, PxsRemoteTree;

import 'udp.dart';

enum PxsClientState { idle, connecting, ready, failed }

/// The device answers, with something else than what was asked.
class _Refused extends HttpException {
  const _Refused(super.message);
}

class PxsOscQueryClient {
  PxsOscQueryClient({this.onReady, this.onFailed, this.onTreeChanged, this.onValue});

  void Function()? onReady;

  /// The device cannot be opened, or is gone since: the client is closed ([listen] is forgotten), and [open] tries again.
  void Function(String reason)? onFailed;
  void Function()? onTreeChanged;
  void Function(String path, List<dynamic> value)? onValue;

  static const _maxListened = 256;
  static const _maxReply = 8 << 20;

  /// What the device said of itself (pxs-core's tree). Valid until [dispose].
  final PxsRemoteTree tree = PxsRemoteTree();
  PxsClientState state = PxsClientState.idle;
  String failure = '';
  String hostName = '';
  String host = '';
  int httpPort = 0, oscPort = 0;
  InternetAddress? address;

  final Set<String> _listening = {};
  HttpClient? _http;
  WebSocket? _socket;
  bool _pushes = false, _opening = false;
  int _pushPort = 0; // of the WebSocket; 0: the device does not push
  Timer? _poll;
  int _generation = 0, _ticks = 0, _slow = 0;
  bool _refreshing = false, _polling = false, _checking = false;

  bool get ready => state == PxsClientState.ready;

  void close() {
    _generation++;
    _poll?.cancel();
    _poll = null;
    _socket?.close();
    _socket = null;
    _http?.close(force: true);
    _http = null;
    _listening.clear();
    _refreshing = false;
    _polling = false;
    _checking = false;
    tree.clear();
    _pushes = false;
    _opening = false;
    _pushPort = 0;
    state = PxsClientState.idle;
  }

  /// Closes the connection and frees the native tree.
  void dispose() {
    close();
    tree.dispose();
  }

  void _fail(String reason) {
    if (state == PxsClientState.failed) return;
    final h = host, p = httpPort;
    close();
    host = h;
    httpPort = p;
    state = PxsClientState.failed;
    failure = reason;
    onFailed?.call(reason);
  }

  /// The body of a GET, as text; null for what the device says it does not have (204, or a 4xx) when [tolerateMissing].
  Future<String?> _getText(String target, {bool tolerateMissing = false}) async {
    final client = _http ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..maxConnectionsPerHost = 8; // a device refuses those past its own limit
    final q = target.contains('?') ? target.substring(target.indexOf('?') + 1) : null;
    final path = target.contains('?') ? target.substring(0, target.indexOf('?')) : target;
    final uri = Uri(scheme: 'http', host: address?.address ?? host, port: httpPort, path: path, query: q);
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
    final res = await req.close().timeout(const Duration(seconds: 5));
    if (res.statusCode == 204 || res.statusCode >= 400) {
      await res.drain<void>();
      if (tolerateMissing) return null;
      throw _Refused(res.statusCode == 204 ? 'no content' : 'HTTP ${res.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(const Duration(seconds: 8))) {
      bytes.add(chunk);
      if (bytes.length > _maxReply) throw const HttpException('reply too large');
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  Map<String, dynamic> _map(String? text) {
    if (text == null) return const {};
    final v = jsonDecode(text);
    return v is Map<String, dynamic> ? v : const {};
  }

  Future<void> open(String host, int httpPort) async {
    close();
    this.host = host;
    this.httpPort = httpPort;
    state = PxsClientState.connecting;
    final gen = _generation;
    try {
      address = await pxsResolveHost(host);
      if (gen != _generation) return;
      if (address == null) return _fail('Cannot find $host');
      final info = _map(await _getText('/?HOST_INFO'));
      if (gen != _generation) return;
      hostName = '${info['NAME'] ?? ''}';
      oscPort = (info['OSC_PORT'] as num?)?.toInt() ?? 0;
      final listen = (info['EXTENSIONS'] is Map) && (info['EXTENSIONS'] as Map)['LISTEN'] == true;
      final wsPort = (info['WS_PORT'] as num?)?.toInt() ?? httpPort;
      if (listen) {
        _pushPort = wsPort;
        unawaited(_openSocket(gen));
      }
      final root = await _getText('/');
      if (gen != _generation) return;
      if (root == null || !tree.load(root)) return _fail('Not an OSCQuery tree');
      // the first write of [onReady] finds the socket open
      try {
        await PxsUdpSender.shared.ensure(address!.type);
      } on Object {
        // the device is reachable all the same: values are read, and a write tries to open the socket again
      }
      if (gen != _generation) return;
      state = PxsClientState.ready;
      _poll = Timer.periodic(const Duration(milliseconds: 250), (_) => _tick());
      for (final p in List.of(_listening)) {
        unawaited(_fetchValue(p, gen));
      }
      onReady?.call();
    } on Object catch (e) {
      if (gen != _generation) return;
      _fail(_explain(e));
    }
  }

  static String _explain(Object e) {
    if (e is SocketException) return 'Cannot reach the device (${e.osError?.message ?? e.message})';
    if (e is TimeoutException) return 'The device does not answer';
    if (e is FormatException) return 'Not OSCQuery';
    return '$e';
  }

  Future<void> _openSocket(int gen) async {
    _opening = true;
    try {
      // an IPv6 address is written between brackets: Uri does it
      final url = Uri(scheme: 'ws', host: address!.address, port: _pushPort, path: '/');
      final ws = await WebSocket.connect('$url').timeout(const Duration(seconds: 4));
      if (gen != _generation) {
        unawaited(ws.close());
        return;
      }
      _socket = ws;
      _pushes = true;
      for (final p in _listening) {
        _send({'COMMAND': 'LISTEN', 'DATA': p});
      }
      ws.listen(
        (data) {
          if (gen != _generation) return;
          if (data is List<int>) {
            _onPacket(data is Uint8List ? data : Uint8List.fromList(data));
          } else if (data is String) {
            try {
              final c = _map(data)['COMMAND'];
              if (c == 'PATH_ADDED' || c == 'PATH_REMOVED' || c == 'PATH_RENAMED' || c == 'PATH_CHANGED') refresh();
            } on Object {
              // not for us
            }
          }
        },
        // the socket of a connection closed since says nothing about this one
        onDone: () => _socketGone(ws, gen),
        onError: (Object _) => _socketGone(ws, gen),
        cancelOnError: true,
      );
    } on Object {
      // the values are polled meanwhile, and _tick() tries again
    } finally {
      if (gen == _generation) _opening = false;
    }
  }

  void _socketGone(WebSocket ws, int gen) {
    if (gen != _generation || !identical(ws, _socket)) return;
    _socket = null;
    _pushes = false;
    unawaited(_check(gen));
  }

  /// Something did not come from a ready device: asked once more who it is, it answers (a connection dropped, a value refused), or it is gone.
  Future<void> _check(int gen) async {
    if (gen != _generation || state != PxsClientState.ready || _checking) return;
    _checking = true;
    try {
      await _getText('/?HOST_INFO');
    } on _Refused {
      // it answers
    } on Object catch (e) {
      if (gen == _generation) _fail(_explain(e));
    } finally {
      if (gen == _generation) _checking = false;
    }
  }

  void _send(Map<String, dynamic> command) {
    try {
      _socket?.add(jsonEncode(command));
    } on Object {
      _pushes = false;
    }
  }

  void _onPacket(Uint8List packet) {
    final List<OscMessage> messages;
    try {
      messages = Osc.decode(packet);
    } on Object {
      return; // a packet that is not OSC: ignored
    }
    for (final m in messages) {
      // what JSON has no word for is not known here: a blob, a number that is none
      final value = [for (final v in m.args) v is Uint8List || (v is double && !v.isFinite) ? null : v];
      if (tree.setValue(m.address, value)) onValue?.call(m.address, value);
    }
  }

  /// Reads the namespace again; tells [onTreeChanged] when what it is made of changed.
  Future<void> refresh() async {
    if (state != PxsClientState.ready || _refreshing) return;
    _refreshing = true;
    final gen = _generation;
    try {
      final doc = await _getText('/');
      if (gen != _generation || doc == null) return;
      final fresh = PxsRemoteTree();
      try {
        if (!fresh.load(doc) || fresh.signature() == tree.signature()) return;
      } finally {
        fresh.dispose();
      }
      tree.load(doc);
      onTreeChanged?.call();
      for (final p in List.of(_listening)) {
        unawaited(_fetchValue(p, gen));
      }
    } on Object {
      unawaited(_check(gen)); // the next refresh tries again
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _fetchValue(String path, int gen) async {
    try {
      final text = await _getText('$path?VALUE', tolerateMissing: true);
      if (gen != _generation || text == null) return;
      final value = _map(text)['VALUE'];
      if (value is! List || value.isEmpty) return;
      final n = tree.node(path);
      if (n == null || _same(n.value, value)) return;
      tree.setValue(path, value);
      onValue?.call(path, value);
    } on Object {
      unawaited(_check(gen)); // a value that did not come: asked again
    }
  }

  static bool _same(List<dynamic> a, List<dynamic> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Hears the changes of this address (and its value now).
  void listen(String path) {
    if (_listening.length >= _maxListened || !_listening.add(path)) return;
    if (_socket != null && _pushes) _send({'COMMAND': 'LISTEN', 'DATA': path});
    if (state == PxsClientState.ready) unawaited(_fetchValue(path, _generation));
  }

  void ignore(String path) {
    if (!_listening.remove(path)) return;
    if (_socket != null && _pushes) _send({'COMMAND': 'IGNORE', 'DATA': path});
  }

  void _tick() {
    if (state != PxsClientState.ready) return;
    // A device that pushes is asked more slowly all the same: what it did not push is found
    if (++_ticks % 12 == 0) {
      refresh();
      if (_pushPort != 0 && _socket == null && !_opening) unawaited(_openSocket(_generation));
    }
    if (_pushes && ++_slow % 4 != 0) return;
    if (_polling) return;
    _polling = true;
    final gen = _generation;
    () async {
      try {
        for (final p in List.of(_listening)) {
          if (gen != _generation) break;
          await _fetchValue(p, gen);
        }
      } finally {
        _polling = false;
      }
    }();
  }

  /// The type tags of a node's arguments (the brackets of an array not counted).
  static List<String> _tags(String type) => [for (final c in type.split('')) if (c != '[' && c != ']') c];

  /// The OSC message that writes [values] to a node of OSC type tags [type] at [path]: its type tags and arguments, each written as the node's tag
  /// says (a switch as T or F, a number as the float or the whole number it is). null: [values] do not fit the node's arguments.
  static ({String types, List<Object?> args})? message(String type, List<dynamic> values) {
    if (type == 'N' || type == 'I') return (types: type, args: const [null]);
    final tags = _tags(type);
    if (values.length != tags.length) return null;
    final types = StringBuffer();
    final args = <Object?>[];
    for (var k = 0; k < tags.length; k++) {
      final tag = tags[k];
      final v = values[k];
      if (tag == 'T' || tag == 'F') {
        final on = v is bool ? v : (v is num && v != 0);
        types.write(on ? 'T' : 'F');
        args.add(on);
      } else if (tag == 's') {
        types.write('s');
        args.add('${v ?? ''}');
      } else if (tag == 'i' || tag == 'h') {
        types.write(tag);
        args.add(v is num ? v.round() : 0);
      } else {
        types.write(tag);
        args.add(v is num ? v.toDouble() : 0.0);
      }
    }
    return (types: types.toString(), args: args);
  }

  /// Writes a parameter as OSC over UDP. false: not ready, not writable, or not sent. A reset is writing the node's DEFAULT_VALUE.
  bool write(String path, List<dynamic> values) {
    final n = tree.node(path);
    final addr = address;
    if (state != PxsClientState.ready || n == null || addr == null || oscPort == 0) return false;
    if (n.access != 0 && n.access & 2 == 0) return false;
    if (n.type.isEmpty) return false;
    // A momentary action keeps the tag it advertises (N or I) and takes no value. A node of kind 'action' with another type is a
    // parameter that is only written: it takes its values below.
    if ((n.type == 'N' || n.type == 'I') && values.isNotEmpty) return false;
    if (values.any((v) => v is double && !v.isFinite)) return false;
    final m = message(n.type, values);
    if (m == null) return false;
    final sent = PxsUdpSender.shared.sendMessage(n.path, m.types, m.args, addr, oscPort);
    if (sent && n.access & 1 != 0) tree.setValue(path, values); // what it holds now, as far as this client knows
    return sent;
  }
}
