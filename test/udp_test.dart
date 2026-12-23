import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

void main() {
  for (final host in [InternetAddress.loopbackIPv4, InternetAddress.loopbackIPv6]) {
    test('sends to ${host.type.name}', () async {
      final sender = PxsUdpSender();
      final device = await RawDatagramSocket.bind(host, 0);
      final heard = Completer<Uint8List>();
      device.listen((_) {
        final d = device.receive();
        if (d != null && !heard.isCompleted) heard.complete(d.data);
      });
      await sender.ensure(host.type);
      expect(sender.send(Uint8List.fromList([1, 2, 3]), host, device.port), isTrue);
      expect(await heard.future.timeout(const Duration(seconds: 3)), [1, 2, 3]);
      sender.close();
      device.close();
    });
  }
}
