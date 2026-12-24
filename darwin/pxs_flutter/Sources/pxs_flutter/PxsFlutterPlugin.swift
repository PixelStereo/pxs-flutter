#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif
import PxsCoreNative

/// No channel: pxs-core is reached through dart:ffi. Registering only makes sure the linker keeps the C interface (a release build
/// strips what nothing references, and DynamicLibrary.process() could then not find the functions).
public class PxsFlutterPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    var count: Int32 = 0
    _ = pxs_flutter_keep(&count)
  }
}
