// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
//
// Finds the devices of the network by Bonjour (native on iOS and Android): OSCQuery devices (_oscjson._tcp) and plain OSC services
// (_osc._udp). Extracted from Kadran's mobile app, which this package is meant to serve.
import 'dart:async';
import 'dart:io';
import 'dart:math' show max;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:nsd/nsd.dart' as nsd;

class PxsFoundService {
  const PxsFoundService({required this.name, required this.host, required this.port, required this.oscQuery, this.computer = ''});

  /// The instance name on the network.
  final String name;

  /// An address when known, else the host name.
  final String host;
  final int port;

  /// False: plain OSC over UDP.
  final bool oscQuery;

  /// The host name, for a dialog.
  final String computer;

  String get key => '${oscQuery ? 'q' : 'o'}:$name';
}

class PxsDiscovery {
  PxsDiscovery({required this.onFound, required this.onLost, this.browseOscQuery = true, this.browseOsc = true});

  final void Function(PxsFoundService s) onFound;
  final void Function(PxsFoundService s) onLost;
  final bool browseOscQuery;
  final bool browseOsc;

  nsd.Discovery? _query, _osc;
  bool _running = false;
  int _generation = 0;

  bool get running => _running;

  List<InternetAddress> _own = const []; // this machine's
  bool _looking = false;

  /// The address of a device to talk to, among those it announces: a machine with two network cards announces both, and only one of them may
  /// be reachable from here. The one that starts most like an address of this machine ([own]); a self-assigned one (169.254) only if this
  /// machine has one too, or if there is no other.
  @visibleForTesting
  static InternetAddress? nearest(List<InternetAddress> announced, List<InternetAddress> own) {
    int alike(InternetAddress a, InternetAddress b) {
      final x = a.rawAddress, y = b.rawAddress;
      if (x.length != y.length) return 0;
      for (var i = 0; i < x.length; i++) {
        if (x[i] != y[i]) return i * 8 + 8 - (x[i] ^ y[i]).bitLength;
      }
      return x.length * 8;
    }

    InternetAddress? best;
    var most = -2;
    for (final a in announced) {
      if (a.type != InternetAddressType.IPv4) continue;
      var score = own.fold(0, (n, mine) => max(n, alike(a, mine)));
      if (a.isLinkLocal && score < 16) score = -1;
      if (score > most) {
        best = a;
        most = score;
      }
    }
    return best;
  }

  /// This machine's addresses, which change with its network: the devices found are told again when another address of theirs is nearer.
  Future<void> _look(int gen) async {
    if (_looking) return;
    _looking = true;
    try {
      final own = [for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4, includeLinkLocal: true)) ...i.addresses];
      if (gen != _generation) return;
      final before = _own;
      _own = own;
      for (final (discovery, oscQuery) in [(_query, true), (_osc, false)]) {
        for (final s in List.of(discovery?.services ?? const <nsd.Service>[])) {
          final all = s.addresses ?? const <InternetAddress>[];
          if (nearest(all, before) != nearest(all, own)) _handle(s, nsd.ServiceStatus.found, oscQuery);
        }
      }
    } on Object {
      // the last ones known
    } finally {
      _looking = false;
    }
  }

  Future<void> start() async {
    if (_running) return;
    _running = true;
    final gen = _generation;
    await _look(gen);
    if (gen != _generation) return; // stopped meanwhile
    if (browseOscQuery) {
      final query = await _browse('_oscjson._tcp', true, gen);
      if (gen != _generation) return _end(query); // stopped meanwhile
      _query = query;
    }
    if (browseOsc) {
      final osc = await _browse('_osc._udp', false, gen);
      if (gen != _generation) return _end(osc);
      _osc = osc;
    }
  }

  Future<nsd.Discovery?> _browse(String type, bool oscQuery, int gen) async {
    try {
      final d = await nsd.startDiscovery(type, autoResolve: true, ipLookupType: nsd.IpLookupType.v4);
      void handle(nsd.Service s, nsd.ServiceStatus status) {
        if (gen != _generation) return; // nothing is told once stopped
        _handle(s, status, oscQuery);
        unawaited(_look(gen));
      }

      d.addServiceListener(handle);
      for (final s in d.services) {
        handle(s, nsd.ServiceStatus.found);
      }
      return d;
    } on Object {
      // No Bonjour (a simulator without local network access, a refused permission): devices can still be added by hand.
      return null;
    }
  }

  Future<void> stop() async {
    _running = false;
    _generation++;
    final q = _query, o = _osc;
    _query = _osc = null;
    await _end(q);
    await _end(o);
  }

  Future<void> _end(nsd.Discovery? discovery) async {
    if (discovery == null) return;
    try {
      await nsd.stopDiscovery(discovery);
    } on Object {
      // already gone
    }
  }

  Future<void> restart() async {
    await stop();
    await start();
  }

  void _handle(nsd.Service s, nsd.ServiceStatus status, bool oscQuery) {
    final name = s.name;
    if (name == null) return;
    var host = s.host ?? '';
    if (host.endsWith('.')) host = host.substring(0, host.length - 1);
    final address = nearest(s.addresses ?? const [], _own)?.address ?? host;
    final port = s.port;
    if (status == nsd.ServiceStatus.lost) {
      onLost(PxsFoundService(name: name, host: address, port: port ?? 0, oscQuery: oscQuery, computer: host));
      return;
    }
    if (port == null || address.isEmpty) return;
    onFound(PxsFoundService(name: name, host: address, port: port, oscQuery: oscQuery, computer: host));
  }
}
