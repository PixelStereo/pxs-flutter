// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:ui' as dart_ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:pxs_core/pxs_core.dart';

import 'ui_painter.dart';

/// The controls a [PxsUiView] shows. The application's model owns the values: it writes them with [setValues] (never an event) and
/// hears what the hand did through [onEvent], after which it reads them with [values]. For anything [PxsUi] has and this class does
/// not repeat, call it on [ui], then [refresh].
class PxsUiController extends ChangeNotifier {
  PxsUiController({this.fontFamily, this.onEvent});

  final PxsUi ui = PxsUi();
  final String? fontFamily;

  /// Edits (one gesture: begin, updates, end or cancel), haptics and the rest, oldest first.
  void Function(PxsUiEvent event)? onEvent;

  final Map<int, Rect> _bounds = {}; // in the order added: the order drawn
  final Map<int, dart_ui.Picture> _pictures = {};
  bool _all = true, _disposed = false;

  int add(PxsUiKind kind, {String? label}) {
    final id = ui.add(kind, label: label);
    _bounds[id] = Rect.zero;
    refresh();
    return id;
  }

  void remove(int control) {
    ui.remove(control);
    _bounds.remove(control);
    _pictures.remove(control)?.dispose();
    notifyListeners();
  }

  /// Where the control is in the view. From [PxsUiView.onLayout], no repaint is asked: the view is about to paint.
  void setBounds(int control, Rect r) {
    ui.setBounds(control, r.left, r.top, r.width, r.height);
    _bounds[control] = r;
  }

  Rect boundsOf(int control) => _bounds[control] ?? Rect.zero;

  void setValues(int control, List<double> values) {
    ui.setValues(control, values);
    refresh();
  }

  List<double> values(int control) => ui.values(control);

  /// 0: graphite, 1: porcelain.
  void setThemePreset(int preset) {
    ui.setThemePreset(preset);
    refresh();
  }

  void refresh() => notifyListeners();

  void _draw(Canvas canvas) {
    for (final entry in ui.paint(all: _all).entries) {
      final recorder = dart_ui.PictureRecorder();
      paintPxsCommands(Canvas(recorder), entry.value, fontFamily: fontFamily);
      _pictures.remove(entry.key)?.dispose();
      _pictures[entry.key] = recorder.endRecording();
    }
    _all = false;
    for (final id in _bounds.keys) {
      final picture = _pictures[id];
      if (picture != null) canvas.drawPicture(picture);
    }
  }

  // The events since the last call, to the application
  void _tell() {
    if (_disposed) return;
    for (final event in ui.takeEvents()) {
      onEvent?.call(event);
      if (_disposed) return;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final picture in _pictures.values) {
      picture.dispose();
    }
    _pictures.clear();
    ui.dispose();
    super.dispose();
  }
}

/// The Flutter host of pxs-core's shared widgets: it gives the controls of a [PxsUiController] the pointers, the wheel and the
/// keyboard, paints them, and shows what only a host can: text entry, menus and the colour sheet.
class PxsUiView extends StatefulWidget {
  const PxsUiView({super.key, required this.controller, required this.onLayout, this.wheel = true, this.onType});

  final PxsUiController controller;

  /// Places the controls with [PxsUiController.setBounds] when the view takes its size.
  final void Function(Size size) onLayout;

  /// Whether the mouse wheel and two fingers on a trackpad turn the control under them. False: they scroll the page around the view.
  final bool wheel;

  /// Asks for the value of a control in the application's own way (a dialog above a phone's keyboard), then
  /// [PxsUi.commitText] with what was typed. Null: the view shows a field where the value is.
  final void Function(int control)? onType;

  @override
  State<PxsUiView> createState() => _PxsUiViewState();
}

