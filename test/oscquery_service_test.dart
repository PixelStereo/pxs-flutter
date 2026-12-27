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

  group('what a client writes is told to the others', () {
    late WebSocket a, b;
    final heard = <String>[];

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 200));

    setUp(() async {
      a = await WebSocket.connect('ws://127.0.0.1:${service.httpPort}');
      b = await WebSocket.connect('ws://127.0.0.1:${service.httpPort}');
      heard.clear();
      b.listen((d) => heard.addAll(Osc.decode(Uint8List.fromList(d as List<int>)).map((m) => '${m.address} ${m.types}')));
      for (final path in ['/capture/freeze', '/omt/quality', '/capture/start', '/told']) {
        b.add(jsonEncode({'COMMAND': 'LISTEN', 'DATA': path}));
      }
      await settle();
    });
    tearDown(() async {
      await a.close();
      await b.close();
    });

    test('once, whether the setter says it or not', () async {
      var told = false;
      tree.addParameter('/told', ParameterType.bool_, get: () => told, set: (v) {
        told = v == true;
        tree.changed('/told');
      });
      a.add(Osc.encode('/capture/freeze', 'T', const []));
      a.add(Osc.encode('/told', 'T', const []));
      await settle();
      expect(heard, ['/capture/freeze T', '/told T']);
    });

    test('not what was refused, nor an action', () async {
      tree.lock('/capture/freeze', true);
      a.add(Osc.encode('/capture/freeze', 'T', const []));
      a.add(Osc.encode('/capture/start', 'N', const []));
      await settle();
      expect(freeze, isFalse);
      expect(received, ['start']);
      expect(heard, isEmpty);
    });

    test('for a pattern and for each message of a bundle', () async {
      a.add(Osc.encode('/cap*/fr{ee,oo}z[a-f]', 'T', const []));
      await settle();
      expect(freeze, isTrue);
      expect(heard, ['/capture/freeze T']);
      heard.clear();
      final bundle = BytesBuilder()..add([...ascii.encode('#bundle'), 0, 0, 0, 0, 0, 0, 0, 0, 1]);
      for (final m in [Osc.encode('/capture/freeze', 'F', const []), Osc.encode('/omt/quality', 's', ['low'])]) {
        bundle
          ..add([0, 0, 0, m.length])
          ..add(m);
      }
      a.add(bundle.takeBytes());
      await settle();
      expect(quality, 'low');
      expect(heard, ['/capture/freeze F', '/omt/quality s']);
    });

    test('and not to who writes over UDP: two devices would answer each other for ever', () async {
      final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(udp.close);
      var back = 0;
      udp.listen((_) => back += udp.receive() == null ? 0 : 1);
      udp.send(Osc.encode('/capture/freeze', 'T', const []), InternetAddress.loopbackIPv4, service.oscPort);
      await settle();
      expect(heard, ['/capture/freeze T']);
      expect(back, 0);
    });
  });

  group('a WebSocket client by hand', () {
    final frames = <int>[];
    late Socket socket;
    late StreamSubscription<Uint8List> reading;

    // A client's frame, masked with zeros
    List<int> frame(int first, List<int> payload) => [
      first,
      if (payload.length < 126) 0x80 | payload.length else ...[0xfe, payload.length >> 8, payload.length & 0xff],
      0, 0, 0, 0,
      ...payload,
    ];

    Future<void> connect(PxsOscQueryService to) async {
      frames.clear();
      socket = await Socket.connect('127.0.0.1', to.httpPort);
      addTearDown(socket.destroy);
      unawaited(socket.done.then((_) {}, onError: (Object _) {}));
      socket.write('GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
          'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n');
      final open = Completer<void>();
      reading = socket.listen((d) {
        if (open.isCompleted) return frames.addAll(d);
        expect(latin1.decode(d), allOf(startsWith('HTTP/1.1 101'), contains('s3pPLMBiTxaQ9kYGzzhZRbK+xOo=')));
        open.complete();
      }, onError: (Object _) {});
      await open.future.timeout(const Duration(seconds: 3));
    }

    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 300 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue);
    }

    test('a message in pieces, cut anywhere, and a ping', () async {
      await connect(service);
      final bytes = [
        ...frame(0x01, utf8.encode('{"COMMAND":"LISTEN",')),
        ...frame(0x89, [7]), // between the pieces
        ...frame(0x80, utf8.encode('"DATA":"/capture/freeze"}${' ' * 200}')),
        ...frame(0x82, Osc.encode('/capture/freeze', 'T', const [])),
      ];
      for (var i = 0; i < bytes.length; i += 7) {
        socket.add(bytes.sublist(i, i + 7 > bytes.length ? bytes.length : i + 7));
        await socket.flush();
      }
      await until(() => frames.length >= 3 + 2 + 20);
      expect(frames.sublist(0, 3), [0x8a, 1, 7]);
      expect(frames[3], 0x82);
      expect(freeze, isTrue);
    });

    test('one that breaks the protocol, or sends too much, is told why and let go', () async {
      for (final (bytes, code) in [
        ([0x82, 1, 0], 1002), // not masked
        ([0x80, 0x80, 0, 0, 0, 0], 1002), // the rest of nothing
        ([0x82, 0xff, 0, 0, 0, 0, 0, 0x10, 0, 1, 0, 0, 0, 0], 1009),
        ([0x82, 0xff, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0], 1009),
      ]) {
        await connect(service);
        expect(service.webSockets, 1);
        socket.add(bytes);
        await until(() => service.webSockets == 0 && frames.length >= 4);
        expect(frames, [0x88, 2, code >> 8, code & 0xff]);
      }
    });

    test('one that reads nothing is let go before it fills the memory', () async {
      tree.addSignal('/big', 'b');
      await connect(service);
      socket.add(frame(0x81, utf8.encode('{"COMMAND":"LISTEN","DATA":"/big"}')));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      reading.pause();
      final blob = Uint8List(60000);
      var sent = 0;
      while (service.webSockets == 1 && sent < 1000) {
        tree.fire('/big', [blob]);
        sent++;
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(service.webSockets, 0);
      expect(sent, greaterThan(17)); // 1 MiB
    });

    test('one that sleeps is let go; one that answers stays', () async {
      final asking = PxsOscQueryService(tree, name: 'Asking', pingEvery: const Duration(milliseconds: 50));
      await asking.start(advertise: false);
      addTearDown(asking.stop);
      final awake = await WebSocket.connect('ws://127.0.0.1:${asking.httpPort}');
      awake.listen((_) {});
      await connect(asking);
      expect(asking.webSockets, 2);
      await until(() => asking.webSockets == 1);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(asking.webSockets, 1);
      expect(awake.readyState, WebSocket.open);
      await awake.close();
    });

    test('the service stops without waiting for one that does not answer', () async {
      await connect(service);
      reading.pause();
      await service.stop().timeout(const Duration(seconds: 3));
      expect(service.webSockets, 0);
    });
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
