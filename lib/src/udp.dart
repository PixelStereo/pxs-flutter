// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
//
// One UDP socket for everything an app sends as OSC. Extracted from Kadran's mobile app.
import 'dart:io';
import 'dart:typed_data';

import 'package:pxs_core/pxs_core.dart' show Osc;

class PxsUdpSender {
  PxsUdpSender();

  /// The one every part of an app can share.
  static final PxsUdpSender shared = PxsUdpSender();

  RawDatagramSocket? _socket;
  Future<void>? _binding;

  Future<void> ensure() => _binding ??= _bind();

  Future<void> _bind() async {
    try {
      _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    } on Object {
      _binding = null;
      rethrow;
    }
  }

  /// Sends now when the socket is open (false: not yet, or a failure; the socket is being opened for the next call).
  bool send(Uint8List packet, InternetAddress address, int port) {
    final s = _socket;
    if (s == null) {
      ensure().ignore();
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
    _socket?.close();
    _socket = null;
    _binding = null;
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
