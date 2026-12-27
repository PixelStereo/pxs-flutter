// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' hide WebSocket;
import 'dart:typed_data';

import 'package:pxs_core/pxs_core.dart' show WebSocket;

/// The server's end of a WebSocket (RFC 6455). `dart:io`'s own keeps whatever its client does not read, without a limit and without saying
/// so: this one writes only what the system takes, and lets go of a client that is too far behind or that no longer answers.
class PxsServerSocket {
  PxsServerSocket._(this._socket);

  // pxs-core's own limits (oscquery/server.h)
  static const maxFrame = 1 << 20; // from a client, its fragments put together
  static const maxBacklog = 1 << 20;
  static const _maxUnanswered = 3; // pings

  final Socket _socket;

  /// A text (String) or a binary message (Uint8List).
  void Function(Object message)? onMessage;

  /// Once, however it ends.
  void Function()? onClosed;

  final Queue<Uint8List> _waiting = Queue();
  int _backlog = 0;
  bool _writing = false;
  bool _closing = false; // the close frame is the last one
  bool _ended = false;
  int _unanswered = 0;
  Timer? _ping;
  final Completer<void> _done = Completer();

  final BytesBuilder _heard = BytesBuilder(copy: false);
  int _need = 2; // what _heard must hold for something to be read in it
  final BytesBuilder _message = BytesBuilder();
  int _kind = 0; // of the message under way: 1 text, 2 binary, 0 none

  /// Answers the handshake ([WebSocketTransformer.isUpgradeRequest] has said that it is one).
  static Future<PxsServerSocket> upgrade(HttpRequest request, {required Duration pingEvery}) async {
    final accept = WebSocket.acceptKey(request.headers.value('Sec-WebSocket-Key')!.trim());
    final response = request.response
      ..statusCode = HttpStatus.switchingProtocols
      ..headers.set(HttpHeaders.connectionHeader, 'Upgrade')
      ..headers.set(HttpHeaders.upgradeHeader, 'websocket')
      ..headers.set('Sec-WebSocket-Accept', accept)
      ..contentLength = 0;
    final ws = PxsServerSocket._(await response.detachSocket());
    ws._ping = Timer.periodic(pingEvery, (_) => ws._check());
    return ws;
  }

  /// Listens. Set [onMessage] and [onClosed] before.
  void start() {
    unawaited(_socket.done.then((_) {}, onError: (Object _) {}));
    _socket.listen(_read, onError: (Object _) => destroy(), onDone: destroy, cancelOnError: true);
  }

  void sendText(String text) => _send(1, utf8.encode(text));
  void sendBinary(Uint8List data) => _send(2, data);

  /// Says goodbye, and hangs up when the client has taken it or has had the time to.
  Future<void> close([int code = 1000]) {
    if (!_closing) {
      _send(8, Uint8List.fromList([code >> 8, code & 0xff]));
      _closing = true;
      Timer(const Duration(seconds: 1), destroy);
    }
    return _done.future;
  }

  void destroy() {
    if (_ended) return;
    _ended = _closing = true;
    _ping?.cancel();
    _waiting.clear();
    _socket.destroy();
    _done.complete();
    onClosed?.call();
  }

  // A client that is there answers, if only with a pong
  void _check() {
    if (_unanswered >= _maxUnanswered) return destroy();
    _unanswered++;
    _send(9, Uint8List(0));
  }

  void _send(int opcode, Uint8List payload) {
    if (_closing) return;
    // It would miss values without knowing: it is better told, it connects again and reads them all
    if (_backlog > maxBacklog) return destroy();
    final n = payload.length;
    final head = n < 126 ? 2 : n < 65536 ? 4 : 10;
    final frame = Uint8List(head + n)..[0] = 0x80 | opcode;
    if (head == 2) {
      frame[1] = n;
    } else if (head == 4) {
      frame[1] = 126;
      ByteData.sublistView(frame).setUint16(2, n);
    } else {
      frame[1] = 127;
      ByteData.sublistView(frame).setUint32(6, n);
    }
    frame.setAll(head, payload);
    _waiting.add(frame);
    _backlog += frame.length;
    if (!_writing) unawaited(_write());
  }

  Future<void> _write() async {
    _writing = true;
    try {
      while (_waiting.isNotEmpty && !_ended) {
        final frame = _waiting.removeFirst();
        _socket.add(frame);
        await _socket.flush(); // the system has it
        _backlog -= frame.length;
      }
    } on Object {
      return destroy();
    } finally {
      _writing = false;
    }
    if (_closing) destroy();
  }

  void _read(Uint8List data) {
    if (_closing) return;
    _heard.add(data);
    if (_heard.length < _need) return;
    final bytes = _heard.takeBytes();
    var at = 0;
    _need = 2;
    while (!_closing) {
      final left = bytes.length - at;
      if (left < 2) break;
      final first = bytes[at], second = bytes[at + 1];
      final opcode = first & 0x0f;
      final last = first & 0x80 != 0;
      // An extension nobody agreed on, a frame that is not masked, a control frame that is cut or long
      if (first & 0x70 != 0 || second & 0x80 == 0 || (opcode >= 8 && (!last || second & 0x7f > 125))) return _refuse(1002);
      var length = second & 0x7f, head = 6;
      if (length == 126) {
        head = 8;
      } else if (length == 127) {
        head = 14;
      }
      if (left < head) {
        _need = head;
        break;
      }
      if (head == 8) {
        length = ByteData.sublistView(bytes, at + 2).getUint16(0);
      } else if (head == 14) {
        final long = ByteData.sublistView(bytes, at + 2);
        length = long.getUint32(0) != 0 ? maxFrame + 1 : long.getUint32(4);
      }
      if (length > maxFrame) return _refuse(1009);
      if (left < head + length) {
        _need = head + length;
        break;
      }
      final start = at + head;
      final payload = Uint8List(length);
      for (var i = 0; i < length; i++) {
        payload[i] = bytes[start + i] ^ bytes[start - 4 + (i & 3)];
      }
      at = start + length;
      _unanswered = 0;
      _frame(opcode, last, payload);
    }
    if (!_closing && at < bytes.length) _heard.add(Uint8List.sublistView(bytes, at));
  }

  void _frame(int opcode, bool last, Uint8List payload) {
    switch (opcode) {
      case 8:
        unawaited(close());
      case 9:
        _send(10, payload);
      case 10:
        break;
      case 0 || 1 || 2:
        if ((opcode == 0) == (_kind == 0)) return _refuse(1002); // the rest of nothing, or a message inside another
        if (opcode != 0) _kind = opcode;
        if (_message.length + payload.length > maxFrame) return _refuse(1009);
        _message.add(payload);
        if (!last) return;
        final whole = _message.takeBytes();
        final text = _kind == 1;
        _kind = 0;
        onMessage?.call(text ? utf8.decode(whole, allowMalformed: true) : whole);
      default:
        _refuse(1002);
    }
  }

  void _refuse(int code) => unawaited(close(code));
}
