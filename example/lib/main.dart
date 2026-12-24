// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'package:flutter/material.dart';
import 'package:pxs_flutter/pxs_flutter.dart';

import 'gallery.dart';

void main() {
  Pxs.open();
  runApp(const MaterialApp(title: 'pxs widgets', debugShowCheckedModeBanner: false, home: Gallery()));
}
