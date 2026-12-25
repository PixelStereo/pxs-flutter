// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

/// One widget of a page: its kind, its size, and what it starts with.
class Sample {
  const Sample(this.kind, this.label, this.width, this.height, [this.setUp]);
  final PxsUiKind kind;
  final String label;
  final double width, height;
  final void Function(PxsUi ui, int id)? setUp;
}

void Function(PxsUi, int) _options(Map<PxsUiOption, double> options, [void Function(PxsUi, int)? then]) => (ui, id) {
  options.forEach((option, value) => ui.setOption(id, option, value));
  then?.call(ui, id);
};

/// Every kind of [PxsUiKind] is on one of these pages.
final Map<String, List<Sample>> galleryPages = {
  'Values': [
    Sample(PxsUiKind.knob, 'Gain', 96, 140, (ui, id) {
      ui.setRange(id, -60, 12, defaultValue: -8, decimals: 1, suffix: ' dB');
      ui.setValues(id, [-8]);
    }),
    Sample(
      PxsUiKind.knob,
      'Depth',
      96,
      156,
      _options({PxsUiOption.spread: 1}, (ui, id) => ui.setValues(id, [0.6, 0.2])),
    ),
    Sample(PxsUiKind.slider, 'Opacity', 300, 44, (ui, id) => ui.setValues(id, [0.7])),
    Sample(PxsUiKind.fader, 'Level', 56, 160, _options({PxsUiOption.vertical: 1}, (ui, id) => ui.setValues(id, [0.8]))),
    Sample(
      PxsUiKind.fader,
      'Bend',
      56,
      160,
      _options({PxsUiOption.vertical: 1, PxsUiOption.spring: 1}, (ui, id) {
        ui.setRange(id, -1, 1);
        ui.setValues(id, [0]);
      }),
    ),
    Sample(PxsUiKind.stepper, 'Count', 160, 52, (ui, id) {
      ui.setRange(id, 0, 16, whole: true, decimals: 0);
      ui.setValues(id, [4]);
    }),
    const Sample(PxsUiKind.readout, 'Readout', 120, 52),
    Sample(PxsUiKind.meter, 'Meter', 36, 160, (ui, id) => ui.setValues(id, [0.6])),
    Sample(PxsUiKind.graph, 'Graph', 220, 100, (ui, id) {
      for (var i = 0; i < 200; i++) {
        ui.setValues(id, [0.5 + 0.4 * math.sin(i / 12)]);
      }
    }),
    const Sample(PxsUiKind.fadeProgress, '', 220, 24),
  ],
  'Choices': [
    Sample(PxsUiKind.toggle, 'Freeze', 130, 60, (ui, id) => ui.setValues(id, [1])),
    const Sample(PxsUiKind.pushButton, 'Go', 130, 60),
    Sample(PxsUiKind.choiceButtons, 'Mode', 260, 56, (ui, id) => ui.setChoices(id, ['Time', 'Ratio', 'Free'])),
    Sample(PxsUiKind.choiceMenu, 'Curve', 160, 56, (ui, id) => ui.setChoices(id, ['Linear', 'Ease in', 'Ease out'])),
    Sample(PxsUiKind.textBox, 'Name', 220, 56, (ui, id) => ui.setText(id, 'Key light')),
    Sample(PxsUiKind.led, 'Signal', 60, 60, (ui, id) => ui.setValues(id, [1])),
    const Sample(PxsUiKind.section, 'A section that folds', 340, 32),
  ],
  'Multi': [
    const Sample(PxsUiKind.xyPad, 'Position', 170, 190),
    const Sample(PxsUiKind.pointsPad, 'Points', 170, 190),
    const Sample(PxsUiKind.multiSlider, 'Bands', 240, 150),
    const Sample(PxsUiKind.adsr, 'Envelope', 280, 150),
    const Sample(PxsUiKind.curve, 'Curve', 280, 150),
  ],
  'Control': [
    Sample(PxsUiKind.rangeSlider, 'Limits', 300, 60, (ui, id) => ui.setValues(id, [0.2, 0.8])),
    const Sample(PxsUiKind.angle, 'Pan', 160, 190),
    const Sample(PxsUiKind.jog, 'Jog', 160, 190),
    const Sample(PxsUiKind.tapTempo, 'Tempo', 300, 90),
    Sample(PxsUiKind.holdButton, 'Hold: blackout', 180, 80, (ui, id) => ui.setAccent(id, 0xffff5a4d)),
    Sample(
      PxsUiKind.xyPad,
      'Stick',
      170,
      190,
      _options({PxsUiOption.round: 1, PxsUiOption.spring: 1, PxsUiOption.inertia: 0.6}, (ui, id) {
        ui.setRange(id, -1, 1);
        ui.setRange(id, -1, 1, number: 1);
        ui.setValues(id, [0, 0]);
      }),
    ),
  ],
  'Play': [
    Sample(
      PxsUiKind.stepGrid,
      'Steps',
      340,
      150,
      _options({
        PxsUiOption.rows: 4,
        PxsUiOption.columns: 16,
        PxsUiOption.playhead: 4,
      }, (ui, id) => ui.setValues(id, [for (var i = 0; i < 64; i++) (i * 7) % 5 == 0 ? 1 : 0])),
    ),
    Sample(
      PxsUiKind.pads,
      'Pads',
      240,
      200,
      _options({
        PxsUiOption.velocity: 1,
      }, (ui, id) => ui.setChoices(id, ['Intro', 'Verse', 'Drop', 'Wash', 'Strobe', 'Blind'])),
    ),
    const Sample(PxsUiKind.piano, 'Piano', 340, 130),
  ],
  'Colour': [
    Sample(PxsUiKind.colorSwatch, 'Tint', 120, 60, (ui, id) => ui.setValues(id, [1, 0.6, 0.2])),
    const Sample(PxsUiKind.colorPicker, 'Colour', 240, 240),
    const Sample(PxsUiKind.gradient, 'Gradient', 340, 90),
  ],
};

