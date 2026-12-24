// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:nsd_platform_interface/nsd_platform_interface.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

// A Bonjour that answers when it is told to
class _Bonjour extends NsdPlatformInterface {
  final asked = <Completer<void>>[];
  final announced = <String>{};

  @override
  Future<Registration> register(Service service) async {
    final answer = Completer<void>();
    asked.add(answer);
    await answer.future;
    announced.add(service.type!);
    return Registration('${asked.length}', service);
  }

  @override
  Future<void> unregister(Registration registration) async => announced.remove(registration.service.type);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late PxsTree tree;
  late PxsOscQueryService service;
  var freeze = false;
  var quality = 'high';
  final received = <String>[];

  setUpAll(() {
    Pxs.open(path: Platform.environment['PXS_C_LIBRARY'] ?? 'libpxs_c.dylib');
  });

  setUp(() async {
    freeze = false;
    quality = 'high';
    received.clear();
    tree = PxsTree();
    tree.addParameter('/capture/freeze', ParameterType.bool_, label: 'Freeze', get: () => freeze, set: (v) => freeze = v == true);
    tree.addParameter('/omt/quality', ParameterType.choice,
        choices: ['default', 'low', 'medium', 'high'], get: () => quality, set: (v) => quality = '$v');
    tree.addAction('/capture/start', 'N', (_) {
      received.add('start');
      return true;
    });
    service = PxsOscQueryService(tree, name: 'Test');
    await service.start(advertise: false);
  });

  tearDown(() async {
    await service.stop();
    tree.dispose();
  });

  test('start and stop that cross: the last one asked wins', () async {
    await service.stop();
    final starting = service.start(advertise: false);
    await service.stop();
    await starting;
    expect(service.running, isFalse); // stopped while it opened

    await Future.wait([service.start(advertise: false), service.start(advertise: false)]);
    final http = service.httpPort, osc = service.oscPort;
    unawaited(service.stop());
    expect(service.running, isFalse);
    await service.start(httpPort: http, oscPort: osc, advertise: false); // on the ports it is giving back
    expect((service.httpPort, service.oscPort), (http, osc));
    unawaited(service.stop());
    unawaited(service.start(httpPort: http, oscPort: osc, advertise: false));
    unawaited(service.stop());
    await service.start(httpPort: http, oscPort: osc, advertise: false);
    expect(service.running, isTrue);
  });

