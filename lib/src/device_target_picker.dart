// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:pxs_core/pxs_core.dart';

typedef PxsDeviceTarget = ({String deviceId, String path});

/// An application's device and the complete addresses it can write.
class PxsTargetDevice {
  const PxsTargetDevice({
    required this.id,
    required this.name,
    required this.paths,
  });

  factory PxsTargetDevice.oscQuery({
    required String id,
    required String name,
    required PxsRemoteTree tree,
  }) {
    return PxsTargetDevice(
      id: id,
      name: name,
      paths: [
        for (final path in tree.leaves())
          if (_writableScalar(tree.node(path))) path,
      ],
    );
  }

  final String id;
  final String name;
  final List<String> paths;

  static bool _writableScalar(PxsRemoteNode? node) {
    final parameter = node?.param;
    return parameter != null &&
        parameter.canWrite &&
        !parameter.signal &&
        !parameter.action &&
        const {'float', 'int', 'bool'}.contains(parameter.type);
  }
}

/// A device menu grouped by address, returning a device ID and full path.
/// Use the same device IDs the application stores with its mappings.
class PxsDeviceTargetPicker extends StatelessWidget {
  const PxsDeviceTargetPicker({
    super.key,
    required this.devices,
    required this.onSelected,
    this.selected,
    this.child = const Text('Devices'),
  });

  final List<PxsTargetDevice> devices;
  final ValueChanged<PxsDeviceTarget> onSelected;
  final PxsDeviceTarget? selected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      menuChildren: devices.isEmpty
          ? const [MenuItemButton(child: Text('No devices'))]
          : [
              for (final device in devices)
                SubmenuButton(
                  menuChildren: _entries(device),
                  child: Text(device.name),
                ),
            ],
      builder: (context, controller, _) => TextButton(
        onPressed: () =>
            controller.isOpen ? controller.close() : controller.open(),
        child: child,
      ),
    );
  }

  List<Widget> _entries(PxsTargetDevice device) {
    final root = _TargetNode();
    for (final path in device.paths) {
      if (path.isEmpty) continue;
      var parent = root;
      final relative = path.startsWith('/') ? path.substring(1) : path;
      for (final segment
          in relative.isEmpty ? const <String>[] : relative.split('/')) {
        parent = parent.children.putIfAbsent(segment, _TargetNode.new);
      }
      parent.path = path;
    }
    return root.path == null && root.children.isEmpty
        ? const [MenuItemButton(child: Text('No writable parameters'))]
        : _branch(device.id, root);
  }

  List<Widget> _branch(String id, _TargetNode node) => [
    if (node.path case final path?) _item(id, path, path),
    for (final entry in node.children.entries)
      if (entry.value.children.isEmpty && entry.value.path != null)
        _item(id, entry.value.path!, entry.key.isEmpty ? '/' : entry.key)
      else
        SubmenuButton(
          menuChildren: _branch(id, entry.value),
          child: Text(entry.key.isEmpty ? '/' : entry.key),
        ),
  ];

  Widget _item(String id, String path, String label) {
    final target = (deviceId: id, path: path);
    return MenuItemButton(
      leadingIcon: selected == target ? const Icon(Icons.check) : null,
      onPressed: () => onSelected(target),
      child: Text(label),
    );
  }
}

class _TargetNode {
  String? path;
  final children = SplayTreeMap<String, _TargetNode>();
}
