// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
//
// The UDP sockets for everything an app sends as OSC (one per address family). Extracted from Kadran's mobile app.
import 'dart:io';
import 'dart:typed_data';

import 'package:pxs_core/pxs_core.dart' show Osc;

class PxsUdpSender {
  PxsUdpSender();

  /// The one every part of an app can share.
  static final PxsUdpSender shared = PxsUdpSender();

  final _sockets = <InternetAddressType, RawDatagramSocket>{};
  final _binding = <InternetAddressType, Future<void>>{};
  int _closes = 0; // a socket asked for before the last close() is not kept

  /// Opens the socket that sends to addresses of [type].
  Future<void> ensure([InternetAddressType type = InternetAddressType.IPv4]) => _binding[type] ??= _bind(type);

  Future<void> _bind(InternetAddressType type) async {
    final asked = _closes;
    try {
      final any = type == InternetAddressType.IPv6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4;
      final socket = await RawDatagramSocket.bind(any, 0);
      // closed while it was opening: nobody would close this one
      if (asked == _closes) {
        _sockets[type] = socket;
        socket
          ..readEventsEnabled = false
          ..writeEventsEnabled = false
          ..listen((_) {}, onError: (Object _) {}, onDone: () => _gone(type, socket));
      } else {
        socket.close();
      }
    } on Object {
      if (asked == _closes) _binding.remove(type);
      rethrow;
    }
  }

  /// Dart closes a socket for one packet that could not leave (the Wi-Fi off a moment: "No route to host"): another one takes its place.
  void _gone(InternetAddressType type, RawDatagramSocket socket) {
    if (_sockets[type] != socket) return; // closed by close()
    _sockets.remove(type);
    _binding.remove(type);
    ensure(type).ignore();
  }

  /// Sends now when the socket is open (false: not yet, or a failure; the socket is being opened for the next call).
  bool send(Uint8List packet, InternetAddress address, int port) {
    final s = _sockets[address.type];
    if (s == null) {
      ensure(address.type).ignore();
      return false;
    }
    try {
      return s.send(packet, address, port) > 0;
    } on Object {
      return false;
    }
  }

  /// One OSC message ([types] are the type tags: "f", "T", "si"...).
  bool sendMessage(String path, String types, List<Object?> args, InternetAddress address, int port) =>
      send(Osc.encode(path, types, args), address, port);

  void close() {
    _closes++;
    for (final s in _sockets.values) {
      s.close();
    }
    _sockets.clear();
    _binding.clear();
  }
}

/// A host given as an address or a name, as an address to send to (IPv4 preferred); null when it does not resolve.
Future<InternetAddress?> pxsResolveHost(String host) async {
  final literal = InternetAddress.tryParse(host);
  if (literal != null) return literal;
  try {
    final found = await InternetAddress.lookup(host).timeout(const Duration(seconds: 4));
    if (found.isEmpty) return null;
    return found.firstWhere((a) => a.type == InternetAddressType.IPv4, orElse: () => found.first);
  } on Object {
    return null;
  }
}
