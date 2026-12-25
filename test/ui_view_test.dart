// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

void main() {
  setUpAll(() => Pxs.open(path: Platform.environment['PXS_C_LIBRARY']));

  testWidgets('pointers, keys and typing reach the controls, and they paint', (tester) async {
    final events = <PxsUiEvent>[];
    final c = PxsUiController(onEvent: events.add);
    final knob = c.add(PxsUiKind.knob, label: 'Position');
    final toggle = c.add(PxsUiKind.toggle, label: 'Freeze');
    final menu = c.add(PxsUiKind.choiceMenu, label: 'Mode');
    final meter = c.add(PxsUiKind.meter);
    c.ui.setChoices(menu, ['Time', 'Ratio']);
    c.setValues(knob, [0.5]);

    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 420,
            height: 130,
            child: PxsUiView(
              controller: c,
              onLayout: (_) {
                c.setBounds(knob, const Rect.fromLTWH(0, 0, 90, 130));
                c.setBounds(toggle, const Rect.fromLTWH(100, 0, 120, 60));
                c.setBounds(menu, const Rect.fromLTWH(230, 0, 120, 56));
                c.setBounds(meter, const Rect.fromLTWH(370, 0, 30, 130));
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50)); // the meter keeps the clock running
    expect(tester.takeException(), isNull);

    await tester.dragFrom(const Offset(45, 40), const Offset(0, -40));
    expect(c.values(knob).first, greaterThan(0.5));
    final edits = [
      for (final e in events)
        if (e.kind == PxsUiEventKind.edit) PxsUiEdit.values[e.value],
    ];
    expect(edits.first, PxsUiEdit.begin);
    expect(edits.last, PxsUiEdit.end);

    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(const Offset(160, 35));
    expect(c.values(toggle), [1]);

    await tester.pump(const Duration(seconds: 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(c.values(toggle), [0]);

    await tester.tapAt(const Offset(290, 38));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Ratio').last, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(c.values(menu), [1]);

    // a tap on the knob's value types it
    final (x, y, w, h) = c.ui.textRect(knob);
    await tester.tapAt(Offset(x + w / 2, y + h / 2));
    await tester.pump();
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), '0.25');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(c.values(knob).first, 0.25);
    expect(find.byType(TextField), findsNothing);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('a right click puts a control back to its default', (tester) async {
    final events = <PxsUiEvent>[];
    final c = PxsUiController(onEvent: events.add);
    final knob = c.add(PxsUiKind.knob, label: 'Position');
    c.setValues(knob, [0.5]);
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 200,
            height: 130,
            child: PxsUiView(
              controller: c,
              onLayout: (_) => c.setBounds(knob, const Rect.fromLTWH(0, 0, 90, 130)),
            ),
          ),
        ),
      ),
    );

    // beside the control: nothing
    await tester.tapAt(const Offset(150, 40), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
    expect(c.values(knob).first, 0.5);
    expect(events, isEmpty);

    // dragging with the right button does not turn it: it is reset once, as the button goes down
    final right = await tester.startGesture(
      const Offset(45, 40),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    expect(c.values(knob).first, 0);
    await right.moveBy(const Offset(0, -40));
    await right.up();
    expect(c.values(knob).first, 0);
    expect(
      [
        for (final e in events)
          if (e.kind == PxsUiEventKind.edit) PxsUiEdit.values[e.value],
      ],
      [PxsUiEdit.begin, PxsUiEdit.update, PxsUiEdit.end],
    );

    // a value being typed is taken first, as with the left button
    final (x, y, w, h) = c.ui.textRect(knob);
    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(Offset(x + w / 2, y + h / 2));
    await tester.pump();
    await tester.pump();
    await tester.enterText(find.byType(TextField), '0.25');
    events.clear();
    await tester.tapAt(const Offset(45, 40), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    expect(c.values(knob).first, 0);
    expect(events.where((e) => e.kind == PxsUiEventKind.edit), hasLength(4));

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('a swatch opens the shared picker, and keeps what was picked', (tester) async {
    final c = PxsUiController();
    final swatch = c.add(PxsUiKind.colorSwatch, label: 'Colour');
    c.setValues(swatch, [1, 0, 0]);
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 120,
            height: 60,
            child: PxsUiView(controller: c, onLayout: (size) => c.setBounds(swatch, Offset.zero & size)),
          ),
        ),
      ),
    );
    await tester.tapAt(const Offset(60, 40));
    await tester.pumpAndSettle();
    final picker = find.descendant(of: find.byType(AlertDialog), matching: find.byType(PxsUiView));
    expect(picker, findsOneWidget);
    await tester.tapAt(tester.getCenter(picker));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(c.values(swatch), isNot([1.0, 0.0, 0.0]));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  // One control of a page that scrolls
  Widget page(PxsUiController c) => MaterialApp(
    home: Scaffold(
      body: ListView(
        children: [
          SizedBox(height: 200, child: PxsUiView(controller: c, onLayout: (_) => c.setBounds(1, const Rect.fromLTWH(0, 0, 120, 150)))),
          const SizedBox(height: 3000),
        ],
      ),
    ),
  );

  testWidgets('a menu of a page that went does not change the next one', (tester) async {
    final pages = [for (var i = 0; i < 2; i++) PxsUiController()];
    for (final c in pages) {
      c.ui.setChoices(c.add(PxsUiKind.choiceMenu, label: 'Mode'), ['Time', 'Ratio']);
    }
    await tester.pumpWidget(page(pages[0]));
    await tester.tapAt(const Offset(60, 60));
    await tester.pumpAndSettle();
    await tester.pumpWidget(page(pages[1]));
    await tester.tap(find.text('Ratio').last, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(pages[1].values(1), [0]);
  });

  testWidgets('a trackpad over a control turns it, and the page stays', (tester) async {
    final c = PxsUiController();
    c.setValues(c.add(PxsUiKind.knob), [0.5]);
    await tester.pumpWidget(page(c));
    double scrolled() => tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
    Future<void> swipe(Offset at) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.trackpad);
      await g.panZoomStart(at);
      for (var i = 1; i <= 10; i++) {
        await g.panZoomUpdate(at, pan: Offset(0, -20.0 * i));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.panZoomEnd();
      await tester.pumpAndSettle();
    }

    await swipe(const Offset(60, 80));
    expect(c.values(1).first, lessThan(0.5));
    expect(scrolled(), 0);
    await swipe(const Offset(400, 400)); // beside it: the page's
    expect(scrolled(), greaterThan(0));
  });

  testWidgets('without the wheel, the page scrolls under a control', (tester) async {
    final c = PxsUiController();
    final fader = c.add(PxsUiKind.fader);
    c.setValues(fader, [0.5]);
    await tester.pumpWidget(
      MaterialApp(
        home: ListView(
          children: [
            SizedBox(
              height: 200,
              child: PxsUiView(controller: c, wheel: false, onLayout: (size) => c.setBounds(fader, Offset.zero & size)),
            ),
            const SizedBox(height: 2000),
          ],
        ),
      ),
    );
    double scrolled() => tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
    const at = Offset(100, 100);
    final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(at);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 60)));
    await tester.pumpAndSettle();
    expect(scrolled(), 60);
    final trackpad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await trackpad.panZoomStart(at);
    await trackpad.panZoomUpdate(at, pan: const Offset(0, -80));
    await trackpad.panZoomEnd();
    await tester.pumpAndSettle();
    expect(scrolled(), greaterThan(60));
    expect(c.values(fader), [0.5]);
  });

  testWidgets('an application asks for a value its own way', (tester) async {
    final c = PxsUiController();
    final knob = c.add(PxsUiKind.knob);
    final asked = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: PxsUiView(controller: c, onType: asked.add, onLayout: (size) => c.setBounds(knob, Offset.zero & size)),
      ),
    );
    final (x, y, w, h) = c.ui.textRect(knob);
    await tester.tapAt(Offset(x + w / 2, y + h / 2));
    await tester.pump();
    expect(asked, [knob]);
    expect(find.byType(TextField), findsNothing);
    c.ui.commitText(knob, '0.25');
    expect(c.values(knob).first, 0.25);
  });

  testWidgets('a button held when its page goes is let go', (tester) async {
    List<PxsUiEdit> edits = [];
    PxsUiController button() => PxsUiController(
      onEvent: (e) {
        if (e.kind == PxsUiEventKind.edit) edits.add(PxsUiEdit.values[e.value]);
      },
    )..add(PxsUiKind.pushButton, label: 'Hold');
    final first = button(), second = button();
    await tester.pumpWidget(page(first));
    final hand = await tester.startGesture(const Offset(60, 80));
    expect(first.values(1), [1]);
    await tester.pumpWidget(page(second)); // another page, under the finger
    expect(first.values(1), [0]);
    expect(edits.last, isIn([PxsUiEdit.end, PxsUiEdit.cancel]));
    await hand.up();
    expect(second.values(1), [0]);

    final last = await tester.startGesture(const Offset(60, 80));
    await tester.pumpWidget(const SizedBox());
    second.dispose(); // its owner went too
    await last.up();
    expect(tester.takeException(), isNull);
  });
}
