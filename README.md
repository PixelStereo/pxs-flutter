# pxs-flutter

[pxs-core](https://github.com/PixelStereo/pxs-core) for Flutter applications on iOS and Android.

| | |
|---|---|
| **Native library** | pxs-core's C interface built from source (`third_party/pxs-core`, a submodule pinned by tag) and linked into the app: a static library on iOS (`Pxs.open()` finds it in the process), `libpxs_c.so` on Android (to come). |
| **`PxsOscQueryClient`** | the other way round: reads a device's namespace over HTTP into pxs-core's remote tree (`PxsRemoteTree`: what a node is, a parameter's range and default, decided by pxs-core), follows its values (WebSocket `LISTEN`, or polling), and writes OSC over UDP. A reset is writing the node's `DEFAULT_VALUE`. |
| **`PxsOscQueryService`** | serves a `PxsTree` as an OSCQuery device: HTTP (namespace, `?VALUE`, `HOST_INFO`), a WebSocket that pushes what a client `LISTEN`s to and takes OSC, UDP for OSC, and the Bonjour announcement (`_oscjson._tcp`, `_osc._udp`). |

The Dart bindings stay in pxs-core (`dart/`, generated from the C header and checked by its CI); this package re-exports them.

```dart
Pxs.open();                                              // iOS: the library is in the process
final tree = PxsTree()
  ..addParameter('/capture/freeze', ParameterType.bool_, get: () => freeze, set: (v) => freeze = v == true);
final service = PxsOscQueryService(tree, name: 'My app');
await service.start();                                   // HTTP + WebSocket + UDP + Bonjour
// OSC "/capture/freeze T" from the network sets it; tree.changed('/capture/freeze') tells the listeners
```

An iOS app needs, in its `Info.plist`: `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_oscjson._tcp`, `_osc._udp`).

## Selecting a device parameter

Use `PxsDeviceTargetPicker` with `PxsTargetDevice.oscQuery` for a discovered namespace, or supply the configured paths of an OSC, MIDI, or DMX device. The callback returns the device ID and the full path. The host application can save that pair in an interaction or use its device transport to send a value.

## Developing

```sh
git submodule update --init
cmake -S third_party/pxs-core -B /tmp/pxs -DPXS_CORE_BUILD_SHARED_C=ON && cmake --build /tmp/pxs --target pxs_c
PXS_C_LIBRARY=/tmp/pxs/libpxs_c.dylib flutter test
python3 tool/gen_keep.py            # after updating pxs-core: regenerates the table that keeps the C functions linked on iOS
```

`pubspec_overrides.yaml` (not committed) points `pxs_core` at a sibling checkout.

## License

Dual-licensed like pxs-core: the GNU AGPL v3, or a commercial licence from Pixel Stereo.
