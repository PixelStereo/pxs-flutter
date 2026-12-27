// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' show max;

import 'package:flutter_test/flutter_test.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

Future<void> until(bool Function() ok, {Duration timeout = const Duration(seconds: 6)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late PxsTree tree;
  late PxsOscQueryService service;
  late PxsOscQueryClient client;
  var level = 0.4;
  var blend = 'add';
  final started = <String>[];

  setUpAll(() => Pxs.open(path: Platform.environment['PXS_C_LIBRARY'] ?? 'libpxs_c.dylib'));

  setUp(() async {
    level = 0.4;
    blend = 'add';
    started.clear();
    tree = PxsTree();
    tree.addParameter('/mix/level', ParameterType.float, label: 'Level', min: 0, max: 2, get: () => level, set: (v) => level = (v as num).toDouble());
    tree.addParameter('/mix/blend', ParameterType.choice, choices: ['normal', 'add', 'screen'], get: () => blend, set: (v) => blend = '$v');
    tree.addAction('/mix/start', 'N', (_) {
      started.add('start');
      return true;
    });
    tree.addAction('/mix/fire', '', (_) {
      started.add('fire');
      return true;
    });
    service = PxsOscQueryService(tree, name: 'Test device');
    await service.start(advertise: false);
    client = PxsOscQueryClient();
  });

  tearDown(() async {
    client.dispose();
    await service.stop();
    tree.dispose();
  });

  test('the namespace is read, and a parameter is understood the way pxs-core says it', () async {
    await client.open('127.0.0.1', service.httpPort);
    await until(() => client.ready);
    expect(client.hostName, 'Test device');
    final level = client.tree.node('/mix/level')!;
    expect(level.hasValue, isTrue);
    expect(level.value, [0.4]);
    expect(level.param!.type, 'float');
    expect(level.param!.max, 2);
    expect(client.tree.node('/mix/blend')!.param!.choices, ['normal', 'add', 'screen']);
    expect(client.tree.node('/mix/start')!.kind, 'action');
    expect(client.tree.node('/mix')!.isContainer, isTrue);
  });

  test('a write reaches the device, an action too, and what is not writable is refused', () async {
    await client.open('127.0.0.1', service.httpPort);
    await until(() => client.ready);
    expect(client.write('/mix/level', [1.25]), isTrue);
    await until(() => level == 1.25);
    expect(client.tree.node('/mix/level')!.value, [1.25]);
    expect(client.write('/mix/blend', ['screen']), isTrue);
    await until(() => blend == 'screen');
    expect(client.write('/mix/start', []), isTrue);
    await until(() => started.length == 1);
    expect(client.write('/mix/fire', []), isTrue); // an action with no type: no argument goes out
    await until(() => started.contains('fire'));
    expect(client.write('/nothing', [1]), isFalse);
    expect(client.write('/mix/level', [1, 2]), isFalse); // one argument only
  });

  test('a device that does not say its OSC port has the one of HTTP', () async {
    final device = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => device.close(force: true));
    device.listen((r) {
      r.response.write(r.uri.query == 'HOST_INFO' ? '{"NAME":"other"}' : '{"FULL_PATH":"/","CONTENTS":{}}');
      r.response.close();
    });
    await client.open('127.0.0.1', device.port);
    await until(() => client.ready);
    expect(client.oscPort, device.port);
  });

  test('a parameter that is only written takes its value, and an action keeps its tag', () async {
    final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(udp.close);
    final got = <String>[];
    udp.listen((_) {
      final d = udp.receive();
      if (d != null) got.addAll(Osc.decode(d.data).map((m) => '${m.address} ${m.types} ${m.args}'));
    });
    final device = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => device.close(force: true));
    device.listen((r) {
      r.response.write(r.uri.query == 'HOST_INFO'
          ? '{"NAME":"other","OSC_PORT":${udp.port}}'
          : '{"FULL_PATH":"/","CONTENTS":{"gain":{"FULL_PATH":"/gain","TYPE":"f","ACCESS":2},'
              '"go":{"FULL_PATH":"/go","TYPE":"I","ACCESS":2}}}');
      r.response.close();
    });
    await client.open('127.0.0.1', device.port);
    await until(() => client.ready);
    expect(client.write('/gain', [0.5]), isTrue);
    expect(client.write('/go', []), isTrue);
    expect(client.write('/go', [1]), isTrue); // the value is not sent
    await until(() => got.length == 3);
    expect(got, ['/gain f [0.5]', '/go I [null]', '/go I [null]']);
  });

  test('what the device changes is told to a client that listens', () async {
    final seen = <String>[];
    client.onValue = (path, value) => seen.add('$path=$value');
    await client.open('127.0.0.1', service.httpPort);
    await until(() => client.ready);
    client.listen('/mix/level');
    await until(() => client.tree.node('/mix/level')!.value.isNotEmpty);
    level = 0.9;
    tree.changed('/mix/level');
    await until(() => client.tree.node('/mix/level')!.value.first == 0.9);
    expect(seen, isNotEmpty);
  });

  test('a number that is none is not written', () async {
    await client.open('127.0.0.1', service.httpPort);
    await until(() => client.ready);
    expect(client.write('/mix/level', [double.nan]), isFalse);
    expect(client.write('/mix/level', [double.infinity]), isFalse);
    expect(client.tree.node('/mix/level')!.value, [0.4]);
  });

  test('many values are asked for a few at a time', () async {
    const count = 100;
    var now = 0, most = 0;
    final device = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => device.close(force: true));
    device.listen((r) async {
      most = max(most, ++now);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      now--;
      r.response.write(switch (r.uri.query) {
        'HOST_INFO' => '{"NAME":"many","OSC_PORT":9}',
        'VALUE' => '{"VALUE":[1]}',
        _ => '{"FULL_PATH":"/","CONTENTS":{${[for (var i = 0; i < count; i++) '"v$i":{"FULL_PATH":"/v$i","TYPE":"f","ACCESS":1}'].join(',')}}}',
      });
      await r.response.close();
    });
    final heard = <String>{};
    client.onValue = (path, _) => heard.add(path);
    client.onReady = () {
      for (var i = 0; i < count; i++) {
        client.listen('/v$i');
      }
    };
    await client.open('127.0.0.1', device.port);
    await until(() => heard.length == count);
    expect(most, lessThanOrEqualTo(8)); // a device refuses connections past its own limit
  });

  test('a device that goes away is told, once', () async {
    final failed = <String>[];
    client.onFailed = failed.add;
    await client.open('127.0.0.1', service.httpPort);
    await until(() => client.ready);
    client.listen('/mix/level');
    await until(() => client.tree.node('/mix/level')!.value.isNotEmpty);
    await service.stop();
    await until(() => failed.isNotEmpty);
    expect(client.state, PxsClientState.failed);
    expect(failed.single, contains('Cannot reach'));
    expect(client.failure, failed.single);
    expect(client.write('/mix/level', [1]), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(failed.length, 1);
  });

  test('a device that only drops a connection, or refuses a value, is still there', () async {
    var cut = 0, refused = 0;
    final device = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => device.close(force: true));
    device.listen((r) async {
      if (r.uri.query == 'VALUE') {
        if (r.uri.path == '/broken') {
          refused++;
          r.response.statusCode = 500;
        } else if (++cut <= 3) {
          (await r.response.detachSocket(writeHeaders: false)).destroy();
          return;
        } else {
          r.response.write('{"VALUE":[2]}');
        }
      } else {
        r.response.write(r.uri.query == 'HOST_INFO'
            ? '{"NAME":"other","OSC_PORT":9}'
            : '{"FULL_PATH":"/","CONTENTS":{"gain":{"FULL_PATH":"/gain","TYPE":"f","ACCESS":1},'
                '"broken":{"FULL_PATH":"/broken","TYPE":"f","ACCESS":1}}}');
      }
      await r.response.close();
    });
    final failed = <String>[];
    client.onFailed = failed.add;
    await client.open('127.0.0.1', device.port);
    await until(() => client.ready);
    client.listen('/gain');
    client.listen('/broken');
    await until(() => refused >= 3 && client.tree.node('/gain')!.value.isNotEmpty);
    expect(client.tree.node('/gain')!.value, [2]);
    expect(failed, isEmpty);
    expect(client.ready, isTrue);
  });

  test('a connection that pushes values and is lost is opened again', () async {
    var asked = 0;
    final sockets = <WebSocket>[];
    final listened = <String>[];
    final device = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => device.close(force: true));
    device.listen((r) async {
      if (WebSocketTransformer.isUpgradeRequest(r)) {
        final ws = await WebSocketTransformer.upgrade(r);
        sockets.add(ws);
        ws.listen((data) => listened.add('$data'));
        return;
      }
      if (r.uri.query == 'VALUE') asked++;
      r.response.write(switch (r.uri.query) {
        'HOST_INFO' => '{"NAME":"pushes","OSC_PORT":9,"EXTENSIONS":{"LISTEN":true}}',
        'VALUE' => '{"VALUE":[1]}',
        _ => '{"FULL_PATH":"/","CONTENTS":{"gain":{"FULL_PATH":"/gain","TYPE":"f","ACCESS":1}}}',
      });
      await r.response.close();
    });
    final failed = <String>[];
    client.onFailed = failed.add;
    await client.open('127.0.0.1', device.port);
    await until(() => client.ready && sockets.length == 1);
    client.listen('/gain');
    await until(() => listened.length == 1);
    await sockets.first.close();
    await until(() => listened.length == 2); // the second one is told what is listened to
    expect(sockets.length, 2);
    expect(listened.last, contains('/gain'));
    await Future<void>.delayed(const Duration(milliseconds: 300)); // the poll that was running
    final before = asked;
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(asked - before, lessThanOrEqualTo(3)); // once a second, not four times
    expect(sockets.length, 2);
    expect(failed, isEmpty);
  });

  test('a device that is not there fails, with a reason', () async {
    final failed = Completer<String>();
    client.onFailed = failed.complete;
    await client.open('127.0.0.1', 1);
    expect(await failed.future.timeout(const Duration(seconds: 8)), contains('Cannot reach'));
    expect(client.state, PxsClientState.failed);
  });
}