class _PxsUiViewState extends State<PxsUiView> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final FocusNode _focus = FocusNode(debugLabel: 'PxsUiView');
  final TextEditingController _text = TextEditingController();
  final FocusNode _textFocus = FocusNode();
  Duration _ticked = Duration.zero;
  MouseCursor _cursor = SystemMouseCursors.basic;
  int? _typing; // the control whose value is being typed
  Rect _typingRect = Rect.zero;
  Size? _size;
  final Set<int> _held = {}; // the pointers down

  PxsUiController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_animate);
    _animate();
  }

  @override
  void didUpdateWidget(PxsUiView old) {
    super.didUpdateWidget(old);
    _size = null;
    if (old.controller == widget.controller) return;
    old.controller.removeListener(_animate);
    _letGo(old.controller);
    _c.addListener(_animate);
    _c._all = true;
    _typing = null;
    _animate();
  }

  @override
  void dispose() {
    _c.removeListener(_animate);
    _ticker.dispose();
    _focus.dispose();
    _textFocus.dispose();
    _text.dispose();
    super.dispose();
  }

  // The hand holds nothing of a controller that left the view: its edit ends (told once this frame is built)
  void _letGo(PxsUiController c) {
    if (c._disposed || _held.isEmpty) return;
    _held.forEach(c.ui.cancel);
    _held.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) => c._tell());
  }

  void _animate() {
    if (_ticker.isActive || !_c.ui.animating) return;
    _ticked = Duration.zero;
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    final dt = (elapsed - _ticked).inMicroseconds / 1e6;
    _ticked = elapsed;
    final changed = _c.ui.tick(dt);
    if (!_c.ui.animating) _ticker.stop();
    _dispatch(repaint: changed);
  }

  // What followed an input: the events, then the picture
  void _dispatch({bool repaint = true}) {
    for (final event in _c.ui.takeEvents()) {
      _c.onEvent?.call(event);
      if (!mounted) return;
      if (!_c._bounds.containsKey(event.control)) continue; // removed meanwhile
      if (event.kind == PxsUiEventKind.type) _type(event.control);
      if (event.kind == PxsUiEventKind.request) {
        switch (PxsUiRequest.values[event.value]) {
          case PxsUiRequest.menu:
            _menu(event.control);
          case PxsUiRequest.colorSheet:
            _colorSheet(event.control);
          case PxsUiRequest.text:
            _type(event.control);
        }
      }
    }
    if (repaint) _c.refresh();
  }

  static bool get _fine => HardwareKeyboard.instance.isShiftPressed;
  static bool get _alt => HardwareKeyboard.instance.isAltPressed;
  static double _seconds(PointerEvent e) => e.timeStamp.inMicroseconds / 1e6;
  static int _pointer(PointerEvent e) => e.kind == PointerDeviceKind.mouse ? 0 : e.pointer + 1;

  void _down(PointerDownEvent e) {
    final p = e.localPosition;
    if (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryButton) {
      if (e.buttons != kSecondaryButton) return;
      _commit();
      _c.ui.secondary(p.dx, p.dy);
      return _dispatch();
    }
    _commit();
    _held.add(_pointer(e));
    final used = _c.ui.down(
      p.dx,
      p.dy,
      _seconds(e),
      touch: e.kind != PointerDeviceKind.mouse,
      pointer: _pointer(e),
      fine: _fine,
      alt: _alt,
    );
    if (used) _focus.requestFocus();
    _dispatch();
    _hover(p);
  }

  // A pointer down when the view went still tells its end here: the controller may have gone with the page
  void _move(PointerMoveEvent e) {
    if (_c._disposed) return;
    _c.ui.move(e.localPosition.dx, e.localPosition.dy, pointer: _pointer(e), fine: _fine, alt: _alt);
    _dispatch();
  }

  void _up(PointerUpEvent e) {
    _held.remove(_pointer(e));
    if (_c._disposed) return;
    _c.ui.up(e.localPosition.dx, e.localPosition.dy, _seconds(e), pointer: _pointer(e), fine: _fine, alt: _alt);
    _dispatch();
  }

  void _lost(PointerCancelEvent e) {
    _held.remove(_pointer(e));
    if (_c._disposed) return;
    _c.ui.cancel(_pointer(e));
    _dispatch();
  }

  void _hover(Offset p) {
    final cursor = switch (_c.ui.cursor(p.dx, p.dy)) {
      PxsUiCursor.basic => SystemMouseCursors.basic,
      PxsUiCursor.vertical => SystemMouseCursors.resizeUpDown,
      PxsUiCursor.horizontal => SystemMouseCursors.resizeLeftRight,
      PxsUiCursor.cross => SystemMouseCursors.precise,
      PxsUiCursor.text => SystemMouseCursors.text,
      PxsUiCursor.hand => SystemMouseCursors.click,
    };
    if (cursor != _cursor) setState(() => _cursor = cursor);
  }

  // A notch of a mouse wheel is about 100 logical pixels; a trackpad sends fractions of it
  void _wheel(Offset p, double pixels) {
    if (pixels == 0) return;
    _c.ui.wheel(p.dx, p.dy, pixels / 100, fine: _fine, alt: _alt);
    _dispatch();
  }

  void _signal(PointerSignalEvent e) {
    if (!widget.wheel || e is! PointerScrollEvent || _c.ui.controlAt(e.localPosition.dx, e.localPosition.dy) == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(
      e,
      (_) => _wheel(e.localPosition, e.scrollDelta.dy != 0 ? -e.scrollDelta.dy : -e.scrollDelta.dx),
    );
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent || _typing != null) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.tab) {
      final controls = _c._bounds.keys;
      if (controls.isEmpty || _c.ui.focus == (_fine ? controls.first : controls.last)) return KeyEventResult.ignored;
      _c.ui.focusNext(backwards: _fine);
      _dispatch();
      return KeyEventResult.handled;
    }
    final key = <LogicalKeyboardKey, PxsUiKey>{
      LogicalKeyboardKey.arrowLeft: PxsUiKey.left,
      LogicalKeyboardKey.arrowRight: PxsUiKey.right,
      LogicalKeyboardKey.arrowUp: PxsUiKey.up,
      LogicalKeyboardKey.arrowDown: PxsUiKey.down,
      LogicalKeyboardKey.home: PxsUiKey.reset,
      LogicalKeyboardKey.escape: PxsUiKey.escape,
      if (e is KeyDownEvent) LogicalKeyboardKey.enter: PxsUiKey.activate,
      if (e is KeyDownEvent) LogicalKeyboardKey.space: PxsUiKey.activate,
    }[k];
    if (key == null || !_c.ui.key(key, fine: _fine, alt: _alt)) return KeyEventResult.ignored;
    _dispatch();
    return KeyEventResult.handled;
  }

  void _type(int control) {
    final asks = widget.onType;
    if (asks != null) return asks(control);
    final (x, y, w, h) = _c.ui.textRect(control);
    if (w <= 0) return;
    final text = _c.ui.text(control);
    _text.value = TextEditingValue(
      text: text,
      selection: TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    setState(() {
      _typing = control;
      _typingRect = Rect.fromLTWH(x, y - 2, w, h + 4);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _typing != null) _textFocus.requestFocus();
    });
  }

  void _commit({bool keep = true}) {
    final control = _typing;
    if (control == null) return;
    setState(() => _typing = null);
    _focus.requestFocus();
    if (keep && _c._bounds.containsKey(control)) _c.ui.commitText(control, _text.text);
    _dispatch();
  }

  // What a menu or a sheet of [c] gives is for [c]: another controller has controls of the same numbers
  bool _shows(PxsUiController c, int control) => mounted && identical(c, _c) && c._bounds.containsKey(control);

  Future<void> _menu(int control) async {
    final c = _c;
    final box = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final bounds = _c.boundsOf(control);
    final at = box.localToGlobal(bounds.bottomLeft, ancestor: overlay);
    final choices = _c.ui.choices(control);
    final selected = _c.values(control).first.round();
    final picked = await showMenu<int>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, overlay.size.width - at.dx - bounds.width, 0),
      items: [
        for (var i = 0; i < choices.length; i++)
          CheckedPopupMenuItem(value: i, checked: i == selected, child: Text(choices[i])),
      ],
    );
    if (picked == null || !_shows(c, control)) return;
    c.ui.choose(control, picked);
    _dispatch();
  }

  // The colour sheet is one more surface: the shared colour picker in a dialog
  Future<void> _colorSheet(int control) async {
    final c = _c;
    final sheet = PxsUiController(fontFamily: _c.fontFamily);
    final picker = sheet.add(PxsUiKind.colorPicker);
    sheet.ui.setValues(picker, _c.ui.color(control));
    final route = DialogRoute<List<double>>(
      context: context,
      builder: (context) => AlertDialog(
        content: SizedBox(
          width: 240,
          height: 240,
          child: PxsUiView(controller: sheet, onLayout: (size) => sheet.setBounds(picker, Offset.zero & size)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, sheet.values(picker)),
            child: Text(MaterialLocalizations.of(context).okButtonLabel),
          ),
        ],
      ),
    );
    // the dialog is still leaving once popped: its view goes first
    route.completed.then((_) => WidgetsBinding.instance.addPostFrameCallback((_) => sheet.dispose()));
    final picked = await Navigator.of(context, rootNavigator: true).push(route);
    if (picked == null || !_shows(c, control)) return;
    c.ui.chooseColor(control, picked[0], picked[1], picked[2]);
    _dispatch();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      if (size != _size) {
        _size = size;
        widget.onLayout(size);
      }
      final typing = _typing;
      return Focus(
        focusNode: _focus,
        onKeyEvent: _key,
        onFocusChange: (has) {
          if (!has && !_textFocus.hasFocus) _c.ui.blur();
          if (has && _c.ui.focus == 0) _c.ui.focusNext();
          _c.refresh();
        },
        child: Stack(
          children: [
            Positioned.fill(
              child: MouseRegion(
                cursor: _cursor,
                onExit: (_) {
                  _c.ui.leave();
                  _c.refresh();
                },
                // a pointer on a control is its own: a list around the view does not scroll with it
                child: RawGestureDetector(
                  gestures: {
                    _OnControl: GestureRecognizerFactoryWithHandlers<_OnControl>(
                      () => _OnControl(),
                      (r) => r
                        ..onControl = ((p) => _c.ui.controlAt(p.dx, p.dy) != 0)
                        ..wheel = widget.wheel,
                    ),
                  },
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: _down,
                    onPointerMove: _move,
                    onPointerUp: _up,
                    onPointerCancel: _lost,
                    onPointerHover: (e) {
                      _c.ui.hover(e.localPosition.dx, e.localPosition.dy);
                      _hover(e.localPosition);
                      _dispatch();
                    },
                    onPointerSignal: _signal,
                    onPointerPanZoomUpdate: (e) {
                      if (widget.wheel) _wheel(e.localPosition, e.panDelta.dy);
                    },
                    child: CustomPaint(painter: _Painter(_c), size: size),
                  ),
                ),
              ),
            ),
            if (typing != null)
              Positioned.fromRect(
                rect: _typingRect,
                child: Material(
                  child: CallbackShortcuts(
                    bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _commit(keep: false)},
                    child: TextField(
                      controller: _text,
                      focusNode: _textFocus,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, fontFamily: _c.fontFamily),
                      decoration: const InputDecoration.collapsed(hintText: null),
                      onSubmitted: (_) => _commit(),
                      onTapOutside: (_) => _commit(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _Painter extends CustomPainter {
  _Painter(this.controller) : super(repaint: controller);
  final PxsUiController controller;

  @override
  void paint(Canvas canvas, Size size) => controller._draw(canvas);

  @override
  bool shouldRepaint(_Painter old) => true;
}

class _OnControl extends OneSequenceGestureRecognizer {
  bool Function(Offset local) onControl = (_) => false;
  bool wheel = true;

  @override
  bool isPointerAllowed(PointerDownEvent event) => onControl(event.localPosition) && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    startTrackingPointer(event.pointer, event.transform);
    resolve(GestureDisposition.accepted);
  }

  // Two fingers on a trackpad, as the wheel
  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) => wheel && onControl(event.localPosition);

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    startTrackingPointer(event.pointer, event.transform);
    resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent || event is PointerPanZoomEndEvent) stopTrackingPointer(event.pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'a pointer on a pxs control';
}