  test('stopped while Bonjour registers: the announcement is taken back', () async {
    await service.stop();
    final bonjour = _Bonjour();
    NsdPlatformInterface.instance = bonjour;
    final starting = service.start();
    while (bonjour.asked.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await service.stop();
    bonjour.asked.first.complete();
    await starting;
    expect(bonjour.announced, isEmpty);
    expect(service.announcedName, isNull);

    final again = service.start();
    while (bonjour.asked.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    bonjour.asked[1].complete();
    while (bonjour.asked.length < 3) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    bonjour.asked[2].complete();
    await again;
    expect(bonjour.announced, {'_oscjson._tcp', '_osc._udp'});
    await service.stop();
    expect(bonjour.announced, isEmpty);
  });

  test('OSC T and F set a bool parameter (UDP)', () async {
    final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    udp.send(Osc.encode('/capture/freeze', 'T', const []), InternetAddress.loopbackIPv4, service.oscPort);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(freeze, isTrue);
    udp.send(Osc.encode('/capture/freeze', 'F', const []), InternetAddress.loopbackIPv4, service.oscPort);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(freeze, isFalse);
    // the integer and float forms work too
    udp.send(Osc.encode('/capture/freeze', 'i', const [1]), InternetAddress.loopbackIPv4, service.oscPort);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(freeze, isTrue);
    udp.close();
  });

  test('OSC is still heard after a packet that could not leave', () async {
    final port = service.oscPort;
    service.heardFrom(InternetAddress('::ffff:255.255.255.255'), 9); // refused by the system: this socket may not broadcast
    tree.changed('/capture/freeze');
    final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(udp.close);
    for (var i = 0; i < 100 && !freeze; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      udp.send(Osc.encode('/capture/freeze', 'T', const []), InternetAddress.loopbackIPv4, port);
    }
    expect(freeze, isTrue);
    expect(service.oscPort, port);
  });

  test('who can be reached is still sent what changes after a packet that could not leave', () async {
    final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(udp.close);
    var heard = 0;
    udp.listen((e) {
      if (e != RawSocketEvent.read) return;
      while (udp.receive() != null) {
        heard++;
      }
    });
    service
      ..heardFrom(InternetAddress('::ffff:127.0.0.1'), udp.port)
      ..heardFrom(InternetAddress('::ffff:255.255.255.255'), 9);
    tree.changed('/capture/freeze');
    await Future<void>.microtask(() {});
    tree.changed('/capture/freeze'); // while the socket is closing: nobody is reached
    await Future<void>.delayed(const Duration(milliseconds: 300));
    heard = 0;
    tree.changed('/capture/freeze');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(heard, 1);
  });

  test('an action fires, a choice takes its key', () async {
    final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    udp.send(Osc.encode('/capture/start', '', const []), InternetAddress.loopbackIPv4, service.oscPort);
    udp.send(Osc.encode('/omt/quality', 's', const ['low']), InternetAddress.loopbackIPv4, service.oscPort);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(received, ['start']);
    expect(quality, 'low');
    udp.close();
  });

  test('HTTP serves the namespace, values and host info', () async {
    final client = HttpClient();
    Future<(int, String)> get(String path) async {
      final r = await (await client.getUrl(Uri.parse('http://127.0.0.1:${service.httpPort}$path'))).close();
      return (r.statusCode, await utf8.decoder.bind(r).join());
    }

    final (s1, root) = await get('/');
    expect(s1, 200);
    final json = jsonDecode(root) as Map<String, dynamic>;
    expect(json['CONTENTS']['capture']['CONTENTS']['freeze']['TYPE'], isNotNull);
    final (s2, value) = await get('/capture/freeze?VALUE');
    expect(s2, 200);
    expect(jsonDecode(value)['VALUE'], [false]);
    final (s3, host) = await get('/?HOST_INFO');
    expect(s3, 200);
    expect(jsonDecode(host)['OSC_PORT'], service.oscPort);
    expect(jsonDecode(host)['WS_PORT'], service.httpPort);
    expect(jsonDecode(host)['EXTENSIONS']['LISTEN'], isTrue);
    final (s4, _) = await get('/nope');
    expect(s4, 404);
    client.close();
  });

  test('WebSocket LISTEN gets the feedback of a change, and takes OSC', () async {
    final ws = await WebSocket.connect('ws://127.0.0.1:${service.httpPort}');
    final messages = <dynamic>[];
    ws.listen(messages.add);
    ws.add(jsonEncode({'COMMAND': 'LISTEN', 'DATA': '/capture/freeze'}));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    // a change made inside the app (not from the network)
    freeze = true;
    tree.changed('/capture/freeze');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(messages, isNotEmpty);
    final m = Osc.decode(Uint8List.fromList(messages.first as List<int>)).single;
    expect(m.address, '/capture/freeze');
    // binary OSC in
    ws.add(Osc.encode('/capture/freeze', 'F', const []));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(freeze, isFalse);
    // not listening any more
    ws.add(jsonEncode({'COMMAND': 'IGNORE', 'DATA': '/capture/freeze'}));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    messages.clear();
    tree.changed('/capture/freeze');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(messages, isEmpty);
    await ws.close();
  });

  test('a web page of another machine cannot open a WebSocket; one of this machine can', () async {
    Future<WebSocket> open(Object origin) =>
        WebSocket.connect('ws://127.0.0.1:${service.httpPort}', headers: {'Origin': origin});
    for (final Object origin in [
      'https://example.com',
      'null', // a sandboxed frame of any page
      ['http://localhost', 'https://example.com'],
    ]) {
      await expectLater(open(origin), throwsA(isA<WebSocketException>()), reason: '$origin');
    }
    final here = [
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
        for (final a in i.addresses) 'http://${a.address}:8000',
    ];
    for (final origin in ['http://localhost:8080', 'http://[::1]', ...here]) {
      final ws = await open(origin);
      ws.add(Osc.encode('/capture/freeze', 'T', const []));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(freeze, isTrue, reason: origin);
      freeze = false;
      await ws.close();
    }
  });

  test('a client is told when the namespace changed', () async {
    final ws = await WebSocket.connect('ws://127.0.0.1:${service.httpPort}/');
    final told = Completer<String>();
    ws.listen((d) {
      if (d is String && !told.isCompleted) told.complete(d);
    });
    await Future<void>.delayed(const Duration(milliseconds: 100));
    service.notifyStructureChanged();
    expect(await told.future.timeout(const Duration(seconds: 3)), contains('PATH_CHANGED'));
    await ws.close();
  });

  _udpTests();

  test('a malformed packet is refused without harm', () async {
    final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    udp.send(Uint8List.fromList([1, 2, 3, 4, 5]), InternetAddress.loopbackIPv4, service.oscPort);
    udp.send(Osc.encode('/capture/freeze', 'T', const []), InternetAddress.loopbackIPv4, service.oscPort);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(freeze, isTrue);
    udp.close();
  });
}

void _udpTests() {
  test('PxsUdpSender sends an OSC message to a socket, and the host resolves', () async {
    final receiver = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final got = Completer<Datagram>();
    receiver.listen((e) {
      final d = receiver.receive();
      if (d != null && !got.isCompleted) got.complete(d);
    });
    final sender = PxsUdpSender();
    await sender.ensure();
    final address = await pxsResolveHost('127.0.0.1');
    expect(address, InternetAddress.loopbackIPv4);
    expect(sender.sendMessage('/a/b', 'fT', [0.5, true], address!, receiver.port), isTrue);
    final m = Osc.decode((await got.future.timeout(const Duration(seconds: 2))).data).single;
    expect(m.address, '/a/b');
    expect(m.args.first, closeTo(0.5, 1e-6));
    expect(await pxsResolveHost('no-such-host.invalid'), isNull);
    sender.close();
    receiver.close();
  });

  test('a start that cannot take its UDP port leaves nothing running', () async {
    final busy = await RawDatagramSocket.bind(InternetAddress.anyIPv6, 0);
    addTearDown(busy.close);
    final empty = PxsTree();
    addTearDown(empty.dispose);
    final other = PxsOscQueryService(empty, name: 'busy');
    await expectLater(other.start(oscPort: busy.port, advertise: false), throwsA(isA<SocketException>()));
    expect(other.running, isFalse);
  });
}
