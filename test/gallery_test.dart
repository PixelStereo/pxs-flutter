// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

import '../example/lib/gallery.dart'; // ignore: avoid_relative_lib_imports

void main() {
  setUpAll(() => Pxs.open(path: Platform.environment['PXS_C_LIBRARY']));

  test('every widget is in the gallery', () {
    final shown = {
      for (final page in galleryPages.values)
        for (final sample in page) sample.kind,
    };
    expect(shown, PxsUiKind.values.toSet());
  });

  testWidgets('every page paints, on a phone and on a desktop, dark and light', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    for (final size in const [Size(390, 844), Size(1100, 700)]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(const MaterialApp(home: Gallery()));
      for (final title in galleryPages.keys) {
        await tester.ensureVisible(find.text(title));
        await tester.tap(find.text(title));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull, reason: '$title, $size');
        if (Platform.environment['PXS_GALLERY_IMAGES'] case final String folder) {
          await expectLater(find.byType(Gallery), matchesGoldenFile('$folder/$title-${size.width.round()}.png'));
        }
        await tester.tap(find.byTooltip('Theme'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull, reason: '$title, $size, light');
        await tester.tap(find.byTooltip('Theme'));
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a colour is chosen for the point of a gradient', (tester) async {
    final c = PxsUiController();
    final gradient = c.add(PxsUiKind.gradient);
    await tester.pumpWidget(
      MaterialApp(
        home: PxsUiView(controller: c, onLayout: (_) => c.setBounds(gradient, const Rect.fromLTWH(0, 0, 300, 80))),
      ),
    );
    final before = c.values(gradient);
    await tester.tapAt(const Offset(12, 70)); // the first point
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(12, 70));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.byType(PxsUiView).last));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(c.values(gradient), isNot(before));
    expect(c.values(gradient).length, before.length);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}
