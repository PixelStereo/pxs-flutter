// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

void main() {
  test('of the addresses a device announces, the one of our network', () {
    String? nearest(List<String> announced, List<String> own) =>
        PxsDiscovery.nearest([for (final a in announced) InternetAddress(a)], [for (final a in own) InternetAddress(a)])?.address;
    expect(nearest(['10.0.0.5', '192.168.1.20'], ['127.0.0.1', '192.168.1.7']), '192.168.1.20');
    expect(nearest(['192.168.1.20', '10.0.0.5'], ['10.0.0.9']), '10.0.0.5');
    expect(nearest(['192.168.1.20', '192.168.2.20'], ['192.168.2.7']), '192.168.2.20');
    // self-assigned: only when we have one too, or when there is no other
    expect(nearest(['169.254.3.4', '10.0.0.5'], ['192.168.1.7']), '10.0.0.5');
    expect(nearest(['10.0.0.5', '169.254.3.4'], ['169.254.9.9']), '169.254.3.4');
    expect(nearest(['169.254.3.4'], ['192.168.1.7']), '169.254.3.4');
    // nothing known of this machine: the first one, as before
    expect(nearest(['10.0.0.5', '192.168.1.20'], []), '10.0.0.5');
    expect(nearest(['fe80::1'], ['192.168.1.7']), isNull);
  });
}