/// The gallery: a tab for each page.
class Gallery extends StatefulWidget {
  const Gallery({super.key});

  @override
  State<Gallery> createState() => _GalleryState();
}

class _GalleryState extends State<Gallery> {
  bool _light = false;

  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData(brightness: _light ? Brightness.light : Brightness.dark, useMaterial3: true),
    child: DefaultTabController(
      length: galleryPages.length,
      child: Scaffold(
        backgroundColor: _light ? const Color(0xffeceef1) : const Color(0xff1a1a1a),
        appBar: AppBar(
          title: const Text('pxs widgets'),
          actions: [
            IconButton(
              tooltip: 'Theme',
              icon: Icon(_light ? Icons.dark_mode : Icons.light_mode),
              onPressed: () => setState(() => _light = !_light),
            ),
          ],
          bottom: TabBar(isScrollable: true, tabs: [for (final title in galleryPages.keys) Tab(text: title)]),
        ),
        body: SafeArea(
          child: TabBarView(
            physics: const NeverScrollableScrollPhysics(), // a sideways drag is a widget's
            children: [for (final page in galleryPages.values) GalleryPage(page, light: _light)],
          ),
        ),
      ),
    ),
  );
}

/// The samples one after the other, on as many rows as the width asks for. The page scrolls between them.
class GalleryPage extends StatefulWidget {
  const GalleryPage(this.samples, {super.key, required this.light});
  final List<Sample> samples;
  final bool light;

  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> with AutomaticKeepAliveClientMixin {
  static const double _gap = 20;
  final PxsUiController _controls = PxsUiController();
  final Map<int, Sample> _placed = {};

  @override
  bool get wantKeepAlive => true; // the values stay from one tab to another

  @override
  void initState() {
    super.initState();
    for (final sample in widget.samples) {
      final id = _controls.add(sample.kind, label: sample.label.isEmpty ? null : sample.label);
      sample.setUp?.call(_controls.ui, id);
      _placed[id] = sample;
    }
    _controls.setThemePreset(widget.light ? 1 : 0);
  }

  @override
  void didUpdateWidget(GalleryPage old) {
    super.didUpdateWidget(old);
    if (old.light != widget.light) _controls.setThemePreset(widget.light ? 1 : 0);
  }

  @override
  void dispose() {
    _controls.dispose();
    super.dispose();
  }

  /// Where each one goes in [width], and the height they take.
  (Map<int, Rect>, double) _flow(double width) {
    final places = <int, Rect>{};
    var x = _gap, y = _gap, row = 0.0;
    _placed.forEach((id, sample) {
      final w = math.min(sample.width, math.max(0.0, width - 2 * _gap));
      if (x > _gap && x + w > width - _gap) {
        x = _gap;
        y += row + _gap;
        row = 0;
      }
      places[id] = Rect.fromLTWH(x, y, w, sample.height);
      x += w + _gap;
      row = math.max(row, sample.height);
    });
    return (places, y + row + _gap);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        child: SizedBox(
          width: constraints.maxWidth,
          height: _flow(constraints.maxWidth).$2,
          child: PxsUiView(
            controller: _controls,
            onLayout: (size) => _flow(size.width).$1.forEach(_controls.setBounds),
          ),
        ),
      ),
    );
  }
}
