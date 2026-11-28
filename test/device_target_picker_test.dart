// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

void main() {
  testWidgets('device picker returns the full address of a nested parameter', (
    tester,
  ) async {
    PxsDeviceTarget? target;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PxsDeviceTargetPicker(
            devices: const [
              PxsTargetDevice(
                id: '1',
                name: 'Fixture',
                paths: ['/color', '/color/red'],
              ),
            ],
            onSelected: (value) => target = value,
          ),
        ),
      ),
    );
    for (final label in ['Devices', 'Fixture', 'color']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(find.text('/color'), findsOneWidget);
    await tester.tap(find.text('red'));
    await tester.pumpAndSettle();
    expect(target, (deviceId: '1', path: '/color/red'));
  });
}
