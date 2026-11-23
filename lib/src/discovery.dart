// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
//
// Finds the devices of the network by Bonjour (native on iOS and Android): OSCQuery devices (_oscjson._tcp) and plain OSC services
// (_osc._udp). Extracted from Kadran's mobile app, which this package is meant to serve.
import 'dart:async';
import 'dart:io';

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

  bool get running => _running;

  Future<void> start() async {
    if (_running) return;
    _running = true;
    if (browseOscQuery) _query = await _browse('_oscjson._tcp', true);
    if (browseOsc) _osc = await _browse('_osc._udp', false);
  }

  Future<nsd.Discovery?> _browse(String type, bool oscQuery) async {
    try {
      final d = await nsd.startDiscovery(type, autoResolve: true, ipLookupType: nsd.IpLookupType.v4);
      d.addServiceListener((s, status) => _handle(s, status, oscQuery));
      for (final s in d.services) {
        _handle(s, nsd.ServiceStatus.found, oscQuery);
      }
      return d;
    } on Object {
      // No Bonjour (a simulator without local network access, a refused permission): devices can still be added by hand.
      return null;
    }
  }

  Future<void> stop() async {
    _running = false;
    final q = _query, o = _osc;
    _query = _osc = null;
    try {
      if (q != null) await nsd.stopDiscovery(q);
      if (o != null) await nsd.stopDiscovery(o);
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
    final v4 = s.addresses?.where((a) => a.type == InternetAddressType.IPv4).toList() ?? const <InternetAddress>[];
    final address = v4.isNotEmpty ? v4.first.address : host;
    final port = s.port;
    if (status == nsd.ServiceStatus.lost) {
      onLost(PxsFoundService(name: name, host: address, port: port ?? 0, oscQuery: oscQuery, computer: host));
      return;
    }
    if (port == null || address.isEmpty) return;
    onFound(PxsFoundService(name: name, host: address, port: port, oscQuery: oscQuery, computer: host));
  }
}
