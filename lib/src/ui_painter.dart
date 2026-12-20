// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:pxs_core/pxs_core.dart';

/// Replays what one of pxs-core's shared widgets draws, in order. A text never leaves its rect: it is elided, except a value,
/// which is drawn smaller.
void paintPxsCommands(Canvas canvas, List<PxsUiCommand> commands, {String? fontFamily}) {
  final saved = canvas.getSaveCount();
  for (final c in commands) {
    final rect = Rect.fromLTWH(c.x, c.y, c.w, c.h);
    final rounded = RRect.fromRectAndRadius(rect, Radius.circular(c.radius.clamp(0, rect.shortestSide.abs() / 2)));
    switch (c.kind) {
      case PxsUiCommandKind.fillRect:
        canvas.drawRRect(rounded, _paint(c));
      case PxsUiCommandKind.strokeRect:
        canvas.drawRRect(rounded, _stroke(c));
      case PxsUiCommandKind.fillCircle:
        canvas.drawCircle(Offset(c.centerX, c.centerY), c.radius, _paint(c));
      case PxsUiCommandKind.arc: // radians clockwise from the x axis, as Flutter counts them
        canvas.drawArc(
          Rect.fromCircle(center: Offset(c.centerX, c.centerY), radius: c.radius),
          c.start,
          c.sweep,
          false,
          _stroke(c),
        );
      case PxsUiCommandKind.line:
        canvas.drawLine(Offset(c.fromX, c.fromY), Offset(c.toX, c.toY), _stroke(c));
      case PxsUiCommandKind.text:
        _text(canvas, c, fontFamily);
      case PxsUiCommandKind.path:
        if (c.points.isEmpty) break;
        final path = Path()..moveTo(c.points.first.$1, c.points.first.$2);
        for (final p in c.points) {
          path.lineTo(p.$1, p.$2);
        }
        canvas.drawPath(path, c.width > 0 ? _stroke(c) : _paint(c));
      case PxsUiCommandKind.clipPush:
        canvas.save();
        canvas.clipRRect(rounded);
      case PxsUiCommandKind.clipPop:
        if (canvas.getSaveCount() > saved) canvas.restore();
    }
  }
  canvas.restoreToCount(saved);
}

Paint _paint(PxsUiCommand c) {
  final paint = Paint()
    ..isAntiAlias = true
    ..color = Color(c.colorFrom);
  if (c.paintKind == PxsUiPaintKind.solid) return paint;
  final stops = [...c.stops]..sort((a, b) => a.$1.compareTo(b.$1));
  final colors = [Color(c.colorFrom), for (final s in stops) Color(s.$2), Color(c.colorTo)];
  final at = [0.0, for (final s in stops) s.$1.clamp(0.0, 1.0), 1.0];
  paint.color = const Color(0xFF000000); // a shader is drawn with the paint's opacity
  paint.shader = c.paintKind == PxsUiPaintKind.linear
      ? ui.Gradient.linear(Offset(c.ax, c.ay), Offset(c.bx, c.by), colors, at)
      : ui.Gradient.radial(Offset(c.ax, c.ay), c.paintRadius > 0 ? c.paintRadius : 1, colors, at);
  return paint;
}

Paint _stroke(PxsUiCommand c) => _paint(c)
  ..style = PaintingStyle.stroke
  ..strokeWidth = c.width
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

void _text(Canvas canvas, PxsUiCommand c, String? fontFamily) {
  if (c.w <= 0 || c.size <= 0) return;
  TextPainter layout(double size) => TextPainter(
    text: TextSpan(
      text: c.text,
      style: TextStyle(
        fontSize: size,
        fontFamily: fontFamily,
        fontWeight: c.bold ? FontWeight.bold : FontWeight.normal,
        color: Color(c.colorFrom),
      ),
    ),
    textDirection: TextDirection.ltr,
    textAlign: const [TextAlign.left, TextAlign.center, TextAlign.right][c.align.index],
    maxLines: c.whole ? null : c.lines,
    ellipsis: c.whole ? null : '\u2026',
  );
  var painter = layout(c.size);
  if (c.whole) {
    painter.layout();
    if (painter.width > c.w) {
      final smaller = c.size * c.w / painter.width * 0.98;
      painter.dispose();
      painter = layout(smaller);
    }
  }
  painter.layout(minWidth: c.w, maxWidth: c.w);
  painter.paint(canvas, Offset(c.x, c.y + (c.h - painter.height) / 2));
  painter.dispose();
}
