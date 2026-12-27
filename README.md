# pxs-flutter

[pxs-core](https://github.com/PixelStereo/pxs-core) for Flutter applications on iOS, Android, macOS, Windows and Linux. [OSCQontrol](https://github.com/PixelStereo/OSCQontrol) is built on it.

| | |
|---|---|
| **Native library** | pxs-core's C interface built from source (`third_party/pxs-core`, a submodule pinned to a commit on main) and linked into the app: a static library on iOS and macOS (`Pxs.open()` finds it in the process; one Swift Package for both in `darwin/`), `pxs_c.dll` / `libpxs_c.so` on Windows and Linux (CMake in `windows/` and `linux/`, bundled next to the executable), `libpxs_c.so` on Android (Gradle and the NDK, in `android/`). |
| **`PxsOscQueryClient`** | the other way round: reads a device's namespace over HTTP into pxs-core's remote tree (`PxsRemoteTree`: what a node is, a parameter's range and default, decided by pxs-core), follows its values (WebSocket `LISTEN`, or polling), and writes OSC over UDP. A reset is writing the node's `DEFAULT_VALUE`. |
| **`PxsOscQueryService`** | serves a `PxsTree` as an OSCQuery device: HTTP (namespace, `?VALUE`, `HOST_INFO`), a WebSocket that pushes what a client `LISTEN`s to and takes OSC, UDP for OSC, and the Bonjour announcement (`_oscjson._tcp`, `_osc._udp`). |

The Dart bindings come from `third_party/pxs-core/dart`, the same checkout that provides the native C library. This package re-exports the bindings.

```dart
Pxs.open();                                              // iOS: the library is in the process
final tree = PxsTree()
  ..addParameter('/capture/freeze', ParameterType.bool_, get: () => freeze, set: (v) => freeze = v == true);
final service = PxsOscQueryService(tree, name: 'My app');
await service.start();                                   // HTTP + WebSocket + UDP + Bonjour
// OSC "/capture/freeze T" from the network sets it, and the clients that listen are told. When the application changes it by itself,
// tree.changed('/capture/freeze') tells them
```

An iOS app needs, in its `Info.plist`: `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_oscjson._tcp`, `_osc._udp`).

## The shared widgets

`PxsUiView` shows pxs-core's widgets (`pxs::ui`): pointers, wheel, keyboard, text entry, menus and the colour sheet. The application owns the values. The interface is provisional.

```dart
final controls = PxsUiController(onEvent: (event) { /* after an edit, read controls.values(event.control) */ });
final knob = controls.add(PxsUiKind.knob, label: 'Position');
PxsUiView(controller: controls, onLayout: (size) => controls.setBounds(knob, const Rect.fromLTWH(0, 0, 90, 130)));
```

[example](example/README.md) shows them all.

## Selecting a device parameter

Use `PxsDeviceTargetPicker` with `PxsTargetDevice.oscQuery` for a discovered namespace, or supply the configured paths of an OSC, MIDI, or DMX device. The callback returns the device ID and the full path. The host application can save that pair in an interaction or use its device transport to send a value.

## Developing

```sh
git submodule update --init --recursive
flutter pub get
cmake -S third_party/pxs-core -B /tmp/pxs -DPXS_CORE_BUILD_SHARED_C=ON && cmake --build /tmp/pxs --target pxs_c
PXS_C_LIBRARY=/tmp/pxs/libpxs_c.dylib flutter test
python3 tool/gen_keep.py            # after updating pxs-core: regenerates the table that keeps the C functions linked on iOS
```

After successful CI on `pxs-core/main`, the PixelStereo Dependency Bot proposes updates to the pxs-core submodule commit. If the C API changes, include the regenerated iOS symbol table in the same PR.

## License

Dual-licensed like pxs-core: the GNU AGPL v3, or a commercial licence from Pixel Stereo.
